# Webcam Utility Bar

Small macOS menu-bar utility for controlling UVC webcam settings.

## Features

- Menu-bar camera controls
- Live preview window
- Autofocus toggle and manual focus slider
- Sliders/toggles for supported UVC parameters
- Reset supported controls to camera defaults
- Bundles a local `uvc-util` helper for USB Video Class controls

## Build

```sh
./script/build_app.sh
```

The app bundle is written to `dist/Webcam Utility Bar.app`.

## Notes

macOS does not expose all webcam hardware controls through AVFoundation. This app uses AVFoundation for preview and device selection, and uses `uvc-util` for supported UVC controls such as focus, exposure, white balance, gain, and zoom.

The available controls depend on the connected webcam firmware.
