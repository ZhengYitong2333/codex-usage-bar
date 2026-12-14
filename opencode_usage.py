"""Read OpenCode local usage stats and the OpenCode Go allowance.

The background service publishes its endpoint and a private local password in
$XDG_STATE_HOME/opencode/service.json. Reading that file is the documented
discovery contract for OpenCode clients. Neither value is logged or persisted.
"""
import base64
import hashlib
import datetime as dt
import json
import math
import os
import shutil
import sqlite3
import subprocess
import time
import http.client
import urllib.error
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import codex_routes
import metrics
from settings import SUPPORT, atomic_write


class OpenCodeError(Exception):
    """A safe, user-facing error without credentials or raw output."""


def number(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)


def timestamp(value):
    if isinstance(value, str):
        try:
            parsed = dt.datetime.fromisoformat(value.replace('Z', '+00:00'))
        except ValueError:
            return None
        return parsed.timestamp()
    if not number(value):
        return None
    # OpenCode sends milliseconds; tolerate seconds from older builds.
    return value / 1000 if value > 10**12 else value


def local_time(value):
    return dt.datetime.fromtimestamp(value).strftime('%m-%d %H:%M')


def countdown(value, now):
    if not number(value) or value <= now:
        return '已到期'
    seconds = int(value - now)
    days, remainder = divmod(seconds, 86400)
    hours, remainder = divmod(remainder, 3600)
    minutes = remainder // 60
    if days:
        return f'{days}天{hours}小时'
    if hours:
        return f'{hours}小时{minutes}分'
    return f'{max(1, minutes)}分钟'


def compact(value):
    value = int(value or 0)
    for scale, suffix in ((1_000_000_000, 'B'), (1_000_000, 'M'), (1_000, 'k')):
        if value >= scale:
            return f'{value / scale:.1f}'.rstrip('0').rstrip('.') + suffix
    return str(value)


def find_opencode():
    candidates = [
        str(Path(__file__).resolve().parent / 'opencode'),
        shutil.which('opencode'),
        str(Path.home() / '.local/bin/opencode'),
        str(Path.home() / '.opencode/bin/opencode'),
        str(Path.home() / '.volta/bin/opencode'),
        str(Path.home() / '.asdf/shims/opencode'),
        '/opt/homebrew/bin/opencode',
        '/usr/local/bin/opencode',
    ]
    node_versions = Path.home() / '.nvm/versions/node'
    if node_versions.is_dir():
        candidates = [str(path) for path in sorted(node_versions.glob('*/bin/opencode'), reverse=True)] + candidates
    for candidate in candidates:
        if candidate and os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            return candidate
    raise OpenCodeError('未找到 OpenCode CLI')


def service_registration():
    state = Path(os.environ.get('XDG_STATE_HOME', str(Path.home() / '.local/state')))
    path = state / 'opencode' / 'service.json'
    try:
        info = json.loads(path.read_text())
    except (OSError, ValueError):
        return None
    if not isinstance(info, dict) or not isinstance(info.get('url'), str):
        return None
    return info


LOCAL_OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def local_json(info, path, timeout):
    request = urllib.request.Request(info['url'].rstrip('/') + path,
                                     headers={'Accept': 'application/json'})
    password = info.get('password')
    if isinstance(password, str):
        token = base64.b64encode(f'opencode:{password}'.encode()).decode('ascii')
        request.add_unredirected_header('Authorization', 'Basic ' + token)
    with LOCAL_OPENER.open(request, timeout=timeout) as response:
        return json.load(response)


def usage_limits(timeout=8):
    """Go allowance and Console budgets from the local OpenCode service.

    Returns a (payload, status) pair. status is one of ok, signed_out,
    unsupported, or unavailable, so the UI can explain why meters are empty.
    """
    info = service_registration()
    if info is None:
        return None, 'unavailable'
    try:
        data = local_json(info, '/api/experimental/usage/limits', timeout)
        return (data, 'ok') if isinstance(data, dict) else (None, 'signed_out')
    except urllib.error.HTTPError as error:
        if error.code in (401, 403):
            raise OpenCodeError('OpenCode 本地服务认证失败') from None
        if error.code == 404:
            return None, 'unsupported'  # This OpenCode release has no limits route.
        raise OpenCodeError('OpenCode 额度接口暂时不可用') from None
    except http.client.HTTPException:
        return None, 'unavailable'
    except (urllib.error.URLError, OSError, ValueError):
        return None, 'unavailable'


