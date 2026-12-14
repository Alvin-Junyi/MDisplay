# MDisplay user guide

[Build MDisplay](../README.md#get-started) · [Display compatibility](../HARDWARE.md) · [Known limitations](../RELEASE_NOTES.md#known-limitations)

## First look

Save your work before experimenting. Connecting a new display can trigger a preview, and reconnecting a remembered display can restore brightness. To avoid automatic changes, first turn off **Preview the best setup on first connection** and **Remember display settings** in Settings.

![Overview with a simulated 4K monitor connected to the laptop’s upper left port](Examples/Overview.png)

1. Open **Overview**. Point at the built-in screen, a port, a cable or a monitor. Click a screen or a connected port to open **Output**.
2. Inspect **Resolution**, **HiDPI**, **Refresh rate** and the current signal. Change a menu to see **Apply** turn blue. Use **Revert** to discard the draft without touching the monitor. **Apply** tries your choices. Choose **Keep** within 15 seconds, or use **Revert** or Escape to go back.
3. Scroll to **Brightness**. Brightness changes live while you drag in Output, in the menu bar or on an external indicator. It has no Apply step. The examples in this guide use simulated displays.
4. Open **Settings → Keyboard → Preview the external brightness indicator** to try the hover slider without changing any display. Turn **Show display name** off for the sun and bar alone.

![Output controls for a simulated display](Examples/Output.png)

## Built-in Display

In Overview, hover over the drawing of the built-in screen. The card follows your pointer and shows native pixels, effective desktop size, refresh, preset or profile and brightness when available. It disappears when you leave. Click the screen or choose **Built-in Display** in the sidebar.

Choose a size between **Larger Text** and **More Space**. **Use default** returns to the recommended size. The exact list and refresh rates come from macOS. On compatible panels this includes ProMotion. Brightness changes while you drag. Automatic brightness, True Tone, preset or color profile, size and refresh use **Apply** with a 15-second preview. True Tone can affect other compatible screens. Some reference presets lock lighting adjustments.

## Advanced and Night Shift

Choose **Advanced** on a display’s Output page to show resolutions as a list or include additional built-in sizes. These preferences affect MDisplay. Some extra sizes may look less sharp or have black bars. The separately labeled **Universal Control in System Settings** link opens Apple’s controls for sharing your pointer and keyboard with another Mac or iPad. Preset customization, calibration and TV preferences also use System Settings.

Choose **Night Shift** for a manual switch, warmer or cooler colors, or a custom or sunset schedule. This is a Mac-wide preference for supported displays. **Apply** saves it separately from output previews. Some presets disable the feature. If macOS does not provide the needed controls, the sheet offers an explicit System Settings link.

## Arrange your screens

With two or more displays, choose **Overview → Arrange**. Drag a screen, or select it and choose a position from **Move**. The white bar marks the main display. The screen snaps to a shared edge so you can move the pointer between desktops. If a move would split the layout, move an outer screen first. Choose **Apply** and then **Keep** within 15 seconds. **Revert** before Apply discards the draft. After Apply it requests the original positions.

To change a screen’s role, open its Output page and choose **Use as**. Choose a main screen, extend the desktop or select a named mirror source. Mirroring shows that screen’s content on the other display. Apply a role separately because macOS can rebuild the available modes. Confirm with **Keep** or return to the earlier layout with **Revert**. MDisplay never starts mirroring automatically on reconnect.

For a mirrored external display, look for **Resolution** on the receiving monitor’s page. Choose a listed resolution that fits within the source width and height. A different aspect ratio can introduce black bars. The menu keeps the existing color format and HDR state, and shows the expected refresh rate. A shared hardware signal or missing source information can prevent this adjustment. Choose **Extended display** for independent desktop sizing.

## Connect a monitor

**Overview** shows display-capable ports. Hover over the port for its output limits and current configuration, the cable for known link information, and the monitor for its highest reported input. A solid cable indicates a system-derived route. A dashed cable indicates your assignment. If the port is unknown or wrong, right-click the monitor and choose **Identify port**. Right-click the cable to enter the speed class printed on its packaging. Annotations last for that connection only.

## Choose the signal and desktop size

On **Output**, the header shows the current signal when macOS reports it. Choose **Resolution** first, then **HiDPI**. **Looks like** tells you how much fits on the desktop. The available rates and formats follow those choices. A desktop with a 5120 × 2880 render buffer can still use a 3840 × 2160 signal.

When only desktop sizes are available, a note in the same card explains that macOS manages the physical signal. If the Mac cannot restore the current mode, the affected controls stay visible and disabled.

| 4K signal | Horizontal desktop | Desktop at 90° or 270° |
| --- | --- | --- |
| HiDPI off | 3840 × 2160 | 2160 × 3840 |
| HiDPI on at 1.5× | 2560 × 1440 | 1440 × 2560 |
| HiDPI on at 2× | 1920 × 1080 | 1080 × 1920 |

These are examples. Available zoom levels depend on the monitor and macOS. Click a thumbnail to change text size at the selected output settings. The **HiDPI** menu also includes other available scales, some of which can change the refresh rate. Choosing a custom scale leaves the thumbnails unselected when the other settings stay the same. **On · 1×** only appears when the driver offers an actual 1× HiDPI desktop. **Rotation** turns the desktop. **Color profile** selects an installed ColorSync profile. Choose the display’s own profile to restore its factory assignment. **Color format** controls the signal encoding, bit depth and range.

### Choose a variable refresh rate

1. Select your external monitor and open **Output → Refresh rate**.
2. Choose **Variable** at the top of the menu. For example, **Variable (48–120 Hz)** lets the display adapt within that range. **120 Hz** in the fixed list requests a constant rate. To turn off adaptive refresh, choose a fixed rate.
3. Click **Apply**. If the picture looks right, choose **Keep** within 15 seconds. Choose **Revert** or wait for the timer to request the previous settings.

The range depends on the current connection and desktop scale. **Variable (up to …)** means the driver provided only an upper limit. If Variable is missing, try another listed scale or rate combination. See [Apple’s Adaptive Sync guide](https://support.apple.com/en-us/102144) for connection requirements.

### Color format and connection limits

1. Select the display and choose a resolution, scale, refresh rate and HDR state.
2. Open **Color format**. Pick the complete combination the display needs. For example, choose **RGB · 10-bit · Full** for a high-depth RGB signal or **RGB · 8-bit · Full** for a compatibility test. The menu can also include YCbCr and Limited range. Match the monitor’s range setting to the signal.
3. Choose **Apply**. To go back, choose **Revert** or let the 15-second timer expire. If you already chose **Keep**, select the earlier format and apply it again.

A different desktop, HDR setting or connection can change that list. If you see one HDR format, look for the refresh rate hint. When the driver exposes only desktop-specific formats, apply the indicated refresh rate first and reopen **Color format**. A color-only choice keeps the refresh rate. An entry labeled with a rate explicitly stages both changes.

**Automatic (macOS)** means there is no verified manual color choice or active format to display for that selection. On connections with an independent HDR switch, finish or revert the desktop change before adjusting HDR. See **Details → Current signal** for the format reported by the Mac when available.

Open **Details** to compare the display’s advertised resolution and refresh rate with the highest combination macOS offers on this connection. The comparison takes your selected refresh rate out of the calculation. For example, choosing 60 Hz on a connection that supports the monitor’s full 144 Hz does not trigger a notice. If the numbers differ, check the Mac port, cable and monitor input. Try connecting directly if you use an adapter or dock.

The comparison needs trustworthy data from both sides. Some monitors, adapters and drivers omit or change that information. MDisplay cannot identify the cause from the timing list alone. It leaves out the notice when the evidence is incomplete or the display is mirrored or inactive.

### HDR and confirmation

Choose **Resolution** and **HiDPI** first. Enable **HDR** if available. Reopen **Color format** to check which combinations you can preview. The menu may offer different choices when you change refresh rate or scale.

If an entry lists a new refresh rate, selecting it stages both the rate and the color format. Reduced chroma can make small colored text look softer. Use **Revert** to discard a draft or request restoration during a preview. After **Keep**, select and apply your earlier settings manually.

**Current output** continues to describe the live signal while the controls show a pending selection. The large settings window may be closed while the menu bar app stays open. Use **Details** if you need to compare the current signal with what the monitor advertises.

**Dolby Vision** appears below HDR. A supported selection uses a compatible refresh rate and color format at the selected resolution and turns on HDR. The switch stays unavailable without a verified display configuration and a reversible physical mode. A signal labeled **LLDV** uses low-latency Dolby Vision. Check the monitor’s own status for independent confirmation.

With first-connection previews enabled, a new display can trigger automatic setup after the link settles. Automatic setup and saved profiles use one preview when the full physical configuration is available. A driver warning requires manual review. **Use recommended** only stages the selection. After **Apply**, confirm with **Keep** within 15 seconds. A change may briefly blank the screen or move windows. If recovery fails, check **System Settings → Displays** and the monitor. Desktop modes can revert when MDisplay quits. Rotation, ColorSync assignments, HDR and monitor hardware settings may persist.

![Keep or Revert for a simulated output change](Examples/Confirmation.png)

## Brightness and advanced controls

**Output** checks hardware brightness automatically. For a third-party monitor, enable DDC/CI in its own menu. Leave Output open for an automatic retry or press **Retry**. A direct cable is often the easiest connection to test. External backlight writes pause in HDR. The slider updates during a drag. The system path targets the panel’s maximum refresh rate. DDC/CI allows roughly 20 writes per second at the fastest standard timing and slows down for monitors that need more time. On release, MDisplay checks the reported value. If a check fails, it tries to read the actual level and leaves your saved setting unchanged. **Details** includes a local report that omits raw serial numbers and EDID.

Expand **Advanced DDC/CI Settings** at the end of Output to check the monitor. MDisplay shows only valid responses for contrast, sharpness, saturation, RGB gain and speaker volume. The numbers show the monitor’s own range. Release the slider to send the change, then use the curved arrow to undo the last adjustment in that row. **Check again** refreshes the values. These adjustments may persist on the monitor. They are separate from the output preview and saved presets. Switch to SDR to use them.

## Brightness keys and saved displays

Open **Settings** with **⌘,**.

- **Built-in display only** with the default 0–100% limits leaves the physical keys and Apple’s original indicator with macOS. The other choices are **All external displays**, **Sync built-in and external displays** and **Custom Combination**.
- In Custom Combination, check one or more displays. Each takes a step from its current brightness within its own range. Offline displays stay checked until removed. With no boxes checked, physical keys stay with macOS. Sync instead matches the relative position across displays.
- Drag the two handles for each screen to set its usable range. With sync enabled, halfway through a 10–90% range maps to halfway through each other screen’s range. Limits apply to MDisplay changes. Other software and automatic brightness can still adjust the display.
- Custom physical-key routing and capped internal keys require **Accessibility**. Choose **Allow Accessibility…** only if you want that behavior. macOS may require **Privacy & Security → Accessibility → MDisplay**, followed by **Check again** or a relaunch. A newly built, locally signed copy may require authorization again. No permission is granted by the project.
- **Dimmer** and **Brighter** in Settings or the menu bar use the chosen route without Accessibility. With Sync and one uncapped macOS-controlled panel built into the Mac, the original physical key press goes to macOS. MDisplay reads that panel’s new level and maps it to the external ranges. Other routed changes show MDisplay’s own Liquid Glass indicator with the verified level. The display name is on by default for external screens. Hover to reveal the thumb. Click or drag to adjust just that monitor, even when keys control a group. Release to verify the last position. Move away to let the indicator fade.
- The default for **Global shortcuts** is Off. With Off selected, **⌥⌘↓** and **⌥⌘↑** work in Settings. To use shortcuts from another app, choose **⌥⌘↓ / ⌥⌘↑** or **⇧⌥⌘↓ / ⇧⌥⌘↑**. Down dims and Up brightens. Each pair uses the same assignment and limits as the buttons. It can take precedence over another app’s shortcuts. If registration fails, the previous pair stays in place. Choose Off to release both.
- **Remember display settings** is on by default. Use each display’s **Remember** switch to opt out. **Save current** records an existing setup without switching it. **Restore…** checks saved choices against today’s connection. Turning off Remember pauses saving and restoring, while calibration and the history entry remain. **Forget…** removes an offline record and its calibration.
- **Preview the best setup on first connection** and remembering are separate. Disable both to avoid any automatic changes on a later connection. Reconnection can restore a previously confirmed brightness directly. Disruptive output changes still require confirmation.

### First check with your keyboard

1. Open **Settings**, choose **Custom Combination** and check the monitor you want. Set its minimum and maximum. Expand **Preview the external brightness indicator** to try a drag safely.
2. Use **Dimmer** or **Brighter** once. This changes the backlight. Check the name on the indicator and the monitor’s own brightness reading. If the monitor does not respond, check DDC/CI before granting any permission.
3. To use the physical brightness keys, choose **Allow Accessibility…** and enable this copy of MDisplay in System Settings. Wait for **Custom brightness keys active**. If needed, use **Check again**. Press one brightness key. Hold Fn if the top row is set to standard function keys.
4. To return the brightness keys to macOS, choose **Built-in display only** and reset the built-in range to **0–100%**. Set **Global shortcuts** to **Off** to release any extra bindings. You can also revoke Accessibility permission in System Settings.

![Menu bar sliders with simulated brightness values](Examples/MenuBar.png)

## Launch at login

Open **Settings → General → Launch at macOS startup**. Turn it on to open MDisplay when you sign in to your account. If macOS asks for approval, choose **Open Login Items…** and allow MDisplay. Turn it off in MDisplay to unregister this copy. For consistent results keep a single copy in a stable location. If you move the app, reopen it from the new location and check the setting.

## Quick access

- Click the display icon in the **menu bar**. Drag a named slider to change just that display. The two sun buttons below control the whole assigned group. Click a display name to open its settings. The panel also includes Overview, Settings, preview recovery and Quit. Inside MDisplay, **⌘R** rescans displays.
- For **Control Center**, run MDisplay once, open Control Center, choose **Edit Controls**, find **MDisplay** and add its button. The user controls placement. The widget requests the same Settings window. Local extension discovery can vary with signing and app location.

## If the screen goes blank

Let the confirmation timer expire without clicking **Keep**. MDisplay tries to return to the previous mode. If a usable screen remains, you can also choose **Revert** from the preview or menu bar. If the picture does not return, use a working display to check **System Settings → Displays**, reconnect the affected display and check the input and picture controls on the monitor itself. Monitor adjustments can outlast the app.

[Back to MDisplay](../README.md)
