#!/usr/bin/env python3
"""Give every room the same code-defined Windows support, preserving user apps.

A clean, local base is built once per engine/configuration and copied for new
rooms. Existing rooms receive the identical component set and managed settings.
Only the local base has a global lock; room serialization belongs to PrefixSetup.
"""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile


def digest_file(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').digest()


def atomic_text(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    handle, name = tempfile.mkstemp(prefix=path.name + '.', dir=path.parent)
    try:
        with os.fdopen(handle, 'w') as stream:
            stream.write(text)
        Path(name).replace(path)
    finally:
        Path(name).unlink(missing_ok=True)


class Preparation:
    def __init__(self):
        self.root = Path(os.environ['WINMAC_ROOT']).expanduser().resolve()
        self.assets = Path(os.environ.get('WINMAC_ASSETS_ROOT', str(self.root))).resolve()
        self.runtime = Path(os.environ.get('WINMAC_RUNTIME', str(self.assets / 'runtime'))).resolve()
        self.prefix = Path(os.environ['WINEPREFIX']).expanduser().resolve()
        self.plan_path = self.assets / 'support/runtime-baseline.json'
        self.plan = json.loads(self.plan_path.read_text())
        self.components = self.plan.get('prerequisites', []) + self.plan['components']
        self.backend = os.environ.get('VIRTUAL_COMMON_GRAPHICS_BACKEND', 'dxvk')
        if self.backend not in ('dxvk', 'dxmt', 'd3dmetal'):
            raise RuntimeError('Unknown common graphics backend')
        fingerprint = hashlib.sha256(self.plan_path.read_bytes())
        for relative in ('scripts/prepare-room.py', 'scripts/init-prefix.sh', 'scripts/setup-dotnet48.sh', 'scripts/setup-webview2.sh',
                         'scripts/setup-dependencies.sh', 'scripts/install-dotnet-runtime.py', 'setup-graphics.sh'):
            fingerprint.update(digest_file(self.assets / relative))
        engine_id = self.assets / 'engine-version'
        fingerprint.update(engine_id.read_bytes() if engine_id.exists() else
                           digest_file(self.runtime / 'wine-build/lib/wine/x86_64-unix/ntdll.so'))
        fingerprint.update(str(self.runtime).encode())
        fingerprint.update(self.backend.encode())
        fingerprint.update(os.environ.get('VIRTUAL_D3DMETAL_VERSION', '').encode())
        self.version = fingerprint.hexdigest()
        self.bases = self.root / '.virtual/system-bases'
        self.base = self.bases / self.version
        self.child = None
        self.touched = set()
        self.stages = set()

    def environment(self, prefix, metadata):
        return dict(os.environ, WINEPREFIX=str(prefix), WINMAC_ROOT=str(self.root),
                    WINMAC_ASSETS_ROOT=str(self.assets), WINMAC_RUNTIME=str(self.runtime),
                    VIRTUAL_BASE_INTERNAL='1', VIRTUAL_BASELINE_METADATA=str(metadata),
                    VIRTUAL_COMMON_GRAPHICS_BACKEND=self.backend)

    def run(self, script, prefix, metadata, *arguments):
        self.touched.add(prefix)
        self.child = subprocess.Popen(['/bin/bash', str(self.assets / script), *arguments],
                                      env=self.environment(prefix, metadata), start_new_session=True)
        try:
            status = self.child.wait()
            if status:
                raise RuntimeError(f'{script} failed with status {status}; room preparation is incomplete')
        finally:
            self.child = None

    def stop_server(self, prefix):
        env = dict(os.environ, WINEPREFIX=str(prefix))
        server = str(self.runtime / 'bin/virtualserver')
        subprocess.run([server, '-k'], env=env, timeout=30, check=False)
        subprocess.run([server, '-w'], env=env, timeout=30, check=True)

    def health(self, prefix):
        virtual = prefix / '.virtual'
        if not (virtual / 'dotnet').is_file():
            return False
        if any(not (prefix / 'drive_c' / path).is_file() for path in self.plan['required_files']):
            return False
        if any(not (virtual / 'components' / component).is_file() for component in self.components):
            return False
        webview = [prefix / 'drive_c' / folder / 'Microsoft/EdgeWebView/Application'
                   for folder in ('Program Files', 'Program Files (x86)')]
        if not any(any(root.glob('*/msedgewebview2.exe')) for root in webview):
            return False
        for major in (6, 7, 8, 9, 10):
            for folder in ('Program Files', 'Program Files (x86)'):
                shared = prefix / 'drive_c' / folder / 'dotnet/shared'
                for framework in ('Microsoft.NETCore.App', 'Microsoft.WindowsDesktop.App'):
                    root = shared / framework
                    if not root.is_dir() or not any(p.is_dir() and p.name.startswith(f'{major}.0.')
                                                    for p in root.iterdir()):
                        return False
        return True

    def native_dotnet_ready(self, prefix, metadata):
        native_files = [p for p in self.plan['required_files'] if 'Microsoft.NET/' in p or 'WinMetadata/' in p]
        if not (prefix / '.virtual/dotnet').is_file() or any(not (prefix / 'drive_c' / p).is_file() for p in native_files):
            return False
        result = subprocess.run([str(self.runtime / 'bin/virtual'), 'reg', 'query',
                                 'HKLM\\Software\\Microsoft\\NET Framework Setup\\NDP\\v4\\Full'],
                                env=self.environment(prefix, metadata), capture_output=True, text=True, timeout=60)
        release = re.search(r'Release\s+REG_DWORD\s+(0x[0-9a-fA-F]+|\d+)', result.stdout)
        version = re.search(r'Version\s+REG_SZ\s+4\.8[.\s]', result.stdout)
        return result.returncode == 0 and release is not None and int(release[1], 0) >= 528040 and version is not None

    def install(self, prefix, metadata, force=False):
        version = self.plan['windows_version']
        # Remove only generated, Virtual-managed room profiles. User files and
        # Windows ACLs are not a capability selector and are not wiped.
        for name in ('graphics-env.sh', 'graphics-backend'):
            (prefix / '.virtual' / name).unlink(missing_ok=True)
        self.run('scripts/init-prefix.sh', prefix, metadata, version)
        virtual = prefix / '.virtual'
        virtual.mkdir(mode=0o700, parents=True, exist_ok=True)
        virtual.chmod(0o700)
        identity = virtual / 'local-identity.json'
        if identity.is_file():
            identity.chmod(0o600)
        prerequisites = self.plan.get('prerequisites', [])
        legacy_needed = force or any(not (virtual / 'components' / c).is_file() for c in prerequisites)
        if legacy_needed and prerequisites:
            self.run('scripts/setup-dependencies.sh', prefix, metadata, *prerequisites)
        if force or not self.native_dotnet_ready(prefix, metadata):
            self.run('scripts/setup-dotnet48.sh', prefix, metadata, version)
        # A verified CLR 4.8 satisfies CLR 4.0 dependencies as well. This also
        # covers existing rooms whose .NET was installed outside Winetricks.
        log = prefix / 'winetricks.log'
        installed = log.read_text().splitlines() if log.exists() else []
        for name in ('dotnet40', 'dotnet48'):
            if name not in installed:
                installed.append(name)
        atomic_text(log, '\n'.join(installed) + '\n')
        # A migration or repair does not inherit old "installed" assertions from
        # a room with a different profile. Install the entire common recipe set.
        for component in self.plan['components']:
            (virtual / 'components' / component).unlink(missing_ok=True)
        self.run('scripts/setup-dependencies.sh', prefix, metadata, *self.plan['components'])
        # Never allow a legacy recipe to leave a downgraded CLR/WinRT profile.
        if not self.native_dotnet_ready(prefix, metadata):
            self.run('scripts/setup-dotnet48.sh', prefix, metadata, version)
        if not self.native_dotnet_ready(prefix, metadata):
            raise RuntimeError('The native .NET 4.8/WinRT profile was not preserved')
        # Clear old room-specific disabled-runtime values even if its files
        # were already present before this update.
        for module, mode in (('mscoree', 'native'), ('mshtml', 'builtin')):
            subprocess.run([str(self.runtime / 'bin/virtual'), 'reg', 'add',
                            'HKCU\\Software\\Wine\\DllOverrides', '/v', module, '/d', mode, '/f'],
                           env=self.environment(prefix, metadata), check=True)
        for key in ('HKLM\\Software\\Microsoft\\.NETFramework',
                    'HKLM\\Software\\Wow6432Node\\Microsoft\\.NETFramework'):
            subprocess.run([str(self.runtime / 'bin/virtual'), 'reg', 'add', key,
                            '/v', 'OnlyUseLatestCLR', '/t', 'REG_DWORD', '/d', '0', '/f'],
                           env=self.environment(prefix, metadata), check=True)
        if not self.health(prefix):
            raise RuntimeError('The common Windows support is incomplete; no ready marker was written')
        self.stop_server(prefix)
        self.touched.discard(prefix)
        atomic_text(virtual / 'runtime-baseline', self.version)

    def ensure_base(self):
        self.bases.mkdir(parents=True, exist_ok=True)
        with (self.bases / 'preparation.lock').open('a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            if (self.base / 'ready').is_file() and self.health(self.base / 'prefix'):
                return
            print('==> Bereite die gemeinsame Windows-Unterstützung für alle Räume vor…', flush=True)
            stage = Path(tempfile.mkdtemp(prefix='.building-', dir=self.bases))
            self.stages.add(stage)
            try:
                metadata = stage / 'metadata'
                metadata.mkdir()
                # Reuse only a previous clean system base, never a user's room.
                # Component recipes and wineboot still apply the new engine's
                # complete profile and metadata is resolved afresh for this version.
                previous = sorted((p for p in self.bases.iterdir()
                                   if p != self.base and not p.is_symlink() and (p / 'ready').is_file()
                                   and (p / 'prefix/.virtual/runtime-baseline').is_file()),
                                  key=lambda p: (p / 'ready').stat().st_mtime, reverse=True)
                if previous:
                    print('==> Übernehme die bisherige saubere Systembasis für das Update…', flush=True)
                    self.clone(previous[0] / 'prefix', stage / 'prefix')
                self.install(stage / 'prefix', metadata)
                # No app, password, room-specific identity or background runner
                # belongs to a reusable system base.
                (stage / 'prefix/.virtual/local-identity.json').unlink(missing_ok=True)
                atomic_text(stage / 'ready', self.version)
                if self.base.exists():
                    shutil.rmtree(self.base)
                stage.rename(self.base)
                self.stages.discard(stage)
            finally:
                if stage.exists() and not any(p == stage or stage in p.parents for p in self.touched):
                    shutil.rmtree(stage)
                    self.stages.discard(stage)

    @staticmethod
    def clone(source, destination):
        result = subprocess.run(['/bin/cp', '-cR', str(source), str(destination)],
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if result.returncode:
            if destination.exists():
                shutil.rmtree(destination)
            shutil.copytree(source, destination, symlinks=True)

    def copy_base(self):
        self.prefix.parent.mkdir(parents=True, exist_ok=True)
        stage = Path(tempfile.mkdtemp(prefix='.virtual-room-', dir=self.prefix.parent))
        stage.rmdir()
        try:
            self.clone(self.base / 'prefix', stage)
            if self.prefix.exists():
                self.prefix.rmdir()  # only an empty, unused room can be replaced
            stage.rename(self.prefix)
        finally:
            if stage.exists():
                shutil.rmtree(stage)

    def refresh(self, prefix):
        """A complete room only takes over what a new engine changes (wineboot,
        registry, graphics); installers whose files are all present are not re-run."""
        version = self.plan['windows_version']
        metadata = Path(tempfile.mkdtemp(prefix='virtual-metadata-'))
        try:
            for name in ('graphics-env.sh', 'graphics-backend'):
                (prefix / '.virtual' / name).unlink(missing_ok=True)
            self.run('scripts/init-prefix.sh', prefix, metadata, version)
            if not self.native_dotnet_ready(prefix, metadata):
                return False
            for module, mode in (('mscoree', 'native'), ('mshtml', 'builtin')):
                subprocess.run([str(self.runtime / 'bin/virtual'), 'reg', 'add',
                                'HKCU\\Software\\Wine\\DllOverrides', '/v', module, '/d', mode, '/f'],
                               env=self.environment(prefix, metadata), check=True)
            if not self.health(prefix):
                return False
            self.stop_server(prefix)
            self.touched.discard(prefix)
            atomic_text(prefix / '.virtual/runtime-baseline', self.version)
            return True
        finally:
            shutil.rmtree(metadata, ignore_errors=True)

    def prepare(self):
        marker = self.prefix / '.virtual/runtime-baseline'
        force = os.environ.get('VIRTUAL_REPAIR_BASELINE') == '1'
        if not force and marker.is_file() and marker.read_text() == self.version and self.health(self.prefix):
            return
        # Engine or setup scripts changed, but the room already has every component:
        # check the files instead of reinstalling everything, and build the shared
        # base only when a new, empty room actually needs it.
        if not force and marker.is_file() and self.health(self.prefix):
            print('==> Alle Windows-Komponenten sind schon da – übernehme nur die Engine-Anpassungen…', flush=True)
            if self.refresh(self.prefix):
                print('==> Gemeinsame Windows-Unterstützung ist vollständig eingerichtet.', flush=True)
                return
            print('==> Schnellabgleich reicht nicht – richte die fehlenden Teile ein…', flush=True)
        self.ensure_base()
        if not self.prefix.exists() or not any(self.prefix.iterdir()):
            print('==> Übernehme die vollständige gemeinsame Basis in den neuen Raum…', flush=True)
            self.copy_base()
        else:
            print('==> Aktualisiere den bestehenden Raum auf die gemeinsame Windows-Basis…', flush=True)
            self.install(self.prefix, self.base / 'metadata', force=force)
        print('==> Gemeinsame Windows-Unterstützung ist vollständig eingerichtet.', flush=True)

    def cancel(self, signum, frame):
        if self.child is not None:
            try:
                os.killpg(self.child.pid, signal.SIGTERM)
                self.child.wait(timeout=5)
            except subprocess.TimeoutExpired:
                os.killpg(self.child.pid, signal.SIGKILL)
                self.child.wait(timeout=5)
        raise InterruptedError('Windows preparation cancelled')


def main():
    preparation = Preparation()
    signal.signal(signal.SIGTERM, preparation.cancel)
    signal.signal(signal.SIGINT, preparation.cancel)
    try:
        preparation.prepare()
    finally:
        for prefix in list(preparation.touched):
            preparation.stop_server(prefix)
        for stage in preparation.stages:
            if stage.exists():
                shutil.rmtree(stage)


if __name__ == '__main__':
    try:
        main()
    except Exception as error:
        print(f'Windows-Unterstützung konnte nicht vollständig vorbereitet werden: {error}', file=sys.stderr)
        sys.exit(1)
