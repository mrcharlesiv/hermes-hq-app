"""Usage & Limits (#1243): JSON-RPC `model.options` with `{profile?, explicit_only?, refresh?, session_id?}`.

Invented data only: one signed-in provider with a session and a weekly allowance, one with a day allowance, and one
pay-as-you-go login with nothing to report. The chat's own provider is the first.
"""

import time
from datetime import datetime, timedelta, timezone

NEW = True
RPC_METHODS = {'model.options'}
REST_PREFIXES = ()


def ahead(hours):
    """An ISO time `hours` from now, so the allowances always have a reset still to come."""
    return (datetime.now(timezone.utc) + timedelta(hours=hours)).strftime('%Y-%m-%dT%H:%M:%S+00:00')


def rpc(method, params):
    if method != 'model.options': return None
    ctx.keys(params, {'profile', 'explicit_only', 'refresh', 'session_id'})
    return {
        'model': 'claude-sonnet-5-5', 'provider': 'anthropic',
        'providers': [
            {'slug': 'anthropic', 'name': 'Anthropic', 'authenticated': True, 'models': ['claude-sonnet-5-5'],
             'usage': {'windows': [{'label': 'Session', 'used_percent': 40, 'resets_at': ahead(3)},
                                   {'label': 'Weekly', 'used_percent': 10, 'resets_at': ahead(100)}]}},
            {'slug': 'nous', 'name': 'Nous Portal', 'authenticated': True, 'models': ['hermes-5'],
             'plan_usage': {'kind': 'window', 'plan': 'Plus',
                            'gauges': [{'label': 'day', 'left_fraction': 0.56, 'style': 'bar', 'resets_at_ms': int((time.time() + 7 * 3600) * 1000)}]}},
            {'slug': 'deepseek', 'name': 'DeepSeek', 'authenticated': True, 'models': ['deepseek-v4']},
        ],
    }