def console_credential(integration="opencode"):
    """The signed-in OpenCode credential, read from OpenCode's own store.

    OpenCode keeps integration credentials in its local database. Reading it
    here only fills the Authorization header of the user's own Console
    requests; the value is never logged, stored, or shown.

    Returns (credential, status) where status is "ok", "signed_out" or
    "unreadable", so a locked database is not reported as a missing sign-in.
    """
    data_home = Path(os.environ.get('XDG_DATA_HOME', str(Path.home() / '.local/share')))
    database = data_home / 'opencode' / 'opencode.db'
    if not database.is_file():
        return None, 'signed_out'
    try:
        connection = sqlite3.connect(f'file:{database}?mode=ro', uri=True, timeout=2)
        try:
            rows = connection.execute(
                "select integration_id, value, active from credential").fetchall()
        finally:
            connection.close()
    except sqlite3.Error:
        return None, 'unreadable'
    for integration_id, raw, active in rows:
        if integration_id != integration or not active:
            continue
        try:
            value = json.loads(raw)
        except (TypeError, ValueError):
            continue
        if not isinstance(value, dict):
            continue
        metadata = value.get('metadata') if isinstance(value.get('metadata'), dict) else {}
        token = value.get('access') if value.get('type') == 'oauth' else value.get('key')
        if not isinstance(token, str) or not token:
            continue
        return {'token': token, 'org_id': metadata.get('orgID'),
                'org_name': metadata.get('orgName'),
                'server': metadata.get('server')}, 'ok'
    return None, 'signed_out'


def console_server(credential):
    server = credential.get('server')
    if not isinstance(server, str) or not server:
        server = 'https://opencode.ai/console'
    # Credentials saved before August 2026 name the retired console host.
    if server.startswith('https://console.opencode.ai'):
        server = 'https://opencode.ai' + server[len('https://console.opencode.ai'):]
    return server.rstrip('/')


class ConsoleConnectionError(OpenCodeError):
    """The remote request can be retried on another route."""


def console_request(url, credential, timeout=8, org_header='x-org-id'):
    # macOS curl supports the same HTTP(S) and SOCKS proxies as the Codex CLI.
    # Feed private headers on stdin so they never appear in the process arguments.
    headers = ['Authorization: Bearer ' + credential['token']]
    org_id = credential.get('org_id')
    if isinstance(org_id, str) and org_id:
        headers.append(f'{org_header}: {org_id}')
    if any('\r' in header or '\n' in header for header in headers):
        raise OpenCodeError('OpenCode 凭据格式不正确')
    def request(env):
        try:
            code, status, body = codex_routes.curl_get(url, headers, timeout, env, follow_redirects=True)
        except subprocess.TimeoutExpired:
            raise ConsoleConnectionError('OpenCode 额度查询超时，请稍后重试') from None
        except OSError:
            raise OpenCodeError('无法启动 OpenCode 额度查询') from None
        if status == b'401':
            raise OpenCodeError('OpenCode 登录凭据已失效，请重新登录')
        if status == b'403':
            raise OpenCodeError('OpenCode 额度查询被拒绝（HTTP 403），请检查 Go 订阅或访问权限')
        if status == b'429':
            raise OpenCodeError('OpenCode 额度接口暂时限流，请稍后重试')
        if code in codex_routes.CURL_CONNECTION_ERRORS:
            raise ConsoleConnectionError('OpenCode 额度连接失败，请稍后重试')
        if code or not status.startswith(b'2'):
            raise OpenCodeError('OpenCode Console 额度接口暂时不可用')
        try:
            return json.loads(body)
        except ValueError:
            raise OpenCodeError('无法解析 OpenCode 额度响应') from None

    return codex_routes.routed_request(codex_routes.OPENCODE_ROUTE_FILE, request, ConsoleConnectionError)


