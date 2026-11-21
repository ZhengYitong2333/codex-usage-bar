"""Read the official DeepSeek API balance, preserving amounts and currencies."""
import json
import re
import subprocess
import sys

import codex_routes

BALANCE_URL = 'https://api.deepseek.com/user/balance'
AMOUNTS = ('total_balance', 'topped_up_balance', 'granted_balance')


class BalanceError(Exception):
    pass


class ConnectionFailure(BalanceError):
    pass


def parse_balance(payload):
    if not isinstance(payload, dict) or type(payload.get('is_available')) is not bool:
        raise BalanceError('DeepSeek 余额数据格式异常')
    rows = payload.get('balance_infos')
    if not isinstance(rows, list):
        raise BalanceError('DeepSeek 余额数据格式异常')
    balances = []
    for row in rows:
        if not isinstance(row, dict) or row.get('currency') not in ('CNY', 'USD'):
            raise BalanceError('DeepSeek 余额币种异常')
        for field in AMOUNTS:
            value = row.get(field)
            if not isinstance(value, str) or not re.fullmatch(r'-?[0-9]+(?:\.[0-9]+)?', value):
                raise BalanceError('DeepSeek 余额金额格式异常')
        balances.append({key: row[key] for key in ('currency', *AMOUNTS)})
    return {'is_available': payload['is_available'], 'balance_infos': balances}


def query(key):
    if not key or not key.isascii() or any(not 33 <= ord(c) <= 126 for c in key):
        raise BalanceError('请输入有效的 DeepSeek API Key')

    def request(env):
        try:
            code, status, body = codex_routes.curl_get(BALANCE_URL, ['Authorization: Bearer ' + key], 8, env)
        except subprocess.TimeoutExpired:
            raise ConnectionFailure('DeepSeek 余额查询超时') from None
        except OSError:
            raise BalanceError('无法启动 DeepSeek 余额查询') from None
        if status in (b'401', b'403'):
            raise BalanceError('DeepSeek 拒绝访问，请检查 API Key')
        if status == b'429':
            raise BalanceError('DeepSeek 请求过于频繁，请稍后刷新')
        if code in codex_routes.CURL_CONNECTION_ERRORS:
            raise ConnectionFailure('无法连接 DeepSeek 余额接口')
        if code or status != b'200':
            raise BalanceError('DeepSeek 余额接口暂时不可用')
        try:
            return parse_balance(json.loads(body))
        except ValueError:
            raise BalanceError('无法解析 DeepSeek 余额响应') from None

    return codex_routes.routed_request(codex_routes.DEEPSEEK_ROUTE_FILE, request, ConnectionFailure)


if __name__ == '__main__':
    try:
        result = query(sys.stdin.read())
    except BalanceError as exc:
        result = {'error': str(exc)}
    print(json.dumps(result, ensure_ascii=False))
