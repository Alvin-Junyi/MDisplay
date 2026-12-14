import SwiftUI

/// Every external driver uses this page. Signal controls are independent
/// from the desktop picker so an absent color catalog never hides scaling.
struct OutputControls: View {
    @ObservedObject var store: DisplayStore
    let display: Display
    let menu: OutputMenu?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let roles = DisplayRoleMenu(store.displays, for: display.id) {
                DisplayRolePicker(store: store, menu: roles)
                Divider()
            }
            Group {
                if display.mirrored, let mirror = MirrorOutputOptions(store.displays, for: display.id) {
                    MirrorOutputControls(store: store, display: display, options: mirror)
                } else if let menu {
                    ResolutionControls(store: store, display: display, options: menu)
                        .disabled(store.stagedHDR != nil || (store.stagedFormat != nil && !store.canCombineLinkEdits))
                } else {
                    unavailable
                }
            }
            .disabled(store.pendingRole != nil)
        }
        .displayGroup()

        VStack(alignment: .leading, spacing: 12) {
            AppearanceControls(store: store, display: display)
            Divider()
            if let physical = menu?.physical, store.pendingOutput?.desktop == nil {
                SignalControls(store: store, display: display, options: physical)
            } else {
                ManagedSignalControls(store: store, display: display, otherHDRRate: menu?.otherManagedHDRRate)
            }
        }
        .displayGroup()
        .disabled(store.pendingRole != nil)
    }

    private var restriction: String {
        if display.mirrored {
            return display.placement?.source == nil
                ? "This screen supplies the shared desktop. Select a receiving display to change its output resolution when available."
                : "The source controls the shared desktop. macOS hasn’t exposed a separate, reversible resolution for this mirror."
        }
        return display.restriction ?? "macOS hasn’t reported a restorable mode for this connection."
    }

    private var unavailable: some View {
        VStack(alignment: .leading, spacing: 12) {
            OutputPickerRow(wide: display.adaptiveRate != nil,
                resolution: ReportedValue(title: "Resolution", value: display.link?.now?.outputSize.label)
                    .accessibilityIdentifier("resolution"),
                density: ReportedValue(title: "HiDPI", value: display.current.map { $0.hiDPI ? "On" : "Off" })
                    .accessibilityIdentifier("hidpi"),
                rate: ReportedValue(title: "Refresh rate", value: display.adaptiveRate?.label ?? display.current?.rate ?? display.link?.now?.rate)
                    .accessibilityIdentifier("refresh-rate"))
            if let mode = display.current, mode.valid {
                Text("Looks like " + mode.size).font(.callout.weight(.medium)).monospacedDigit()
            }
            Label(restriction, systemImage: "info.circle")
                .foregroundStyle(.supporting).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ReportedValue: View {
    let title: String
    let value: String?

    var body: some View {
        Picker(title, selection: .constant(0)) {
            Text(value ?? "Unavailable").tag(0)
        }.disabled(true)
    }
}

/// Preserve the same locations and labels when a driver only exposes
/// part of a display's configuration or when a mirror shares its zoom.
struct OutputPickerRow<R: View, Z: View, F: View>: View {
    let wide: Bool
    let resolution: R
    let density: Z
    let rate: F

    private var resolutionField: some View { field("Resolution", width: 139, picker: resolution) }
    private var zoomField: some View { field("HiDPI", width: 110, picker: density) }
    private var rateField: some View { field("Refresh rate", width: wide ? 190 : 111, picker: rate) }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 14) {
                resolutionField
                zoomField
                rateField
            }
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 16) { resolutionField; zoomField }
                rateField
            }
        }
    }

    private func field<Content: View>(_ title: String, width: CGFloat, picker: Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.callout.weight(.medium)).accessibilityHidden(true)
            picker.labelsHidden()
        }.frame(minWidth: width, maxWidth: .infinity, alignment: .leading)
    }
}

private struct ResolutionControls: View {
    @ObservedObject var store: DisplayStore
    @AppStorage(DisplayPresentation.listKey) private var showList = false
    let display: Display
    let options: OutputMenu

