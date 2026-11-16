"""Exercise room creation, migration and failed updates without real installers."""
import importlib.util
import json
import os
from pathlib import Path
import shlex
import tempfile
import unittest
from unittest.mock import patch
import sys

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('room_preparation', ROOT / 'scripts/prepare-room.py')
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class RuntimeBaselineTests(unittest.TestCase):
    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory(prefix='virtual-baseline-contract-')
        self.root = Path(self.scratch.name)
        self.assets = self.root / 'assets'
        self.runtime = self.assets / 'runtime'
        self.prefix = self.root / 'rooms/first/prefix'
        self.required = ['windows/system32/vcruntime140.dll',
                         'windows/Microsoft.NET/Framework/v4.0.30319/clr.dll']
        self.plan = dict(revision=1, windows_version='win10', native_dotnet48=True,
                         prerequisites=[], components=['vcrun2026', 'd3dcompiler_47'],
                         required_files=self.required)
        self.write(self.assets / 'support/runtime-baseline.json', json.dumps(self.plan))
        self.write(self.assets / 'engine-version', 'engine-one')
        self.installer = self.root / 'installer.py'
        self.write(self.installer, '''
import json, os, pathlib, sys
root = pathlib.Path(os.environ['WINMAC_ROOT'])
prefix = pathlib.Path(os.environ['WINEPREFIX'])
assets = pathlib.Path(os.environ['WINMAC_ASSETS_ROOT'])
virtual = prefix / '.virtual'
virtual.mkdir(parents=True, exist_ok=True)
plan = json.loads((assets / 'support/runtime-baseline.json').read_text())
action = sys.argv[1]
with (root / 'operations.jsonl').open('a') as log:
    log.write(json.dumps([action, str(prefix), sys.argv[2:]]) + '\\n')
if (root / 'fail').exists() and action == 'components':
    sys.exit(23)
if action == 'init':
    (prefix / 'drive_c/windows/system32').mkdir(parents=True, exist_ok=True)
    (virtual / 'system-version').write_text(sys.argv[2])
elif action == 'dotnet48':
    (virtual / 'dotnet').write_text('4.8')
    for name in plan['required_files']:
        target = prefix / 'drive_c' / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text('system runtime')
elif action == 'components':
    for name in plan['required_files']:
        if 'Microsoft.NET/' not in name:
            target = prefix / 'drive_c' / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text('component runtime')
    for component in sys.argv[2:]:
        target = virtual / 'components' / component
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(component)
    for folder in ('Program Files', 'Program Files (x86)'):
        for major in range(6, 11):
            for framework in ('Microsoft.NETCore.App', 'Microsoft.WindowsDesktop.App'):
                (prefix / 'drive_c' / folder / 'dotnet/shared' / framework / f'{major}.0.1').mkdir(parents=True, exist_ok=True)
    target = prefix / 'drive_c/Program Files (x86)/Microsoft/EdgeWebView/Application/1.0/msedgewebview2.exe'
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text('web runtime')
''')
        for name, action in [('init-prefix.sh', 'init'), ('setup-dotnet48.sh', 'dotnet48'),
                             ('setup-dependencies.sh', 'components')]:
            self.write(self.assets / 'scripts' / name,
                       '#!/bin/bash\nexec ' + shlex.quote(sys.executable) + ' ' +
                       shlex.quote(str(self.installer)) + ' ' + action + ' "$@"\n', executable=True)
        for name in ('prepare-room.py', 'install-dotnet-runtime.py', 'setup-webview2.sh'):
            self.write(self.assets / 'scripts' / name, name)
        self.write(self.assets / 'setup-graphics.sh', 'graphics policy')
        self.write(self.runtime / 'bin/virtual', '''#!/bin/sh
if [ "$1" = reg ] && [ "$2" = query ]; then
    [ -f "$WINEPREFIX/.virtual/dotnet" ] || exit 1
    printf 'Release REG_DWORD 0x81072\\nVersion REG_SZ 4.8.1\\n'
fi
exit 0
''', executable=True)
        self.write(self.runtime / 'bin/virtualserver', '#!/bin/sh\nexit 0\n', executable=True)
        self.env = patch.dict(os.environ, dict(WINMAC_ROOT=str(self.root), WINMAC_ASSETS_ROOT=str(self.assets),
                                              WINMAC_RUNTIME=str(self.runtime), WINEPREFIX=str(self.prefix),
                                              VIRTUAL_COMMON_GRAPHICS_BACKEND='dxvk'), clear=False)
        self.env.start()

    def tearDown(self):
        self.env.stop()
        self.scratch.cleanup()

    def write(self, path, text, executable=False):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        if executable:
            path.chmod(0o755)

    def prepare(self, prefix=None):
        if prefix is not None:
            os.environ['WINEPREFIX'] = str(prefix)
        preparation = module.Preparation()
        try:
            preparation.prepare()
        finally:
            for target in preparation.touched:
                preparation.stop_server(target)
            for stage in preparation.stages:
                if stage.exists():
                    import shutil
                    shutil.rmtree(stage)
        return preparation

    def operations(self):
        return [json.loads(line) for line in (self.root / 'operations.jsonl').read_text().splitlines()]

    def test_new_rooms_clone_one_complete_base_without_app_specific_installers(self):
        first = self.prepare()
        second_prefix = self.root / 'rooms/second/prefix'
        second = self.prepare(second_prefix)
        self.assertEqual(first.version, second.version)
        self.assertTrue(first.health(self.prefix))
        self.assertTrue(second.health(second_prefix))
        self.assertEqual([op[0] for op in self.operations()], ['init', 'dotnet48', 'components'])
        for prefix in (self.prefix, second_prefix):
            self.assertIn('dotnet40', (prefix / 'winetricks.log').read_text().splitlines(),
                          'Legacy recipes must recognize the verified native CLR 4 dependency')
        for component in self.plan['components']:
            self.assertEqual((self.prefix / '.virtual/components' / component).read_bytes(),
                             (second_prefix / '.virtual/components' / component).read_bytes())

    def test_existing_room_gets_common_profile_without_losing_apps_data_or_file_permissions(self):
        user_file = self.prefix / 'drive_c/Program Files/User App/keep.dat'
        self.write(user_file, 'personal application data')
        user_file.chmod(0o640)
        self.write(self.prefix / '.virtual/graphics-env.sh', 'old special room runtime')
        self.write(self.prefix / '.virtual/graphics-backend', 'dxmt')
        preparation = self.prepare()
        self.assertEqual(user_file.read_text(), 'personal application data')
        self.assertEqual(user_file.stat().st_mode & 0o777, 0o640)
        self.assertFalse((self.prefix / '.virtual/graphics-env.sh').exists())
        self.assertEqual((self.prefix / '.virtual/system-version').read_text(), 'win10')
        self.assertTrue(preparation.health(self.prefix))
        self.assertEqual((self.prefix / '.virtual').stat().st_mode & 0o777, 0o700)

    def test_engine_update_migrates_every_existing_room_and_preserves_each_room_data(self):
        self.prepare()
        second = self.root / 'rooms/second/prefix'
        self.prepare(second)
        self.write(self.prefix / 'drive_c/one.txt', 'first room')
        self.write(second / 'drive_c/two.txt', 'second room')
        old = (self.prefix / '.virtual/runtime-baseline').read_text()
        self.write(self.assets / 'engine-version', 'engine-two')
        first = self.prepare(self.prefix)
        last = self.prepare(second)
        self.assertNotEqual(old, first.version)
        self.assertEqual((self.prefix / '.virtual/runtime-baseline').read_text(),
                         (second / '.virtual/runtime-baseline').read_text())
        self.assertEqual((self.prefix / 'drive_c/one.txt').read_text(), 'first room')
        self.assertEqual((second / 'drive_c/two.txt').read_text(), 'second room')
        self.assertTrue(last.health(second))

    def test_complete_room_refreshes_after_engine_update_without_running_installers(self):
        self.prepare()
        before = self.operations()
        self.write(self.assets / 'engine-version', 'updated-engine')
        self.prepare()
        self.assertEqual([op[0] for op in self.operations()[len(before):]], ['init'])
        self.assertEqual(len(list((self.root / '.virtual/system-bases').glob('*/ready'))), 1)

    def test_failed_refresh_keeps_old_marker_and_can_be_retried(self):
        self.prepare()
        marker = self.prefix / '.virtual/runtime-baseline'
        old = marker.read_text()
        self.write(self.assets / 'engine-version', 'updated-engine')
        init = self.assets / 'scripts/init-prefix.sh'
        original = init.read_text()
        self.write(init, '#!/bin/sh\nexit 23\n', executable=True)
        with self.assertRaisesRegex(RuntimeError, 'status 23'):
            self.prepare()
        self.assertEqual(marker.read_text(), old)
        self.write(init, original, executable=True)
        retry = self.prepare()
        self.assertEqual(marker.read_text(), retry.version)
        self.assertNotEqual(marker.read_text(), old)
        self.assertEqual([op[0] for op in self.operations()], ['init', 'dotnet48', 'components', 'init'])

    def test_failed_common_base_cannot_create_a_partially_supported_room(self):
        self.write(self.root / 'fail', 'installer failure')
        with self.assertRaisesRegex(RuntimeError, 'status 23'):
            self.prepare()
        self.assertFalse(self.prefix.exists())
        self.assertFalse(any((self.root / '.virtual/system-bases').glob('*/ready')))

    def test_unchanged_room_does_not_reinstall_the_baseline(self):
        self.prepare()
        before = self.operations()
        self.prepare()
        self.assertEqual(before, self.operations())

    def test_missing_runtime_is_repaired_even_with_an_old_ready_marker(self):
        self.prepare()
        (self.prefix / 'drive_c' / self.required[0]).unlink()
        repaired = self.prepare()
        self.assertTrue(repaired.health(self.prefix))


if __name__ == '__main__':
    unittest.main()
