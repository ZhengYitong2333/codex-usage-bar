"""Validated settings shared by the native menu bar app and the settings window."""
import fcntl
import json
import os
import tempfile
from pathlib import Path
import metrics

SUPPORT = Path.home() / 'Library/Application Support/CodexUsage'
CONFIG = SUPPORT / 'settings.json'
DEFAULTS = dict(refresh_minutes=5, window='primary', display='remaining',
                show_tokens=True, show_countdown=True, label_size=7,
                value_size=12, weight='regular', width=30, value_offset=0,
                stale_minutes=15, low_quota_warning=False, low_quota_threshold=20,
                show_codex=True, codex_show_quota=True, codex_show_primary=True, codex_show_secondary=True,
                show_opencode=False, show_deepseek=False, deepseek_show_breakdown=True,
                show_claude=False, claude_display='remaining',
                show_antigravity=False, antigravity_show_gemini=True, antigravity_show_3p=True,
                antigravity_show_5h=True, antigravity_show_weekly=True, antigravity_cli='',
                auto_check_updates=True, skipped_version='',
                opencode_display='remaining', opencode_days=7,
                opencode_show_go=True, opencode_show_rolling=True,
                opencode_show_weekly=True, opencode_show_monthly=True,
                opencode_show_stats=True, opencode_show_cost=True,
                opencode_cli='', enabled_sources=['codex'],
                menu_bar_items=[dict(provider='codex', meter='auto')])
INTERVALS = (1, 2, 5, 10, 15, 30)
SOURCES = ('codex', 'opencode', 'deepseek', 'claude', 'antigravity')


def validate(raw, *, allow_unknown_metrics=False):
    if not isinstance(raw, dict):
        raise ValueError('设置格式不正确')
    result = {**DEFAULTS, **raw}
    for key, choices in dict(refresh_minutes=INTERVALS, window=('primary', 'secondary'),
                             display=('remaining', 'used'), weight=('regular', 'medium', 'semibold'),
                             stale_minutes=(15, 30, 60, 120), low_quota_threshold=(10, 20, 30),
                             opencode_display=('remaining', 'used'), claude_display=('remaining', 'used'), opencode_days=(7, 30)).items():
        if result[key] not in choices or isinstance(result[key], bool):
            raise ValueError(f'无效设置：{key}')
    for key in ('show_tokens', 'show_countdown', 'low_quota_warning', 'auto_check_updates',
                'show_codex', 'show_opencode', 'show_deepseek',
                'show_claude', 'show_antigravity', 'antigravity_show_gemini', 'antigravity_show_3p',
                'antigravity_show_5h', 'antigravity_show_weekly',
                'codex_show_quota', 'codex_show_primary', 'codex_show_secondary', 'deepseek_show_breakdown', 'opencode_show_go', 'opencode_show_rolling', 'opencode_show_weekly', 'opencode_show_monthly',
                'opencode_show_stats', 'opencode_show_cost'):
        if not isinstance(result[key], bool):
            raise ValueError(f'无效设置：{key}')
    for key in ('refresh_minutes', 'stale_minutes', 'low_quota_threshold', 'opencode_days'):
        if type(result[key]) is not int:
            raise ValueError(f'无效设置：{key}')
    if not any(result['show_' + name] for name in SOURCES):
        raise ValueError('至少保留一张卡片')
    for key in ('opencode_cli', 'antigravity_cli', 'skipped_version'):
        if not isinstance(result[key], str):
            raise ValueError(f'无效设置：{key}')
    result['menu_bar_items'] = metrics.selection(result['menu_bar_items'], allow_unknown_metrics)
    if 'enabled_sources' not in raw:
        # Old card visibility and independently selected menu items both imply membership.
        selected = {item['provider'] for item in result['menu_bar_items']}
        result['enabled_sources'] = [name for name in SOURCES
                                     if result['show_' + name] or name in selected]
    sources = result['enabled_sources']
    if (not isinstance(sources, list) or not sources
            or any(not isinstance(name, str) or not name for name in sources)
            or len(sources) != len(set(sources))):
        raise ValueError('无效设置：enabled_sources')
    if any(result['show_' + name] and name not in sources for name in SOURCES):
        raise ValueError('卡片必须属于已添加的数据源')
    if any(item['provider'] in SOURCES and item['provider'] not in sources
           for item in result['menu_bar_items']):
        raise ValueError('菜单栏项目必须属于已添加的数据源')
    # Legacy fields remain readable by older installed helpers, with one global authority.
    result['opencode_display'] = result['claude_display'] = result['display']
    result['opencode_show_stats'] = result['show_tokens']
    for key, low, high in [('label_size', 6, 10), ('value_size', 10, 15), ('width', 30, 44), ('value_offset', -2, 2)]:
        value = result[key]
        if type(value) is not int or not low <= value <= high:
            raise ValueError(f'无效设置：{key}')
    return result


