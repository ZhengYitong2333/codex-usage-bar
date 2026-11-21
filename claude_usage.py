"""Forward Claude Code's status line and keep only its quota windows locally."""
import json
import os
import shlex
import sys
import time
from pathlib import Path

from settings import SUPPORT, atomic_write

SNAPSHOT = SUPPORT / 'claude-quota.json'
COMMAND = '/usr/bin/python3 ' + shlex.quote(str(Path(__file__).resolve()))
PREFIX = COMMAND + ' forward | (\n'
SUFFIX = '\n)'
STANDALONE = COMMAND + ' statusline'


def windows(payload):
    limits = payload.get('rate_limits') if isinstance(payload, dict) else None
    result = []
    for key in ('five_hour', 'seven_day'):
        item = limits.get(key) if isinstance(limits, dict) else None
        if not isinstance(item, dict):
            continue
        used, reset = item.get('used_percentage'), item.get('resets_at')
        if type(used) not in (float, int) or not 0 <= used <= 100:
            continue
        reset = reset if type(reset) in (float, int) and 0 < reset < 253402300800 else None
        result.append(dict(key=key, used=used, reset=reset))
    return result


def capture(raw):
    rows = windows(json.loads(raw))
    atomic_write(SNAPSHOT, json.dumps(dict(windows=rows, updated=time.time())))
    return rows


def connection(action):
    config = (Path(os.environ.get('CLAUDE_CONFIG_DIR') or Path.home() / '.claude') / 'settings.json').resolve()
    try:
        raw = config.read_bytes()
    except FileNotFoundError:
        raw = None
    prefs = json.loads(raw) if raw is not None else {}
    if not isinstance(prefs, dict):
        raise ValueError()
    line = prefs.get('statusLine', {})
    command = line.get('command') if isinstance(line, dict) else None
    wrapped = isinstance(command, str) and command.startswith(PREFIX) and command.endswith(SUFFIX)
    connected = command == STANDALONE or wrapped
    if action == 'connect' and not connected:
        if 'statusLine' in prefs and (not isinstance(command, str) or line.get('type') != 'command'):
            raise ValueError()
        prefs['statusLine'] = {**line, 'type': 'command', 'command':
                               PREFIX + command + SUFFIX if command is not None else STANDALONE}
    elif action == 'disconnect' and connected:
        if wrapped:
            line['command'] = command[len(PREFIX):-len(SUFFIX)]
        else:
            del prefs['statusLine']
    else:
        return connected
    # Re-read before replacing so edits made while parsing are not silently lost.
    if (config.read_bytes() if config.exists() else None) != raw:
        raise ValueError()
    atomic_write(config, json.dumps(prefs, ensure_ascii=False, indent=2) + '\n')
    return action == 'connect'


def status(action):
    connected = connection(action)
    if action == 'disconnect':
        SNAPSHOT.unlink(missing_ok=True)
    data = {}
    if connected:
        try:
            data = json.loads(SNAPSHOT.read_bytes())
        except (FileNotFoundError, ValueError):
            pass
    now = time.time()
    rows = [row for row in data.get('windows', []) if row.get('reset') is None or row['reset'] > now]
    return dict(connected=connected, updated=data.get('updated'), windows=rows)


if __name__ == '__main__':
    action = sys.argv[1] if len(sys.argv) == 2 else 'read'
    if action in ('forward', 'statusline'):
        raw = sys.stdin.buffer.read()
        try:
            rows = capture(raw)
            if action == 'statusline':
                print(' · '.join(('5h' if row['key'] == 'five_hour' else '7d') +
                                 f" {100-row['used']:.0f}%" for row in rows) or 'Claude Code')
        except (OSError, ValueError, TypeError):
            pass
        if action == 'forward':
            sys.stdout.buffer.write(raw)
    elif action in ('read', 'connect', 'disconnect'):
        try:
            print(json.dumps(status(action)))
        except (OSError, ValueError, TypeError, KeyError, AttributeError):
            print(json.dumps(dict(windows=[], connected=False, error='无法读取或更新 Claude 状态栏配置，请检查设置文件。')))
    else:
        sys.exit(2)