    private var selected: OutputTarget { options.selection }
    private var angle: DisplayRotation? { store.pendingOutput?.after.rotation ?? display.rotation }
    private var swap: Bool { display.rotation?.swapsAxes != angle?.swapsAxes }

    private func choose(_ target: OutputTarget?) {
        store.stageMenu(target, on: display.id)
    }

    var body: some View {
        let zoom = selected.zoom
        let equivalent = swap ? "\(zoom.height) × \(zoom.width)" : zoom.equivalent
        return VStack(alignment: .leading, spacing: 12) {
            OutputPickerRow(wide: options.rates.contains(where: \.variable),
                            resolution: resolution, density: density, rate: rate)
            HStack(alignment: .firstTextBaseline) {
                Text("Looks like " + equivalent).font(.headline).monospacedDigit()
                    .accessibilityIdentifier("desktop-equivalent")
                Spacer(minLength: 6)
                if let recommended = options.recommended, recommended != selected {
                    Button("Use Recommended") { choose(recommended) }
                        .buttonStyle(.link).font(.callout)
                        .help(recommended.summary)
                }
            }
            let previews = showList ? [] : options.previews
            if previews.count > 1 {
                ZoomStrip(choices: previews, selection: selected.zoom, swap: swap) { item in
                    choose(options.previewTarget(item))
                }
            } else if !options.zooms.contains(where: \.hiDPI) {
                Text("HiDPI isn’t available at this resolution.")
                    .font(.callout).foregroundStyle(.supporting)
            }
            if options.showsDesktopSizes {
                Text("Resolution shows desktop sizes. macOS manages the output signal.")
                    .font(.callout).foregroundStyle(.supporting).fixedSize(horizontal: false, vertical: true)
            }
            if let current = options.activeRate, !options.rates.contains(current),
               current.variable || selected.rate.hertz < current.hertz {
                Text("At this resolution and scale the refresh rate will change to " + selected.rate.label + ".")
                    .font(.callout).foregroundStyle(.supporting).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var resolution: some View {
        Picker("Resolution", selection: Binding(get: { options.size }, set: { choose(options.changingResolution($0)) })) {
            ForEach(options.resolutions, id: \.self) { size in Text(size.label).tag(size) }
        }
        .accessibilityIdentifier("resolution")
        .disabled(options.resolutions.count < 2)
        .help(options.showsDesktopSizes ? "Available macOS desktop sizes." : "The signal sent to the display, shown in landscape order.")
    }
    private var rate: some View {
        let variable = options.rates.filter(\.variable)
        let fixed = options.rates.filter { !$0.variable }
        return Picker("Refresh rate", selection: Binding(get: { selected.rate }, set: { choose(options.changingRate($0)) })) {
            ForEach(variable, id: \.self) { value in Text(value.label).tag(value) }
            if !variable.isEmpty && !fixed.isEmpty { Divider() }
            ForEach(fixed, id: \.self) { value in Text(value.label).tag(value) }
        }
        .accessibilityIdentifier("refresh-rate").disabled(options.rates.count < 2)
        .help(variable.isEmpty ? "Refresh rates for this resolution and scale." :
              "Variable lets the display adapt its refresh rate to the content.")
    }

    private var density: some View {
        let sizes = options.densityMenu
        return Picker("HiDPI", selection: Binding(get: { selected.zoom }, set: { choose(options.changingZoom($0)) })) {
            ForEach(sizes, id: \.self) { value in
                let duplicate = sizes.contains { $0 != value && $0.menuLabel == value.menuLabel }
                let equivalent = display.rotation?.swapsAxes == angle?.swapsAxes ?
                    value.equivalent : "\(value.height) × \(value.width)"
                // With no verified output reference the Mac may only give
                // a logical size. Avoid claiming this represents a 1× signal.
                let unverified = value.hiDPI && value.factor == 1 && options.showsDesktopSizes
                let label = duplicate ? value.menuLabel + " · " + equivalent : value.menuLabel
                Text(unverified ? "On · " + equivalent : label).tag(value)
            }
        }
        .disabled(sizes.count < 2).accessibilityIdentifier("hidpi")
        .help("Choose how large text and windows appear at this output resolution.")
    }
}

/// A picker always has a real alternative. A single value remains readable
/// even when the system controls it or the user has staged a timing change.
private struct ColorFormatRow: View {
    let selected: OutputFormat?
    let options: [OutputFormat]
    var otherHDRRates: [OutputSelection] = []
    let hint: String
    let choose: (OutputFormat) -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text("Color format")
            Spacer(minLength: 6)
            if let selected, options.count > 1 || !otherHDRRates.isEmpty, options.contains(selected) {
                Picker("Color format", selection: Binding(get: { selected }, set: choose)) {
                    ForEach(options) { value in Text(value.colorLabel).tag(value) }
                    if !otherHDRRates.isEmpty {
                        Section("HDR at another refresh rate") {
                            ForEach(otherHDRRates, id: \.self) { item in
                                Text(item.rate.label + " · " + item.signal.format.colorLabel)
                                    .tag(item.signal.format)
                            }
                        }
                    }
                }
                .labelsHidden().frame(maxWidth: 285, alignment: .trailing)
                .accessibilityIdentifier("signal-format")
                .help(otherHDRRates.isEmpty
                      ? "Change encoding, bit depth or range at this refresh rate. Apply to preview for 15 seconds."
                      : "Choices labeled with a refresh rate also change that rate. Apply to preview both settings for 15 seconds.")
            } else {
                Text(selected?.colorLabel ?? "Automatic (macOS)")
                    .multilineTextAlignment(.trailing).textSelection(.enabled)
                    .accessibilityIdentifier("signal-format")
                    .help(hint)
            }
        }
    }
}

private struct SignalControls: View {
    @ObservedObject var store: DisplayStore
    let display: Display
    let options: OutputOptions
    private var signal: SystemSignal { options.selection.signal }

