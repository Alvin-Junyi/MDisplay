import SwiftUI

struct ContentView: View {
    @ObservedObject var store: DisplayStore
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var page = Page.output
    @State private var copied = false

    private enum Page: String, CaseIterable { case output = "Output", details = "Details" }
    var body: some View {
        GeometryReader { available in
            HStack(spacing: 0) {
                DisplayNavigation(store: store) { id in
                    store.select(id)
                    page = .output
                }
                .frame(width: 209)
                .background(.bar)
                Divider()
                detail.frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            }
            .frame(width: available.size.width, height: available.size.height)
        }
        .navigationTitle(store.showingSettings ? "Settings" : (store.overview ? "Overview" : "MDisplay"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh Displays", systemImage: "arrow.clockwise") {
                    store.message = nil
                    store.rescan()
                }.disabled(store.locked).help("Refresh displays (⌘R)").keyboardShortcut("r")
            }
        }
        .onChange(of: store.selection) { _, _ in page = .output; copied = false }
        .onChange(of: store.overview) { _, _ in page = .output }
        .frame(minWidth: 710, minHeight: 480)
        .sheet(isPresented: Binding(get: { store.preview != nil }, set: { if !$0 { store.revert() } })) {
            DisplayConfirmation(store: store).interactiveDismissDisabled()
        }
    }

    @ViewBuilder private var detail: some View {
        if store.showingSettings {
            AppSettings(store: store, preferences: store.preferences, keys: store.keys)
        } else if store.overview {
            ScrollView {
                Overview(store: store).containerRelativeFrame(.vertical)
            }
            .scrollBounceBehavior(.basedOnSize)
        } else if let display = store.selected {
            dashboard(display)
        } else {
            ContentUnavailableView("No displays found", systemImage: "display",
                                   description: Text(store.message ?? "Connect a display or refresh."))
        }
    }

    private func dashboard(_ display: Display) -> some View {
        let roles = DisplayRoleMenu(store.displays, for: display.id)
        let editable = !display.builtIn || display.panelAvailable
        let editing = page == .output || !editable
        return ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                header(display)
                if editable {
                    Picker("Display controls", selection: $page) {
                        ForEach(Page.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
                    }
                    .labelsHidden().pickerStyle(.segmented).disabled(store.locked)
                    .onChange(of: page) { _, _ in store.message = nil; copied = false }
                }
                if editing, let roles {
                    DisplayRolePicker(store: store, menu: roles).disabled(store.locked)
                }
                if !editable {
                    BrightnessControl(store: store, display: display).disabled(store.locked)
                    Divider()
                    Text(display.mirrored ? "Extend the desktop to adjust the built-in screen independently." :
                         "The built-in display is inactive or macOS hasn’t reported a restorable desktop.")
                        .foregroundStyle(.secondary)
                    OpenDisplaysButton(title: "Open Displays…", section: .displays).disabled(store.locked)
                    details(display)
                } else {
                    Group {
                        switch page {
                        case .output:
                            if display.builtIn {
                                PanelControls(store: store, screen: display)
                            } else {
                                output(display)
                            }
                        case .details: details(display)
                        }
                    }.disabled(store.locked)
                }
            }
            .frame(maxWidth: 650, alignment: .leading)
            .padding(.horizontal, 26).padding(.vertical, 18)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                if let busy = store.busy {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(busy).foregroundStyle(.secondary)
                        Spacer()
                    }.padding(.horizontal, 22).padding(.vertical, 12)
                } else if store.preview == nil {
                    if let message = store.message {
                        HStack {
                            Label(message, systemImage: "info.circle").textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button("Dismiss", systemImage: "xmark.circle") { store.message = nil }
                                .labelStyle(.iconOnly).buttonStyle(.plain)
                        }.padding(.horizontal, 22).padding(.vertical, 9)
                    }
                    if editing && (editable || roles != nil) {
                        EditActionBar(store: store, display: display)
                    }
                }
            }
            .frame(minWidth: 398, maxWidth: .infinity)
            .background {
                if reduceTransparency { Color(nsColor: .windowBackgroundColor) }
                else { Rectangle().fill(.bar) }
            }
        }
    }

    private func header(_ display: Display) -> some View {
        HStack(spacing: 18) {
            let ratio = min(2.4,max(0.56,display.current?.ratio ?? 1.6))
            let width = min(82,52*ratio)
            if display.builtIn && store.computer.body.isNotebook {
                Image(systemName: "laptopcomputer").resizable().scaledToFit()
                    .fontWeight(.ultraLight).foregroundStyle(.secondary)
                    .frame(width: 84, height: 57).accessibilityHidden(true)
            } else {
                MonitorOutline().stroke(.secondary, style: StrokeStyle(lineWidth: 1.45, lineJoin: .round))
                    .frame(width: width, height: width/ratio + 12).frame(width: 84).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(display.name).font(.title2.bold()).lineLimit(2).textSelection(.enabled).help(display.name)
                if display.builtIn, let size = display.panelPixels {
                    let refresh = display.current.map { " · " + display.panelRate($0, mac: store.computer) } ?? ""
                    Text("Native · " + size.label + refresh)
                        .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                } else if let link = display.link, link.now != nil {
                    let range = link.currentRange.map { " · " + $0 } ?? ""
                    Text("Current output · " + display.outputSummary + range)
                        .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                } else {
                    Text(display.current.map { "Desktop · " + $0.summary } ?? "Current mode unavailable")
                        .foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
    }

    @ViewBuilder private func output(_ display: Display) -> some View {
        OutputControls(store: store, display: display, menu: store.outputMenu(for: display))
            .disabled(store.pendingRole != nil)
        Divider()
        BrightnessControl(store: store, display: display)
        Divider()
        HStack {
            Spacer()
            MoreDisplayControls(nightShiftBlocked: store.displays.contains { $0.panel?.preset?.blocksNightShift == true })
        }.disabled(store.hasOutputEdits)
        Divider()
        AdvancedDDC(store: store, display: display).id(display.id)
    }

    private func details(_ display: Display) -> some View {
        let limit = display.connectionLimit
        return VStack(alignment: .leading, spacing: 11) {
            if let limit { ConnectionLimitDetails(limit: limit) }
            if let link = display.link {
                LabeledContent("Port", value: link.port.map { $0.name + " · " + $0.position } ?? "Unknown")
                LabeledContent("Output timing", value: link.now?.label ?? "Unknown")
                if let signal = display.currentColor {
                    LabeledContent("Current signal", value: signal.label)
                } else if let range = link.currentRange {
                    LabeledContent("Reported signal range", value: range)
                }
                if !link.reportedRanges.isEmpty {
                    LabeledContent("Ranges across listed modes", value: link.reportedRanges.sorted().joined(separator: " · "))
                }
                if link.advertised?.dolbyVideoBlock == true || link.reportedRanges.contains("Dolby Vision") {
                    Text(link.advertised?.dolbyConfiguration == true
                        ? "Dolby Vision configuration found. Check the monitor’s status during playback to confirm reception."
                        : "Dolby Vision is listed, but a complete monitor configuration couldn’t be verified.")
                        .foregroundStyle(.secondary).font(.callout)
                }
                if let route = link.route { LabeledContent("Connection", value: route) }
                if let linkSpeed = link.driverRate { LabeledContent("Upstream link", value: linkSpeed) }
                if let forum = link.advertised?.hdmiForum { LabeledContent("HDMI capabilities", value: forum.label) }
                if limit == nil {
                    if let advertised = link.advertisedTiming {
                        LabeledContent("Advertised timing", value: advertised.label)
                    }
                    LabeledContent("Maximum on this connection", value: link.reportedMaximum?.label ?? "Unknown")
                }
                if let bits = link.depth { LabeledContent("Maximum depth across modes", value: "\(bits) bits per channel") }
                Divider()
            }
            LabeledContent("Reported size", value: display.diagonal.map { String(format: "%.1f inches", $0) } ?? "Unknown")
            LabeledContent("Desktop size", value: display.current?.size ?? "Unknown")
            LabeledContent("Backing pixels", value: display.current.map { "\($0.pixelsWide) × \($0.pixelsHigh)" } ?? "Unknown")
            if let current = display.current, let signal = display.verifiedSignal {
                LabeledContent("Desktop zoom", value: OutputSelection(mode: current, signal: signal).zoom.label)
            } else if let current = display.current, let now = display.link?.now, current.valid {
                let zoom = DesktopSelection(mode: current, size: now.outputSize, timing: now).zoom
                LabeledContent("Desktop zoom", value: zoom.label)
            }
            if display.builtIn {
                if let size = display.panelPixels { LabeledContent("Native resolution", value: size.label) }
                if let preset = display.panel?.preset { LabeledContent("Preset", value: preset.name) }
                if let auto = display.panel?.automatic { LabeledContent("Automatic brightness", value: auto ? "On" : "Off") }
                if let tone = display.panel?.trueTone { LabeledContent("True Tone", value: tone ? "On" : "Off") }
            } else {
                LabeledContent("Rotation", value: display.rotation?.label ?? "Unknown")
            }
            if !display.builtIn || display.profiles != nil {
                LabeledContent("Color profile", value: display.profiles?.active.name ?? "Unknown")
            }
            LabeledContent("Render scale", value: display.current?.scaling ?? "Unknown")
            LabeledContent("Desktop refresh rate", value: display.adaptiveRate?.label ?? display.current?.rate ?? "Unknown")
            LabeledContent("Desktop modes", value: "\(display.choices.count)")
            if !display.builtIn {
                LabeledContent("HDR switch", value: display.hdr.map { $0 ? "On" : "Off" } ?? "Unavailable")
                if display.currentColor == nil {
                    let color = display.canUseColorCatalog ? store.formats?.active.label : nil
                    LabeledContent("Color format", value: color ?? "Automatic (macOS)")
                }
                if let capabilities = display.link?.advertised ?? store.capabilities {
                    LabeledContent("Advertised color", value: capabilities.colorSummary)
                    LabeledContent("Advertised video", value: capabilities.videoSummary)
                } else if display.canConfigure {
                    Button("Read monitor capabilities") { Task { await store.inspectFormats() } }
                        .disabled(store.hasOutputEdits)
                }
            }
            LabeledContent("Potential EDR headroom", value: display.headroom.map { String(format: "%.2f×", $0) } ?? "Unknown")
            if !display.id.simulated {
                LabeledContent("Vendor / model", value: display.id.vendor == 0 ? "Unknown" : String(format: "%04X / %04X", display.id.vendor, display.id.model))
            }
            Text(display.builtIn ? "Backing pixels describe rendering. The panel’s native resolution stays fixed when you change text size." :
                 "Backing pixels describe rendering. Neither pixel count nor headroom confirms the cable format or whether HDR is on.")
                .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(copied ? "Copied" : "Copy display report", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(store.report(for: display), forType: .string)
                }
                Spacer()
                Text("Serial numbers excluded").foregroundStyle(.secondary).font(.caption)
            }
        }
        .labeledContentStyle(DisplayDetailRow())
        .padding(.top, 6).textSelection(.enabled)
    }
}

private struct DisplayDetailRow: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            configuration.label.foregroundStyle(.secondary).layoutPriority(1)
            Spacer(minLength: 0)
            configuration.content.multilineTextAlignment(.trailing)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

#if DEBUG
extension ContentView {
    /// Start the offscreen preview on the same Details page as the segmented control.
    init(previewDetails store: DisplayStore) {
        self.init(store: store)
        _page = State(initialValue: .details)
    }
}
#endif
