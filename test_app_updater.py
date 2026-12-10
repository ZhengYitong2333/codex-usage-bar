import hashlib
import json
import os
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

import app_updater
import codex_routes
import settings


def build_sample_zip(path, version='2.2.0', *, include_traversal=False):
    root = f'codex-usage-bar-v{version}-macos'
    with zipfile.ZipFile(path, 'w') as archive:
        if include_traversal:
            archive.writestr('../escape.txt', 'bad')
            return
        archive.writestr(f'{root}/VERSION', version + '\n')
        archive.writestr(f'{root}/Codex Usage.app/Contents/MacOS/CodexUsage', '#!/bin/sh\n')
        archive.writestr(f'{root}/Codex Usage.app/Contents/Info.plist', '<plist/>')
        archive.writestr(f'{root}/Codex Usage Settings.app/Contents/MacOS/CodexUsageSettings', '#!/bin/sh\n')
        archive.writestr(f'{root}/Codex Usage Settings.app/Contents/Info.plist', '<plist/>')
        for script in app_updater.RUNTIME_SCRIPTS:
            archive.writestr(f'{root}/scripts/{script}', f'# updated {version} {script}\n')


class AppUpdaterTests(unittest.TestCase):
    def test_version_parsing_and_comparison(self):
        self.assertEqual(app_updater.parse_version('v2.1.0'), (2, 1, 0))
        self.assertEqual(app_updater.parse_version('2.10'), (2, 10, 0))
        self.assertTrue(app_updater.is_newer('v2.1.0', '2.0.0'))
        self.assertTrue(app_updater.is_newer('2.10.0', '2.2.0'))
        self.assertFalse(app_updater.is_newer('2.1.0', 'v2.1.0'))
        self.assertFalse(app_updater.is_newer('1.9.9', '2.0.0'))
        self.assertIsNone(app_updater.parse_version('not-a-version'))

    def test_url_trust_validation(self):
        self.assertEqual(
            app_updater.validate_url('https://github.com/ZhengYitong2333/codex-usage-bar/releases/download/v2.2.0/app.zip'),
            'https://github.com/ZhengYitong2333/codex-usage-bar/releases/download/v2.2.0/app.zip',
        )
        self.assertTrue(app_updater.validate_url('https://objects.githubusercontent.com/file.zip').startswith('https://'))
        for bad in ('http://github.com/a.zip', 'https://evil.example.com/a.zip', 'file:///tmp/a.zip', ''):
            with self.subTest(bad=bad), self.assertRaises(app_updater.UpdateError):
                app_updater.validate_url(bad)

    def test_check_update_states_skipping_and_route_failover(self):
        release_payload = {
            'tag_name': 'v2.2.0',
            'name': 'Codex Usage v2.2.0',
            'body': '## 更新内容\n- 新增更新推送与进度提示',
            'html_url': 'https://github.com/ZhengYitong2333/codex-usage-bar/releases/tag/v2.2.0',
            'published_at': '2026-12-01T10:00:00Z',
            'draft': False,
            'prerelease': False,
            'assets': [
                {
                    'name': 'codex-usage-bar-v2.2.0-macos.zip',
                    'size': 123456,
                    'browser_download_url': 'https://github.com/ZhengYitong2333/codex-usage-bar/releases/download/v2.2.0/codex-usage-bar-v2.2.0-macos.zip',
                },
                {
                    'name': 'codex-usage-bar-v2.2.0-macos.zip.sha256',
                    'size': 96,
                    'browser_download_url': 'https://github.com/ZhengYitong2333/codex-usage-bar/releases/download/v2.2.0/codex-usage-bar-v2.2.0-macos.zip.sha256',
                },
            ],
        }

        with tempfile.TemporaryDirectory() as folder:
            config = Path(folder) / 'settings.json'
            route_file = Path(folder) / 'update-route.json'
            calls = []

            def fake_curl(url, headers, timeout, env, *, follow_redirects=False):
                calls.append(env.get('HTTPS_PROXY'))
                if len(calls) == 1:
                    return 7, b'000', b''
                return 0, b'200', json.dumps(release_payload).encode()

            with patch.object(codex_routes, 'UPDATE_ROUTE_FILE', route_file), \
                 patch.object(codex_routes, 'proxy_settings', return_value=('http://127.0.0.1:7890', '')), \
                 patch.object(codex_routes, 'curl_get', side_effect=fake_curl):
                result = app_updater.check_update(current='2.1.0', config_path=config)

            self.assertEqual(calls, [None, 'http://127.0.0.1:7890'])
            self.assertEqual(result['status'], 'update_available')
            self.assertEqual(result['latest_version'], '2.2.0')
            self.assertTrue(result['can_auto_install'])
            self.assertTrue(result['sha256_url'].endswith('.zip.sha256'))

            # Skipped version suppresses automatic check, but manual check still shows it.
            settings.save({'skipped_version': '2.2.0'}, config)
            with patch.object(app_updater, 'fetch_latest_release', return_value=release_payload):
                auto_res = app_updater.check_update(current='2.1.0', include_skipped=False, config_path=config)
                manual_res = app_updater.check_update(current='2.1.0', include_skipped=True, config_path=config)
                up_to_date = app_updater.check_update(current='2.2.0', config_path=config)
            self.assertEqual(auto_res['status'], 'skipped')
            self.assertEqual(manual_res['status'], 'update_available')
            self.assertEqual(up_to_date['status'], 'up_to_date')

            # No releases yet (404 -> None) or draft/prerelease reports up_to_date.
            with patch.object(app_updater, 'fetch_latest_release', return_value=None):
                self.assertEqual(app_updater.check_update(current='2.1.0', config_path=config)['status'], 'up_to_date')
            draft = {**release_payload, 'draft': True}
            with patch.object(app_updater, 'fetch_latest_release', return_value=draft):
                self.assertEqual(app_updater.check_update(current='2.1.0', config_path=config)['status'], 'up_to_date')

    @unittest.skipUnless(sys.platform == 'darwin', '安装解压依赖 macOS 的 /usr/bin/ditto')
    def test_install_verifies_sha256_blocks_zip_slip_and_preserves_user_data(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            bad_zip = root / 'traversal.zip'
            build_sample_zip(bad_zip, include_traversal=True)
            with self.assertRaises(app_updater.UpdateError):
                app_updater.verify_zip_entries(bad_zip)

            good_zip = root / 'release.zip'
            build_sample_zip(good_zip, version='2.2.0')
            good_hash = hashlib.sha256(good_zip.read_bytes()).hexdigest()

            app_dir = root / 'Applications'
            support_dir = root / 'Support'
            support_dir.mkdir(parents=True)
            settings.save({'display': 'used', 'skipped_version': '2.2.0'}, support_dir / 'settings.json')
            (support_dir / 'deepseek.key').write_text('keep-secret-fixture')

            # Mismatched SHA-256 aborts before installation.
            def fake_download(url, dest, **kwargs):
                dest.write_bytes(good_zip.read_bytes())
                return dest.stat().st_size

            with patch.object(app_updater, '_download_file', side_effect=fake_download), \
                 patch.object(app_updater, '_fetch_text', return_value='0' * 64 + '  release.zip\n'):
                with self.assertRaises(app_updater.UpdateError):
                    app_updater.install_update(
                        asset_url='https://github.com/ZhengYitong2333/codex-usage-bar/releases/download/v2.2.0/release.zip',
                        sha256_url='https://github.com/ZhengYitong2333/codex-usage-bar/releases/download/v2.2.0/release.zip.sha256',
                        version='2.2.0',
                        app_dir=app_dir,
                        support_dir=support_dir,
                    )
            self.assertFalse((app_dir / 'Codex Usage.app').exists())

            # Matching SHA-256 installs both apps + scripts and preserves personal files.
            events = []
            with patch.object(app_updater, '_download_file', side_effect=fake_download), \
                 patch.object(app_updater, '_fetch_text', return_value=f'{good_hash}  release.zip\n'):
                installed = app_updater.install_update(
                    asset_url='https://github.com/ZhengYitong2333/codex-usage-bar/releases/download/v2.2.0/release.zip',
                    sha256_url='https://github.com/ZhengYitong2333/codex-usage-bar/releases/download/v2.2.0/release.zip.sha256',
                    version='2.2.0',
                    app_dir=app_dir,
                    support_dir=support_dir,
                    emit=events.append,
                )

            self.assertEqual(installed, str((app_dir / 'Codex Usage.app').resolve()))
            self.assertTrue((app_dir / 'Codex Usage.app/Contents/MacOS/CodexUsage').is_file())
            self.assertTrue((app_dir / 'Codex Usage Settings.app/Contents/MacOS/CodexUsageSettings').is_file())
            self.assertEqual((support_dir / 'VERSION').read_text().strip(), '2.2.0')
            self.assertIn('updated 2.2.0', (support_dir / 'codex_usage.py').read_text())
            self.assertEqual((support_dir / 'deepseek.key').read_text(), 'keep-secret-fixture')
            saved = settings.read(support_dir / 'settings.json')
            self.assertEqual(saved['display'], 'used')
            self.assertEqual(saved['skipped_version'], '')
            stages = [e['stage'] for e in events]
            self.assertEqual(stages, ['downloading', 'verifying', 'extracting', 'installing', 'done'])

    def test_update_settings_validation(self):
        validated = settings.validate({'auto_check_updates': False, 'skipped_version': '2.2.0'})
        self.assertFalse(validated['auto_check_updates'])
        self.assertEqual(validated['skipped_version'], '2.2.0')
        for bad in ({'auto_check_updates': 1}, {'skipped_version': 220}):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                settings.validate(bad)


if __name__ == '__main__':
    unittest.main()