def _stored(path):
    data = json.loads(path.read_text())
    if not isinstance(data, dict):
        raise ValueError('设置格式不正确')
    if 'show_deepseek' not in data:
        # Before source selection, OpenCode was visible by default.
        data.setdefault('show_opencode', True)
    return data


def read(path=CONFIG):
    try:
        return validate(_stored(path), allow_unknown_metrics=True)
    except (OSError, ValueError, TypeError):
        return validate({})


def atomic_write(path, content, mode=0o600):
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, name = tempfile.mkstemp(prefix='.codex-usage-', dir=str(path.parent))
    try:
        with os.fdopen(fd, 'w') as stream:
            stream.write(content)
        os.chmod(name, mode)
        os.replace(name, path)
    finally:
        if os.path.exists(name):
            os.unlink(name)


def save(raw, config=CONFIG):
    """Apply changed keys to the latest file, preserving fields from newer versions."""
    config.parent.mkdir(parents=True, exist_ok=True)
    # The settings file itself is replaced, so lock a stable sibling inode.
    with config.with_name('.' + config.name + '.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        return _save_locked(raw, config)


def _save_locked(raw, config):
    if not isinstance(raw, dict):
        raise ValueError('设置格式不正确')
    try:
        stored = _stored(config)
    except FileNotFoundError:
        stored = {}
    changes = dict(raw)
    removed_sources = set()
    if 'enabled_sources' in changes:
        if not isinstance(changes['enabled_sources'], list):
            raise ValueError('无效设置：enabled_sources')
        previous_sources = validate(stored, allow_unknown_metrics=True)['enabled_sources']
        if any(name not in SOURCES and name not in previous_sources for name in changes['enabled_sources']):
            raise ValueError('无效设置：enabled_sources')
        changes['enabled_sources'] = list(changes['enabled_sources']) + [
            name for name in previous_sources if name not in SOURCES and name not in changes['enabled_sources']]
        removed_sources = {name for name in previous_sources if name in SOURCES and name not in changes['enabled_sources']}
    if 'menu_bar_items' in changes:
        items = metrics.selection(changes['menu_bar_items'], allow_unknown=True)
        previous = metrics.selection(stored.get('menu_bar_items', DEFAULTS['menu_bar_items']), allow_unknown=True)
        known = {metrics.key({'provider': m['provider'], 'meter': m['meter']}) for m in metrics.CATALOG}
        previous_keys = {metrics.key(item) for item in previous}
        if any(metrics.key(item) not in known | previous_keys for item in items):
            raise ValueError('无效设置：menu_bar_items')
        # Older windows cannot edit metrics they do not recognize.
        selected = {metrics.key(item) for item in items}
        changes['menu_bar_items'] = items + [item for item in previous
                                            if metrics.key(item) not in known | selected
                                            and item['provider'] not in removed_sources]
    values = validate({**stored, **changes}, allow_unknown_metrics=True)
    atomic_write(config, json.dumps(values, ensure_ascii=False, indent=2) + '\n')
    return values
