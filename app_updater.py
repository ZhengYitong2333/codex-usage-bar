#!/usr/bin/python3
"""Check, download, verify, and install GitHub Release updates for Codex Usage Bar."""
import argparse
import fcntl
import hashlib
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
import zipfile
from pathlib import Path
from urllib.parse import urlsplit

import codex_routes
import settings as preferences

REPO = 'ZhengYitong2333/codex-usage-bar'
LATEST_RELEASE_URL = f'https://api.github.com/repos/{REPO}/releases/latest'
RELEASES_PAGE_URL = f'https://github.com/{REPO}/releases'
ALLOWED_HOSTS = frozenset({
    'api.github.com',
    'github.com',
    'objects.githubusercontent.com',
    'release-assets.githubusercontent.com',
    'github-releases.githubusercontent.com',
})
RUNTIME_SCRIPTS = (
    'codex_usage.py', 'opencode_usage.py', 'deepseek_usage.py', 'claude_usage.py',
    'antigravity_usage.py', 'app_updater.py', 'quota_api.py', 'codex_routes.py',
    'settings.py', 'metrics.py',
)
APP_BUNDLES = (
    ('Codex Usage.app', 'Contents/MacOS/CodexUsage'),
    ('Codex Usage Settings.app', 'Contents/MacOS/CodexUsageSettings'),
)
MAX_ARCHIVE_BYTES = 200 * 1024 * 1024


class UpdateError(Exception):
    """A safe, user-facing update error without raw network output."""


class ConnectionFailure(UpdateError):
    """A transport failure for which direct/proxy route failover may succeed."""


def parse_version(text):
    """Parse semantic version string like 'v2.1.0' into a comparable tuple."""
    if not isinstance(text, str):
        return None
    cleaned = text.strip()
    if cleaned.startswith(('v', 'V')):
        cleaned = cleaned[1:]
    match = re.fullmatch(r'([0-9]+(?:\.[0-9]+){1,3})(?:[-+].*)?', cleaned)
    if not match:
        return None
    parts = [int(part) for part in match.group(1).split('.')]
    while len(parts) < 3:
        parts.append(0)
    return tuple(parts)


def normalized_version(text):
    parsed = parse_version(text)
    if parsed is None:
        return None
    return '.'.join(str(part) for part in parsed[:3]) if len(parsed) == 3 else '.'.join(str(part) for part in parsed)


def is_newer(candidate, current):
    left, right = parse_version(candidate), parse_version(current)
    if left is None or right is None:
        return False
    width = max(len(left), len(right))
    return left + (0,) * (width - len(left)) > right + (0,) * (width - len(right))


def current_version(explicit=None):
    if explicit and parse_version(explicit) is not None:
        return normalized_version(explicit)
    here = Path(__file__).resolve().parent
    for path in (here / 'VERSION', preferences.SUPPORT / 'VERSION'):
        try:
            text = path.read_text().strip()
        except OSError:
            continue
        if parse_version(text) is not None:
            return normalized_version(text)
    for plist_path in (
        here / 'CodexUsageInfo.plist',
        Path.home() / 'Applications/Codex Usage.app/Contents/Info.plist',
    ):
        try:
            info = plistlib.loads(plist_path.read_bytes())
        except (OSError, ValueError, plistlib.InvalidFileException):
            continue
        short = info.get('CFBundleShortVersionString')
        if isinstance(short, str) and parse_version(short) is not None:
            return normalized_version(short)
    return '0.0.0'


def validate_url(url):
    if not isinstance(url, str) or not url.strip():
        raise UpdateError('更新下载地址无效')
    parsed = urlsplit(url.strip())
    host = (parsed.hostname or '').lower()
    if parsed.scheme != 'https' or not host:
        raise UpdateError('仅支持通过 HTTPS 下载官方发布包')
    if host not in ALLOWED_HOSTS and not host.endswith('.githubusercontent.com'):
        raise UpdateError('下载地址不在受信任的 GitHub 发布域名列表中')
    return url.strip()


