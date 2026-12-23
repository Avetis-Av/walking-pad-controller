# <img src="icon.png" width="48" alt=""> Walking Pad

A free, simple remote for Bluetooth walking pads and treadmills. Start, stop and change speed from your phone. No account, no ads, no subscription.

On iPhone, your speed shows in the Dynamic Island and on the Lock Screen while the belt is moving. Tap it to open the app.

Made for a no-name auction treadmill that came without its remote.

## Use it

### Any phone or laptop, nothing to install

Open **https://avetis-av.github.io/walking-pad-controller/** and press Connect.

- **Android, Mac, Windows:** use Chrome or Edge.
- **iPhone:** use [Bluefy](https://apps.apple.com/app/bluefy-web-ble-browser/id1492822055), because Safari can't use Bluetooth.

The iPhone app needs iOS 16.2 or later.

### iPhone app, without Xcode

1. Download `WalkingPad.ipa` from [Releases](https://github.com/Avetis-Av/walking-pad-controller/releases/latest).
2. Install it with a sideloading tool such as [AltStore](https://altstore.io) or [Sideloadly](https://sideloadly.io), using your own Apple ID.

The file is unsigned, so it can't be installed by opening it on the phone.

### iPhone app, with Xcode on a Mac

1. Download this repo and open `WalkingPad.xcodeproj`.
2. Under Signing & Capabilities, choose your team for both targets and change the bundle identifiers to something of your own, such as `com.yourname.walkingpad` and `com.yourname.walkingpad.widget`.
3. Plug in the iPhone, choose it at the top of the window and press Run.

With a free Apple ID, an installed app stops opening after 7 days. Install it again to renew it.

## Will it work with my treadmill?

It should if the treadmill supports the standard Bluetooth Fitness Machine Service (FTMS, service `1826`). Many walking pads do.

| Treadmill | iPhone app | Web version |
| --- | --- | --- |
| Unbranded 2-in-1, shows up as "Treadmill Linker" | Works | Not tested yet |

Older KingSmith WalkingPads use their own protocol (`FE00`) and aren't supported.

If yours doesn't work, open an issue with the text from **Details** in the app, or **Connection log** in the web version.

## Safety

- Stand off the belt the first time, and check that Stop works before you step on.
- Bluetooth can drop while the belt is moving. Keep the power switch or plug within reach. The Stop button is not an emergency stop.
- The app never asks for more than 4 mph. The web version has a cap you can set, up to 3.5 mph.
- Don't use it to get around a safety key.

This is an independent project, not made or approved by any treadmill maker. Use it at your own risk.

## License

[MIT](LICENSE)