def console_limits(timeout=8):
    """Go allowance and Console budgets straight from the Console API.

    OpenCode releases before 2.2 do not expose the local limits route, so the
    same two Console endpoints the CLI uses are called directly.
    """
    credential, credential_status = console_credential()
    go_credential, go_status = console_credential('opencode-go')
    if go_credential is None:
        go_credential = credential
    if go_credential is None:
        if 'unreadable' in (go_status, credential_status):
            return None, 'unreadable'
        return None, 'no_credentials'
    payload = {'workspace': None, 'go': None, 'budgets': []}
    error = None
    server = console_server(go_credential)
    parsed = urllib.parse.urlsplit(server)
    try:
        usage = console_request(parsed.scheme + '://' + parsed.netloc + '/zen/go/v1/usage',
                                go_credential, timeout, org_header='x-opencode-org-id')
        if isinstance(usage, dict) and isinstance(usage.get('usage'), dict):
            payload['go'] = usage['usage']
    except OpenCodeError as exc:
        error = exc
        if '凭据已失效' in str(exc):
            return None, 'signed_out'

    # Go provider keys authorize Go usage, not Console workspace budgets.
    if credential is not None:
        server = console_server(credential)
        try:
            budgets = console_request(server + '/api/policies/current-budgets', credential, timeout)
            if isinstance(budgets, list):
                payload['budgets'] = budgets
        except OpenCodeError as exc:
            error = error or exc
        org_id = credential.get('org_id')
        payload['workspace'] = {'id': org_id, 'name': credential.get('org_name'),
                                'usageURL': server + '/' + str(org_id) + '/activity/overview'}
    if payload['go'] is None and not payload['budgets']:
        if error:
            raise error
        return None, 'unavailable'
    return payload, 'ok'


def read_stats(binary, days=7, timeout=45):
    command = [binary, 'stats', '--json', '--days', str(days)]
    try:
        result = subprocess.run(command, capture_output=True, text=True, timeout=timeout)
    except (OSError, subprocess.SubprocessError):
        raise OpenCodeError('OpenCode 统计查询超时或失败') from None
    if result.returncode != 0:
        message = (result.stderr or '').lower()
        if 'unknown' in message or 'argument' in message or 'json' in message:
            raise OpenCodeError('当前 OpenCode 版本不支持 stats --json，请升级')
        raise OpenCodeError('OpenCode 统计查询失败')
    try:
        stats = json.loads(result.stdout)
    except ValueError:
        raise OpenCodeError('无法解析 OpenCode 统计结果') from None
    if not isinstance(stats, dict):
        raise OpenCodeError('OpenCode 统计结果格式不正确')
    return stats


def local_stats(now, days=7, timeout=8):
    """Aggregate usage from the running OpenCode service.

    Newer releases expose the same statistics as `opencode stats` on the local
    server, including per-model totals. Returns None when the service or the
    route is unavailable so the caller can fall back to the CLI.
    """
    info = service_registration()
    if info is None:
        return None
    start = dt.datetime.fromtimestamp(now).replace(hour=0, minute=0, second=0, microsecond=0)
    start -= dt.timedelta(days=max(0, days - 1))
    parameters = urllib.parse.urlencode({'from': int(start.timestamp() * 1000),
                                         'to': int(now * 1000), 'tools': 'none'})
    try:
        payload = local_json(info, '/api/experimental/session/stats?' + parameters, timeout)
    except (urllib.error.HTTPError, http.client.HTTPException, urllib.error.URLError,
            OSError, ValueError):
        return None
    data = payload.get('data') if isinstance(payload, dict) else None
    if not isinstance(data, dict) or not isinstance(data.get('tokens'), dict):
        return None
    window = data.get('range')
    if not isinstance(window, dict) or not number(window.get('from')):
        data['range'] = {'from': start.timestamp() * 1000, 'to': now * 1000}
    return data


class ServiceStatsUnavailable(OpenCodeError):
    """Retry the complete set of calendar windows against one CLI."""


def remaining_time(deadline):
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        raise OpenCodeError('OpenCode 统计查询超时')
    return remaining


def stats_window(binary, now, days, deadline):
    timeout = remaining_time(deadline)
    if binary is not None:
        return read_stats(binary, days=days, timeout=timeout)
    stats = local_stats(now, days=days, timeout=min(timeout, 8))
    if stats is None:
        raise ServiceStatsUnavailable('OpenCode 本地统计服务不可用')
    return stats


def token_counts(stats):
    tokens = stats.get('tokens')
    if not isinstance(tokens, dict):
        raise OpenCodeError('OpenCode 未提供 token 统计')
    cache = tokens.get('cache') or {}
    if not isinstance(cache, dict):
        raise OpenCodeError('OpenCode token 统计格式不正确')
    values = [tokens.get('input', 0), tokens.get('output', 0),
              tokens.get('reasoning', 0), cache.get('read', 0), cache.get('write', 0)]
    if not all(number(value) and value >= 0 for value in values):
        raise OpenCodeError('OpenCode token 统计格式不正确')
    return {'input_tokens': int(values[0]), 'output_tokens': int(values[1]),
            'tokens': int(sum(values))}


