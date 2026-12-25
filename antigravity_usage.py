"""Query Antigravity model-group quotas via the official `agy` CLI."""
import datetime as dt
import json
import math
import os
import re
import shutil
import subprocess
import time
from pathlib import Path

import codex_routes
import metrics


class AntigravityError(Exception):
    """A safe, user-facing error without credentials or raw CLI output."""


class NotFoundError(AntigravityError):
    """The Antigravity CLI binary could not be located."""


class AuthError(AntigravityError):
    """The Antigravity account is not signed in or its session expired."""


class VerificationRequired(AntigravityError):
    """The CLI needs an account check in the browser, not another login."""


class ConnectionFailure(AntigravityError):
    """A transport failure for which another network route may work."""


BUCKET_KEYS = {
    'gemini-5h': ('gemini', '5h', 'gemini_5h'),
    'gemini-weekly': ('gemini', 'weekly', 'gemini_weekly'),
    '3p-5h': ('3p', '5h', '3p_5h'),
    '3p-weekly': ('3p', 'weekly', '3p_weekly'),
}
CANONICAL_KEYS = frozenset(item[2] for item in BUCKET_KEYS.values())
MISSING_WINDOW_LABELS = {
    'gemini_5h': 'Gemini 5 小时',
    'gemini_weekly': 'Gemini 每周',
    '3p_5h': 'Claude/GPT 5 小时',
    '3p_weekly': 'Claude/GPT 每周',
}
GROUP_LABELS = {'gemini': 'Gemini 模型', '3p': 'Claude / GPT'}
GROUP_SHORT_LABELS = {'gemini': 'Gemini', '3p': 'Claude/GPT'}
WINDOW_ORDER = {'5h': 0, 'weekly': 1}
GROUP_ORDER = {'gemini': 0, '3p': 1}


def number(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)


def timestamp(value):
    if isinstance(value, str):
        text = value.strip()
        if not text:
            return None
        try:
            return dt.datetime.fromisoformat(text.replace('Z', '+00:00')).timestamp()
        except ValueError:
            return None
    if number(value) and 0 < value < 253402300800:
        return float(value)
    return None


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


def find_antigravity(cli=None):
    if cli is not None:
        configured = cli.strip()
        if configured:
            path = str(Path(configured).expanduser())
            if os.path.isfile(path) and os.access(path, os.X_OK):
                return path
            raise NotFoundError('指定的 Antigravity CLI 路径不可执行')
    candidates = [
        shutil.which('agy'),
        str(Path.home() / '.local/bin/agy'),
        str(Path.home() / '.antigravity/bin/agy'),
        str(Path.home() / '.gemini/antigravity-cli/bin/agy'),
        '/opt/homebrew/bin/agy',
        '/usr/local/bin/agy',
    ]
    for candidate in candidates:
        if candidate and os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            return candidate
    raise NotFoundError('未找到 Antigravity CLI (agy)')


def _classify_error(text):
    message = str(text or '').lower()
    # The CLI includes a private verification URL and may also suggest signing in again.
    if 'verify your account' in message or 'account verification required' in message:
        return VerificationRequired('请在终端运行 agy usage --json，打开验证链接完成 Google 账号验证后刷新')
    if 'not eligible for antigravity' in message:
        return AntigravityError('当前 Google 账号不符合 Antigravity 使用条件，请检查账号资格')
    if any(word in message for word in (
            '401', 'unauthorized', 'unauthenticated', 'not logged',
            'not authenticated', 'login required', 'sign in', 'please log in',
            'invalid_grant', 'invalid_token', 'expired_token', 'token expired',
            'token has expired', 'invalid credentials', 'missing credentials',
            'not signed in', 'interactive oauth', 'oauth authentication flow')):
        return AuthError('Antigravity 登录状态不可用，请在终端中登录 agy')
    if any(word in message for word in ('429', 'too many requests', 'resource_exhausted',
                                        'resource exhausted', 'rate limit')):
        return AntigravityError('Antigravity 额度接口暂时限流，稍后重试')
    if any(word in message for word in ('403', 'forbidden', 'permission_denied', 'permission denied')):
        return AntigravityError('Antigravity 额度接口拒绝访问')
    if any(word in message for word in (
            'timed out', 'timeout', 'deadline exceeded', 'connection refused',
            'connection reset', 'no such host', 'dial tcp', 'network is unreachable',
            'failed to connect', 'unexpected eof', 'tls handshake', 'proxyconnect',
            'i/o timeout', 'eof')):
        return ConnectionFailure('无法连接 Antigravity 额度接口')
    return AntigravityError('Antigravity 额度接口暂时不可用')


def _extract_json(text):
    raw = (text or '').strip()
    if not raw:
        return None
    try:
        parsed = json.loads(raw)
        if isinstance(parsed, dict):
            return parsed
    except ValueError:
        pass
    for line in reversed(raw.splitlines()):
        stripped = line.strip()
        if stripped.startswith('{') and stripped.endswith('}'):
            try:
                parsed = json.loads(stripped)
                if isinstance(parsed, dict):
                    return parsed
            except ValueError:
                continue
    return None


