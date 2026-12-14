# MDisplay

<img src="Artwork/MDisplay-preview.png" alt="MDisplay app icon" width="88" align="right">

MDisplay is a free, open-source monitor manager for Mac. Its interface follows the layout of macOS System Settings, so everyday adjustments feel familiar and more powerful controls are easy to find.

Want to dim two monitors together while leaving your built-in screen alone? Choose which screens respond to the brightness keys. For finer control, open **Output** to see the current signal and choose a supported color format, refresh rate or desktop scale.

**Version 1.0 · Build 14 · macOS 26 or later · [MIT license](LICENSE)**

[Build from source](#get-started) · [User guide](Documentation/UserGuide.md) · [Compatibility](HARDWARE.md) · [Release notes](RELEASE_NOTES.md) · [Get help](#get-help)

<img src="Documentation/Examples/Overview.png" width="740" alt="MDisplay Overview showing a simulated 4K monitor connected to a laptop’s left Thunderbolt port">

*Overview shows how your screens connect. In the app, hover over a cable for details or click a screen to open its controls. Both examples use simulated displays.*

## Beyond the standard display settings

- **Control external brightness.** Use a separate slider for each compatible screen in the menu bar. Set brightness limits and use the keyboard to adjust one screen or a group.
- **See how your screens connect.** Select a display in the connection diagram to inspect its active signal, check the available modes and see which port it uses when macOS reports that information.
- **Fine-tune the picture.** Choose from the combinations of resolution, scaling, refresh rate and color format available on the current connection. [See how scaling works](Documentation/UserGuide.md#choose-the-signal-and-desktop-size).
- **Remember your setup.** Save preferences for each display and choose what to restore when it reconnects. You can also arrange screens, change the main display or mirror a desktop.

<img src="Documentation/Examples/Output.png" width="680" alt="MDisplay’s Output page with resolution, text size, refresh rate, color and brightness controls">

*Output brings picture settings and brightness together. Available controls depend on the display, connection and macOS version.*

## Get started

**Source only.** There is no prebuilt app download. To run MDisplay, you need a Mac running macOS 26 or later and a compatible version of Xcode. The project builds locally without a paid Apple Developer Program membership.

1. Install Xcode from the Mac App Store. Open it once to finish setup.
2. On the GitHub repository page, choose **Code → Download ZIP**. Double-click the ZIP in Finder to extract the project.
3. Open [MDisplay.xcodeproj](MDisplay.xcodeproj) in Xcode. In the toolbar, choose the **MDisplay** scheme and **My Mac** as the destination.
4. Choose **Product → Run** (⌘R). Xcode builds and opens the app. The project uses local signing and has no external package dependencies.
5. In **Overview**, select a display and open **Details** to inspect its signal. Closing the window leaves the menu bar controls running. Choose **Quit MDisplay** to exit.

## Before changing a display

Save your work and note the current settings. A change may blank the screen or move windows. **Apply** starts a 15-second preview for supported output changes. Choose **Keep** to accept, or **Revert** to go back. If time runs out MDisplay attempts to restore the previous settings. Recovery can fail. Use **System Settings → Displays** or the monitor's controls if needed.

Brightness changes immediately. Advanced monitor controls can persist after you quit. On a new connection, MDisplay can preview a suggested setup or restore remembered settings. To keep changes manual, turn off both **Preview the best setup on first connection** and **Remember display settings** in Settings before connecting a display.

Some features use undocumented macOS interfaces that can change or disappear. Read the [known limitations](RELEASE_NOTES.md#known-limitations) before trying HDR or Dolby Vision.

## Permissions and privacy

MDisplay keeps display names, settings and hashed display identifiers in local preferences. It does not send analytics or upload this information. The main app runs outside App Sandbox. The Control Center extension is sandboxed.

Accessibility is optional for routing physical brightness keys. You can use the sliders without it. Launch at login is optional.

## Get help

Please keep MDisplay conversations on GitHub. Open the **Issues** tab, search for an existing thread or choose **New issue** to ask a question, report a bug or suggest a feature. Follow up in the same thread. There is no email support channel.

Before posting, remove personal details, serial numbers, device identifiers and local paths from text and screenshots. Avoid uploading full diagnostic reports or logs. Do not post sensitive security details in an issue.

## Build and test

Use **Product → Test** (⌘U) in Xcode or run the following from the project directory.

```sh
xcodebuild -project MDisplay.xcodeproj -scheme MDisplay -destination 'platform=macOS' test
```

The tests simulate setting changes. Some read the current display configuration. Keep test results and local build folders out of source distributions.

## License and warranty

MDisplay is distributed under the [MIT License](LICENSE). You may use, modify and redistribute it, including commercially, provided you retain the required notices. See [third-party notices](THIRD_PARTY_NOTICES.txt) for additional credits and terms.

The software is provided **as is**, without warranty. Use it at your own risk. The warranty disclaimer and limitation of liability in the license apply to the extent permitted by law. MDisplay is an independent project. Product names belong to their respective owners.