def read_history(binary, now, deadline, known=None):
    """Derive calendar-day tokens from cumulative calendar-day windows.

    `known` carries the window already fetched so it is not queried twice.
    Windows come from the local service when it offers statistics, otherwise
    from `opencode stats --json`.
    """
    today = dt.datetime.fromtimestamp(now).date()
    previous = dict.fromkeys(('input_tokens', 'output_tokens', 'tokens'), 0)
    history = []
    for days in range(1, 8):
        stats = known[days] if known and days in known else stats_window(binary, now, days, deadline)
        day = today - dt.timedelta(days=days - 1)
        window = stats.get('range')
        start = timestamp(window.get('from')) if isinstance(window, dict) else None
        if start is None or dt.datetime.fromtimestamp(start).date() != day:
            raise OpenCodeError('OpenCode 未提供按自然日统计的用量')
        counts = token_counts(stats)
        if any(counts[key] < previous[key] for key in previous):
            raise OpenCodeError('OpenCode 累计统计发生变化，请稍后重试')
        entry = {key: max(0, counts[key] - previous[key]) for key in previous}
        entry.update(date=day.strftime('%m-%d'), text=compact(entry['tokens']))
        history.append(entry)
        previous = counts
    return list(reversed(history))


def history_cache_path(binary=None):
    if binary:
        path = Path(binary).resolve()
        try:
            stat = path.stat()
            version = (stat.st_mtime_ns, stat.st_size)
        except OSError:
            version = None
        identity = repr(('opencode-cli-v2', str(path), version, str(Path.cwd()), time.tzname))
    else:
        # The service aggregates every project, so the working directory
        # does not change the numbers.
        identity = repr(('opencode-service-v2', time.tzname))
    return SUPPORT / ('opencode-history-' + hashlib.sha256(identity.encode()).hexdigest()[:16] + '.json')


def cached_history(binary, now, seven_day_stats, deadline, cache_file=None):
    """Refresh today's counts; reuse completed days while the seven-day total agrees."""
    cache_file = cache_file or history_cache_path(binary)
    today_stats = stats_window(binary, now, 1, deadline)
    # Validate the CLI's natural-day range even when cached days are reusable.
    today = read_history_day(today_stats, now)
    start = timestamp((seven_day_stats.get('range') or {}).get('from')) if isinstance(seven_day_stats.get('range'), dict) else None
    if start is None or dt.datetime.fromtimestamp(start).date() != dt.datetime.fromtimestamp(now).date() - dt.timedelta(days=6):
        raise OpenCodeError('OpenCode 未提供按自然日统计的用量')
    counts = token_counts(seven_day_stats)
    day = dt.datetime.fromtimestamp(now).date().isoformat()
    try:
        cached = json.loads(cache_file.read_text())
        history = cached['history']
        expected = [(dt.datetime.fromtimestamp(now).date() - dt.timedelta(days=i)).strftime('%m-%d')
                    for i in range(6, -1, -1)]
        if (cached['day'] == day and len(history) == 7
                and [entry['date'] for entry in history] == expected
                and all(all(number(entry[key]) and entry[key] >= 0 for key in counts) for entry in history)):
            history[-1] = today
            if all(sum(entry[key] for entry in history) == value for key, value in counts.items()):
                return [{**{key: entry[key] for key in counts}, 'date': date, 'text': compact(entry['tokens'])}
                        for date, entry in zip(expected, history)]
    except (OSError, ValueError, KeyError, TypeError):
        pass
    history = read_history(binary, now, deadline, known={1: today_stats, 7: seven_day_stats})
    try:
        atomic_write(cache_file, json.dumps({'day': day, 'history': history}))
    except OSError:
        pass  # A read-only cache must not hide successfully queried usage.
    return history


def read_history_day(stats, now):
    start = timestamp((stats.get('range') or {}).get('from')) if isinstance(stats.get('range'), dict) else None
    date = dt.datetime.fromtimestamp(now).date()
    if start is None or dt.datetime.fromtimestamp(start).date() != date:
        raise OpenCodeError('OpenCode 未提供按自然日统计的用量')
    counts = token_counts(stats)
    return {**counts, 'date': date.strftime('%m-%d'), 'text': compact(counts['tokens'])}