    private func choose(_ target: OutputSelection?) {
        store.stageOutput(target, on: display.id)
    }

    var body: some View {
        let extra = store.pendingOutput == nil && store.formats?.display == display.id ? store.formats : nil
        let choices = ColorChoices(options, additional: extra)
        Group {
            ColorFormatRow(selected: store.stagedFormat ?? signal.format, options: choices.formats,
                           otherHDRRates: choices.otherHDRRates,
                           hint: "Only one format is available for this resolution, scale and refresh rate.") { format in
                if let value = choices.signals.first(where: { $0.format == format }) {
                    choose(options.changingFormat(value))
                } else if let pair = choices.otherHDRRates.first(where: { $0.signal.format == format }) {
                    choose(pair)
                } else {
                    store.stageFormat(format)
                }
            }
            if let first = choices.otherHDRRates.first {
                Text(choices.otherHDRRates.count == 1
                     ? "Another HDR format is available at " + first.rate.label + ". Choose it in Color format."
                     : "For more HDR formats, choose a different refresh rate in Color format.")
                    .font(.callout).foregroundStyle(.supporting).fixedSize(horizontal: false, vertical: true)
            } else if choices.formats.count == 1 && signal.hdr && !signal.dolby,
               let sdr = options.changingHDR(false), options.selecting(sdr).formats.count > 1 {
                Text("Only one HDR format is available at this resolution and scale. More formats are available in SDR.")
                    .font(.callout).foregroundStyle(.supporting).fixedSize(horizontal: false, vertical: true)
            }
            if signal != options.active.signal || store.stagedFormat != nil {
                let warning = formatWarning
                if !warning.isEmpty {
                    Text(warning).foregroundStyle(.supporting).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            RangeControl(title: "HDR", explanation: hdrHint, id: "hdr-output",
                         enabled: options.canSwitchHDR && store.stagedFormat == nil,
                         active: signal.hdr) { choose(options.changingHDR($0)) }
            RangeControl(title: "Dolby Vision", explanation: dolbyHint, id: "dolby-vision-output",
                         enabled: options.canSwitchDolby && store.stagedFormat == nil, active: signal.dolby) {
                store.stageDolby($0, on: display.id)
            }
        }
    }

    private var formatWarning: String {
        let current = options.active.signal.format
        let target = store.stagedFormat ?? signal.format
        var warnings = [String]()
        if store.stagedFormat.map({ display.link?.needsReview($0) == true }) ?? (display.link?.needsReview(signal) == true) {
            warnings.append("The driver flags this color depth for review.")
        }
        if !target.chroma.isEmpty && !target.fullDetail {
            warnings.append("Fine colored text may look softer.")
        }
        if !target.range.isEmpty, !current.range.isEmpty, target.range != current.range {
            warnings.append("Match the monitor’s range setting for accurate blacks.")
        }
        if target.bits < current.bits { warnings.append("Lower bit depth can make gradients less smooth.") }
        return warnings.joined(separator: " ")
    }

    private var hdrHint: String? {
        if signal.dolby { return "Dolby Vision uses HDR." }
        if !options.hasHDRControl { return "macOS hasn’t provided an HDR switch." }
        if !options.canSwitchHDR { return signal.hdr ? "Only HDR is available at this resolution." : "No HDR mode at this resolution." }
        if let next = options.changingHDR(!signal.hdr) {
            var changes = [String]()
            if next.rate != options.selection.rate { changes.append(next.rate.label) }
            if next.zoom != options.selection.zoom { changes.append(next.zoom.hiDPI ? next.zoom.label + " zoom" : "HiDPI off") }
            if !changes.isEmpty { return "Switching also sets " + changes.joined(separator: " and ") + "." }
        }
        return nil
    }

    private var dolbyHint: String? {
        if !options.hasDolbyConfig { return "No Dolby Vision configuration reported by this display." }
        if !options.canSwitchDolby { return "No reversible Dolby Vision mode at this resolution." }
        if signal.dolby { return "Uses the display’s Dolby Vision color and refresh settings." }
        guard let mode = options.changingDolby(true) else { return nil }
        let f = mode.signal.format
        if f.encoding == "LLDV" {
            return "Sets HDR, \(mode.signal.rate.label) and \(f.bits)-bit low-latency Dolby Vision."
        }
        let color = [f.encoding, f.chroma].filter { !$0.isEmpty }.joined(separator: " ")
        return "Sets HDR, \(mode.signal.rate.label) and \(color) at \(f.bits)-bit."
    }

}

/// Some drivers provide an independent HDR switch or a timing-specific
/// format list without exposing a writable set of physical signals.
private struct ManagedSignalControls: View {
    @ObservedObject var store: DisplayStore
    let display: Display
    let otherHDRRate: OutputRate?

    private var dolby: Bool { display.link?.currentRange == "Dolby Vision" }
    private var editingDesktop: Bool { store.pendingOutput != nil || store.manual != nil }
    private var catalog: OutputCatalog? {
        guard let value = store.formats, value.display == display.id, display.canUseColorCatalog,
              value.options.contains(value.active), display.restriction == nil else { return nil }
        return value
    }
    private var canSwitchHDR: Bool {
        display.hasIndependentHDR && !editingDesktop && store.stagedFormat == nil
    }
    private var hdrHint: String? {
        if dolby { return "Dolby Vision uses HDR." }
        if display.hdr == nil { return "macOS hasn’t provided an HDR switch." }
        if editingDesktop || store.stagedFormat != nil {
            return "Apply or revert the pending changes before adjusting HDR."
        }
        return canSwitchHDR ? nil : "No verified HDR change for this selection."
    }

    var body: some View {
        Group {
            let current = store.pendingMirror?.proposed.format ?? store.stagedFormat ?? catalog?.active ?? display.currentColor
            let choices = catalog == nil ? [] : store.colorsForDraft
            let pending = store.stagedHDR != nil || (editingDesktop && (!store.canCombineLinkEdits ||
                !choices.contains(where: { $0 == current })))
            ColorFormatRow(selected: current, options: pending ? [] : choices,
                           hint: "macOS hasn’t offered a reversible color change for this mode.", choose: store.stageFormat)
            if pending && catalog != nil {
                Text("Showing the current signal. Apply or revert to refresh color choices.")
                    .font(.callout).foregroundStyle(.supporting).fixedSize(horizontal: false, vertical: true)
            } else if current == nil && display.restriction == nil {
                Text("macOS hasn’t listed color choices for this mode. Press ⌘R to check again or try another refresh rate.")
                    .font(.callout).foregroundStyle(.supporting).fixedSize(horizontal: false, vertical: true)
            } else if !pending, display.hdrActive, catalog?.source == .windowServer, let otherHDRRate {
                Text("For more HDR formats, apply " + otherHDRRate.label + " first, then open Color format.")
                    .font(.callout).foregroundStyle(.supporting).fixedSize(horizontal: false, vertical: true)
            } else if display.hdrActive && canSwitchHDR && catalog?.options.count == 1,
                      let mode = display.current, let choices = display.link?.colorsByMode[mode.id],
                      choices.filter({ !$0.hdr }).count > 1 {
                Text("Turn off HDR for more color formats.").font(.callout).foregroundStyle(.supporting)
            }
            if let target = store.stagedFormat {
                Text(signalWarning(target)).foregroundStyle(.supporting).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            RangeControl(title: "HDR", explanation: hdrHint, id: "hdr-output",
                         enabled: canSwitchHDR, active: store.stagedHDR ?? display.hdrActive, set: store.stageHDR)
            RangeControl(title: "Dolby Vision", explanation: "A verified display configuration and compatible signal are required.",
                         id: "dolby-vision-output", enabled: false, active: dolby) { _ in }
        }
    }

    private func signalWarning(_ target: OutputFormat) -> String {
        var lines = [String]()
        if store.selected?.link?.needsReview(target) == true {
            lines.append("The driver flags some formats at this depth. The screen may briefly go dark.")
        }
        if !target.fullDetail { lines.append("Fine colored text can look softer.") }
        if let current = store.formats?.active {
            if target.range != current.range {
                lines.append("Match the monitor’s range setting to avoid crushed or washed-out blacks.")
            }
            if target.bits < current.bits { lines.append("Lower bit depth can make gradients less smooth.") }
        }
        if store.manual != nil || store.pendingOutput?.desktop != nil {
            lines.append("The display and color changes will preview together.")
        }
        if lines.isEmpty { return "Apply to preview this format for 15 seconds." }
        return lines.joined(separator: " ")
    }
}

struct AppearanceControls: View {
    @ObservedObject var store: DisplayStore
    let display: Display

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Rotation")
                Spacer()
                if let current = display.rotation {
                    Picker("Rotation", selection: Binding(get: { store.pendingOutput?.after.rotation ?? current },
                                                          set: { store.stageAppearance(rotation: $0, on: display.id) })) {
                        ForEach(DisplayRotation.allCases, id: \.self) { angle in Text(angle.label).tag(angle) }
                    }
                    .labelsHidden().frame(width: 148, alignment: .trailing).disabled(!display.rotatable)
                    .accessibilityIdentifier("display-rotation")
                } else { Text("Unavailable").foregroundStyle(.supporting) }
            }
            HStack {
                Text("Color profile")
                Spacer(minLength: 9)
                if let profiles = display.profiles {
                    Picker("Color profile", selection: Binding(get: { store.pendingOutput?.after.profile ?? profiles.active },
                                                              set: { store.stageAppearance(profile: $0, on: display.id) })) {
                        ForEach(profiles.options) { value in
                            if value.factory, profiles.options.count > 1 { Divider() }
                            Text(value.name).tag(value)
                        }
                    }
                    .labelsHidden().frame(maxWidth: 285, alignment: .trailing)
                    .disabled(profiles.options.count < 2).accessibilityIdentifier("color-profile")
                    .help("ColorSync profile for this display. Select the monitor’s own profile to restore its default.")
                } else { Text("Unavailable").foregroundStyle(.supporting) }
            }
        }
        .disabled(display.restriction != nil || store.manual != nil || store.stagedFormat != nil || store.stagedHDR != nil)
    }
}

struct RangeControl: View {
    let title: String
    let explanation: String?
    let id: String
    let enabled: Bool
    let active: Bool
    let set: (Bool) -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                if let explanation {
                    Text(explanation).font(.callout).foregroundStyle(.supporting)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            Toggle(title, isOn: Binding(get: { active }, set: set))
                .labelsHidden().toggleStyle(.switch).disabled(!enabled)
                .accessibilityIdentifier(id).accessibilityHint(explanation ?? "")
        }
    }
}

