import datetime as dt
import os
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from threading import Event, Thread
import json
import sqlite3
import tempfile
import unittest
import subprocess
from pathlib import Path
from unittest.mock import patch

import codex_routes
import opencode_usage


class LocalServiceOff:
    """These tests exercise the CLI path; keep the local service out of them."""
    def setUp(self):
        patcher = patch.object(opencode_usage, 'local_stats', return_value=None)
        patcher.start()
        self.addCleanup(patcher.stop)


class OpenCodeUsageTests(unittest.TestCase):
    def test_normalize_go_budget_and_activity(self):
        stats = {
            'sessions': 12, 'activeDays': 5, 'streak': 3,
            'tokens': {'input': 1_500_000, 'output': 250_000, 'reasoning': 0,
                       'cache': {'read': 100_000, 'write': 0}},
            'cost': 12.34,
            'activity': [{'date': '10-24', 'steps': 10}, {'date': '10-25', 'steps': 40}],
        }
        limits = {
            'workspace': {'name': 'Team', 'usageURL': 'https://opencode.ai/console/x/activity'},
            'go': {
                'rolling': {'percent': 40, 'limited': False, 'resetsAt': 1_800_003_600_000},
                'weekly': {'percent': 80, 'limited': False, 'resetsAt': 1_800_007_200_000},
                'monthly': {'percent': 100, 'limited': True, 'resetsAt': 1_800_010_800_000},
            },
            'budgets': [{'limit': 100, 'spent': 25, 'resetsAt': 1_800_014_400_000}],
        }
        model = opencode_usage.normalize(stats, limits, 7, 'remaining', now=1_800_000_000)
        self.assertTrue(model['available'])
        self.assertEqual(model['workspace'], 'Team')
        self.assertEqual(model['stats']['total'], 1_850_000)
        self.assertTrue(model['stats']['total_text'].endswith('M'))
        self.assertEqual(model['stats']['input_text'], '1.5M')
        self.assertEqual(model['stats']['cost'], 12.34)
        self.assertEqual([m['label'] for m in model['go_meters']],
                         ['5 小时额度', '每周额度', '每月额度'])
        self.assertEqual(model['go_meters'][0]['remaining'], 60)
        self.assertTrue(model['go_meters'][2]['limited'])
        self.assertEqual(model['go_meters'][0]['reset_text'], '1小时0分后重置')
        self.assertEqual(model['budgets'][0]['remaining'], 75)
        self.assertEqual(model['stats']['activity'][1]['level'], 4)
        used = opencode_usage.normalize(stats, limits, 7, 'used', now=1_800_000_000)
        self.assertEqual(used['go_meters'][0]['amount'], 40)

    def test_missing_go_and_bad_values(self):
        model = opencode_usage.normalize(
            {'tokens': {'input': 10}}, {'go': {'rolling': {'percent': 'x'}}, 'budgets': [{'limit': 0}]},
            7, 'remaining', now=1_000)
        self.assertIsNone(model['go'])
        self.assertEqual(model['go_meters'], [])
        self.assertEqual(model['budgets'], [])
        self.assertEqual(model['stats']['total'], 10)

    def test_menu_bar_quotas_remain_available_when_card_meters_are_hidden(self):
        limits = {'go': {key: {'percent': index * 10} for index, key in enumerate(('rolling', 'weekly', 'monthly'))}}
        model = opencode_usage.normalize({}, limits, 7, 'used', now=1000, show_go=False, show_weekly=False)
        self.assertEqual(model['go_meters'], [])
        self.assertEqual([meter['key'] for meter in model['menu_bar_meters']], ['rolling', 'weekly', 'monthly'])
        self.assertEqual(model['menu_bar_meters'][1]['remaining'], 90)

    def test_empty_reason(self):
        model = opencode_usage.empty('未找到 OpenCode CLI')
        self.assertFalse(model['available'])
        self.assertEqual(model['reason'], '未找到 OpenCode CLI')


class ConsoleFallbackTests(LocalServiceOff, unittest.TestCase):
    def test_console_go_payload_becomes_meters(self):
        payload = {'workspace': {'id': 'org-1', 'name': 'Team', 'usageURL': 'https://opencode.ai/console/org-1/activity/overview'},
                   'go': {'rolling': {'percent': 30, 'status': 'ok', 'resetsAt': 1_800_003_600_000},
                          'weekly': {'percent': 55, 'status': 'rate-limited', 'resetsAt': 1_800_007_200_000},
                          'monthly': {'percent': 10, 'status': 'ok', 'resetsAt': 1_800_010_800_000}},
                   'budgets': []}
        model = opencode_usage.normalize({'tokens': {'input': 1}}, payload, 7, 'remaining', now=1_800_000_000)
        self.assertEqual([m['label'] for m in model['go_meters']],
                         ['5 小时额度', '每周额度', '每月额度'])
        self.assertTrue(model['go_meters'][1]['limited'])
        self.assertEqual(model['go_meters'][0]['remaining'], 70)
        self.assertEqual(model['workspace'], 'Team')

    def test_console_server_rewrites_retired_host(self):
        self.assertEqual(opencode_usage.console_server({'server': 'https://console.opencode.ai'}),
                         'https://opencode.ai')
        self.assertEqual(opencode_usage.console_server({}), 'https://opencode.ai/console')


