"""Exercise candidate installation and the packaged Mac driver's import gate."""
from pathlib import Path
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


@unittest.skipUnless(shutil.which('make') and shutil.which('rsync'), 'make and rsync required')
class CandidateInstallationTests(unittest.TestCase):
    def test_complete_build_replaces_old_artifacts_and_preserves_additional_libraries(self):
        with tempfile.TemporaryDirectory(prefix='virtual-candidate-') as temporary:
            root = Path(temporary)
            build = root / 'build with spaces'
            candidate = root / 'candidate runtime'
            staged = build / 'artifacts/wine-build'
            existing = candidate / 'wine-build'
            for base in (staged, existing):
                (base / 'bin').mkdir(parents=True)
                (base / 'lib/wine/x86_64-unix').mkdir(parents=True)
                (base / 'share/wine').mkdir(parents=True)
                (base / 'bin/wine').write_text('#!/bin/sh\nexit 0\n')
                (base / 'bin/wine').chmod(0o755)
                (base / 'share/wine/wine.inf').write_text('unchanged wine.inf')
            old = existing / 'lib/wine/x86_64-unix/winemac.so'
            fresh = staged / 'lib/wine/x86_64-unix/winemac.so'
            old.write_bytes(b'old driver with an already-supported minimum OS')
            fresh.write_bytes(b'rebuilt driver with the same supported minimum OS')
            extra = existing / 'lib/wine/x86_64-unix/winemetal.so'
            extra.write_bytes(b'additional graphics bridge')
            inf = existing / 'share/wine/wine.inf'
            os.utime(inf, (1600000000, 1600000000))
            before_mtime = inf.stat().st_mtime_ns
            (build / 'Makefile').write_text(
                'install:\n\tmkdir -p "$(DESTDIR)/configured prefix"\n'
                '\tcp -R artifacts/wine-build "$(DESTDIR)/configured prefix/"\n')
            subprocess.run(['bash', str(ROOT / 'scripts/install-candidate-wine.sh'),
                            str(build), str(candidate)], check=True, capture_output=True)
            self.assertEqual(old.read_bytes(), fresh.read_bytes())
            self.assertEqual(extra.read_bytes(), b'additional graphics bridge')
            self.assertEqual(inf.stat().st_mtime_ns, before_mtime)

    def test_incomplete_staged_install_preserves_candidate(self):
        with tempfile.TemporaryDirectory(prefix='virtual-candidate-incomplete-') as temporary:
            root = Path(temporary)
            build = root / 'build'
            existing = root / 'candidate/wine-build'
            build.mkdir()
            existing.mkdir(parents=True)
            sentinel = existing / 'driver'
            sentinel.write_bytes(b'previous working runtime')
            (build / 'Makefile').write_text('install:\n\tmkdir -p "$(DESTDIR)/configured/wine-build"\n')
            result = subprocess.run(['bash', str(ROOT / 'scripts/install-candidate-wine.sh'),
                                     str(build), str(existing.parent)], capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('missing bin/wine', result.stderr)
            self.assertEqual(sentinel.read_bytes(), b'previous working runtime')

    def test_failed_install_preserves_candidate(self):
        with tempfile.TemporaryDirectory(prefix='virtual-candidate-failed-') as temporary:
            root = Path(temporary)
            build = root / 'build'
            existing = root / 'candidate/wine-build'
            build.mkdir()
            existing.mkdir(parents=True)
            sentinel = existing / 'driver'
            sentinel.write_bytes(b'previous working runtime')
            (build / 'Makefile').write_text('install:\n\texit 23\n')
            result = subprocess.run(['bash', str(ROOT / 'scripts/install-candidate-wine.sh'),
                                     str(build), str(existing.parent)], capture_output=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(sentinel.read_bytes(), b'previous working runtime')


@unittest.skipUnless(sys.platform == 'darwin' and shutil.which('clang'), 'Mach-O compiler required')
class DriverPackagingTests(unittest.TestCase):
    def check_driver(self, symbol):
        with tempfile.TemporaryDirectory(prefix='virtual-driver-gate-') as temporary:
            root = Path(temporary)
            runtime = root / 'runtime'
            driver = runtime / 'wine-build/lib/wine/x86_64-unix/winemac.so'
            driver.parent.mkdir(parents=True)
            wine = runtime / 'wine-build/bin/wine'
            wine.parent.mkdir(parents=True)
            wine.write_text('#!/bin/sh\nexit 0\n')
            wine.chmod(0o755)
            source = root / 'driver.c'
            source.write_text(f'extern void {symbol}(void);\nvoid deactivate(void) {{ {symbol}(); }}\n')
            subprocess.run(['clang', '-dynamiclib', '-Wl,-undefined,dynamic_lookup',
                            str(source), '-o', str(driver)], check=True, capture_output=True)
            return subprocess.run(['bash', str(ROOT / 'scripts/package-engine.sh'), str(root / 'Engine')],
                                  env=dict(os.environ, WINMAC_RUNTIME=str(runtime)),
                                  capture_output=True, text=True)

    def test_old_foreground_driver_is_rejected_before_packaging(self):
        result = self.check_driver('NtUserCallHwnd')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('lacks the foreground-clearing API', result.stderr)

    def test_correct_import_passes_driver_gate_and_reaches_dependency_checks(self):
        result = self.check_driver('NtUserSetForegroundWindow')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Wine Mono is missing', result.stderr)
        self.assertNotIn('lacks the foreground-clearing API', result.stderr)


if __name__ == '__main__':
    unittest.main()