def select_assets(assets):
    """Pick the macOS zip archive and its matching sha256 checksum asset."""
    if not isinstance(assets, list):
        return None, None
    zips = []
    checksums = {}
    for asset in assets:
        if not isinstance(asset, dict):
            continue
        name = asset.get('name')
        url = asset.get('browser_download_url')
        if not isinstance(name, str) or not isinstance(url, str):
            continue
        lower = name.lower()
        if lower.endswith('.zip.sha256') or lower.endswith('.sha256'):
            checksums[lower] = url
        elif lower.endswith('.zip') and ('macos' in lower or 'darwin' in lower or 'codex-usage' in lower):
            zips.append(asset)
    if not zips:
        for asset in assets:
            if isinstance(asset, dict) and isinstance(asset.get('name'), str) and asset['name'].lower().endswith('.zip'):
                zips.append(asset)
    if not zips:
        return None, None
    # Prefer universal macOS package when multiple zips exist.
    zips.sort(key=lambda item: (0 if 'macos' in item['name'].lower() else 1, item['name'].lower()))
    chosen = zips[0]
    sha_url = checksums.get(chosen['name'].lower() + '.sha256')
    return chosen, sha_url


def fetch_latest_release(url=LATEST_RELEASE_URL, timeout=10):
    target = validate_url(url)

    def request(env):
        try:
            code, status, body = codex_routes.curl_get(
                target,
                ['Accept: application/vnd.github+json', 'X-GitHub-Api-Version: 2022-11-28'],
                timeout, env, follow_redirects=True,
            )
        except subprocess.TimeoutExpired:
            raise ConnectionFailure('检查更新超时，请稍后重试') from None
        except OSError:
            raise UpdateError('无法启动更新检查') from None
        if status == b'404':
            return None
        if status == b'403' or status == b'429':
            raise UpdateError('GitHub 接口暂时限流，请稍后再试')
        if code in codex_routes.CURL_CONNECTION_ERRORS:
            raise ConnectionFailure('无法连接 GitHub 检查更新')
        if code or status != b'200':
            raise UpdateError('检查更新服务暂时不可用')
        try:
            data = json.loads(body)
        except ValueError:
            raise UpdateError('无法解析 GitHub 发布信息') from None
        if not isinstance(data, dict):
            raise UpdateError('GitHub 发布信息格式不正确')
        return data

    return codex_routes.routed_request(codex_routes.UPDATE_ROUTE_FILE, request, ConnectionFailure)


def check_update(*, current=None, include_skipped=False, release_url=LATEST_RELEASE_URL,
                 config_path=preferences.CONFIG, timeout=10):
    local_ver = current_version(current)
    prefs = preferences.read(config_path)
    skipped = normalized_version(prefs.get('skipped_version', '')) or ''
    try:
        release = fetch_latest_release(url=release_url, timeout=timeout)
    except UpdateError as error:
        return {
            'status': 'error',
            'current_version': local_ver,
            'latest_version': None,
            'skipped_version': skipped,
            'release_url': RELEASES_PAGE_URL,
            'can_auto_install': False,
            'error': str(error),
        }
    if release is None or release.get('draft') is True or release.get('prerelease') is True:
        return {
            'status': 'up_to_date',
            'current_version': local_ver,
            'latest_version': local_ver,
            'skipped_version': skipped,
            'release_url': RELEASES_PAGE_URL,
            'can_auto_install': False,
            'error': None,
        }
    tag = str(release.get('tag_name') or '').strip()
    latest_ver = normalized_version(tag)
    if latest_ver is None:
        return {
            'status': 'error',
            'current_version': local_ver,
            'latest_version': None,
            'skipped_version': skipped,
            'release_url': RELEASES_PAGE_URL,
            'can_auto_install': False,
            'error': '发布版本号格式不正确',
        }
    page_url = release.get('html_url')
    if not isinstance(page_url, str) or not page_url.startswith('https://github.com/'):
        page_url = RELEASES_PAGE_URL
    asset, sha_url = select_assets(release.get('assets'))
    asset_url = None
    asset_name = None
    asset_size = None
    if asset is not None:
        try:
            asset_url = validate_url(asset.get('browser_download_url'))
            asset_name = str(asset.get('name') or '')
            raw_size = asset.get('size')
            asset_size = int(raw_size) if isinstance(raw_size, int) and not isinstance(raw_size, bool) and raw_size > 0 else None
        except UpdateError:
            asset_url = None
    if sha_url is not None:
        try:
            sha_url = validate_url(sha_url)
        except UpdateError:
            sha_url = None
    notes = release.get('body')
    notes = notes.strip() if isinstance(notes, str) else ''
    name = release.get('name')
    name = name.strip() if isinstance(name, str) and name.strip() else f'v{latest_ver}'
    published_at = release.get('published_at')
    published_at = published_at if isinstance(published_at, str) else None

    newer = is_newer(latest_ver, local_ver)
    if not newer:
        status = 'up_to_date'
    elif not include_skipped and skipped and latest_ver == skipped:
        status = 'skipped'
    else:
        status = 'update_available'
    return {
        'status': status,
        'current_version': local_ver,
        'latest_version': latest_ver,
        'skipped_version': skipped,
        'release_name': name,
        'release_notes': notes,
        'release_url': page_url,
        'published_at': published_at,
        'asset_name': asset_name,
        'asset_url': asset_url,
        'asset_size': asset_size,
        'sha256_url': sha_url,
        'can_auto_install': asset_url is not None and sha_url is not None,
        'error': None,
    }


