"""Run the APK root query in local filesystems. No handset or ADB access."""
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

import pq

ROOT = Path(__file__).resolve().parents[2]

class AppRemoval(unittest.TestCase):
    def test_controller_removal_message_matches_java_contract(self):
        # covers: install.removal-app-status/E1
        java=(ROOT/'android/app/src/com/rungic/plasma/RemovalState.java').read_text()
        literal=re.search(r'INCOMPLETE_MESSAGE = "(.*?)";',java).group(1)
        import json
        expected=json.loads('"'+literal+'"')
        for name in ('system/rungic-plasma','system/rungic-runtime','tools/ci/rungic-firstboot.sh'):
            with self.subTest(script=name):
                messages=[]
                for line in (ROOT/name).read_text().splitlines():
                    if 'rungic-uninstalling' not in line:continue
                    messages.extend(match.group(2) for match in re.finditer(r"echo\s+(['\"])(.*?)\1",line))
                self.assertTrue(messages,'The removal guard no longer emits a checked message')
                for message in messages:self.assertEqual(message,expected,name)

    def test_marker_query_without_controller_and_unknown_root_access(self):
        # covers: install.removal-app-status/E1 install.removal-app-status/E2
        source = (ROOT / 'android/app/src/com/rungic/plasma/RemovalState.java').read_text()
        literal = re.search(r'ROOT_COMMAND = "(.*?)";', source).group(1)
        import json
        command = json.loads('"' + literal + '"')
        for shell in (['bash'], ['/usr/bin/busybox', 'ash']):
            with tempfile.TemporaryDirectory() as directory:
                adb = Path(directory) / 'adb'
                adb.mkdir()
                marker = adb / 'rungic-uninstalling'
                script = command.replace('/data/adb', str(adb))
                def run(prelude='id() { echo 0; }\n'):
                    return subprocess.run([*shell, '-c', prelude + script], capture_output=True, text=True, timeout=5)
                for content in ('', 'operation:0:-\n'):
                    marker.write_text(content)
                    result = run()
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(result.stdout.strip(), 'RUNGIC_REMOVAL_PENDING')
                    self.assertFalse((adb / 'rungic-plasma').exists())
                marker.unlink()
                result = run()
                self.assertEqual(result.stdout.strip(), 'RUNGIC_REMOVAL_ABSENT')
                marker.symlink_to(adb / 'missing')
                self.assertEqual(run().stdout.strip(), 'RUNGIC_REMOVAL_PENDING')
                marker.unlink()
                for prelude in ('id() { echo 2000; }\n', 'id() { return 1; }\n', 'id() { echo 0; }\nls() { return 1; }\n', 'id() { echo 0; }\ngrep() { return 2; }\n'):
                    result = run(prelude)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertNotIn('RUNGIC_REMOVAL_ABSENT', result.stdout)
                self.assertEqual(list(adb.iterdir()), [])

    def test_activity_routes_marker_query_independently_of_removed_controller(self):
        # covers: install.removal-app-status/E1 install.removal-app-status/E2
        # Compile and execute the actual Activity control methods. Only the su
        # executable is replaced; its argv is observed, never run on a phone.
        import json
        source_dir = ROOT / 'android/app/src/com/rungic/plasma'
        source = (source_dir / 'MainActivity.java').read_text()
        methods = source[source.index('    static String control(String action)'):source.index('    @Override public void onBackPressed()')]
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            su = path / 'su'
            su.write_text('#!/bin/sh\n/usr/bin/printf "%s" "$3"\n')
            su.chmod(0o755)
            # The root provider's su (RootShell.su(), formerly a fixed /product/bin/su) is the stand-in.
            methods = methods.replace('RootShell.su()', json.dumps(str(su))).replace('"/product/bin/su"', json.dumps(str(su)))
            harness = path / 'MainActivity.java'
            harness.write_text('package com.rungic.plasma; import java.io.*; import java.util.concurrent.*;\n'
                'public class MainActivity { static String controlTimeout="timeout";\n' + methods + '''
                public static void main(String[] args) throws Exception {
                    String removal=control("removal-status");
                    if(!removal.equals(RemovalState.ROOT_COMMAND) || removal.contains("/data/adb/rungic-plasma/"))throw new AssertionError("marker read depends on removed controller: "+removal);
                    if(!control("start").equals("/data/adb/rungic-plasma/rungic-plasma start"))throw new AssertionError("normal controller route changed");
                    if(!control("account-status").equals("/data/adb/rungic-plasma/rungic-plasma account-status"))throw new AssertionError("account controller route changed");
                }}''')
            subprocess.run(['javac', '-encoding', 'UTF-8', '-d', directory, str(harness),
                str(source_dir / 'RemovalState.java'), str(source_dir / 'ControlException.java'), 
                str(pq.pinned('rungic-link') / 'services/src/com/rungic/plasma/RootShell.java')],
                check=True, capture_output=True, text=True)
            subprocess.run(['java', '-cp', directory, 'com.rungic.plasma.MainActivity'], check=True, capture_output=True, text=True, timeout=10)
