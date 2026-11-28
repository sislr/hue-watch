# Hue Lights for Garmin

A Connect IQ widget that allows you to control your Hue lights with your watch. It talks to the Hue cloud (Remote API, CLIP v2) over HTTPS.

On the watch:

- **Lights**: one switch per room and zone, plus "All lights". Press to toggle.
- **Dim & scenes**: pick a room, then a brightness step (100/75/50/25/10 %) or one of its scenes.

## How it works

The watch has no network of its own. Every request goes over Bluetooth to Garmin Connect on the phone, which sends it to `api.meethue.com`, which forwards it to your bridge.

The Hue login happens once on your machine (`setup/hue_setup.py`). The script writes the tokens and the bridge app key into `source/Secrets.mc`, which is compiled into the app and never committed.
After that, the watch refreshes the access token by itself and keeps the newest tokens in its own storage.

## Setup

1. **Tools.** Run `mise install` for Python 3.11.2 (pinned in `mise.toml`).
2. **Connect IQ SDK.** Install the [SDK Manager](https://developer.garmin.com/connect-iq/sdk/), sign in, download SDK 9.3.0 and select it as the current SDK, and download your watch model (for example "fēnix 7" or "fēnix 7 Pro"). `make build` checks the SDK version; pass `SDK_VERSION=...` to use another.
3. **Hue developer app.** At [developers.meethue.com](https://developers.meethue.com), open *Remote Hue API* and add an app. Any callback URL works, for example `https://localhost/hue-callback`. Note the Client ID and Client Secret.
4. **Sign in to Hue:** `make setup`. A browser opens. Sign in, allow access, then paste the address you land on back into the terminal. The script then lists your rooms and asks whether the watch should show only one of them; leave it empty to show all rooms, zones and "All lights".
5. **Build:** `make build`. It writes `bin/HueLights-<version>.prg`, with the version taken from `version` in `manifest.xml`. It builds for `fenix7pro` by default. For another model, pass its ID from the SDK Manager, for example `make build DEVICE=fenix7pronowifi`.
6. **Try it in the simulator:** `make sim`.
7. **Install on the watch**, either way:
   - USB: copy `bin/HueLights-<version>.prg` into `GARMIN/APPS` on the watch. The Fenix 7 uses MTP, so on a Mac use [OpenMTP](https://openmtp.ganeshrvel.com).
   - Connect IQ Store beta: upload as a beta app, visible only to you, and install it with the Connect IQ app on the phone.

## Choosing the room

The room picked during `make setup` is built into the app. To change it without rebuilding, open the widget's settings in the Connect IQ app on the phone (or in the simulator under *File > Edit Persistent Storage > Edit Application.Properties data*) and set **Room**. A name there wins over the one from setup; an empty field falls back to it. Phone settings are only available for apps installed through the Connect IQ Store (a beta counts), not for apps copied over USB.

## When the login expires

The watch shows "Login expired. Rerun setup". This happens if the watch's storage was reset after a token refresh, or if it hasn't been used for months. Run `make setup` and `make build` again, then reinstall.

## Files

- `source/HueClient.mc`: tokens, Hue requests, rooms, zones and scenes
- `source/Views.mc`: loading screen and menus
- `resources/settings/`: the "Room" setting
- `setup/hue_setup.py`: one-time sign-in, standard library only
- `source/Secrets.mc`: generated, git-ignored

## License

MIT. See [LICENSE](LICENSE).