def parse_sha256(text):
    if not isinstance(text, str):
        return None
    for line in text.splitlines():
        match = re.search(r'\b([0-9a-fA-F]{64})\b', line.strip())
        if match:
            return match.group(1).lower()
    return None


def file_sha256(path):
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(65536), b''):
            digest.update(chunk)
    return digest.hexdigest().lower()


def _download_file(url, dest, *, total_size=None, timeout=180, on_progress=None):
    target = validate_url(url)

    def request(env):
        if dest.exists():
            dest.unlink()
        command = [
            '/usr/bin/curl', '--disable', '--silent', '--show-error', '--globoff',
            '--location', '--proto', '=https', '--proto-redir', '=https',
            '--fail', '--max-time', str(timeout),
            '--user-agent', 'CodexUsageBar/1.0',
            '--output', str(dest), '--url', target,
        ]
        try:
            proc = subprocess.Popen(command, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, env=env)
        except OSError:
            raise UpdateError('无法启动安装包下载') from None
        last_sent = -1.0
        try:
            while proc.poll() is None:
                downloaded = dest.stat().st_size if dest.exists() else 0
                if downloaded > MAX_ARCHIVE_BYTES:
                    proc.terminate()
                    raise UpdateError('安装包体积异常，已中止下载')
                now = time.monotonic()
                if on_progress is not None and now - last_sent >= 0.12:
                    progress = min(0.99, downloaded / total_size) if total_size else None
                    on_progress(downloaded, total_size, progress)
                    last_sent = now
                time.sleep(0.08)
            stderr = proc.stderr.read().decode('utf-8', 'replace') if proc.stderr else ''
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()
            if proc.stderr:
                proc.stderr.close()
        if proc.returncode in codex_routes.CURL_CONNECTION_ERRORS:
            raise ConnectionFailure('下载更新失败，请检查网络连接')
        if proc.returncode != 0 or not dest.is_file() or dest.stat().st_size == 0:
            if '404' in stderr:
                raise UpdateError('未找到对应的更新安装包')
            raise UpdateError('下载更新安装包失败')
        size = dest.stat().st_size
        if size > MAX_ARCHIVE_BYTES:
            raise UpdateError('安装包体积异常，已中止安装')
        if on_progress is not None:
            on_progress(size, total_size or size, 1.0)
        return size

    return codex_routes.routed_request(codex_routes.UPDATE_ROUTE_FILE, request, ConnectionFailure)


def _fetch_text(url, timeout=15):
    target = validate_url(url)

    def request(env):
        try:
            code, status, body = codex_routes.curl_get(target, [], timeout, env, follow_redirects=True)
        except subprocess.TimeoutExpired:
            raise ConnectionFailure('获取校验文件超时') from None
        except OSError:
            raise UpdateError('无法下载校验文件') from None
        if code in codex_routes.CURL_CONNECTION_ERRORS:
            raise ConnectionFailure('无法连接服务器获取校验文件')
        if code or status != b'200':
            raise UpdateError('校验文件暂时不可用')
        return body.decode('utf-8', 'replace')

    return codex_routes.routed_request(codex_routes.UPDATE_ROUTE_FILE, request, ConnectionFailure)


