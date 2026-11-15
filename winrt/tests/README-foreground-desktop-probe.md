# Foreground and input-desktop probe

`foreground_desktop_probe.c` is a standalone Win32 probe. It creates only a
visible probe window, an intentionally hidden sentinel, and (for the custom
case) a desktop named `VirtualFocusProbe`. It does not change SEB or another
application's focus policy.

## Build

With Zig installed, build the PE executable without a Wine build tree:

```sh
TEST_DIR=/path/to/Virtual/winrt/tests
ZIG_LOCAL_CACHE_DIR=/tmp/foreground-desktop-probe-zig-cache \
  zig cc -target x86_64-windows-gnu -Wall -Wextra -Werror \
  "$TEST_DIR/foreground_desktop_probe.c" \
  -o /tmp/foreground_desktop_probe.exe -Wl,/subsystem:console
```

## Isolated process-exit cases

Use the `wine` and `wineboot` belonging to the engine under evaluation. Create
a new disposable prefix for each case; never point these commands at a user
room. Initialize each prefix with its engine's `wineboot -u`, then run:

```sh
WINEPREFIX=/tmp/foreground-probe-graceful WINEARCH=win64 VIRTUAL_STAY_ACTIVE=0 \
  /path/to/engine/bin/wine /tmp/foreground_desktop_probe.exe --lifecycle graceful
WINEPREFIX=/tmp/foreground-probe-abrupt WINEARCH=win64 VIRTUAL_STAY_ACTIVE=0 \
  /path/to/engine/bin/wine /tmp/foreground_desktop_probe.exe --lifecycle abrupt
```

The parent must report `custom_seen=1`, `default_restored=1`, the expected child
exit code (`0` graceful, `23` abrupt), and `hidden_visible=0`. The graceful
child destroys its visible window then exits without switching desktops back;
the abrupt child is terminated while its custom desktop is still active. Both
exercise automatic input-desktop restoration. After each run, stop and wait on
only that disposable prefix's wineserver before removing the prefix.
These Win32 assertions do not establish native Mac window visibility. Also
verify that the default desktop's visible window reappears on macOS and that
the intentionally hidden window remains absent.

## macOS app deactivation observation

Run one focus case at a time from its own disposable prefix:

```sh
WINEPREFIX=/tmp/foreground-probe-default WINEARCH=win64 VIRTUAL_STAY_ACTIVE=0 \
  /path/to/engine/bin/wine /tmp/foreground_desktop_probe.exe --focus default 90
WINEPREFIX=/tmp/foreground-probe-custom WINEARCH=win64 VIRTUAL_STAY_ACTIVE=0 \
  /path/to/engine/bin/wine /tmp/foreground_desktop_probe.exe --focus custom 90
```

While each visible window is active, switch normally to another macOS app once,
wait briefly, then return to the probe. The log records `WM_ACTIVATEAPP`,
`WM_ACTIVATE`, `WM_KILLFOCUS`, the input desktop name, `GetForegroundWindow()`,
and its classification (`zero`, `desktop`, `probe-window`, or
`other-window`). On macOS app deactivation the foreground must become `zero`,
never `desktop`; on return the probe window must be foreground again.
The focus run does not periodically force
foreground after startup, so the user's ordinary deactivation remains real.

For custom mode, `VirtualFocusProbe` must remain the input desktop through the
macOS app switch and return; this distinguishes app deactivation from a Windows
desktop switch. These are manual UI acceptance cases; merely building or
starting the probe does not establish them.
