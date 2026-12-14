# MDisplay version history

[Build from source](README.md#get-started) · [Screenshot tour](Documentation/Screenshots.md) · [GitHub Releases](https://github.com/Alvin-Junyi/MDisplay/releases)

## v1.1

**December 14, 2026 · Build 19 · macOS 26 or later · Source only**

This release brings the connection map, display controls and Settings into one resizable window. It includes the features and fixes from the three 1.1 betas.

- **Overview.** Switch between the illustrated Map and a keyboard-friendly List. Inspect port limits, identify an unknown connection or label a cable. The drawings use [model-specific dimensions](HARDWARE.md#reading-the-connection-diagram). A thin outline highlights the selected port. The black bezel meets the deck on both sides of the hinge.
- **Navigation.** Back (⌘[), Forward (⌘]) and Go To work with the sidebar hidden. The sidebar shows refresh rates and flags inactive or mirrored displays. Matching names get numbers.
- **Output and Details.** Compare desktop sizes, check the current signal and inspect connection limits. Apply and Revert stay visible while you review a draft. The confirmation sheet shows the selected changes and time remaining.
- **Brightness.** Use the menu bar sliders for individual screens or the sun buttons for a group. Adjust calibration limits one point at a time in Settings.
- **Appearance.** Open Settings (⌘,) → General → App appearance. Choose Light, Dark or Follow System. The choice persists and applies only to MDisplay.

[View v1.1 on GitHub](https://github.com/Alvin-Junyi/MDisplay/tree/v1.1)

## v1.0

**December 13, 2026 · Build 14 · macOS 26 or later · Initial public source**

The first public version introduced the connection diagram, built-in and external display controls, menu bar brightness, custom brightness keys and remembered settings. It also supported arranging and mirroring displays and previewing supported output changes for 15 seconds.

[Browse the v1.0 source at its original commit](https://github.com/Alvin-Junyi/MDisplay/tree/8f69fdb48abb2a55bc13a1c7045ba5b635fcbddc)

## Known limitations

- Support depends on what the driver and the active connection report. Some options may be unavailable, automatic or read-only. Undocumented system interfaces may change with macOS updates.
- The 15-second preview cannot guarantee recovery. Brightness and monitor adjustments follow separate rules. Read [Before changing a display](README.md#before-changing-a-display).
- HDR and Dolby Vision mode switching and recovery still need physical verification. A mode label alone cannot confirm what the monitor displays or what a video player delivers.
- Local builds use ad hoc signing. Accessibility permission and Control Center discovery can vary after rebuilding or moving the app. No Developer ID signature or Apple notarization is included.

For questions, bugs and feature requests, [use GitHub Issues](README.md#get-help). See the [user guide](Documentation/UserGuide.md), [compatibility notes](HARDWARE.md), [license](LICENSE) and [third-party notices](THIRD_PARTY_NOTICES.txt).