def meter(key, label, raw, now, display):
    if not isinstance(raw, dict) or not number(raw.get('percent')):
        return None
    used = min(100.0, max(0.0, float(raw['percent'])))
    resets = timestamp(raw.get('resetsAt'))
    status = raw.get('status')
    limited = bool(raw.get('limited')) or status == 'rate-limited'
    return {
        'key': key,
        'label': label,
        'used': used,
        'remaining': 100 - used,
        'amount': 100 - used if display == 'remaining' else used,
        'limited': limited,
        'resets_at': resets,
        'reset_text': (countdown(resets, now) + '后重置') if resets and resets > now else None,
        'reset_clock': local_time(resets) if resets else None,
    }


def budget(label, raw, now):
    if not isinstance(raw, dict):
        return None
    # Both routes report US dollars; only the field names differ.
    limit = raw.get('limit', raw.get('limitDollars'))
    spent = raw.get('spent', raw.get('spentDollars'))
    if not number(limit) or float(limit) <= 0:
        return None
    limit = float(limit)
    spent = float(spent) if number(spent) else 0.0
    resets = timestamp(raw.get('resetsAt'))
    return {
        'label': label,
        'limit': limit,
        'spent': spent,
        'remaining': max(0.0, limit - spent),
        'percent': min(100.0, max(0.0, spent / limit * 100)),
        'resets_at': resets,
        'reset_text': (countdown(resets, now) + '后重置') if resets and resets > now else None,
    }


def count(value, default=0):
    """A count from untrusted CLI output; anything unexpected reads as zero."""
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return default
    if isinstance(value, float) and (value != value or value in (float('inf'), float('-inf'))):
        return default
    return int(value)


def model_usage(items, total):
    """Per-model tokens, largest first; unusable entries are dropped."""
    result = []
    for item in items if isinstance(items, list) else []:
        if not isinstance(item, dict):
            continue
        ref = item.get('model')
        if not isinstance(ref, dict):
            continue
        identifier = ref.get('id')
        if not isinstance(identifier, str) or not identifier:
            continue
        try:
            value = token_counts(item)['tokens']
        except OpenCodeError:
            continue
        provider = ref.get('providerID')
        result.append({
            'id': identifier,
            'provider': provider if isinstance(provider, str) and provider else None,
            'tokens': value,
            'cost': float(item['cost']) if number(item.get('cost')) else None,
            'share': round(value / total * 100, 1) if total > 0 else 0.0,
        })
    result.sort(key=lambda entry: entry['tokens'], reverse=True)
    return result


def normalize(stats, limits, days, display, now,
              show_go=True, show_rolling=True, show_weekly=True, show_monthly=True,
              show_stats=True, show_cost=True):
    tokens = stats.get('tokens') if isinstance(stats.get('tokens'), dict) else {}
    cache = tokens.get('cache') if isinstance(tokens.get('cache'), dict) else {}
    values = {
        'input': count(tokens.get('input')),
        'output': count(tokens.get('output')),
        'reasoning': count(tokens.get('reasoning')),
        'cache_read': count(cache.get('read')),
        'cache_write': count(cache.get('write')),
    }
    total = sum(values.values())
    activity = []
    for item in stats.get('activity') or []:
        if isinstance(item, dict) and isinstance(item.get('date'), str) and number(item.get('steps')):
            activity.append({'date': item['date'], 'steps': count(item['steps'])})
    peak = max([item['steps'] for item in activity] + [1])
    for item in activity:
        item['level'] = min(4, round(item['steps'] / peak * 4)) if item['steps'] else 0
    result = {
        'available': True,
        'days': days,
        'display': display,
        'workspace': None,
        'usage_url': None,
        'go': None,
        'go_meters': [],
        'menu_bar_meters': [],
        'budgets': [],
        'show_go': show_go,
        'limits_status': None,
        'stats': {
            'tokens': values,
            'total': total,
            'total_text': compact(total),
            'input_text': compact(values['input']),
            'output_text': compact(values['output']),
            'cost': float(stats['cost']) if number(stats.get('cost')) else None,
            'sessions': count(stats.get('sessions')),
            'active_days': count(stats.get('activeDays')),
            'streak': count(stats.get('streak')),
            'activity': activity,
            'models': model_usage(stats.get('models'), total),
        },
        'updated': time.time(),
        'error': None,
    }
    if isinstance(limits, dict):
        workspace = limits.get('workspace')
        if isinstance(workspace, dict):
            result['workspace'] = workspace.get('name') or None
            result['usage_url'] = workspace.get('usageURL') if isinstance(workspace.get('usageURL'), str) else None
        go = limits.get('go')
        if isinstance(go, dict):
            labels = [(key, metrics.QUOTA_LABELS[key]) for key in ('rolling', 'weekly', 'monthly')]
            meters = {key: meter(key, label, go.get(key), now, display) for key, label in labels}
            result['menu_bar_meters'].extend(m for m in meters.values() if m is not None)
            enabled = {'rolling': show_rolling, 'weekly': show_weekly, 'monthly': show_monthly}
            if not show_go:
                enabled = {key: False for key in enabled}
            result['go'] = {key: m for key, m in meters.items() if enabled[key] and m is not None}
            result['go_meters'] = [m for m in result['go'].values() if m]
            result['go'] = result['go'] if result['go_meters'] else None
        budgets = limits.get('budgets') if isinstance(limits.get('budgets'), list) else []
        for index, raw in enumerate(budgets):
            entry = budget('月度预算' if len(budgets) == 1 else f'预算 {index + 1}', raw, now)
            if entry:
                result['budgets'].append(entry)
    if not show_cost and result['stats']:
        result['stats']['cost'] = None
        for entry in result['stats']['models']:
            entry['cost'] = None
    if not show_stats:
        result['stats'] = None
    return result


