import json
import os
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import antigravity_usage
import codex_routes
import codex_usage
import metrics
import settings


SAMPLE_PAYLOAD = {
    'conversation_id': '',
    'status': 'SUCCESS',
    'duration_seconds': 0,
    'num_turns': 0,
    'usage': {'input_tokens': 0, 'output_tokens': 0, 'total_tokens': 0},
    'command': {
        'name': 'usage',
        'data': {
            'groups': [
                {
                    'name': 'Gemini Models',
                    'buckets': [
                        {
                            'id': 'gemini-weekly',
                            'name': 'Weekly Limit Remaining',
                            'window': 'weekly',
                            'remaining_fraction': 0.78,
                            'reset_time': '2026-12-04T02:25:10Z',
                        },
                        {
                            'id': 'gemini-5h',
                            'name': 'Five Hour Limit Remaining',
                            'window': '5h',
                            'remaining_fraction': 0.16,
                            'reset_time': '2026-11-27T12:25:10Z',
                        },
                    ],
                },
                {
                    'name': 'Claude and GPT models',
                    'buckets': [
                        {
                            'id': '3p-weekly',
                            'name': 'Weekly Limit Remaining',
                            'window': 'weekly',
                            'remaining_fraction': 0.5,
                            'reset_time': '2026-12-04T11:03:02Z',
                        },
                        {
                            'id': '3p-5h',
                            'name': 'Five Hour Limit Remaining',
                            'window': '5h',
                            'remaining_fraction': 0,
                            'reset_time': '2026-11-27T16:03:02Z',
                        },
                    ],
                },
            ],
        },
    },
}


