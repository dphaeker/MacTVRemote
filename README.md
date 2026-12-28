# MacTVRemote

A Mac app that controls an Apple TV and a PS5 on your network.

- **Apple TV:** directions, select, back, home, Control Center, playback, volume,
  sleep and wake, opening apps, typing into text fields, and what's playing.
- **PS5:** moving through menus with every DualSense button except the sticks,
  home, wake, and rest mode. It doesn't show the PS5's picture.

The buttons sit where they do on a Siri Remote and a DualSense. Click and hold one
to hold it on the device. The arrow keys, Return, Esc,
Space and H also work. When a text field is open on the TV, just type.

## Build

You need macOS 14 or later and Xcode or its command line tools
(`xcode-select --install`).

```
scripts/build_app.sh
open build/MacTVRemote.app
```

The first build downloads a private copy of Python, which goes inside the app.
When macOS asks, allow MacTVRemote to find devices on your local network.

## Pair

**Apple TV:** select it, click Pair, and enter the code on the TV. A second,
optional code turns on now-playing details. If no code appears on the TV, click
Try Another Way, which asks for it over AirPlay instead. If that doesn't work
either, check these on the Apple TV:

- Settings > AirPlay and Apple Home: Allow Access is Anyone on the Same Network,
  and Require Password is off.
- Settings > General > Restrictions: AirPlay Settings and Remote App Pairing are
  allowed.

**PS5:**

1. On the PS5, turn on Settings > System > Remote Play > Enable Remote Play.
2. To wake it from the Mac, open Settings > System > Power Saving > Features
   Available in Rest Mode, then turn on Stay Connected to the Internet and
   Enable Turning On PS5 from Network.
3. Select it in the app and click Pair. The first time, you sign in on Sony's
   website and paste back the address of the page you land on. The PS5 needs
   your account ID, and this is how the app gets it.
4. Enter the code from Settings > System > Remote Play > Link Device.

The PS5 allows one Remote Play connection at a time, so close other Remote Play
apps. The app lets go of the PS5 after five minutes without a button press.

If a device doesn't appear, use Add by Address with its IP address.

## How it works

The window is SwiftUI (`app/`). It starts a small Python process (`helper/`) and
exchanges one JSON message per line with it. The helper uses
[pyatv](https://github.com/postlund/pyatv) for the Apple TV and
[playdirector](https://github.com/JackJPowell/playdirector) for the PS5. Neither
Apple nor Sony documents these protocols, so a system update can break them;
updating those two libraries is usually the fix.

Pairings are saved in `~/Library/Application Support/MacTVRemote/devices.json`,
which only your user account can read. They let anyone who has them control your
devices, so don't share that file.

## Test

```
cd helper
python3 -m venv .venv && source .venv/bin/activate
pip install -c constraints.txt -r requirements.txt && pip install -r requirements-dev.txt
pip install --no-deps -r requirements-nodeps.txt
git clone --depth 1 --branch v0.18.0 https://github.com/postlund/pyatv /tmp/pyatv
PYATV_SOURCE=/tmp/pyatv python -m pytest

cd ../app && swift test
```

The Apple TV tests pair with and control pyatv's simulated Apple TV. The PS5
tests use a stand-in console, so they don't exercise the Remote Play protocol.

## Licenses

pyatv is MIT. playdirector is GPL-3.0-only and is bundled when you build the app,
so anyone you give the built app to must get it under GPL-3.0 terms.
