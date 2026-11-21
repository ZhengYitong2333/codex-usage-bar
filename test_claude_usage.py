import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest

import claude_usage
import settings


class ClaudeTests(unittest.TestCase):
    def test_windows_do_not_invent_missing_or_invalid_values(self):
        self.assertEqual(claude_usage.windows({}), [])
        for value in (True, -1, 101, '37', float('nan')):
            self.assertEqual(claude_usage.windows({'rate_limits': {'five_hour': {'used_percentage': value}}}), [])
        self.assertEqual(claude_usage.windows({'rate_limits': {'seven_day': {'used_percentage': 0}}}),
                         [dict(key='seven_day', used=0, reset=None)])

    def test_existing_statusline_roundtrip_and_private_snapshot(self):
        script = Path(claude_usage.__file__).resolve()
        with tempfile.TemporaryDirectory() as folder:
            env = {**os.environ, 'HOME': folder, 'CLAUDE_CONFIG_DIR': folder}
            config = Path(folder) / 'settings.json'
            original = dict(other={'keep': True}, statusLine={'type': 'command', 'command': 'cat', 'padding': 2})
            config.write_text(json.dumps(original))
            def action(value):
                return json.loads(subprocess.check_output([sys.executable, str(script), value], env=env))
            self.assertTrue(action('connect')['connected'])
            self.assertTrue(action('connect')['connected'])
            installed = json.loads(config.read_text())
            self.assertEqual(installed['statusLine']['padding'], 2)
            payload = dict(session_id='exclude-me', rate_limits={
                'five_hour': dict(used_percentage=0, resets_at=int(time.time())-1),
                'seven_day': dict(used_percentage=37.5, resets_at=int(time.time())+3600)})
            raw = json.dumps(payload).encode()
            self.assertEqual(subprocess.check_output(['/bin/sh', '-c', installed['statusLine']['command']],
                                                     input=raw, env=env), raw)
            status = action('read')
            self.assertEqual([(w['key'], w['used']) for w in status['windows']], [('seven_day', 37.5)])
            cache = Path(folder) / 'Library/Application Support/CodexUsage/claude-quota.json'
            self.assertNotIn('exclude-me', cache.read_text())
            self.assertFalse(action('disconnect')['connected'])
            self.assertEqual(json.loads(config.read_text()), original)
            self.assertFalse(cache.exists())
            config.write_text('{}')
            self.assertTrue(action('connect')['connected'])
            standalone = json.loads(config.read_text())['statusLine']['command']
            self.assertIn(b'7d', subprocess.check_output(['/bin/sh', '-c', standalone], input=raw, env=env))
            self.assertFalse(action('disconnect')['connected'])
            self.assertEqual(json.loads(config.read_text()), {})
            config.write_text('broken')
            self.assertIn('error', action('connect'))
            self.assertEqual(config.read_text(), 'broken')

    def test_claude_can_be_the_only_visible_provider(self):
        result = settings.validate(dict(show_codex=False, show_claude=True))
        self.assertEqual(result['claude_display'], 'remaining')
        for invalid in ({'show_claude': 1}, {'claude_display': 'money'}, {'deepseek_show_breakdown': 1}):
            with self.assertRaises(ValueError):
                settings.validate(invalid)
