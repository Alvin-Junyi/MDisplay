# MDisplay

<img src="Artwork/MDisplay-preview.png" alt="MDisplay app icon" width="88" align="right">

**MDisplay is a free, open-source display manager for Mac.** Follow a cable from a port on your Mac to a monitor, check the signal that reaches it, and adjust each screen from one window. The menu bar gives you a brightness slider for each supported display, even when the main window is closed.

If you use a MacBook at a desk, you can have the brightness keys dim both external monitors while leaving the laptop alone. Set a different minimum and maximum for each screen, save the setup, and choose what MDisplay restores when you plug back in.

If text looks too small or a monitor runs below its advertised refresh rate, open **Details**. MDisplay separates the signal sent over the cable from the size of your desktop. You can keep a 4K signal while making text larger, compare available refresh rates and color formats, and try supported changes with a 15-second **Keep** or **Revert** preview.

**v1.1 · Build 19 · macOS 26 or later · Source only · [MIT license](LICENSE)**

[Build from source](#get-started) · [Screenshot tour](Documentation/Screenshots.md) · [User guide](Documentation/UserGuide.md) · [Compatibility](HARDWARE.md) · [Version history](RELEASE_NOTES.md) · [Get help](#get-help)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Documentation/Examples/OverviewDark.png">
  <img src="Documentation/Examples/Overview.png" width="945" alt="Overview map of a 14-inch MacBook Pro and a 4K monitor connected by HDMI">
</picture>

*Overview shows the ports on your Mac. Hover over a connection for details or switch to List to identify a port with the keyboard. All screenshots show MDisplay running with simulated displays.*

## A tour of MDisplay

| [Connections](Documentation/Screenshots.md#overview) | [Arrange Displays](Documentation/Screenshots.md#arrangement-and-mirroring) |
| --- | --- |
| [![List with a manually assigned Thunderbolt connection](Documentation/Examples/Connections.png)](Documentation/Examples/Connections.png) | [![Three displays with the portrait monitor selected](Documentation/Examples/Arrange.png)](Documentation/Examples/Arrange.png) |
| See which ports are free. Identify an unknown connection or label a cable. | Drag screens into position, choose the main display or set up mirroring in Output. |
| **[External Output](Documentation/Screenshots.md#external-monitor)** | **[Built-in Display](Documentation/Screenshots.md#built-in-display)** |
| [![4K signal, desktop scaling and color format](Documentation/Examples/Output.png)](Documentation/Examples/Output.png) | [![Built-in display with True Tone and ProMotion](Documentation/Examples/BuiltIn.png)](Documentation/Examples/BuiltIn.png) |
| Compare desktop sizes, rotate the picture or choose a color profile. Available options depend on the connection. | Adjust brightness, True Tone, presets and refresh rate on supported panels. |
| **[Details](Documentation/Screenshots.md#external-monitor)** | **[Settings](Documentation/Screenshots.md#settings)** |
| [![Signal, desktop size and video information](Documentation/Examples/Details.png)](Documentation/Examples/Details.png) | [![General, keyboard, calibration, connections and display history](Documentation/Examples/Settings.png)](Documentation/Examples/Settings.png) |
| Compare the active signal with the maximum reported on this connection. Copy a display report when troubleshooting. | Choose Light, Dark or Follow System. Set up keyboard controls, brightness limits and saved displays. |

[See the full screenshot tour](Documentation/Screenshots.md) for the hidden sidebar, menu bar, brightness indicator, Advanced, Night Shift, monitor controls and confirmation sheet.

## Get started

**Source only.** There is no prebuilt app download. To run MDisplay, you need a Mac running macOS 26 or later and a compatible version of Xcode. The project builds locally without a paid Apple Developer Program membership.

1. Install Xcode from the Mac App Store. Open it once to finish setup.
2. Download the [v1.1 source ZIP](https://github.com/Alvin-Junyi/MDisplay/archive/refs/tags/v1.1.zip) or choose **Code → Download ZIP** for the current branch. Double-click the ZIP in Finder to extract the project.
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