class ConsoleBudgetTests(unittest.TestCase):
    def test_console_budget_dollar_fields(self):
        limits = {'budgets': [{'limitDollars': 50, 'spentDollars': 12.5,
                               'resetsAt': '2026-10-31T11:39:00.000Z'}]}
        model = opencode_usage.normalize({'tokens': {}}, limits, 7, 'remaining', now=1_800_000_000)
        self.assertEqual(len(model['budgets']), 1)
        self.assertEqual(model['budgets'][0]['limit'], 50)
        self.assertEqual(model['budgets'][0]['remaining'], 37.5)
        self.assertIsNotNone(model['budgets'][0]['resets_at'])


class OpenCodeLoginTests(unittest.TestCase):
    def test_go_key_in_database_is_recognized(self):
        with tempfile.TemporaryDirectory() as folder:
            database = Path(folder) / 'opencode' / 'opencode.db'
            database.parent.mkdir()
            with sqlite3.connect(database) as connection:
                connection.execute('create table credential (integration_id text, value text, active integer)')
                connection.executemany('insert into credential values (?, ?, ?)', [
                    ('opencode-go', json.dumps({'type': 'key', 'key': 'inactive-key'}), 0),
                    ('opencode-go', json.dumps({'type': 'key', 'key': 'go-key'}), 1),
                    ('opencode', json.dumps({'type': 'oauth', 'access': 'console-token',
                                            'metadata': {'orgID': 'org-1'}}), 1),
                ])
            with patch.dict('os.environ', {'XDG_DATA_HOME': folder}):
                go, go_status = opencode_usage.console_credential('opencode-go')
                console, console_status = opencode_usage.console_credential()
                self.assertEqual(go['token'], 'go-key')
                self.assertEqual(go_status, 'ok')
                self.assertEqual(console['token'], 'console-token')
                self.assertEqual(console['org_id'], 'org-1')
                self.assertEqual(console_status, 'ok')

    def test_go_key_queries_usage_without_console_budgets(self):
        credential = {'token': 'go-key'}
        usage = {'rolling': {'percent': 25}}
        with patch.object(opencode_usage, 'console_credential',
                          side_effect=lambda integration='opencode': (credential, 'ok') if integration == 'opencode-go' else (None, 'signed_out')), \
             patch.object(opencode_usage, 'console_request', return_value={'usage': usage}) as request:
            payload, status = opencode_usage.console_limits()
        self.assertEqual(status, 'ok')
        self.assertEqual(payload['go'], usage)
        self.assertEqual(payload['budgets'], [])
        request.assert_called_once_with('https://opencode.ai/zen/go/v1/usage', credential, 8,
                                        org_header='x-opencode-org-id')

    def test_go_and_console_use_separate_credentials(self):
        console = {'token': 'console-token', 'org_id': 'org-1'}
        go = {'token': 'go-key'}
        with patch.object(opencode_usage, 'console_credential',
                          side_effect=lambda integration='opencode': (go, 'ok') if integration == 'opencode-go' else (console, 'ok')), \
             patch.object(opencode_usage, 'console_request',
                          side_effect=[{'usage': {'rolling': {'percent': 25}}}, []]) as request:
            _, status = opencode_usage.console_limits()
        self.assertEqual(status, 'ok')
        self.assertEqual(request.call_args_list[0].args[1], go)
        self.assertEqual(request.call_args_list[1].args[1], console)

    def test_no_credentials_is_distinct_from_expired_login(self):
        with patch.object(opencode_usage, 'console_credential', return_value=(None, 'signed_out')), \
             patch.object(opencode_usage, 'console_request') as request:
            self.assertEqual(opencode_usage.console_limits(), (None, 'no_credentials'))
        request.assert_not_called()

    def test_credentials_without_usage_are_not_signed_out(self):
        with patch.object(opencode_usage, 'console_credential', return_value=({'token': 'test'}, 'ok')), \
             patch.object(opencode_usage, 'console_request', return_value={}):
            self.assertEqual(opencode_usage.console_limits(), (None, 'unavailable'))

    def test_remote_route_retries_and_reuses_without_exposing_credentials(self):
        offline = subprocess.CompletedProcess([], 28, b'\n000')
        success = subprocess.CompletedProcess([], 0, b'{"usage": {}}\n200')
        with tempfile.TemporaryDirectory() as folder, \
             patch.object(codex_routes, 'OPENCODE_ROUTE_FILE', Path(folder) / 'route'), \
             patch.object(codex_routes, 'proxy_settings', return_value=('http://localhost:8080', '')), \
             patch.object(opencode_usage.subprocess, 'run', side_effect=[offline, success, success]) as run:
            for _ in range(2):
                data = opencode_usage.console_request('https://opencode.ai/zen/go/v1/usage',
                                                       {'token': 'test-key', 'org_id': 'test-org'})
                self.assertEqual(data, {'usage': {}})
            self.assertEqual([call.kwargs['env'].get('HTTPS_PROXY') for call in run.call_args_list],
                             [None, 'http://localhost:8080', 'http://localhost:8080'])
            for call in run.call_args_list:
                self.assertIn('CodexUsageBar/1.0', call.args[0])
                self.assertNotIn('test-key', ' '.join(call.args[0]))
                self.assertIn(b'Authorization: Bearer test-key\n', call.kwargs['input'])
                self.assertIn(b'x-org-id: test-org\n', call.kwargs['input'])
            self.assertEqual(codex_routes.cached_route(codex_routes.OPENCODE_ROUTE_FILE), 'proxy')

    def test_http_errors_do_not_switch_routes(self):
        for code, message in [(401, '登录凭据已失效'), (403, '403'), (429, '限流'), (503, '暂时不可用')]:
            with self.subTest(code=code), \
                 patch.object(codex_routes, 'proxy_settings', return_value=('http://localhost:8080', '')), \
                 patch.object(opencode_usage.subprocess, 'run', return_value=subprocess.CompletedProcess(
                     [], 0, f'{{}}\n{code}'.encode())) as run:
                with self.assertRaisesRegex(opencode_usage.OpenCodeError, message):
                    opencode_usage.console_request('https://opencode.ai/zen/go/v1/usage', {'token': 'test'})
                run.assert_called_once()

    def test_local_signed_out_can_fall_back_to_go_key(self):
        limits = {'go': {'rolling': {'percent': 25}}}
        with patch.object(opencode_usage, 'find_opencode', return_value='/test/opencode'), \
             patch.object(opencode_usage, 'read_stats', return_value={}), \
             patch.object(opencode_usage, 'usage_limits', return_value=(None, 'signed_out')), \
             patch.object(opencode_usage, 'console_limits', return_value=(limits, 'ok')):
            result = opencode_usage.query()
        self.assertEqual(result['limits_status'], 'ok')
        self.assertEqual(result['go_meters'][0]['remaining'], 75)

    def test_local_service_error_does_not_prompt_remote_login(self):
        with patch.object(opencode_usage, 'usage_limits', side_effect=opencode_usage.OpenCodeError('本地服务认证失败')), \
             patch.object(opencode_usage, 'console_limits', return_value=(None, 'no_credentials')):
            result = opencode_usage.query(show_stats=False)
        self.assertEqual(result['limits_status'], 'unavailable')
        self.assertEqual(result['error'], '本地服务认证失败')

    def test_quota_stream_precedes_statistics_and_keeps_all_windows(self):
        events = []
        started, displayed = Event(), Event()

        def stats(*args):
            started.set()
            self.assertTrue(displayed.wait(2))
            return {'tokens': {'input': 31}}, [], None

        def limits():
            self.assertTrue(started.wait(2))
            return {'go': {'rolling': {'percent': 25}}}, 'ok'

        def display(partial):
            events.append(partial)
            displayed.set()

        with patch.object(opencode_usage, 'usage_limits', side_effect=limits), \
             patch.object(opencode_usage, 'collect_stats', side_effect=stats):
            final = opencode_usage.query(show_rolling=False, on_quota=display)
        self.assertEqual(events[0]['menu_bar_meters'][0]['remaining'], 75)
        self.assertEqual(events[0]['go_meters'], [])
        self.assertIsNone(events[0]['stats'])
        self.assertEqual(final['stats']['total'], 31)
        self.assertEqual(events[0]['updated'], final['updated'])

    def test_console_error_survives_query_fallback(self):
        with patch.object(opencode_usage, 'find_opencode', return_value='/test/opencode'), \
             patch.object(opencode_usage, 'read_stats', return_value={}), \
             patch.object(opencode_usage, 'usage_limits', return_value=(None, 'unsupported')), \
             patch.object(opencode_usage, 'console_limits',
                          side_effect=opencode_usage.OpenCodeError('HTTP 403')):
            result = opencode_usage.query()
        self.assertEqual(result['limits_status'], 'unavailable')
        self.assertEqual(result['error'], 'HTTP 403')


