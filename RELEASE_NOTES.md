# MDisplay 1.0

**Build 14 · macOS 26 or later · Source distribution**

MDisplay combines the familiar layout of macOS System Settings with per-monitor brightness sliders, custom keyboard controls and detailed signal settings. This source preview includes [instructions for building the app in Xcode](README.md#get-started). There is no prebuilt app download.

## Highlights

- Explore the connection diagram and inspect the signal for a selected display.
- Try a supported resolution, desktop scale, fixed or variable refresh rate, HDR mode or color format. A color option that also changes refresh rate shows the new rate.
- Use the menu bar for brightness. Assign keys to a group of displays, set limits and remember preferences locally.
- Arrange displays, change the main screen or mirror a desktop. Open compatible built-in display controls and Night Shift from the same window.

## Known limitations

- Support depends on what the driver and the active connection report. Some options may be unavailable, automatic or read-only. Undocumented system interfaces may change with macOS updates.
- The 15-second preview cannot guarantee recovery. Brightness and monitor adjustments follow separate rules. Read [Before changing a display](README.md#before-changing-a-display).
- HDR and Dolby Vision mode switching and recovery still need physical verification. A mode label alone cannot confirm what the monitor displays or what a video player delivers.
- Local builds use ad hoc signing. Accessibility permission and Control Center discovery can vary after rebuilding or moving the app. No Developer ID signature or Apple notarization is included.

For questions, bugs and feature requests, [use GitHub Issues](README.md#get-help). See the [user guide](Documentation/UserGuide.md), [compatibility notes](HARDWARE.md), [license](LICENSE) and [third-party notices](THIRD_PARTY_NOTICES.txt).