class AntigravityUsageTests(unittest.TestCase):
    def test_normalize_orders_groups_and_windows_and_picks_most_constrained_headline(self):
        now = antigravity_usage.timestamp('2026-11-27T11:00:00Z')
        model = antigravity_usage.normalize(SAMPLE_PAYLOAD, display='remaining', show_countdown=True, now=now)
        self.assertTrue(model['available'])
        self.assertEqual([g['key'] for g in model['groups']], ['gemini', '3p'])
        self.assertEqual([b['key'] for b in model['groups'][0]['buckets']], ['gemini_5h', 'gemini_weekly'])
        self.assertEqual([b['key'] for b in model['groups'][1]['buckets']], ['3p_5h', '3p_weekly'])

        gemini_5h = model['groups'][0]['buckets'][0]
        self.assertEqual(gemini_5h['remaining'], 16.0)
        self.assertEqual(gemini_5h['used'], 84.0)
        self.assertEqual(gemini_5h['amount'], 16.0)
        self.assertFalse(gemini_5h['limited'])
        self.assertIn('小时', gemini_5h['reset_text'])

        tp_5h = model['groups'][1]['buckets'][0]
        self.assertEqual(tp_5h['remaining'], 0.0)
        self.assertEqual(tp_5h['used'], 100.0)
        self.assertTrue(tp_5h['limited'])

        # 3p_5h has 0% remaining (100% used), so auto headline picks it.
        self.assertEqual(model['headline']['key'], '3p_5h')
        self.assertEqual(model['headline']['used'], 100.0)
        self.assertIn('Claude/GPT', model['headline']['label'])
        self.assertEqual(model['missing_windows'], [])

        readings = {m['meter']: m for m in metrics.readings('antigravity', model, settings.validate({}))}
        self.assertEqual(readings['auto']['used'], 100.0)
        self.assertIn('Claude/GPT', readings['auto']['label'])
        self.assertEqual(readings['gemini_5h']['used'], 84.0)
        self.assertEqual(readings['gemini_weekly']['used'], 22.0)
        self.assertEqual(readings['3p_5h']['used'], 100.0)
        self.assertEqual(readings['3p_weekly']['used'], 50.0)
        self.assertEqual(readings['auto']['updated'], now)

    def test_missing_windows_are_reported_without_inventing_quota(self):
        payload = {'groups': [{'name': 'Gemini', 'buckets': [
            {'id': 'gemini-weekly', 'remaining_fraction': 1, 'reset_time': 9999999999}]}]}
        model = antigravity_usage.normalize(payload, now=1)
        self.assertEqual(model['missing_windows'], ['Gemini 5 小时', 'Claude/GPT 5 小时', 'Claude/GPT 每周'])
        self.assertEqual([bucket['key'] for bucket in model['groups'][0]['buckets']], ['gemini_weekly'])

    def test_automatic_meter_excludes_expired_windows(self):
        payload = {'groups': [{'name': 'Gemini', 'buckets': [
            {'id': 'gemini-5h', 'remaining_fraction': 0, 'reset_time': 10},
            {'id': 'gemini-weekly', 'remaining_fraction': .8, 'reset_time': 30}]}]}
        model = antigravity_usage.normalize(payload, now=10)
        self.assertEqual(model['headline']['remaining'], 80)
        expired = antigravity_usage.normalize(payload, now=31)
        self.assertIsNone(expired['headline'])
        self.assertIsNone(metrics.readings('antigravity', expired, settings.validate({}))[0]['used'])
        self.assertEqual(len(expired['menu_bar_meters']), 2)

    def test_normalize_respects_used_display_exact_time_and_expired_resets(self):
        now = antigravity_usage.timestamp('2026-11-27T13:00:00Z')
        model = antigravity_usage.normalize(SAMPLE_PAYLOAD, display='used', show_countdown=False, now=now)
        gemini_5h = model['groups'][0]['buckets'][0]
        gemini_weekly = model['groups'][0]['buckets'][1]
        self.assertEqual(gemini_5h['amount'], 84.0)
        self.assertEqual(gemini_5h['reset_text'], '已到重置时间，等待更新')
        self.assertTrue(gemini_weekly['reset_text'].startswith('重置于 '))

    def test_normalize_skips_disabled_invalid_and_keeps_extra_buckets(self):
        now = 1_700_000_000
        payload = {
            'command': {
                'name': 'usage',
                'data': {
                    'groups': [
                        {
                            'name': 'Gemini Models',
                            'buckets': [
                                {'id': 'gemini-5h', 'window': '5h', 'remaining_fraction': True},
                                {'id': 'gemini-bad', 'window': '5h', 'remaining_fraction': 1.5},
                                {'id': 'gemini-neg', 'window': '5h', 'remaining_fraction': -0.1},
                                {'id': 'gemini-nan', 'window': '5h', 'remaining_fraction': float('nan')},
                                {'id': 'gemini-off', 'window': 'weekly', 'remaining_fraction': 0.2, 'disabled': True},
                                {'id': 'gemini-weekly', 'window': 'weekly', 'remaining_fraction': 1},
                                {'id': 'gemini-argon-wtu-weekly', 'name': 'Argon Weekly', 'window': 'weekly', 'remaining_fraction': 0.4},
                            ],
                        },
                        {
                            'name': 'Future Lab Models',
                            'buckets': [
                                {'id': 'lab-daily', 'name': 'Daily Limit', 'window': 'daily', 'remaining_fraction': 0.9},
                            ],
                        },
                    ],
                },
            },
        }
        model = antigravity_usage.normalize(payload, now=now)
        self.assertEqual([g['key'] for g in model['groups']], ['gemini', 'future_lab_models'])
        self.assertEqual([b['key'] for b in model['groups'][0]['buckets']],
                         ['gemini_weekly', 'gemini_argon_wtu_weekly'])
        self.assertEqual(model['groups'][0]['buckets'][0]['used'], 0.0)
        self.assertEqual(model['headline']['key'], 'gemini_argon_wtu_weekly')

        for broken in ({}, {'command': {}}, {'command': {'data': {'groups': []}}},
                       {'command': {'data': {'groups': [{'name': 'Gemini', 'buckets': [{'id': 'gemini-5h', 'remaining_fraction': 'bad'}]}]}}}):
            with self.subTest(broken=broken), self.assertRaises(antigravity_usage.AntigravityError):
                antigravity_usage.normalize(broken, now=now)

    def test_cli_discovery_and_missing_binary(self):
        with tempfile.TemporaryDirectory() as folder:
            script = Path(folder) / 'agy'
            script.write_text('#!/bin/sh\necho ok\n')
            script.chmod(0o600)
            with self.assertRaises(antigravity_usage.NotFoundError):
                antigravity_usage.find_antigravity(str(script))
            script.chmod(0o700)
            self.assertEqual(antigravity_usage.find_antigravity(str(script)), str(script))

            with patch('shutil.which', return_value=None), patch('pathlib.Path.home', return_value=Path(folder)):
                result = antigravity_usage.query()
            self.assertFalse(result['available'])
            self.assertIn('未找到', result['reason'])
            self.assertIsNone(result['error'])

    def test_fetch_route_failover_auth_error_and_noisy_stdout(self):
        with tempfile.TemporaryDirectory() as folder:
            route_file = Path(folder) / 'antigravity-route.json'
            calls = []

            def fake_run(cmd, **kwargs):
                calls.append(kwargs['env'].get('HTTPS_PROXY'))
                if len(calls) == 1:
                    return subprocess.CompletedProcess(cmd, 1, '', 'oauth2: cannot fetch token: dial tcp: i/o timeout to secret-host')
                stdout = 'debug log line\n' + json.dumps(SAMPLE_PAYLOAD) + '\n'
                return subprocess.CompletedProcess(cmd, 0, stdout, '')

            with patch.object(codex_routes, 'ANTIGRAVITY_ROUTE_FILE', route_file), \
                 patch.object(codex_routes, 'proxy_settings', return_value=('http://127.0.0.1:7890', '')), \
                 patch.object(antigravity_usage, 'find_antigravity', return_value='/usr/local/bin/agy'), \
                 patch('subprocess.run', side_effect=fake_run):
                result = antigravity_usage.query()
            self.assertTrue(result['available'])
            self.assertEqual(calls, [None, 'http://127.0.0.1:7890'])
            self.assertFalse(result['auth_required'])
            self.assertEqual(codex_routes.cached_route(route_file), 'proxy')
            self.assertEqual(len(result['groups']), 2)

            def auth_fail(cmd, **kwargs):
                return subprocess.CompletedProcess(
                    cmd, 1, '', '401 Unauthorized: oauth token expired for private-user@example.com')

            with patch.object(codex_routes, 'ANTIGRAVITY_ROUTE_FILE', route_file), \
                 patch.object(codex_routes, 'proxy_settings', return_value=('', '')), \
                 patch.object(antigravity_usage, 'find_antigravity', return_value='/usr/local/bin/agy'), \
                 patch('subprocess.run', side_effect=auth_fail):
                auth_result = antigravity_usage.query()
            self.assertTrue(auth_result['available'])
            self.assertTrue(auth_result['auth_required'])
            self.assertIn('登录', auth_result['error'])
            self.assertNotIn('private-user@example.com', auth_result['error'])

    def test_oauth_transport_and_authentication_errors_stay_distinct(self):
        for text in (
            'oauth2: cannot fetch token: dial tcp: i/o timeout',
            'OAuth credential refresh failed: connection reset',
            'requesting credentials: TLS handshake timeout',
        ):
            with self.subTest(text=text):
                self.assertIsInstance(antigravity_usage._classify_error(text), antigravity_usage.ConnectionFailure)
        for text in ('401 Unauthorized', 'oauth2: invalid_grant', 'OAuth token expired',
                     'missing credentials', 'not signed in',
                     'Print mode: triggering interactive OAuth'):
            with self.subTest(text=text):
                self.assertIsInstance(antigravity_usage._classify_error(text), antigravity_usage.AuthError)

    def test_usage_subcommand_reports_sign_in_without_oauth_fallback(self):
        with tempfile.TemporaryDirectory() as folder:
            with patch.object(codex_routes, 'ANTIGRAVITY_ROUTE_FILE', Path(folder) / 'route.json'), \
                 patch.object(codex_routes, 'proxy_settings', return_value=('http://127.0.0.1:7890', '')), \
                 patch.object(antigravity_usage, 'find_antigravity', return_value='/example/agy'), \
                 patch.object(antigravity_usage.subprocess, 'run',
                              return_value=subprocess.CompletedProcess(
                                  [], 1,
                                  'Please sign in to view account usage. '
                                  'Launch the CLI without arguments to sign in.', '')) as run:
                model = antigravity_usage.query()
        self.assertEqual(run.call_args.args[0][1:], ['usage', '--json'])
        self.assertEqual(run.call_count, 1)
        self.assertTrue(model['auth_required'])
        self.assertIn('登录', model['error'])

    def test_verification_is_distinct_from_login_and_does_not_expose_link(self):
        message = ('Error: Eligibility check failed: Your current account is not eligible for Antigravity. '
                   'Verify your account to continue. Alternatively, try signing in with another personal Google account. '
                   'Please verify your account in your browser to continue:\nhttps://example.com/private-check')
        with tempfile.TemporaryDirectory() as folder, \
             patch.object(codex_routes, 'ANTIGRAVITY_ROUTE_FILE', Path(folder) / 'route.json'), \
             patch.object(codex_routes, 'proxy_settings', return_value=('http://127.0.0.1:7890', '')), \
             patch.object(antigravity_usage, 'find_antigravity', return_value='/example/agy'), \
             patch.object(antigravity_usage.subprocess, 'run',
                          return_value=subprocess.CompletedProcess([], 1, '', message)) as run:
            model = codex_usage.antigravity_model(settings.DEFAULTS)
        self.assertEqual(run.call_count, 1)
        self.assertTrue(model['verification_required'])
        self.assertTrue(model['available'])
        self.assertFalse(model['auth_required'])
        self.assertIn('验证', model['error'])
        self.assertNotIn('private-check', json.dumps(model))
        self.assertEqual(model['groups'], [])
        denied = antigravity_usage._classify_error('Your account is not eligible for Antigravity')
        self.assertNotIsInstance(denied, antigravity_usage.VerificationRequired)
        self.assertIn('使用条件', str(denied))

    def test_oauth_limit_denial_and_invalid_grant_do_not_retry_routes(self):
        for text, auth_required, message in (
            ('oauth2: cannot fetch token: 429 Too Many Requests', False, '限流'),
            ('oauth2: cannot fetch token: 403 Forbidden', False, '拒绝'),
            ('oauth2: cannot fetch token: 400 Bad Request invalid_grant', True, '登录'),
        ):
            with self.subTest(text=text), tempfile.TemporaryDirectory() as folder:
                with patch.object(codex_routes, 'ANTIGRAVITY_ROUTE_FILE', Path(folder) / 'route.json'), \
                     patch.object(codex_routes, 'proxy_settings', return_value=('http://127.0.0.1:7890', '')), \
                     patch.object(antigravity_usage, 'find_antigravity', return_value='/example/agy'), \
                     patch.object(antigravity_usage.subprocess, 'run',
                                  return_value=subprocess.CompletedProcess([], 1, '', text)) as run:
                    model = antigravity_usage.query()
                self.assertEqual(run.call_count, 1)
                self.assertEqual(model['auth_required'], auth_required)
                self.assertIn(message, model['error'])

    def test_settings_and_metrics_support_antigravity(self):
        validated = settings.validate({
            'show_codex': False,
            'show_antigravity': True,
            'menu_bar_items': [{'provider': 'antigravity', 'meter': 'auto'}],
        })
        self.assertEqual(validated['enabled_sources'], ['antigravity'])
        self.assertTrue(validated['show_antigravity'])

        for invalid in (
            {'show_antigravity': 1},
            {'antigravity_show_gemini': 'yes'},
            {'antigravity_cli': 123},
            {'show_codex': False, 'show_antigravity': True,
             'menu_bar_items': [{'provider': 'antigravity', 'meter': 'auto'},
                                {'provider': 'antigravity', 'meter': 'gemini_5h'}]},
        ):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                settings.validate(invalid)

        with patch('antigravity_usage.query', return_value=antigravity_usage.empty('未找到 Antigravity CLI (agy)')):
            model = codex_usage.antigravity_model(settings.validate({}))
        self.assertEqual(len(model['metrics']), 5)
        self.assertTrue(all(m['used'] is None for m in model['metrics']))


if __name__ == '__main__':
    unittest.main()