class OpenCodeHistoryTests(LocalServiceOff, unittest.TestCase):
    now = dt.datetime(2026, 1, 3, 12).timestamp()

    def snapshot(self, days, input_tokens=0, output_tokens=0, cache=0):
        day = dt.datetime.fromtimestamp(self.now).date() - dt.timedelta(days=days - 1)
        return {'range': {'from': dt.datetime.combine(day, dt.time()).timestamp() * 1000},
                'tokens': {'input': input_tokens, 'output': output_tokens,
                           'reasoning': 0, 'cache': {'read': cache, 'write': 0}}}

    def test_daily_tokens_across_year_boundary_include_cache(self):
        def stats(binary, days, timeout):
            return self.snapshot(days, days * 100, days * 20, days * 50)
        with patch.object(opencode_usage, 'read_stats', side_effect=stats) as read:
            history = opencode_usage.read_history('/test/opencode', self.now, time.monotonic() + 45)
        self.assertEqual(read.call_count, 7)
        self.assertEqual([day['date'] for day in history],
                         ['12-28', '12-29', '12-30', '12-31', '01-01', '01-02', '01-03'])
        self.assertTrue(all(day['tokens'] == 170 for day in history))
        self.assertEqual(history[-1]['input_tokens'], 100)
        self.assertEqual(history[-1]['output_tokens'], 20)
        self.assertEqual(history[-1]['text'], '170')

    def test_empty_usage_has_seven_zero_days(self):
        with patch.object(opencode_usage, 'read_stats',
                          side_effect=lambda binary, days, timeout: self.snapshot(days)):
            history = opencode_usage.read_history('/test/opencode', self.now, time.monotonic() + 45)
        self.assertEqual(len(history), 7)
        self.assertTrue(all(day['tokens'] == 0 for day in history))

    def test_missing_or_wrong_calendar_range_is_not_a_zero_estimate(self):
        for stats in ({}, self.snapshot(2)):
            with self.subTest(stats=stats), patch.object(opencode_usage, 'read_stats', return_value=stats):
                with self.assertRaises(opencode_usage.OpenCodeError):
                    opencode_usage.read_history('/test/opencode', self.now, time.monotonic() + 45)

    def test_invalid_tokens_are_rejected(self):
        for tokens in (None, {'input': '10'}, {'input': -5}, {'cache': 'bad'}):
            with self.subTest(tokens=tokens), self.assertRaises(opencode_usage.OpenCodeError):
                opencode_usage.token_counts({'tokens': tokens})

    def test_total_timeout_applies_to_whole_history(self):
        with patch.object(opencode_usage, 'read_stats') as read:
            with self.assertRaises(opencode_usage.OpenCodeError):
                opencode_usage.read_history('/test/opencode', self.now, deadline=time.monotonic())
        read.assert_not_called()

    def test_query_daily_failure_preserves_go_quota(self):
        with patch.object(opencode_usage, 'find_opencode', return_value='/test/opencode'), \
             patch.object(opencode_usage, 'read_stats', return_value=self.snapshot(7)), \
             patch.object(opencode_usage, 'usage_limits',
                          return_value=({'go': {'rolling': {'percent': 25}}}, 'ok')), \
             patch.object(opencode_usage, 'cached_history', side_effect=opencode_usage.OpenCodeError('统计失败')):
            result = opencode_usage.query()
        self.assertEqual(result['limits_status'], 'ok')
        self.assertEqual(result['go_meters'][0]['remaining'], 75)
        self.assertIsNone(result['stats']['today_text'])
        self.assertEqual(result['stats']['history'], [])
        self.assertEqual(result['stats']['error'], '统计失败')

    def test_query_publishes_today_and_history(self):
        history = [{'date': '01-03', 'tokens': 1234, 'input_tokens': 1000,
                    'output_tokens': 234, 'text': '1.2k'}]
        with patch.object(opencode_usage, 'find_opencode', return_value='/test/opencode'), \
             patch.object(opencode_usage, 'read_stats', return_value=self.snapshot(7)), \
             patch.object(opencode_usage, 'usage_limits', return_value=({}, 'ok')), \
             patch.object(opencode_usage, 'cached_history', return_value=history) as read:
            result = opencode_usage.query()
            self.assertEqual(result['stats']['today_text'], '1.2k')
            self.assertEqual(result['stats']['history'], history)
            read.reset_mock()
            self.assertIsNone(opencode_usage.query(show_stats=False)['stats'])
            read.assert_not_called()


