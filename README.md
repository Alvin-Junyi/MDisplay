# MDisplay

<img src="Artwork/MDisplay-preview.png" alt="MDisplay app icon" width="88" align="right">

MDisplay is a free macOS utility for adjusting the picture on built-in and external displays. Pick a screen from the connection diagram, try a different desktop size or refresh rate and adjust brightness from the menu bar.

**Version 1.0 · Build 14 · macOS 26 or later · [MIT license](LICENSE)**

[User guide](Documentation/UserGuide.md) · [Compatibility](HARDWARE.md) · [Release notes](RELEASE_NOTES.md)

## Get started

This release provides source code. You need Xcode to build the app locally. There is no notarized installer in this repository.

1. On GitHub choose **Code → Download ZIP** and extract the archive. You can also clone the repository.
2. Open [MDisplay.xcodeproj](MDisplay.xcodeproj) in Xcode. Choose the **MDisplay** scheme and **My Mac**.
3. Choose **Product → Run** (⌘R). The project uses local signing and has no external package dependencies.
4. Open **Overview** and choose a display. Check **Details** for the current signal. Closing the window leaves the menu bar controls running. Choose **Quit MDisplay** to exit.

## Before changing a display

Save your work and note the current settings. A change may blank the screen or move windows. **Apply** starts a 15-second preview for supported output changes. Choose **Keep** to accept, or **Revert** to go back. If time runs out MDisplay attempts to restore the previous settings. Recovery can fail. Use **System Settings → Displays** or the monitor's controls if needed.

Brightness changes immediately. Advanced monitor controls can persist after you quit. On a new connection, MDisplay can preview a suggested setup or restore remembered settings. To keep changes manual, turn off both **Preview the best setup on first connection** and **Remember display settings** in Settings before connecting a display.

<img src="Documentation/Examples/Output.png" width="680" alt="Simulated Output page with resolution, zoom, refresh rate, color and brightness controls">

*Simulated example. The available controls depend on the display, connection and macOS version.*

## What you can do

- Adjust desktop size, rotation, refresh rate, color profile and available signal formats. See [how scaling works](Documentation/UserGuide.md#choose-the-signal-and-desktop-size).
- Arrange screens, choose a main display or mirror a desktop.
- Set brightness ranges and choose which displays respond to the brightness keys.
- Manage compatible built-in display settings, Night Shift and monitor controls. Some features use undocumented macOS interfaces that can change or disappear.

## Permissions and privacy

MDisplay keeps display names, settings and hashed display identifiers in local preferences. It does not send analytics or upload this information. The main app runs outside App Sandbox. The Control Center extension is sandboxed.

Accessibility is optional for routing physical brightness keys. You can use the sliders without it. Launch at login is optional. Review and redact screenshots, display reports and test logs before sharing them.

## Build and test

Use **Product → Test** (⌘U) in Xcode or run the following from the project directory.

```sh
xcodebuild -project MDisplay.xcodeproj -scheme MDisplay -destination 'platform=macOS' test
```

The tests simulate setting changes. Some read the current display configuration. Keep test results and local build folders out of source distributions.

## License and warranty

MDisplay is distributed under the [MIT License](LICENSE). You may use, modify and redistribute it, including commercially, provided you retain the required notices. See [third-party notices](THIRD_PARTY_NOTICES.txt) for additional credits and terms.

The software is provided **as is**, without warranty. Use it at your own risk. The warranty disclaimer and limitation of liability in the license apply to the extent permitted by law. MDisplay is an independent project. Product names belong to their respective owners.
