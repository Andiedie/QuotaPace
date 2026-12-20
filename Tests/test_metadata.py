"""Exercise the metadata helper without using real accounts, keys or a gateway."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'Resources'))
import owner


class MetadataTest(unittest.TestCase):
    def test_desktop_install_without_cli_link(self):
        with tempfile.TemporaryDirectory() as home, patch.object(Path, 'home', return_value=Path(home)), \
                patch.dict(os.environ, {'XDG_CONFIG_HOME': home}), \
                patch.object(owner.shutil, 'which', return_value=None), \
                patch.object(subprocess, 'check_output', return_value='[]') as cli:
            folder = Path(home) / 'magpie'
            folder.mkdir()
            (folder / 'providers.json').write_text('{"providers": []}')
            self.assertEqual(owner.snapshot(['claude']), {'claude': {}})
            self.assertEqual(cli.call_args.args[0][0], '/Applications/magpie.app/Contents/MacOS/magpie')

    def test_summary_uses_only_synthetic_accounts(self):
        account = 'test@example.org'
        providers = [{'id': 'claude', 'accountWindowCaps': {account: {'7 days': 80}}}]
        logins = [{'agent': 'claude', 'user': account, 'hidden': True,
                   'auth': {'claudeAiOauth': {'rateLimitTier': 'default_claude_max_20x', 'other': 'omit-me'}}}]
        accounts = [{'agent': 'claude', 'user': account.upper(), 'on': True}]
        with tempfile.TemporaryDirectory() as config, patch.dict(os.environ, {'XDG_CONFIG_HOME': config}):
            folder = Path(config) / 'magpie'
            folder.mkdir()
            (folder / 'providers.json').write_text(json.dumps({'providers': providers}))
            (folder / 'logins.json').write_text(json.dumps(logins))
            with patch.object(owner.shutil, 'which', return_value='fixture-cli'), \
                    patch.object(subprocess, 'check_output', return_value=json.dumps(accounts)) as cli:
                result = owner.snapshot(['claude'])
                self.assertEqual(cli.call_args.args[0], ['fixture-cli', 'accounts', '--json'])
        self.assertEqual(result, {'claude': {owner.account_key('claude', account): {
            'enabled': False, 'windows': {'7 days': 80}, 'rate_limit_tier': 'default_claude_max_20x'}}})
        self.assertNotIn(account, json.dumps(result))
        self.assertNotIn('omit-me', json.dumps(result))


    def test_remark_alias_is_kept_without_identity_or_control_text(self):
        account = 'test@example.org'
        providers = [{'id': 'claude', 'accountWindowCaps': {account: {'7 days': 80}}}]
        accounts = [{'agent': 'claude', 'user': account, 'on': True, 'alias': '  Aster   Team\n'}]
        with tempfile.TemporaryDirectory() as config, patch.dict(os.environ, {'XDG_CONFIG_HOME': config}):
            folder = Path(config) / 'magpie'
            folder.mkdir()
            (folder / 'providers.json').write_text(json.dumps({'providers': providers}))
            with patch.object(owner.shutil, 'which', return_value='fixture-cli'), \
                    patch.object(subprocess, 'check_output', return_value=json.dumps(accounts)):
                result = owner.snapshot(['claude'])
        self.assertEqual(result, {'claude': {owner.account_key('claude', account): {
            'enabled': True, 'windows': {'7 days': 80}, 'remark': 'Aster Team'}}})
        self.assertNotIn(account, json.dumps(result))

    def test_remark_falls_back_to_providers_account_names(self):
        account = 'test@example.org'
        providers = [{'id': 'claude', 'accountNames': {account: 'Aster'}}]
        accounts = [{'agent': 'claude', 'user': account, 'on': True}]
        with tempfile.TemporaryDirectory() as config, patch.dict(os.environ, {'XDG_CONFIG_HOME': config}):
            folder = Path(config) / 'magpie'
            folder.mkdir()
            (folder / 'providers.json').write_text(json.dumps({'providers': providers}))
            with patch.object(owner.shutil, 'which', return_value='fixture-cli'), \
                    patch.object(subprocess, 'check_output', return_value=json.dumps(accounts)):
                result = owner.snapshot(['claude'])
        self.assertEqual(result['claude'][owner.account_key('claude', account)]['remark'], 'Aster')


if __name__ == '__main__':
    unittest.main()