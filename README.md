# PrinterCam Wallpaper

A tiny macOS menu-bar app that shows a **Bambu Lab P1-series / A1** printer's live camera as your desktop background.

- Live camera behind your desktop icons, on every screen and Space
- Menu bar 🖨️: Pause/Resume, Fill or Fit, printer settings
- Access code stored in the macOS Keychain
- Auto-reconnects if the printer goes offline

## Install
1. Download `PrinterCamWallpaper.zip` from the latest release, unzip, drag **PrinterCam Wallpaper** to Applications.
2. Open it. If macOS says it can't verify the developer: **System Settings → Privacy & Security → Open Anyway**.
3. Enter the printer's IP and LAN access code (printer screen → Settings → Network), click **Save**.
4. Click **Allow** when macOS asks to find devices on your local network.

One-line install (skips the unverified-developer prompt):
```
curl -fsSL https://github.com/patchikins/printercam-wallpaper/releases/latest/download/PrinterCamWallpaper.zip -o /tmp/pcw.zip && ditto -x -k /tmp/pcw.zip /Applications && open "/Applications/PrinterCam Wallpaper.app"
```

Requires macOS 13+, the printer on the same network, and LAN liveview enabled. Build from source with `./build.sh`.
