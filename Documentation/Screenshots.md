# MDisplay 1.1 in pictures

[Introduction](../README.md) · [User guide](UserGuide.md) · [Compatibility](../HARDWARE.md) · [Version history](../RELEASE_NOTES.md)

Follow a 4K monitor from its HDMI connection to its output settings, then compare the Mac’s built-in display. These captures show the actual macOS interface with simulated displays. Select any image to see the full-size screenshot. The examples use different configurations to show controls that depend on the display or cable.

[Overview](#overview) · [Arrange](#arrangement-and-mirroring) · [External monitor](#external-monitor) · [Built-in display](#built-in-display) · [Advanced](#advanced-controls) · [Preview](#preview-and-confirmation) · [Brightness](#menu-bar-and-brightness) · [Settings](#settings)

## Overview

Press **⌘1** to return to the map. A solid cable connects the MacBook Pro’s right HDMI port to the monitor. Select the screen or the connected port to open Output.

[![MacBook Pro with a 4K monitor on its right HDMI port](Examples/v1.1/Overview.png)](Examples/v1.1/Overview.png)

| Map with two external displays | List with a manually assigned port |
| --- | --- |
| [![Landscape and portrait monitors connected to opposite sides of a MacBook Pro](Examples/v1.1/TwoDisplays.png)](Examples/v1.1/TwoDisplays.png) | [![A Thunderbolt assignment and other available display ports](Examples/v1.1/Connections.png)](Examples/v1.1/Connections.png) |

Switch to **List** when the connectors are close together. Use **Identify Port** to correct an assignment, or open **Cable Details** to record the rating printed on the cable. On the map, a dashed line marks a manual assignment.

### What the connection can carry

Hover over each part of the diagram to see what it reports. The port, cable and monitor can have different limits. The active signal in this example is 4K at 60 Hz.

| Port limits and active display | Cable rating and current signal |
| --- | --- |
| [![A thin outline around the HDMI opening and a card listing port capabilities](Examples/v1.1/Port.png)](Examples/v1.1/Port.png) | [![Cable information and active 3840 × 2160 signal](Examples/v1.1/Cable.png)](Examples/v1.1/Cable.png) |
| **Monitor input and color support** | **Built-in panel and preset** |
| [![External display input limits and color formats](Examples/v1.1/Monitor.png)](Examples/v1.1/Monitor.png) | [![Built-in native pixels, desktop size, preset and brightness](Examples/v1.1/BuiltInCard.png)](Examples/v1.1/BuiltInCard.png) |

## Arrangement and mirroring

**Overview → Arrange** opens the layout editor. Drag a display next to its neighbor or use **Move**. The white bar marks the main display. For a mirrored setup, use **Output → Use as** to choose a source.

| Place a portrait display | Adjust the receiving monitor |
| --- | --- |
| [![Portrait monitor on the left of the main screen and a 4K display](Examples/v1.1/Arrange.png)](Examples/v1.1/Arrange.png) | [![Mirroring the built-in screen with a separate resolution on the receiving display](Examples/v1.1/Mirror.png)](Examples/v1.1/Mirror.png) |

## External monitor

**Output** lets you change the picture. **Details** explains the current connection. Here the monitor receives 3840 × 2160 pixels, while the 2× desktop gives you the working space of 1920 × 1080. [How signal and scaling work](UserGuide.md#choose-the-signal-and-desktop-size)

| Output | Details |
| --- | --- |
| [![4K at 60 Hz with 2× HiDPI, text samples and picture controls](Examples/v1.1/Output.png)](Examples/v1.1/Output.png) | [![HDMI connection, desktop scale, backing pixels and video information](Examples/v1.1/Details.png)](Examples/v1.1/Details.png) |

Some monitors support variable refresh. Others offer manual color formats at particular refresh rates. The choices reflect what macOS exposes on that connection.

| Variable refresh draft | Color format at 165 Hz |
| --- | --- |
| [![48–165 Hz variable refresh selected for preview](Examples/v1.1/VariableRefresh.png)](Examples/v1.1/VariableRefresh.png) | [![RGB 10-bit full range selected at 165 Hz](Examples/v1.1/Color.png)](Examples/v1.1/Color.png) |

## Built-in display

Choose a text sample to change desktop space. Compatible displays also offer automatic brightness, True Tone, reference presets and ProMotion. Details shows the panel’s native pixels alongside its current desktop size.

| Built-in Output | Panel Details |
| --- | --- |
| [![Five desktop sizes and panel controls](Examples/v1.1/BuiltIn.png)](Examples/v1.1/BuiltIn.png) | [![3024 × 1964 panel with a 1512 × 982 desktop](Examples/v1.1/BuiltInDetails.png)](Examples/v1.1/BuiltInDetails.png) |

With the sidebar closed, use **Back**, **Forward** and **Go To** in the toolbar. **⌘[** and **⌘]** retrace your steps.

[![Navigation buttons, Go To and Refresh in the toolbar with the sidebar hidden](Examples/v1.1/SidebarHidden.png)](Examples/v1.1/SidebarHidden.png)

## Advanced controls

**Advanced** changes how MDisplay lists resolutions. **Night Shift** changes warmth across supported displays on the Mac and has its own Apply button.

| Advanced | Night Shift |
| --- | --- |
| [![Resolution list, extra sizes and a link to Universal Control](Examples/v1.1/Advanced.png)](Examples/v1.1/Advanced.png) | [![Custom schedule and color temperature slider](Examples/v1.1/NightShift.png)](Examples/v1.1/NightShift.png) |

Expand **Advanced DDC/CI Settings** on a supported external monitor to check for hardware controls. In this example, the monitor responds to contrast, sharpness and speaker volume. Adjustments apply on release and can persist on the monitor.

[![Expanded contrast, sharpness and speaker volume sliders with undo buttons](Examples/v1.1/MonitorControls.png)](Examples/v1.1/MonitorControls.png)

## Preview and confirmation

Review the draft above Output. **Apply** starts a timed preview for supported changes. Choose **Keep** to accept or **Revert** to request the previous setup. If time runs out, MDisplay attempts to restore the old settings. [Read the recovery steps](UserGuide.md#if-the-screen-goes-blank) before testing a new mode.

| Review the draft | Confirm within 15 seconds |
| --- | --- |
| [![Draft with rotated desktop, scaling and color profile changes](Examples/v1.1/Changes.png)](Examples/v1.1/Changes.png) | [![Confirmation sheet with timing, color, rotation, Revert and Keep](Examples/v1.1/Confirmation.png)](Examples/v1.1/Confirmation.png) |

## Menu bar and brightness

Use a named slider to dim just one screen. The sun buttons adjust the group assigned to your brightness keys. Hover over an external display’s indicator to reveal its slider. The four examples show the indicator with and without a name, at rest and during adjustment.

| Menu bar panel | Brightness indicator states |
| --- | --- |
| [![Individual brightness controls for a built-in display and a 4K monitor](Examples/v1.1/MenuBar.png)](Examples/v1.1/MenuBar.png) | [![Four indicator examples showing levels and hover sliders](Examples/v1.1/Brightness.png)](Examples/v1.1/Brightness.png) |

## Settings

Open **Settings** with **⌘,**. **General** contains App appearance and Launch at login. Choose **Light**, **Dark** or **Follow System**. **Keyboard** lets you pick individual displays or a group.

| App appearance | Custom brightness keys |
| --- | --- |
| [![Light selected under General](Examples/v1.1/Appearance.png)](Examples/v1.1/Appearance.png) | [![A built-in screen and a studio monitor selected together](Examples/v1.1/Keyboard.png)](Examples/v1.1/Keyboard.png) |

**Brightness Calibration** sets a range for each display. **Connections** controls previews and automatic restoration. **Display History** shows saved settings and lets you restore them. Below, the 4K monitor has a 10–90% range and a saved brightness of 65%.

[![All Settings sections including calibration, connections and a saved display](Examples/v1.1/Settings.png)](Examples/v1.1/Settings.png)

[Back to Overview](#overview) · [Build MDisplay](../README.md#get-started) · [Read the user guide](UserGuide.md)
