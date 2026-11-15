#!/usr/bin/env python3
"""Test actual Mac-window restoration in a newly created disposable Wine prefix.

Example: python3 scripts/test-desktop-lifecycle.py --wine-bin /path/to/wine-build/bin
Compiles tiny test-only programs. Does not open or modify existing user rooms.
"""
import argparse
import json
import os
from pathlib import Path
import queue
import shutil
import subprocess
import tempfile
import threading
import time
import uuid

ROOT = Path(__file__).resolve().parent.parent


def visibility(observer, pid):
    return json.loads(subprocess.check_output([str(observer), str(pid)], text=True, timeout=5))


def test_processes(probe, launcher):
    # A WoW64 host may be started by wineserver rather than by the initial
    # launcher. Match only this invocation's unique test executable name.
    pids = {launcher}
    processes = subprocess.check_output(['ps', '-axo', 'pid=,args='], text=True, timeout=5)
    for line in processes.splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) == 2 and probe.name in parts[1] and '--child' not in parts[1]:
            pids.add(int(parts[0]))
    return pids


def run_case(wine, env, probe, observer, mode, log):
    lines, phases, failures = [], [], []
    events = queue.Queue()
    process = subprocess.Popen([str(wine), str(probe), mode], env=env, stdout=subprocess.PIPE,
                               stderr=subprocess.STDOUT, text=True, bufsize=1)

    def read_output():
        for line in process.stdout:
            events.put(line)
        events.put(None)

    reader = threading.Thread(target=read_output, daemon=True)
    reader.start()
    baseline = None
    native_pid = process.pid
    label = log.stem
    deadline = time.monotonic() + 45
    try:
        while time.monotonic() < deadline:
            try:
                line = events.get(timeout=max(0.01, deadline - time.monotonic()))
            except queue.Empty as error:
                raise TimeoutError(f'{mode}: probe did not finish') from error
            if line is None:
                break
            lines.append(line)
            if not line.startswith('PHASE '):
                continue
            phase = line.strip().split()[1]
            phases.append(phase)
            sample_until = time.monotonic() + 0.8
            while True:
                native = visibility(observer, native_pid)
                if phase == 'initial' and not native['onscreen']:
                    for pid in test_processes(probe, process.pid):
                        candidate = visibility(observer, pid)
                        if candidate['onscreen']:
                            native = candidate
                            break
                count = native['onscreen']
                if phase == 'initial':
                    good = count > 0
                    if good:
                        baseline = count
                        native_pid = native['pid']
                elif phase == 'temporary':
                    good = count == 0
                else:
                    good = baseline is not None and count == baseline
                if good or time.monotonic() >= sample_until:
                    break
                time.sleep(0.04)
            evidence = f'{label}/{phase}: native={native}, expected baseline={baseline}'
            lines.append(evidence + '\n')
            print(('PASS ' if good else 'FAIL ') + evidence, flush=True)
            if not good:
                failures.append(evidence)
        status = process.wait(timeout=max(0.01, deadline - time.monotonic()))
        if status or phases != ['initial', 'temporary', 'restored']:
            failures.append(f'{label}: exit={status}, phases={phases}')
    finally:
        if process.poll() is None:
            process.terminate()
            process.wait(timeout=5)
        reader.join(timeout=2)
        log.write_text(''.join(lines))
    return failures


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--wine-bin', type=Path, required=True)
    parser.add_argument('--bits', nargs='+', type=int, choices=[32, 64], default=[64])
    parser.add_argument('--modes', nargs='+', choices=['auto', 'abrupt', 'explicit'],
                        default=['auto', 'abrupt', 'explicit'])
    parser.add_argument('--keep', action='store_true', help='Keep disposable prefix and logs')
    args = parser.parse_args()
    wine_bin = args.wine_bin.expanduser().resolve()
    for name in ('wine', 'wineserver'):
        if not (wine_bin / name).is_file():
            parser.error(f'{wine_bin / name} missing')
    work = Path(tempfile.mkdtemp(prefix='virtual-desktop-lifecycle-'))
    env = dict(os.environ, WINEPREFIX=str(work / 'prefix'), WINEARCH='win64', WINEDEBUG='-all',
               WINEDLLOVERRIDES='mscoree,mshtml=d;winedbg.exe=d', CX_REPORT_REAL_USERNAME='1',
               WINEMSYNC='0', MVK_CONFIG_LOG_LEVEL='1')
    env.pop('VIRTUAL_KIOSK_OVERLAY', None)
    print(f'Disposable test artifacts: {work}', flush=True)
    stopped = False
    passed = False
    try:
        observer = work / 'mac-desktop-windows'
        subprocess.run(['clang', '-fobjc-arc', '-Wall', '-Wextra', '-Werror',
                        str(ROOT / 'winrt/tests/mac_desktop_windows.m'), '-o', str(observer),
                        '-framework', 'Foundation', '-framework', 'CoreGraphics'], check=True)
        with (work / 'init.log').open('w') as log:
            subprocess.run([str(wine_bin / 'wine'), 'wineboot', '-u'], env=env, stdout=log,
                           stderr=subprocess.STDOUT, timeout=60, check=True)
        failures = []
        for bits in args.bits:
            probe = work / f'desktop-lifecycle-{bits}-{uuid.uuid4().hex[:8]}.exe'
            compiler = 'i686-w64-mingw32-gcc' if bits == 32 else 'x86_64-w64-mingw32-gcc'
            subprocess.run([compiler, '-Wall', '-Wextra', '-Werror',
                            str(ROOT / 'winrt/tests/desktop_lifecycle.c'), '-o', str(probe),
                            '-luser32', '-lgdi32'], check=True)
            for mode in args.modes:
                failures.extend(run_case(wine_bin / 'wine', env, probe, observer, mode,
                                         work / f'{bits}-{mode}.log'))
        if failures:
            raise RuntimeError('\n'.join(failures))
        print(f'DESKTOP_LIFECYCLE: {len(args.bits) * len(args.modes)} cases passed', flush=True)
        passed = True
    finally:
        # Never stop another server: every invocation uses the prefix allocated above.
        subprocess.run([str(wine_bin / 'wineserver'), '-k'], env=env, timeout=15, check=False)
        result = subprocess.run([str(wine_bin / 'wineserver'), '-w'], env=env, timeout=15, check=False)
        stopped = result.returncode == 0
        if stopped and passed and not args.keep:
            shutil.rmtree(work)
        else:
            print(f'Test artifacts retained: {work}', flush=True)
        if not stopped:
            raise RuntimeError('Test server shutdown could not be confirmed')


if __name__ == '__main__':
    main()
