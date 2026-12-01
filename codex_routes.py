"""Choose a network route for remote quota queries across menu bar refreshes."""
import json
import os
import subprocess
import time
from urllib.parse import urlsplit
from urllib.request import getproxies, getproxies_environment

from settings import SUPPORT, atomic_write

PROBE_INTERVAL = 2 * 60 * 60
ROUTE_FILE = SUPPORT / 'codex-route.json'
OPENCODE_ROUTE_FILE = SUPPORT / 'opencode-route.json'
DEEPSEEK_ROUTE_FILE = SUPPORT / 'deepseek-route.json'
ANTIGRAVITY_ROUTE_FILE = SUPPORT / 'antigravity-route.json'
UPDATE_ROUTE_FILE = SUPPORT / 'update-route.json'
PROXY_FILE = SUPPORT / 'codex-proxy.json'


def read_object(path):
    try:
        data = json.loads(path.read_text())
        return data if isinstance(data, dict) else {}
    except (OSError, ValueError):
        return {}


def remember_install_proxy():
    # Finder and login items do not inherit the installing shell's environment.
    proxies = getproxies_environment()
    url = proxies.get('https') or proxies.get('all')
    if not url:
        return
    try:
        parsed = urlsplit(url)
        safe = (parsed.scheme in ('http', 'https', 'socks5', 'socks5h') and parsed.hostname
                and parsed.username is None and parsed.password is None
                and parsed.path in ('', '/') and not parsed.query and not parsed.fragment)
        if safe:
            parsed.port  # Reject malformed ports before saving.
    except ValueError:
        safe = False
    if safe:
        atomic_write(PROXY_FILE, json.dumps({'https': url, 'no': proxies.get('no', '')}))
    else:
        # A replacement that contains credentials must not leave an old endpoint active.
        PROXY_FILE.unlink(missing_ok=True)


def proxy_settings():
    proxies = getproxies()
    url = proxies.get('https') or proxies.get('all')
    if url:
        return url, proxies.get('no', '')
    saved = read_object(PROXY_FILE)
    url = saved.get('https')
    bypass = proxies.get('no', saved.get('no', ''))
    return url if isinstance(url, str) else '', bypass if isinstance(bypass, str) else ''


def request_env(proxy_url, bypass):
    env = {key: value for key, value in os.environ.items()
           if key.lower() not in ('https_proxy', 'http_proxy', 'all_proxy', 'no_proxy')}
    if proxy_url:
        env['HTTPS_PROXY'] = proxy_url
        env['NO_PROXY'] = bypass
    else:
        env['NO_PROXY'] = '*'
    return env


def cached_route(path):
    state = read_object(path)
    stamp = state.get('probed_at')
    if type(stamp) in (float, int) and 0 <= time.time() - stamp < PROBE_INTERVAL:
        if state.get('route') in ('direct', 'proxy'):
            return state['route']
    return None


def remember_route(path, route):
    try:
        atomic_write(path, json.dumps({'route': route, 'probed_at': time.time()}))
    except OSError:
        pass  # A cache write failure must not discard a successful account response.


def routed_request(path, request, connection_error):
    """Reuse a working route until expiry or a transport failure."""
    proxy, bypass = proxy_settings()
    cached = cached_route(path)
    routes = ['direct']
    if proxy:
        routes = ['proxy', 'direct'] if cached == 'proxy' else ['direct', 'proxy']
    for route in routes:
        env = request_env(proxy if route == 'proxy' else None, bypass)
        try:
            result = request(env)
        except connection_error:
            if route == routes[-1]:
                raise
            continue
        if route != cached:
            remember_route(path, route)
        return result


def curl_get(url, headers, timeout, env, *, follow_redirects=False):
    """Pass private request headers on stdin and separate HTTP status from the body."""
    command = ['/usr/bin/curl', '--disable', '--silent', '--globoff', '--max-time', str(timeout),
               '--user-agent', 'CodexUsageBar/1.0', '--header', 'Accept: application/json',
               '--header', '@-', '--write-out', '\n%{http_code}', '--url', url]
    if follow_redirects:
        command.extend(['--location', '--proto', '=http,https', '--proto-redir', '=https'])
    else:
        command.extend(['--proto', '=https'])
    result = subprocess.run(command, input=('\n'.join(headers) + '\n').encode(),
                            capture_output=True, timeout=timeout + 1, env=env)
    body, _, status = result.stdout.rpartition(b'\n')
    return result.returncode, status, body


CURL_CONNECTION_ERRORS = (5, 6, 7, 16, 18, 28, 35, 52, 55, 56, 92, 97)