def fetch_usage(cli=None, timeout=15):
    """Query Antigravity quotas via `agy usage --json`.

    The dedicated `usage` subcommand reports a sign-in error instead of
    falling back to interactive OAuth, so background refreshes never open
    a browser tab when the stored token cannot be validated.
    """
    binary = find_antigravity(cli)

    def request(env):
        try:
            completed = subprocess.run(
                [binary, 'usage', '--json'],
                stdin=subprocess.DEVNULL, capture_output=True, text=True,
                timeout=timeout + 4, env=env,
            )
        except subprocess.TimeoutExpired:
            raise ConnectionFailure('Antigravity 额度查询超时，稍后重试') from None
        except OSError:
            raise AntigravityError('无法启动 Antigravity 额度查询') from None
        payload = _extract_json(completed.stdout)
        status = str(payload.get('status', '')).upper() if isinstance(payload, dict) else ''
        if completed.returncode != 0 or (payload is not None and status not in ('', 'SUCCESS')):
            parts = [completed.stderr]
            if isinstance(payload, dict):
                for key in ('error', 'message', 'response'):
                    value = payload.get(key)
                    if isinstance(value, str):
                        parts.append(value)
                    elif isinstance(value, dict) and isinstance(value.get('message'), str):
                        parts.append(value['message'])
            else:
                parts.append(completed.stdout)
            raise _classify_error('\n'.join(parts))
        if payload is None:
            output = '\n'.join(part for part in (completed.stdout, completed.stderr) if part)
            if output:
                raise _classify_error(output)
            raise AntigravityError('无法解析 Antigravity 额度数据')
        return payload

    return codex_routes.routed_request(codex_routes.ANTIGRAVITY_ROUTE_FILE, request, ConnectionFailure)


def _slug(value, fallback):
    cleaned = re.sub(r'[^a-z0-9]+', '_', str(value or '').lower()).strip('_')
    return cleaned or fallback


def _detect_group(group, index):
    name = str(group.get('name') or '').strip()
    lower = name.lower()
    buckets = group.get('buckets') if isinstance(group.get('buckets'), list) else []
    ids = [str(b.get('id') or '').lower() for b in buckets if isinstance(b, dict)]
    if any(i.startswith('gemini') for i in ids) or 'gemini' in lower:
        return 'gemini', GROUP_LABELS['gemini'], GROUP_SHORT_LABELS['gemini']
    if any(i.startswith('3p') for i in ids) or any(word in lower for word in ('claude', 'gpt', '3p', 'third')):
        return '3p', GROUP_LABELS['3p'], GROUP_SHORT_LABELS['3p']
    key = _slug(name, f'group_{index + 1}')
    label = name or f'模型分组 {index + 1}'
    return key, label, label


def _detect_window(bucket, bucket_id):
    raw = str(bucket.get('window') or '').strip().lower()
    if raw in ('5h', 'five_hour', '5_hour', 'rolling'):
        return '5h'
    if raw in ('weekly', '7d', 'seven_day', 'week'):
        return 'weekly'
    lower_id = bucket_id.lower()
    if lower_id.endswith('-5h') or lower_id.endswith('_5h'):
        return '5h'
    if lower_id.endswith('-weekly') or lower_id.endswith('_weekly'):
        return 'weekly'
    return raw or 'other'


def _window_label(window, bucket, bucket_id):
    if window == '5h':
        return metrics.FIVE_HOUR
    if window == 'weekly':
        return metrics.WEEKLY
    name = str(bucket.get('name') or '').strip()
    return name or bucket_id or '额度'


def _reset_text(resets_at, now, show_countdown):
    if resets_at is None:
        return None
    if resets_at <= now:
        return '已到重置时间，等待更新'
    if show_countdown:
        return countdown(resets_at, now) + '后重置'
    return '重置于 ' + local_time(resets_at)


