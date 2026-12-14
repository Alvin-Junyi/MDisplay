# Display compatibility

MDisplay checks each control separately. A screen can support resolution changes while leaving brightness or color entirely to macOS. The choices can change when you switch inputs, connect through a dock or use a different cable.

## Reading the connection diagram

[Overview](MDisplay/Overview.swift) draws the computer and display-capable ports using a [catalog of layouts](MDisplay/MacProfile.swift). The drawings use published dimensions and panel specifications where available. Socket positions are schematic. See Apple's [technical specifications](https://support.apple.com/specs) for individual models.

- A solid line shows a port association that MDisplay could establish from system information.
- A dashed line shows a manual assignment. Right-click a display and choose **Identify port** if you know the connection.
- A missing cable rating means the app could not read one. You can enter the printed speed class manually. A port's maximum speed does not establish what a cable supports.

## When a setting is missing

| What you see | What to check |
| --- | --- |
| Different values for Resolution and Looks like | Resolution describes the output signal. Looks like describes the amount of desktop space after scaling. |
| No Variable option | Select a compatible scale and resolution. [Adaptive Sync](https://support.apple.com/en-us/102144) also depends on the driver and connection. |
| Automatic color or disabled controls | Check **Details**. Some drivers omit the available formats or a reliable way back to the current mode. |
| An expected refresh rate is missing | Check the input, adapter, dock and cable. Try a direct connection. The highest advertised refresh rate may only work at a lower resolution. |
| No independent controls on a mirrored display | Mirroring can share a signal. Choose **Extended display** if you want separate desktops. |
| External brightness is unavailable | Check the monitor's own DDC/CI setting. Try SDR and choose **Retry**. Some paths do not carry monitor commands. |
| An HDR or Dolby Vision switch is disabled | A display capability alone is insufficient. The app also checks the live signal, available modes and return path. |
| Built-in controls are unavailable | Presets and system policies can lock adjustments. Check **System Settings → Displays**. |

## Implementation limits

[Quartz Display Services](https://developer.apple.com/documentation/coregraphics/quartz-display-services) supplies display and desktop mode information. [Connection discovery](MDisplay/Connections.swift) uses IOKit and display identification data to associate a screen with a transport. An ambiguous match can leave a setting unavailable. [Signal selection](MDisplay/OutputModes.swift) and [preview recovery](MDisplay/OutputTransaction.swift) check the current state before changing it.

Physical color modes, brightness, HDR and Night Shift can depend on undocumented macOS interfaces. Updates may change these interfaces. The app may have incomplete information when the driver changes a mode list during a switch. Check your monitor menus independently. A listed mode does not establish playback compatibility.

See the [user guide](Documentation/UserGuide.md) for recovery, [release notes](RELEASE_NOTES.md) for limitations and [third-party notices](THIRD_PARTY_NOTICES.txt) for implementation credits.
