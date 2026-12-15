"""Usage & Limits (#1243): JSON-RPC `model.options` with `{profile?, explicit_only?, refresh?, session_id?}`.

Invented data only: one signed-in provider with a session and a weekly allowance, one with a day allowance, and one
pay-as-you-go login with nothing to report. The chat's own provider is the first.
"""

import time
from datetime import datetime, timedelta, timezone

# POST /__fixture/limits {"profile": "realistic"}: one Claude plan with four allowances of the kinds a real one reports
# (session, weekly, a per-model weekly one nearly spent, monthly credits), for looking at the Favorites Limits tile at each
# size. "default" is the small set above (what the UI tests use).
MODE = {'profile': 'default'}

NEW = True
RPC_METHODS = {'model.options'}
REST_PREFIXES = ()


def ahead(hours):
    """An ISO time `hours` from now, so the allowances always have a reset still to come."""
    return (datetime.now(timezone.utc) + timedelta(hours=hours)).strftime('%Y-%m-%dT%H:%M:%S+00:00')


def next_friday(hour=17):
    """Hours until the coming Friday at `hour`:00 UTC (a week on when it is Friday past that hour)."""
    now = datetime.now(timezone.utc)
    target = (now + timedelta(days=(4 - now.weekday()) % 7)).replace(hour=hour, minute=0, second=0, microsecond=0)
    if target <= now: target += timedelta(days=7)
    return (target - now).total_seconds() / 3600


def next_month():
    now = datetime.now(timezone.utc)
    first = datetime(now.year + (now.month == 12), now.month % 12 + 1, 1, tzinfo=timezone.utc)
    return (first - now).total_seconds() / 3600


def anthropic_usage():
    if MODE['profile'] != 'realistic':
        return {'windows': [{'label': 'Session', 'used_percent': 40, 'resets_at': ahead(3)},
                            {'label': 'Weekly', 'used_percent': 10, 'resets_at': ahead(100)}]}
    return {'windows': [{'label': 'Session', 'used_percent': 38, 'resets_at': ahead(2 + 10 / 60)},
                        {'label': 'Weekly', 'used_percent': 62, 'resets_at': ahead(next_friday())},
                        {'label': 'Opus weekly', 'used_percent': 94, 'resets_at': ahead(next_friday())},
                        {'label': 'Credits', 'used_percent': 19, 'resets_at': ahead(next_month())}]}


def control(path, body):
    if path != '/__fixture/limits': return None
    MODE.update({k: v for k, v in (body or {}).items() if k == 'profile'})
    return {'ok': True, **MODE}


def state(): return dict(MODE)


def rpc(method, params):
    if method != 'model.options': return None
    ctx.keys(params, {'profile', 'explicit_only', 'refresh', 'session_id'})
    return {
        'model': 'claude-sonnet-5-5', 'provider': 'anthropic',
        'providers': [
            {'slug': 'anthropic', 'name': 'Anthropic', 'authenticated': True, 'models': ['claude-sonnet-5-5'],
             'usage': anthropic_usage()},
            {'slug': 'nous', 'name': 'Nous Portal', 'authenticated': True, 'models': ['hermes-5'],
             'plan_usage': {'kind': 'window', 'plan': 'Plus',
                            'gauges': [{'label': 'day', 'left_fraction': 0.56, 'style': 'bar', 'resets_at_ms': int((time.time() + 7 * 3600) * 1000)}]}},
            {'slug': 'deepseek', 'name': 'DeepSeek', 'authenticated': True, 'models': ['deepseek-v4']},
        ],
    }