def normalize(payload, *, display='remaining', show_countdown=True, now=None):
    """Normalize `agy -p /usage --output-format json` output into a safe view model."""
    now = time.time() if now is None else now
    if not isinstance(payload, dict):
        raise AntigravityError('Antigravity 额度数据格式不正确')
    command = payload.get('command')
    if isinstance(command, dict) and isinstance(command.get('data'), dict):
        data = command['data']
    elif isinstance(payload.get('data'), dict):
        data = payload['data']
    else:
        data = payload
    raw_groups = data.get('groups')
    if not isinstance(raw_groups, list):
        raise AntigravityError('Antigravity 额度数据格式不正确')

    groups = []
    menu_bar_meters = []
    seen_keys = set()
    for index, raw_group in enumerate(raw_groups):
        if not isinstance(raw_group, dict):
            continue
        raw_buckets = raw_group.get('buckets')
        if not isinstance(raw_buckets, list):
            continue
        group_key, group_label, short_group = _detect_group(raw_group, index)
        parsed_buckets = []
        for b_index, bucket in enumerate(raw_buckets):
            if not isinstance(bucket, dict) or bucket.get('disabled') is True:
                continue
            fraction = bucket.get('remaining_fraction')
            if fraction is None:
                fraction = bucket.get('remainingFraction')
            if not number(fraction) or not 0 <= fraction <= 1:
                continue
            bucket_id = str(bucket.get('id') or '').strip()
            mapped = BUCKET_KEYS.get(bucket_id.lower())
            if mapped:
                b_group_key, window, key = mapped
                group_key = b_group_key
                group_label = GROUP_LABELS[group_key]
                short_group = GROUP_SHORT_LABELS[group_key]
            else:
                window = _detect_window(bucket, bucket_id)
                candidate = f'{group_key}_{window}' if group_key in GROUP_LABELS and window in ('5h', 'weekly') else ''
                if candidate and candidate not in seen_keys:
                    key = candidate
                else:
                    key = _slug(bucket_id, f'{group_key}_{window}_{b_index + 1}')
            if key in seen_keys:
                continue
            seen_keys.add(key)
            remaining = round(min(100.0, max(0.0, float(fraction) * 100.0)), 4)
            used = round(100.0 - remaining, 4)
            amount = used if display == 'used' else remaining
            resets_at = timestamp(bucket.get('reset_time'))
            if resets_at is None:
                resets_at = timestamp(bucket.get('resetTime'))
            label = _window_label(window, bucket, bucket_id)
            entry = {
                'key': key,
                'bucket_id': bucket_id or key,
                'group_key': group_key,
                'group_label': group_label,
                'short_group': short_group,
                'window': window,
                'label': label,
                'used': used,
                'remaining': remaining,
                'amount': amount,
                'limited': remaining <= 0,
                'resets_at': resets_at,
                'reset_text': _reset_text(resets_at, now, show_countdown),
            }
            parsed_buckets.append(entry)
        if not parsed_buckets:
            continue
        parsed_buckets.sort(key=lambda item: (
            WINDOW_ORDER.get(item['window'], 2),
            0 if item['key'] in CANONICAL_KEYS else 1,
            item['key'],
        ))
        groups.append({
            'key': group_key,
            'name': str(raw_group.get('name') or group_label),
            'label': group_label,
            'buckets': parsed_buckets,
        })
        menu_bar_meters.extend(parsed_buckets)

    if not menu_bar_meters:
        raise AntigravityError('Antigravity 暂未返回可用额度窗口')

    groups.sort(key=lambda item: (GROUP_ORDER.get(item['key'], 2), item['key']))
    menu_bar_meters.sort(key=lambda item: (
        GROUP_ORDER.get(item['group_key'], 2),
        WINDOW_ORDER.get(item['window'], 2),
        item['key'],
    ))
    active = [item for item in menu_bar_meters if item['resets_at'] is None or item['resets_at'] > now]
    chosen = min(active, default=None, key=lambda item: (
        item['remaining'],
        WINDOW_ORDER.get(item['window'], 2),
        GROUP_ORDER.get(item['group_key'], 2),
        item['key'],
    ))
    headline = {
        'key': chosen['key'],
        'label': f"{chosen['short_group']} {chosen['label']}",
        'group_label': chosen['group_label'],
        'used': chosen['used'],
        'remaining': chosen['remaining'],
        'amount': chosen['amount'],
        'resets_at': chosen['resets_at'],
        'reset_text': chosen['reset_text'],
    } if chosen else None
    return {
        'available': True,
        'reason': None,
        'display': display,
        'groups': groups,
        'headline': headline,
        'menu_bar_meters': menu_bar_meters,
        'missing_windows': [MISSING_WINDOW_LABELS[key] for key in ('gemini_5h', 'gemini_weekly', '3p_5h', '3p_weekly')
                           if key not in seen_keys],
        'updated': now,
        'error': None,
        'auth_required': False,
    }


def empty(reason=None, *, error=None, auth_required=False, available=False):
    return {
        'available': available,
        'reason': reason,
        'display': 'remaining',
        'groups': [],
        'headline': None,
        'menu_bar_meters': [],
        'missing_windows': [],
        'updated': None,
        'error': error,
        'auth_required': auth_required,
    }


def query(*, display='remaining', cli=None, show_countdown=True, timeout=15):
    try:
        payload = fetch_usage(cli=cli, timeout=timeout)
        return normalize(payload, display=display, show_countdown=show_countdown)
    except NotFoundError as error:
        return empty(str(error), available=False)
    except VerificationRequired as error:
        return {**empty(error=str(error), available=True), 'verification_required': True}
    except AuthError as error:
        return empty(error=str(error), auth_required=True, available=True)
    except AntigravityError as error:
        return empty(error=str(error), available=True)
