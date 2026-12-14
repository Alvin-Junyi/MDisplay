# Display compatibility

MDisplay checks each control separately. A screen can support resolution changes while leaving brightness or color entirely to macOS. The choices can change when you switch inputs, connect through a dock or use a different cable.

## Reading the connection diagram

[Overview](MDisplay/Overview.swift) draws the computer and display-capable ports using a [catalog of layouts](MDisplay/MacProfile.swift). Laptop drawings use case dimensions and panel specifications from [Apple’s technical specifications](https://support.apple.com/specs). MDisplay scales each port center’s distance from the rear edge by the full case depth in the side view. Adjacent controls share a boundary halfway between their centers. The larger click areas leave the cable endpoints in place.

For the [14-inch M6 MacBook Pro](https://cdsassets.apple.com/live/6GJYWVAV/start/macbook-pro-14inch-m6-qsg.pdf), the side views on pages 2–3 give the following estimates on a 221.2 mm case. The [3024 × 1964 panel at 254 ppi](https://www.apple.com/macbook-pro/liquid-retina-xdr-display/specs/) spans 302.4 × 196.4 mm before corner rounding and the camera cutout. Overview projects that panel at a 120° lid angle. Output shows it head-on.

| Side | Video output | Center from rear |
| --- | --- | ---: |
| Left | Upper Thunderbolt | 46.3 mm |
| Left | Lower Thunderbolt | 61.2 mm |
| Right | HDMI | 27.8 mm |
| Right | Thunderbolt | 46.3 mm |

Other chassis references include the [16-inch Pro](https://cdsassets.apple.com/live/6GJYWVAV/start/ma2038_macbook-pro-16inch-2021-qsg.pdf), [13-inch Pro with Touch Bar](https://cdsassets.apple.com/live/6GJYWVAV/start/ma2078_macbook-pro-13inch-m2-2022-qsg.pdf), [M1 Air](https://cdsassets.apple.com/live/6GJYWVAV/start/ma1971_mba-m1-2020-qsg.pdf), [13-inch Air](https://cdsassets.apple.com/live/6GJYWVAV/start/ma2080_macbook-air-m2-2022-qsg.pdf), [15-inch Air](https://cdsassets.apple.com/live/6GJYWVAV/start/ma2140_macbook-air-15inch-m2-2023-qsg.pdf) and [Neo](https://developer.apple.com/download/files/accessories/dimensional-drawings/macbook-neo.pdf). Models that share an enclosure use the same reference. These drawings are visual guides with no guarantee of manufacturing tolerances. Unsupported Macs show a connector strip with no inferred case geometry.

### Desktop drawings

[DeviceDrawing](MDisplay/DeviceDrawing.swift) uses millimetres for desktop faces. The gaps between views separate illustrations. The rear view is seen from behind the machine. The iMac plan view is seen from the user’s seat, so its port order is reversed.

| Mac | Dimensions used | Reference for port locations |
| --- | --- | --- |
| Mac mini, 2020 and 2023 | [197 × 35.8 mm](https://support.apple.com/en-ie/111837) | [Two Thunderbolt ports](https://cdsassets.apple.com/live/6GJYWVAV/start/ma2128_mac-mini-2023-m2-qsg.pdf) and [four Thunderbolt ports](https://cdsassets.apple.com/live/6GJYWVAV/start/ma2129_mac-mini-2023-m2pro-qsg.pdf) |
| Compact Mac mini | 127 × 50 mm | [Apple’s rear view](https://www.apple.com/mac-mini/specs/) |
| Mac Studio | 197 × 95 mm per face | [Rear and front views](https://www.apple.com/mac-studio/specs/). Only Ultra models have front video outputs. |
| iMac | 547 mm wide, 11.5 mm enclosure, 147 × 130 mm foot | [Rear port spacing](https://cdsassets.apple.com/live/6GJYWVAV/start/ma2005_imac-24inch-m1-4ports-2021-qsg.pdf) and [two- and four-port variants](https://www.apple.com/imac/specs/) |
| Mac Pro tower | [218 × 529 mm rear, 218 × 450 mm top](https://support.apple.com/en-ie/111343) | [Mac Pro port groups](https://support.apple.com/en-us/101829), with six rear Thunderbolt ports across |
| Mac Pro rack | [482 × 220.2 mm per face](https://support.apple.com/en-gb/111836) | [Rack port groups](https://support.apple.com/en-us/101829), with six rear Thunderbolt ports down the column |

Port centers are scaled from the available Apple views. The Mac Pro reference crops part of the enclosure, so the second face uses the visible handle and case edges as landmarks. Decorative details such as ventilation holes, keys and corner radii are approximations. Very small port marks have a minimum stroke width for visibility. Use **List** to choose individual ports in a dense group.

### Reading a connection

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