def verify_zip_entries(archive_path):
    """Ensure archive paths cannot escape the extraction directory."""
    try:
        with zipfile.ZipFile(archive_path) as archive:
            names = archive.namelist()
    except (zipfile.BadZipFile, OSError):
        raise UpdateError('更新安装包已损坏或格式无效') from None
    if not names:
        raise UpdateError('更新安装包为空')
    for name in names:
        normalized = name.replace('\\', '/')
        if normalized.startswith('/') or '..' in Path(normalized).parts:
            raise UpdateError('更新安装包包含不安全的路径')


def find_payload_root(extracted_dir):
    """Locate the folder inside the extracted archive containing both apps and scripts."""
    candidates = [extracted_dir] + [p for p in extracted_dir.iterdir() if p.is_dir()]
    for folder in candidates:
        has_apps = all((folder / app / binary).is_file() for app, binary in APP_BUNDLES)
        scripts_dir = folder / 'scripts' if (folder / 'scripts').is_dir() else folder
        has_scripts = (scripts_dir / 'codex_usage.py').is_file()
        if has_apps and has_scripts:
            return folder, scripts_dir
    raise UpdateError('安装包缺少必要的应用或脚本文件')


def _commit_install(replacements):
    """Keep every original until the entire set of staged files is in place."""
    changes = []
    try:
        for staged, target in replacements:
            backup = staged.with_name(staged.name + '.old')
            if target.exists():
                target.rename(backup)
            else:
                backup = None
            changes.append((staged, target, backup))
            staged.rename(target)
    except OSError:
        failures = []
        for staged, target, backup in reversed(changes):
            try:
                if target.exists():
                    target.rename(staged)
                if backup is not None:
                    backup.rename(target)
            except OSError:
                failures.append(target.name)
        if failures:
            raise UpdateError('未能完整恢复旧版本，已保留临时目录，请检查：' + '、'.join(failures)) from None
        raise


