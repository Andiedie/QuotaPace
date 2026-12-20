"""Read the owner's cap settings. Also runs via `ssh HOST python3 -` (stdlib only)."""
import hashlib
import json
import os
import shutil
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path


def account_key(provider, user):
    return hashlib.sha256((provider + '\0' + user.strip().lower()).encode()).hexdigest()


def clean_remark(value):
    if not isinstance(value, str):
        return None
    printable = ''.join(ch if ch.isprintable() else ' ' for ch in value[:4096])
    text = ' '.join(printable.split())
    return text[:120].rstrip() or None


def snapshot(providers):
    root = Path(os.environ.get('XDG_CONFIG_HOME') or Path.home() / '.config') / 'magpie'
    records = json.loads((root / 'providers.json').read_text())['providers']
    result = {provider: {} for provider in providers}
    for record in records:
        provider = record.get('id')
        if provider not in result:
            continue
        for key, field in [('accountCaps', 'all'), ('accountWindowCaps', 'windows'),
                           ('accountWindowAmounts', 'amounts')]:
            for user, value in (record.get(key) or {}).items():
                entry = result[provider].setdefault(account_key(provider, user), {})
                entry[field] = value
        for user, value in (record.get('accountNames') or {}).items():
            remark = clean_remark(value)
            if remark:
                entry = result[provider].setdefault(account_key(provider, user), {})
                entry['remark'] = remark
    # Magpie resolves native active accounts and expired timed stops for this list.
    executable = shutil.which('magpie')
    if not executable:
        local = Path.home() / '.local/bin/magpie'
        executable = str(local) if os.access(local, os.X_OK) else '/Applications/magpie.app/Contents/MacOS/magpie'
    accounts = json.loads(subprocess.check_output([executable, 'accounts', '--json'],
                          stderr=subprocess.DEVNULL, timeout=12))
    for account in accounts:
        provider, user = account['agent'], account.get('user')
        if provider in result and user:
            entry = result[provider].setdefault(account_key(provider, user), {})
            if isinstance(account.get('on'), bool):
                entry['enabled'] = account['on']
            if 'alias' in account:
                entry['remark'] = clean_remark(account.get('alias'))
    logins = root / 'logins.json'
    if logins.exists():
        data = json.loads(logins.read_text())
        for record in data if isinstance(data, list) else data['logins']:
            provider = record.get('agent', '').removeprefix('plugin:')
            if provider not in result or not record.get('user'):
                continue
            entry = result[provider].setdefault(account_key(provider, record['user']), {})
            if record.get('paused') or record.get('hidden'):
                until = record.get('offUntil')
                try:
                    paused = not until or datetime.fromisoformat(until.replace('Z', '+00:00')) > datetime.now(timezone.utc)
                except (ValueError, TypeError):
                    paused = False
                if paused or record.get('hidden'):
                    entry['enabled'] = False
            if provider != 'claude':
                continue
            # Only the tier enum is needed to distinguish the short Max labels.
            auth = record.get('auth') or {}
            if isinstance(auth, str):
                try:
                    auth = json.loads(auth)
                except ValueError:
                    continue
            tier = (auth.get('claudeAiOauth') or {}).get('rateLimitTier') if isinstance(auth, dict) else None
            if tier in ('default_claude_max_5x', 'default_claude_max_20x', 'default_claude_ai'):
                entry['rate_limit_tier'] = tier
    return result


if __name__ == '__main__':
    print(json.dumps(snapshot(sys.argv[1:]), allow_nan=False))