/// Each thumbnail stands for a real mode. Only the sample window changes
/// size, so the same amount of text remains visible at both ends of the scale.
struct ZoomStrip: View {
    let choices: [DesktopZoom]
    let selection: DesktopZoom
    let swap: Bool
    let choose: (DesktopZoom) -> Void
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @State private var hovered: DesktopZoom?

    var body: some View {
        VStack(spacing: 7) {
            HStack(spacing: 8) {
                ForEach(choices, id: \.self) { zoom in
                    if zoom != choices.first { Spacer(minLength: 0) }
                    let active = zoom == selection
                    let equivalent = swap ? "\(zoom.height) × \(zoom.width)" : zoom.equivalent
                    let label = (zoom.hiDPI ? zoom.label : "HiDPI off") + " · Looks like " + equivalent
                    Button { choose(zoom) } label: {
                        miniature(zoom, selected: active)
                            .frame(minWidth: 46, maxWidth: 98)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { inside in hovered = inside ? zoom : nil }
                    .help(label)
                    .accessibilityLabel(label)
                    .accessibilityAddTraits(active ? [.isSelected] : [])
                    .accessibilityIdentifier("preview-\(zoom.width)-\(zoom.height)-\(zoom.hiDPI)")
                }
            }
            HStack {
                Text("Larger Text")
                Spacer(minLength: 4)
                if let hovered {
                    let size = swap ? "\(hovered.height) × \(hovered.width)" : hovered.equivalent
                    Text(size).monospacedDigit().lineLimit(1).accessibilityHidden(true)
                    Spacer(minLength: 4)
                }
                Text("More Space")
            }.font(.callout).foregroundStyle(.supporting)
        }
    }

    private func miniature(_ zoom: DesktopZoom, selected: Bool) -> some View {
        let outline = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let amount = min(1, max(0, (zoom.factor - 1) / 1.65))
        let highlighted = hovered == zoom || contrast == .increased
        return Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            let shape = Path(roundedRect: rect, cornerRadius: 6, style: .continuous)
            DisplayArtwork.paint(shape, in: context, builtIn: true)
            let w = size.width * (0.51 + 0.36 * amount)
            let h = size.height * (0.55 + 0.32 * amount)
            let window = CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
            let frame = Path(roundedRect: window, cornerRadius: 3, style: .continuous)
            let paper = scheme == .dark ? Color(white: 0.18) : .white
            context.fill(frame, with: .color(paper))
            context.stroke(frame, with: .color(.primary.opacity(0.25)), lineWidth: 0.6)
            let dot = min(w / 10, h * 0.09)
            for (index, color) in [Color.red, .yellow, .green].enumerated() {
                let origin = CGPoint(x: window.minX + dot * (1 + CGFloat(index) * 1.6), y: window.minY + dot * 0.85)
                context.fill(Path(ellipseIn: CGRect(origin: origin, size: CGSize(width: dot, height: dot))),
                             with: .color(color))
            }
            let bar = CGRect(x: window.minX, y: window.minY + h * 0.25, width: w, height: 0.6)
            context.fill(Path(bar), with: .color(.primary.opacity(0.18)))
            let sample = Text("Aa").font(.system(size: min(h * 0.54, w * 0.58), weight: .medium))
            context.draw(sample, at: CGPoint(x: window.midX, y: window.minY + h * 0.61))
        }
        .frame(height: 52)
        .padding(4)
        .overlay {
            if selected {
                outline.strokeBorder(Color.accentColor, lineWidth: contrast == .increased ? 3.5 : 2.5)
            } else if highlighted {
                outline.strokeBorder(Color.primary.opacity(0.58), lineWidth: 1.5)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if selected {
                Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette)
                    .foregroundStyle(Color.white, Color.accentColor)
                    .font(.title3.weight(.semibold))
                    .background(Circle().fill(.white).padding(-1))
                    .offset(x: 2, y: 1)
            }
        }
        .accessibilityHidden(true)
    }
}
