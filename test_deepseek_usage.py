import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import codex_routes
import deepseek_usage as ds


def row(currency='CNY', total='0.00'):
    return dict(currency=currency, total_balance=total, topped_up_balance=total, granted_balance='0.00')


class DeepSeekTests(unittest.TestCase):
    def test_balance_preserves_precision_currency_and_zero(self):
        payload = dict(is_available=False, balance_infos=[row(), row('USD', '0.00001')])
        self.assertEqual(ds.parse_balance(payload), payload)
        self.assertEqual(ds.parse_balance(dict(is_available=False, balance_infos=[]))['balance_infos'], [])

    def test_malformed_response_is_an_error(self):
        for payload in ({}, dict(is_available=1, balance_infos=[]),
                        dict(is_available=True, balance_infos=[row(total='NaN')]),
                        dict(is_available=True, balance_infos=[{'currency': 'CNY'}])):
            with self.subTest(payload=payload), self.assertRaises(ds.BalanceError):
                ds.parse_balance(payload)

    def test_missing_or_invalid_key_does_not_connect(self):
        with patch.object(codex_routes, 'curl_get') as get:
            for key in ('', 'two\nheaders'):
                with self.assertRaises(ds.BalanceError):
                    ds.query(key)
            get.assert_not_called()

    def test_proxy_fallback_and_auth_rejection(self):
        balance = dict(is_available=True, balance_infos=[row('CNY', '110.00')])
        ok = subprocess.CompletedProcess([], 0, json.dumps(balance).encode() + b'\n200')
        auth = subprocess.CompletedProcess([], 0, b'private response\n401')
        with tempfile.TemporaryDirectory() as tmp, \
             patch.object(codex_routes, 'DEEPSEEK_ROUTE_FILE', Path(tmp) / 'deepseek'), \
             patch.object(codex_routes, 'proxy_settings', return_value=('http://localhost:8080', '')), \
             patch.object(codex_routes.subprocess, 'run', side_effect=[
                 subprocess.CompletedProcess([], 28, b'\n000'), ok, auth]) as run:
            self.assertEqual(ds.query('fixture-key'), balance)
            with self.assertRaisesRegex(ds.BalanceError, 'API Key') as error:
                ds.query('fixture-key')
            self.assertNotIn('private response', str(error.exception))
            self.assertEqual(run.call_count, 3)
            for call, proxy in zip(run.call_args_list, [None, 'http://localhost:8080', 'http://localhost:8080']):
                command = call.args[0]
                self.assertIn('https://api.deepseek.com/user/balance', command)
                self.assertNotIn('--location', command)
                self.assertNotIn('fixture-key', ' '.join(command))
                self.assertEqual(call.kwargs['input'], b'Authorization: Bearer fixture-key\n')
                self.assertEqual(call.kwargs['env'].get('HTTPS_PROXY'), proxy)