if __name__ == '__main__':
    unittest.main()


class OpenCodeResilienceTests(LocalServiceOff, unittest.TestCase):
    def test_truncated_response_does_not_escape(self):
        with patch.object(opencode_usage.subprocess, 'run', return_value=subprocess.CompletedProcess(
                [], 18, b'{"usage"\n200')):
            with self.assertRaises(opencode_usage.OpenCodeError):
                opencode_usage.console_request('https://opencode.ai/zen/go/v1/usage', {'token': 'x'})

    def test_malformed_stats_payload_reads_as_zero(self):
        model = opencode_usage.normalize({'tokens': {'input': 'n/a'}, 'sessions': 'x'}, None, 7,
                                          'remaining', now=1)
        self.assertEqual(model['stats']['total'], 0)
        self.assertEqual(model['stats']['sessions'], 0)

    def test_unreadable_credential_db_is_not_signed_out(self):
        with patch.object(opencode_usage, 'console_credential', return_value=(None, 'unreadable')):
            self.assertEqual(opencode_usage.console_limits()[1], 'unreadable')

    def test_expired_credential_still_offers_the_login_button(self):
        with patch.object(opencode_usage, 'console_credential', return_value=({'token': 'x'}, 'ok')), \
             patch.object(opencode_usage, 'console_request',
                          side_effect=opencode_usage.OpenCodeError('OpenCode 登录凭据已失效，请重新登录')):
            self.assertEqual(opencode_usage.console_limits()[1], 'signed_out')

    def test_history_reuses_the_window_already_fetched(self):
        now = 1_800_000_000
        today = dt.datetime.fromtimestamp(now).date()
        calls = []
        def fake_read(binary, days=7, timeout=45):
            calls.append(days)
            day = today - dt.timedelta(days=days - 1)
            midnight = dt.datetime.combine(day, dt.time()).timestamp()
            return {'tokens': {'input': days * 10}, 'range': {'from': midnight * 1000}}
        day7 = today - dt.timedelta(days=6)
        midnight7 = dt.datetime.combine(day7, dt.time()).timestamp()
        known = {7: {'tokens': {'input': 70}, 'range': {'from': midnight7 * 1000}}}
        with patch.object(opencode_usage, 'read_stats', side_effect=fake_read):
            history = opencode_usage.read_history('/test/opencode', now=now, deadline=time.monotonic() + 45, known=known)
        self.assertNotIn(7, calls)
        self.assertEqual(len(history), 7)