def collect_stats(cli, now, days, timeout):
    deadline = time.monotonic() + timeout
    binary = None  # Start with the service. All windows in one trend use this source.
    stats = {}
    try:
        while True:
            try:
                stats = stats_window(binary, now, days, deadline)
                seven = stats if days == 7 else stats_window(binary, now, 7, deadline)
                history = cached_history(binary, now, seven, deadline)
                return stats, history, None
            except ServiceStatsUnavailable:
                remaining_time(deadline)
                binary = cli or find_opencode()
    except OpenCodeError as error:
        return stats, [], str(error)


def collect_limits(cli):
    limits = None
    limits_status = 'unavailable'
    error = None
    try:
        limits, limits_status = usage_limits()
    except OpenCodeError as exc:
        error = str(exc)
    if limits_status in ('unsupported', 'unavailable', 'signed_out'):
        try:
            console, console_status = console_limits()
        except OpenCodeError as exc:
            console, console_status = None, 'unavailable'
            error = error or str(exc)
        if console is not None:
            limits, limits_status = console, console_status
            error = None
        elif console_status == 'no_credentials':
            if error is not None:
                limits_status = 'unavailable'
            elif not cli and limits_status == 'unavailable':
                try:
                    find_opencode()
                    limits_status = 'signed_out'
                except OpenCodeError as exc:
                    limits_status = 'missing_cli'
                    error = str(exc)
            else:
                limits_status = 'signed_out'
        else:
            limits_status = console_status
            if console_status == 'signed_out':
                error = None
    return limits, limits_status, error


def query(days=7, display='remaining', timeout=45, cli=None,
          show_go=True, show_rolling=True, show_weekly=True, show_monthly=True,
          show_stats=True, show_cost=True, on_quota=None):
    if cli:
        cli = str(Path(cli).expanduser())
        if not (os.path.isfile(cli) and os.access(cli, os.X_OK)):
            raise OpenCodeError('OpenCode CLI 路径无效')
    now = time.time()

    def snapshot(stats, include_stats):
        result = normalize(stats, limits, days, display, now, show_go=show_go,
                           show_rolling=show_rolling, show_weekly=show_weekly,
                           show_monthly=show_monthly, show_stats=include_stats, show_cost=show_cost)
        result['limits_status'] = limits_status
        result['error'] = error
        result['queried_at'] = now
        result['updated'] = quota_time
        return result

    with ThreadPoolExecutor(max_workers=1) as pool:
        pending = pool.submit(collect_stats, cli, now, days, timeout) if show_stats else None
        limits, limits_status, error = collect_limits(cli)
        quota_time = time.time()
        if pending is None:
            return empty(error) if limits_status == 'missing_cli' else snapshot({}, False)
        if on_quota and limits_status == 'ok':
            on_quota(snapshot({}, False))
        stats, history, stats_error = pending.result()
    if limits_status == 'missing_cli':
        if not stats:
            return empty(error)
        limits_status, error = 'signed_out', None
    result = snapshot(stats, True)
    if result['stats'] is not None:
        result['stats']['updated'] = time.time()
        result['stats']['history'] = history
        result['stats']['today_text'] = history[-1]['text'] if history else None
        if stats_error:
            result['stats']['error'] = stats_error
    return result


def empty(reason):
    return {'available': False, 'reason': reason, 'error': reason, 'updated': time.time()}