def _stage_install(root, scripts_dir, app_dir, support_dir, version):
    missing = [name for name in RUNTIME_SCRIPTS if not (scripts_dir / name).is_file()]
    if missing:
        raise UpdateError('安装包缺少运行脚本：' + '、'.join(missing))
    version_file = root / 'VERSION'
    package_version = version_file.read_text().strip() if version_file.is_file() else version
    if not normalized_version(package_version) or (version and normalized_version(package_version) != normalized_version(version)):
        raise UpdateError('安装包版本缺失或不匹配')

    # Stage beside each destination so renames work across separate volumes.
    staging = []
    try:
        for folder in (support_dir, app_dir):
            folder.mkdir(parents=True, exist_ok=True)
            staging.append(Path(tempfile.mkdtemp(prefix='.codex-update-', dir=str(folder))))
        scripts, apps = staging
        replacements = []
        for name in RUNTIME_SCRIPTS:
            preferences.atomic_write(scripts / name, (scripts_dir / name).read_text(), mode=0o644)
            replacements.append((scripts / name, support_dir / name))
        for name, _ in APP_BUNDLES:
            staged = apps / name
            subprocess.run(['/usr/bin/ditto', str(root / name), str(staged)], check=True)
            subprocess.run(['/usr/bin/xattr', '-dr', 'com.apple.quarantine', str(staged)],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
            replacements.append((staged, app_dir / name))
        preferences.atomic_write(scripts / 'VERSION', package_version + '\n', mode=0o644)
        replacements.append((scripts / 'VERSION', support_dir / 'VERSION'))
        with (support_dir / '.install.lock').open('a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            _commit_install(replacements)
    except UpdateError:
        # Rollback itself failed. Do not remove the remaining originals.
        staging.clear()
        raise
    finally:
        for folder in staging:
            shutil.rmtree(folder, ignore_errors=True)


def install_from_archive(archive_path, *, app_dir, support_dir, version=None, emit=None):
    """Verify, extract, and atomically install apps and Python scripts from a zip archive."""
    def report(stage, message, progress=None, **extra):
        if emit is not None:
            payload = {'stage': stage, 'message': message}
            if progress is not None:
                payload['progress'] = progress
            payload.update(extra)
            emit(payload)

    verify_zip_entries(archive_path)
    app_dir = Path(app_dir).expanduser().resolve()
    support_dir = Path(support_dir).expanduser().resolve()

    with tempfile.TemporaryDirectory(prefix='codex-usage-extract-') as temp_dir:
        extracted = Path(temp_dir) / 'extracted'
        extracted.mkdir()
        report('extracting', '正在解压安装包…', 0.85)
        try:
            subprocess.run(['/usr/bin/ditto', '-xk', str(archive_path), str(extracted)],
                           check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except (OSError, subprocess.CalledProcessError):
            raise UpdateError('解压更新安装包失败') from None

        root, scripts_dir = find_payload_root(extracted)
        report('installing', '正在安装更新…', 0.92)
        try:
            _stage_install(root, scripts_dir, app_dir, support_dir, version)
        except (OSError, UnicodeError, subprocess.CalledProcessError):
            raise UpdateError('安装应用失败，已保留原版本，请检查目标目录写入权限') from None

        # Clear skipped_version once an update succeeds.
        try:
            preferences.save({'skipped_version': ''}, support_dir / 'settings.json')
        except (OSError, ValueError):
            pass

    installed_app = str(app_dir / 'Codex Usage.app')
    report('done', '安装完成，正在重启…', 1.0, installed_app=installed_app)
    return installed_app


def install_update(*, asset_url, version=None, sha256_url=None, asset_size=None,
                   app_dir=None, support_dir=None, relaunch=False, emit=None):
    def report(stage, message, progress=None, **extra):
        if emit is not None:
            payload = {'stage': stage, 'message': message}
            if progress is not None:
                payload['progress'] = progress
            payload.update(extra)
            emit(payload)

    if not sha256_url:
        raise UpdateError('缺少 SHA-256 校验文件，请前往发布页手动下载')
    validate_url(sha256_url)
    app_dir = Path(app_dir) if app_dir else Path.home() / 'Applications'
    support_dir = Path(support_dir) if support_dir else preferences.SUPPORT
    with tempfile.TemporaryDirectory(prefix='codex-usage-update-') as temp_dir:
        archive = Path(temp_dir) / 'update.zip'
        report('downloading', '正在下载更新安装包…', 0.0, downloaded=0, total=asset_size)

        def on_progress(downloaded, total, ratio):
            report('downloading', '正在下载更新安装包…', ratio, downloaded=downloaded, total=total)

        _download_file(asset_url, archive, total_size=asset_size, on_progress=on_progress)

        report('verifying', '正在校验安装包完整性…', 0.80)
        expected = parse_sha256(_fetch_text(sha256_url))
        if not expected:
            raise UpdateError('校验文件格式无效，已中止安装')
        actual = file_sha256(archive)
        if actual != expected:
            raise UpdateError('安装包 SHA-256 校验未通过，已中止安装')
        installed_app = install_from_archive(
            archive, app_dir=app_dir, support_dir=support_dir, version=version, emit=emit
        )

    if relaunch:
        subprocess.Popen(
            ['/bin/sh', '-c',
             'sleep 0.6; pkill -x CodexUsageSettings 2>/dev/null || true; '
             'pkill -x CodexUsage 2>/dev/null || true; sleep 0.4; /usr/bin/open "$1"',
             '_', installed_app],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
    return installed_app


def _emit_line(payload):
    print(json.dumps(payload, ensure_ascii=False), flush=True)


def main():
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest='action', required=True)

    check_cmd = sub.add_parser('check')
    check_cmd.add_argument('--current', default=None)
    check_cmd.add_argument('--include-skipped', action='store_true')

    install_cmd = sub.add_parser('install')
    install_cmd.add_argument('--url', required=True)
    install_cmd.add_argument('--version', default=None)
    install_cmd.add_argument('--sha256-url', default=None)
    install_cmd.add_argument('--size', type=int, default=None)
    install_cmd.add_argument('--app-dir', default=None)
    install_cmd.add_argument('--support-dir', default=None)
    install_cmd.add_argument('--relaunch', action='store_true')

    args = parser.parse_args()
    if args.action == 'check':
        result = check_update(current=args.current, include_skipped=args.include_skipped)
        _emit_line(result)
        return
    if args.action == 'install':
        try:
            install_update(
                asset_url=args.url,
                version=args.version,
                sha256_url=args.sha256_url,
                asset_size=args.size,
                app_dir=args.app_dir,
                support_dir=args.support_dir,
                relaunch=args.relaunch,
                emit=_emit_line,
            )
        except UpdateError as error:
            _emit_line({'stage': 'error', 'message': str(error)})
            sys.exit(1)


if __name__ == '__main__':
    main()