class OpenCodeCacheTests(LocalServiceOff, unittest.TestCase):
    now = OpenCodeHistoryTests.now
    snapshot = OpenCodeHistoryTests.snapshot

    def test_auto_detected_clis_with_equal_totals_have_separate_histories(self):
        values = {'cli-a': [1, 2, 3, 4, 5, 6, 7], 'cli-b': [1, 6, 3, 4, 5, 2, 7]}

        def window(binary, days, timeout):
            return self.snapshot(days, input_tokens=sum(values[binary][:days]))

        with tempfile.TemporaryDirectory() as folder, \
             patch.object(opencode_usage, 'SUPPORT', Path(folder)), \
             patch.object(opencode_usage, 'read_stats', side_effect=window):
            for cli, expected in values.items():
                with patch.object(opencode_usage, 'find_opencode', return_value=cli):
                    _, history, error = opencode_usage.collect_stats(None, self.now, 7, 45)
                self.assertIsNone(error)
                self.assertEqual([d['tokens'] for d in history], list(reversed(expected)))

    def test_service_failure_restarts_all_windows_on_cli(self):
        def service(now, days, timeout):
            return None if days == 3 else self.snapshot(days, input_tokens=days * 100)

        with tempfile.TemporaryDirectory() as folder, \
             patch.object(opencode_usage, 'SUPPORT', Path(folder)), \
             patch.object(opencode_usage, 'local_stats', side_effect=service), \
             patch.object(opencode_usage, 'read_stats', side_effect=lambda binary, days, timeout:
                          self.snapshot(days, input_tokens=days * 2)) as read:
            stats, history, error = opencode_usage.collect_stats('/test/cli', self.now, 7, 45)
            self.assertIsNone(error)
            self.assertEqual(stats['tokens']['input'], 14)
            self.assertEqual([d['tokens'] for d in history], [2] * 7)
            self.assertEqual(sorted(c.kwargs['days'] for c in read.call_args_list), list(range(1, 8)))
            self.assertFalse(opencode_usage.history_cache_path(None).exists())

    def test_warm_history_only_reads_today_and_updates_it(self):
        calls = []
        current = [0]
        def read(binary, days=7, timeout=45):
            calls.append(days)
            return self.snapshot(days, input_tokens=days * 100 + current[0])
        with tempfile.TemporaryDirectory() as folder, patch.object(opencode_usage, 'read_stats', side_effect=read):
            cache = Path(folder) / 'history.json'
            first = opencode_usage.cached_history('/test/opencode', self.now, read('', 7), deadline=time.monotonic() + 45, cache_file=cache)
            self.assertEqual(len(calls), 7)
            calls.clear()
            current[0] = 25
            second = opencode_usage.cached_history('/test/opencode', self.now, read('', 7), deadline=time.monotonic() + 45, cache_file=cache)
            self.assertEqual(calls, [7, 1])
            self.assertEqual(second[:-1], first[:-1])
            self.assertEqual(second[-1]['tokens'], first[-1]['tokens'] + 25)
            self.assertEqual(sum(day['tokens'] for day in second), 725)

    def test_history_rebuilds_when_completed_days_change(self):
        changed = [False]
        calls = []
        def read(binary, days=7, timeout=45):
            calls.append(days)
            return self.snapshot(days, input_tokens=days * 100 + (50 if changed[0] and days >= 3 else 0))
        with tempfile.TemporaryDirectory() as folder, patch.object(opencode_usage, 'read_stats', side_effect=read):
            cache = Path(folder) / 'history.json'
            opencode_usage.cached_history('/test/opencode', self.now, read('', 7), deadline=time.monotonic() + 45, cache_file=cache)
            calls.clear()
            changed[0] = True
            history = opencode_usage.cached_history('/test/opencode', self.now, read('', 7), deadline=time.monotonic() + 45, cache_file=cache)
            self.assertEqual(len(calls), 7)
            self.assertEqual(history[-3]['tokens'], 150)

    def test_corrupt_cache_and_new_day_are_rebuilt(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(opencode_usage, 'read_stats',
                side_effect=lambda binary, days, timeout: self.snapshot(days, days * 10)) as read:
            cache = Path(folder) / 'history.json'
            for content in ('{bad', '{}', '{"day":"yesterday","history":[]}'):
                cache.write_text(content)
                history = opencode_usage.cached_history('/test/opencode', self.now, self.snapshot(7, 70), deadline=time.monotonic() + 45, cache_file=cache)
                self.assertEqual(len(history), 7)
                self.assertEqual(read.call_count, 6)
                read.reset_mock()

    def test_stats_failure_does_not_hide_live_go_quota(self):
        with patch.object(opencode_usage, 'find_opencode', return_value='/test/opencode'), \
             patch.object(opencode_usage, 'read_stats', side_effect=opencode_usage.OpenCodeError('统计失败')), \
             patch.object(opencode_usage, 'usage_limits', return_value=({'go': {'rolling': {'percent': 25}}}, 'ok')):
            result = opencode_usage.query()
        self.assertEqual(result['go_meters'][0]['used'], 25)
        self.assertEqual(result['stats']['error'], '统计失败')

    def test_hidden_stats_skip_all_stats_subprocesses(self):
        with patch.object(opencode_usage, 'find_opencode', return_value='/test/opencode'), \
             patch.object(opencode_usage, 'read_stats') as read, \
             patch.object(opencode_usage, 'usage_limits', return_value=({}, 'ok')):
            result = opencode_usage.query(show_stats=False)
        read.assert_not_called()
        self.assertIsNone(result['stats'])

    def test_thirty_day_total_keeps_seven_day_trend_and_uses_three_warm_calls(self):
        calls = []
        def read(binary, days=7, timeout=45):
            calls.append(days)
            return self.snapshot(days, input_tokens=days * 100)
        with tempfile.TemporaryDirectory() as folder, \
             patch.object(opencode_usage, 'history_cache_path', return_value=Path(folder) / 'history.json'), \
             patch.object(opencode_usage, 'find_opencode', return_value='/test/opencode'), \
             patch.object(opencode_usage, 'read_stats', side_effect=read), \
             patch.object(opencode_usage.time, 'time', return_value=self.now), \
             patch.object(opencode_usage, 'usage_limits', return_value=({}, 'ok')):
            opencode_usage.query(days=30)
            calls.clear()
            result = opencode_usage.query(days=30)
            self.assertEqual(calls, [30, 7, 1])
            self.assertEqual(result['stats']['total'], 3000)
            self.assertEqual(sum(day['tokens'] for day in result['stats']['history']), 700)
            self.assertEqual(len(result['stats']['history']), 7)

    def test_midnight_invalidates_completed_day_cache(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(opencode_usage, 'read_stats',
                side_effect=lambda binary, days, timeout: self.snapshot(days, days * 10)) as read:
            cache = Path(folder) / 'history.json'
            opencode_usage.cached_history('/test/opencode', self.now, self.snapshot(7, 70), deadline=time.monotonic() + 45, cache_file=cache)
            self.now += 86400
            read.reset_mock()
            history = opencode_usage.cached_history('/test/opencode', self.now, self.snapshot(7, 70), deadline=time.monotonic() + 45, cache_file=cache)
            self.assertEqual(read.call_count, 6)
            self.assertEqual(history[-1]['date'], '01-04')


class LocalServiceStatsTests(unittest.TestCase):
    now = dt.datetime(2026, 1, 3, 12).timestamp()

    def snapshot(self, days):
        day = dt.datetime.fromtimestamp(self.now).date() - dt.timedelta(days=days - 1)
        return {'range': {'from': dt.datetime.combine(day, dt.time()).timestamp() * 1000},
                'tokens': {'input': days * 10, 'output': 0, 'reasoning': 0,
                           'cache': {'read': 0, 'write': 0}},
                'sessions': 2}

    def test_local_apis_use_the_service_directly_with_proxy_configured(self):
        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                self.server.paths.append(self.path.split('?')[0])
                self.send_response(200 if self.headers.get('Authorization') else 401)
                self.end_headers()
                self.wfile.write(b'{"data":{"tokens":{}}}')

            def log_message(self, *args):
                pass

        def start_server():
            server = HTTPServer(('127.0.0.1', 0), Handler)
            server.paths = []
            thread = Thread(target=server.serve_forever, kwargs={'poll_interval': 0.01})
            thread.start()
            self.addCleanup(server.server_close)
            self.addCleanup(thread.join)
            self.addCleanup(server.shutdown)
            return server

        local, proxy = start_server(), start_server()
        registration = {'url': f'http://127.0.0.1:{local.server_port}', 'password': 'fixture'}
        with patch.dict(os.environ, {'HTTP_PROXY': f'http://127.0.0.1:{proxy.server_port}',
                                     'NO_PROXY': ''}, clear=True), \
             patch.object(opencode_usage, 'service_registration', return_value=registration):
            self.assertEqual(opencode_usage.usage_limits()[1], 'ok')
            self.assertIsNotNone(opencode_usage.local_stats(self.now))
        self.assertEqual(local.paths, ['/api/experimental/usage/limits', '/api/experimental/session/stats'])
        self.assertEqual(proxy.paths, [])

    def test_install_state_with_and_without_statistics(self):
        for show_stats in (True, False):
            for installed in (True, False):
                with self.subTest(show_stats=show_stats, installed=installed), \
                     patch.object(opencode_usage, 'service_registration', return_value=None), \
                     patch.object(opencode_usage, 'console_credential', return_value=(None, 'signed_out')), \
                     patch.object(opencode_usage, 'read_stats', side_effect=opencode_usage.OpenCodeError('统计失败')), \
                     patch.object(opencode_usage, 'find_opencode', return_value='/test/opencode',
                                  side_effect=None if installed else opencode_usage.OpenCodeError('未找到 OpenCode CLI')):
                    result = opencode_usage.query(show_stats=show_stats)
                    self.assertEqual(result['available'], installed)
                    if installed:
                        self.assertEqual(result['limits_status'], 'signed_out')
                    else:
                        self.assertEqual(result['reason'], '未找到 OpenCode CLI')

    def test_remote_only_quota_stays_visible(self):
        with patch.object(opencode_usage, 'service_registration', return_value=None), \
             patch.object(opencode_usage, 'find_opencode', side_effect=opencode_usage.OpenCodeError('未找到 OpenCode CLI')), \
             patch.object(opencode_usage, 'console_limits', return_value=({'go': {'weekly': {'percent': 20}}}, 'ok')):
            for show_stats in (True, False):
                result = opencode_usage.query(show_stats=show_stats)
                self.assertTrue(result['available'])
                self.assertEqual(result['go_meters'][0]['remaining'], 80)

    def test_local_stats_requests_the_calendar_window(self):
        payload = {'data': {'range': {'from': 1, 'to': 2},
                            'tokens': {'input': 3, 'output': 0, 'reasoning': 0,
                                       'cache': {'read': 0, 'write': 0}},
                            'sessions': 2}}
        with patch.object(opencode_usage, 'service_registration',
                          return_value={'url': 'http://127.0.0.1:65535',
                                        'password': 'local-password'}), \
             patch.object(opencode_usage.LOCAL_OPENER, 'open') as urlopen:
            response = urlopen.return_value.__enter__.return_value
            response.read.return_value = json.dumps(payload).encode()
            stats = opencode_usage.local_stats(self.now)
        self.assertEqual(stats['tokens']['input'], 3)
        request = urlopen.call_args.args[0]
        start = dt.datetime.fromtimestamp(self.now).replace(hour=0, minute=0, second=0, microsecond=0)
        start -= dt.timedelta(days=6)
        self.assertIn('from=%d' % int(start.timestamp() * 1000), request.full_url)
        self.assertIn('tools=none', request.full_url)
        self.assertTrue(request.get_header('Authorization', '').startswith('Basic '))

    def test_local_stats_ignores_unusable_payloads(self):
        for payload in ({}, {'data': {}}, {'data': {'tokens': 'bad'}}, []):
            with self.subTest(payload=payload), \
                 patch.object(opencode_usage, 'service_registration',
                              return_value={'url': 'http://127.0.0.1:65535'}), \
                 patch.object(opencode_usage.LOCAL_OPENER, 'open') as urlopen:
                response = urlopen.return_value.__enter__.return_value
                response.read.return_value = json.dumps(payload).encode()
                self.assertIsNone(opencode_usage.local_stats(self.now))
        with patch.object(opencode_usage, 'service_registration', return_value=None):
            self.assertIsNone(opencode_usage.local_stats(self.now))

    def test_service_fallback_shares_the_deadline(self):
        for elapsed in (1.5, 2):
            clock = [100.0]

            def slow_service(*args, **kwargs):
                self.assertEqual(kwargs['timeout'], 2)
                clock[0] += elapsed
                return None

            with self.subTest(elapsed=elapsed), \
                 patch.object(opencode_usage.time, 'monotonic', side_effect=lambda: clock[0]), \
                 patch.object(opencode_usage, 'local_stats', side_effect=slow_service), \
                 patch.object(opencode_usage, 'read_stats', return_value=self.snapshot(7)) as read, \
                 patch.object(opencode_usage, 'cached_history', return_value=[]):
                _, _, error = opencode_usage.collect_stats('/test/opencode', self.now, 7, 2)
                if elapsed == 2:
                    read.assert_not_called()
                    self.assertIn('超时', error)
                else:
                    read.assert_called_once_with('/test/opencode', days=7, timeout=0.5)
                    self.assertIsNone(error)

    def test_query_uses_the_service_without_a_cli(self):
        with tempfile.TemporaryDirectory() as folder, \
             patch.object(opencode_usage, 'find_opencode') as find, \
             patch.object(opencode_usage, 'local_stats',
                          side_effect=lambda now, days=7, timeout=8: self.snapshot(days)), \
             patch.object(opencode_usage, 'history_cache_path',
                          return_value=Path(folder) / 'history.json'), \
             patch.object(opencode_usage.time, 'time', return_value=self.now), \
             patch.object(opencode_usage, 'usage_limits', return_value=({}, 'ok')):
            result = opencode_usage.query(days=7)
        find.assert_not_called()
        self.assertTrue(result['available'])
        self.assertEqual(result['stats']['sessions'], 2)
        self.assertEqual(result['stats']['total'], 70)
        self.assertEqual([day['tokens'] for day in result['stats']['history']], [10] * 7)

    def test_query_reports_a_missing_cli_when_the_service_is_absent(self):
        with patch.object(opencode_usage, 'local_stats', return_value=None), \
             patch.object(opencode_usage, 'find_opencode',
                          side_effect=opencode_usage.OpenCodeError('未找到 OpenCode CLI')), \
             patch.object(opencode_usage, 'usage_limits', return_value=({}, 'ok')):
            result = opencode_usage.query()
        self.assertEqual(result['stats']['error'], '未找到 OpenCode CLI')
        self.assertEqual(result['stats']['history'], [])


class OpenCodeModelUsageTests(unittest.TestCase):
    def test_models_are_sorted_shared_and_sanitized(self):
        stats = {
            'tokens': {'input': 100, 'output': 0, 'reasoning': 0, 'cache': {'read': 0, 'write': 0}},
            'models': [
                {'model': {'id': 'small', 'providerID': 'opencode-go'},
                 'tokens': {'input': 25}, 'cost': 0.1},
                {'model': {'id': 'big'}, 'tokens': {'input': 75}, 'cost': 0.2},
                {'model': {'id': ''}}, {'model': 'bad'}, 'bad',
            ],
        }
        models = opencode_usage.normalize(stats, None, 7, 'remaining', now=1)['stats']['models']
        self.assertEqual([entry['id'] for entry in models], ['big', 'small'])
        self.assertEqual([entry['share'] for entry in models], [75.0, 25.0])
        self.assertEqual(models[1]['provider'], 'opencode-go')
        self.assertEqual(models[1]['cost'], 0.1)

    def test_model_cost_follows_the_cost_setting(self):
        stats = {'tokens': {'input': 10},
                 'models': [{'model': {'id': 'm'}, 'tokens': {'input': 10}, 'cost': 1.5}]}
        model = opencode_usage.normalize(stats, None, 7, 'remaining', now=1, show_cost=False)
        self.assertIsNone(model['stats']['models'][0]['cost'])

    def test_missing_models_read_as_an_empty_list(self):
        model = opencode_usage.normalize({'tokens': {}}, None, 7, 'remaining', now=1)
        self.assertEqual(model['stats']['models'], [])

    def test_model_share_includes_reasoning_and_both_cache_counts(self):
        tokens = {'input': 10, 'output': 20, 'reasoning': 30,
                  'cache': {'read': 40, 'write': 50}}
        stats = {'tokens': tokens,
                 'models': [{'model': {'id': 'cached-model'}, 'tokens': tokens}]}
        model = opencode_usage.normalize(stats, None, 30, 'remaining', now=1)
        self.assertEqual(model['days'], 30)
        self.assertEqual(model['stats']['models'][0]['tokens'], 150)
        self.assertEqual(model['stats']['models'][0]['share'], 100)

    def test_invalid_model_tokens_are_omitted(self):
        invalid = [None, {}, {'tokens': {'input': -1}},
                   {'tokens': {'output': True}}, {'tokens': {'reasoning': float('nan')}},
                   {'tokens': {'cache': 'bad'}}]
        entries = [dict(item or {}, model={'id': 'invalid'}) for item in invalid]
        self.assertEqual(opencode_usage.model_usage(entries, 100), [])

    def test_zero_usage_has_zero_share(self):
        entries = [{'model': {'id': 'unused'}, 'tokens': {}}]
        self.assertEqual(opencode_usage.model_usage(entries, 0)[0]['share'], 0)
