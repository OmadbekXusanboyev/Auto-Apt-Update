#!/usr/bin/env python3
"""Exercise offline, reconnection and notification scheduling with stub tools."""
from pathlib import Path
import os
import subprocess
import tempfile
import unittest

SOURCE = (Path(__file__).resolve().parents[1] / 'main.sh').read_text()
INNER = SOURCE.split("sudo tee \"$SCRIPT_PATH\" > /dev/null <<'EOF'\n", 1)[1].split('\nEOF\n', 1)[0]

class ScheduleTests(unittest.TestCase):
    def test_networkmanager_states(self):
        function = INNER.split('network_available() {', 1)[1].split('\n}\n', 1)[0]
        with tempfile.TemporaryDirectory() as temp:
            p = Path(temp)
            nmcli = p/'nmcli'
            nmcli.write_text('#!/bin/sh\ncase "$*" in *general*) echo "$NM_STATE";; *) echo "$NM_CONNECTIVITY";; esac\n')
            nmcli.chmod(0o755)
            def check(state, connectivity):
                env = dict(os.environ, PATH=f'{p}:/usr/bin:/bin', NM_STATE=state, NM_CONNECTIVITY=connectivity)
                return subprocess.run(['bash', '-c', 'network_available() {' + function + '\n}\nnetwork_available'], env=env).returncode
            self.assertNotEqual(check('disconnected', 'none'), 0)
            self.assertNotEqual(check('connected', 'limited'), 0)
            self.assertEqual(check('connected', 'full'), 0)
            self.assertEqual(check('connected', 'unknown'), 0)

    def test_offline_reconnection_and_duplicate_warnings(self):
        with tempfile.TemporaryDirectory() as temp:
            p = Path(temp)
            script = INNER.replace('STATE_DIR="/var/lib/apt-update-notify"', f'STATE_DIR="{p}/state"')
            script = script.replace('exec 8>/run/lock/apt-update-notify.lock', f'exec 8>{p}/lock')
            script = script.replace('[ "$(id -u)" -ne 0 ]', '[ 0 -ne 0 ]')
            stubs = '''
network_available() { [ -f "$TEST_ROOT/online" ]; }
log() { :; }
log_cleanup() { :; }
check_disk() { :; }
run_apt() { echo attempt >> "$TEST_ROOT/attempts"; APT_STATE=warning; APT_UPGRADED=0; APT_PENDING=29; APT_DETAIL="29 held"; }
run_flatpak() { :; }
run_snap() { :; }
update_locate_db() { :; }
disk_report() { :; }
notify() { echo notification >> "$TEST_ROOT/notifications"; }
'''
            script = script.replace('# [SEC-12] Skript faqat root sifatida ishlashi kerak', stubs + '\n# [SEC-12] Skript faqat root sifatida ishlashi kerak')
            file = p/'updater.sh'; file.write_text(script)
            env = dict(os.environ, TEST_ROOT=str(p))
            def run(): subprocess.run(['bash', str(file)], env=env, check=True, capture_output=True)
            run()
            self.assertFalse((p/'attempts').exists())
            self.assertFalse((p/'notifications').exists())
            (p/'online').touch(); run()
            self.assertEqual(len((p/'attempts').read_text().splitlines()), 1)
            self.assertEqual(len((p/'notifications').read_text().splitlines()), 1)
            run()
            self.assertEqual(len((p/'attempts').read_text().splitlines()), 1)
            (p/'online').unlink(); run()
            (p/'online').touch(); run()
            self.assertEqual(len((p/'attempts').read_text().splitlines()), 2)
            self.assertEqual(len((p/'notifications').read_text().splitlines()), 1)

if __name__ == '__main__': unittest.main()
