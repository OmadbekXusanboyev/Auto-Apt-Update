#!/usr/bin/env python3
"""APT result handling without changing packages or requiring root."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = (ROOT / 'main.sh').read_text()
FUNCTIONS = SCRIPT.split('APT_STATE=ok', 1)[1].split('\nrun_flatpak()', 1)[0]

class UpdaterTests(unittest.TestCase):
    def run_case(self, update_output='', update_rc=0, upgrade_output='', upgrade_rc=0, pending=0):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            bin_dir = root / 'bin'
            bin_dir.mkdir()
            apt_get = bin_dir / 'apt-get'
            apt_get.write_text('''#!/bin/bash
if [[ " $* " == *" update "* ]]; then
    printf '%s\\n' "$UPDATE_OUTPUT"; exit "$UPDATE_RC"
fi
touch "$CALL_MARKER"
printf '%s\\n' "$UPGRADE_OUTPUT"
exit "$UPGRADE_RC"
''')
            (bin_dir / 'apt').write_text('#!/bin/bash\necho Listing...\nfor ((i=0;i<PENDING;i++)); do echo pkg$i/stable; done\n')
            (bin_dir / 'apt-mark').write_text('#!/bin/bash\necho nvidia-driver\n')
            for file in bin_dir.iterdir():
                file.chmod(0o755)
            env = dict(os.environ, PATH=f'{bin_dir}:/usr/bin:/bin', LOG_FILE=str(root/'log'),
                       CALL_MARKER=str(root/'called'), UPDATE_OUTPUT=update_output,
                       UPDATE_RC=str(update_rc), UPGRADE_OUTPUT=upgrade_output,
                       UPGRADE_RC=str(upgrade_rc), PENDING=str(pending))
            code = 'log() { :; }\nAPT_STATE=ok\n' + FUNCTIONS + '''
run_apt
printf '%s|%s|%s|%s' "$APT_STATE" "$APT_UPGRADED" "$APT_PENDING" "$APT_DETAIL"
'''
            proc = subprocess.run(['bash', '-c', code], env=env, capture_output=True, text=True, check=True)
            return proc.stdout, (root/'called').exists()

    def test_held_packages_are_not_reported_as_upgraded(self):
        result, called = self.run_case(upgrade_output='0 upgraded, 0 newly installed, 0 to remove and 29 not upgraded.', pending=29)
        self.assertTrue(called)
        self.assertTrue(result.startswith('warning|0|29|'), result)

    def test_dns_failure_stops_upgrade(self):
        result, called = self.run_case(update_output='E: Temporary failure resolving host', update_rc=100)
        self.assertFalse(called)
        self.assertTrue(result.startswith('error|unknown|unknown|'), result)

    def test_partial_update_warning_stops_upgrade_even_on_success_exit(self):
        result, called = self.run_case(update_output='W: Failed to fetch repository')
        self.assertFalse(called)
        self.assertTrue(result.startswith('error|unknown|unknown|'), result)

    def test_upgrade_error_does_not_report_success(self):
        result, called = self.run_case(upgrade_output='E: package removal required', upgrade_rc=100)
        self.assertTrue(called)
        self.assertTrue(result.startswith('error|unknown|unknown|'), result)

    def test_success_and_unknown_summary(self):
        result, _ = self.run_case(upgrade_output='3 upgraded, 0 newly installed, 0 to remove and 0 not upgraded.')
        self.assertTrue(result.startswith('ok|3|0|'), result)
        result, _ = self.run_case(upgrade_output='unrecognized output')
        self.assertTrue(result.startswith('warning|unknown|0|'), result)

if __name__ == '__main__':
    unittest.main()
