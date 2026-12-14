import SwiftUI

struct ContentView: View {
    @ObservedObject var store: DisplayStore
    @State private var columns: NavigationSplitViewVisibility = .automatic
    @State private var page = Page.output
    @State private var showingConnectionList = false

    private enum Page: String, CaseIterable { case output = "Output", details = "Details" }
    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            DisplayNavigation(store: store)
                .navigationSplitViewColumnWidth(min: 175, ideal: 210, max: 275)
        } detail: {
            detail
                .frame(minWidth: DisplayPaneMetrics.minimumWidth, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                .navigationTitle(store.showingSettings ? "Settings" : (store.overview ? "Overview" : "MDisplay"))
                .toolbar {
                    ToolbarItemGroup(placement: .navigation) {
                        Button("Back", systemImage: "chevron.backward") { store.travel(forward: false) }
                            .disabled(!store.canGoBack).help("Back (⌘[)")
                            .accessibilityIdentifier("navigate-back")
                        Button("Forward", systemImage: "chevron.forward") { store.travel(forward: true) }
                            .disabled(!store.canGoForward).help("Forward (⌘])")
                            .accessibilityIdentifier("navigate-forward")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        DisplayToolbarNavigation(store: store)
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button("Refresh Displays", systemImage: "arrow.clockwise") {
                            store.message = nil
                            store.rescan()
                        }.disabled(store.locked).help("Refresh displays (⌘R)")
                    }
                }
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: store.selection) { _, _ in page = .output }
        .onChange(of: store.overview) { _, _ in page = .output }
        .onChange(of: store.showingSettings) { _, _ in page = .output }
        .frame(minWidth: 710, minHeight: 480)
        .sheet(isPresented: Binding(get: { store.preview != nil }, set: { if !$0 { store.revert() } })) {
            DisplayConfirmation(store: store).interactiveDismissDisabled()
        }
    }

    @ViewBuilder private var detail: some View {
        if store.showingSettings {
            AppSettings(store: store, preferences: store.preferences, keys: store.keys)
        } else if store.overview {
            Overview(store: store, showingList: $showingConnectionList)
        } else if let display = store.selected {
            dashboard(display)
        } else {
            ContentUnavailableView {
                Label("No Displays Found", systemImage: "display")
            } description: {
                Text(store.message ?? "Connect a display and check again.")
            } actions: {
                Button("Refresh Displays") { store.rescan() }.disabled(store.locked)
            }
        }
    }

    private func dashboard(_ display: Display) -> some View {
        let editable = !display.builtIn || display.panelAvailable
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header(display, editable: editable)
                if !editable || page == .output {
                    BrightnessControl(store: store, display: display)
                        .displayGroup()
                        .disabled(store.locked)
                }
                Group {
                    if !editable {
                        VStack(alignment: .leading, spacing: 12) {
                            if let roles = DisplayRoleMenu(store.displays, for: display.id) {
                                DisplayRolePicker(store: store, menu: roles)
                            }
                            Text(display.mirrored ? "Extend the desktop to adjust the built-in screen independently." :
                                 "The built-in display is inactive or macOS hasn’t reported a restorable desktop.")
                                .fixedSize(horizontal: false, vertical: true)
                            OpenDisplaysButton(title: "Open Displays…", section: .displays)
                        }.displayGroup()
                        DisplayDetails(store: store, display: display)
                    } else if page == .details {
                        DisplayDetails(store: store, display: display)
                    } else if display.builtIn {
                        PanelControls(store: store, screen: display)
                    } else {
                        OutputControls(store: store, display: display, menu: store.outputMenu(for: display))
                        HStack(spacing: 10) {
                            Spacer()
                            MoreDisplayControls(nightShiftBlocked: store.displays.contains { $0.panel?.preset?.blocksNightShift == true })
                        }.disabled(store.hasOutputEdits)
                        AdvancedDDC(store: store, display: display).id(display.id)
                    }
                }.disabled(store.locked)
            }
            .frame(maxWidth: 660, alignment: .leading)
            .padding(.horizontal, 22).padding(.vertical, 20)
            .frame(maxWidth: .infinity)
        }
        .id(display.id)
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .top, spacing: 0) {
            if store.busy != nil || (store.preview == nil && (store.message != nil || store.hasOutputEdits)) {
                VStack(spacing: 10) {
                    DisplayFeedback(store: store)
                    if store.hasOutputEdits && !store.locked {
                        EditActionBar(store: store, display: display)
                    }
                }
                .frame(maxWidth: 660)
                .padding(.horizontal, 22).padding(.vertical, 11)
                .frame(maxWidth: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
                .overlay(alignment: .bottom) { Divider() }
            }
        }
    }

    private func header(_ display: Display, editable: Bool) -> some View {
        let ratio = min(2.4, max(0.56, display.current?.ratio ?? 1.6))
        let notebook = display.builtIn && store.computer.body.isNotebook
        let width = min(88, 52 * ratio)
        let name = display.navigationName(in: store.displays)
        let title = HStack(spacing: 15) {
            ScreenIllustration(laptop: notebook ? NotebookGeometry(mac: store.computer) : nil, active: !display.inactive || display.mirrored)
                .frame(width: notebook ? 98 : width, height: notebook ? 60 : width / ratio + 12)
                .frame(minWidth: 48)
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.title.bold())
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)
                Text(currentOutput(display))
                    .foregroundStyle(.supporting).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        let picker = Picker("Display controls", selection: $page) {
            ForEach(Page.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
        }
        .labelsHidden().pickerStyle(.segmented).fixedSize()
        .disabled(store.locked)
        .onChange(of: page) { _, _ in store.message = nil }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                title.fixedSize()
                Spacer(minLength: 0)
                if editable { picker }
            }
            VStack(alignment: .leading, spacing: 12) {
                title
                if editable { picker }
            }
        }
    }

    private func currentOutput(_ display: Display) -> String {
        if display.builtIn, let size = display.panelPixels {
            let refresh = display.current.map { " · " + display.panelRate($0, mac: store.computer) } ?? ""
            return "Native · " + size.label + refresh
        }
        if let link = display.link, link.now != nil {
            return "Current output · " + display.outputSummary + (link.currentRange.map { " · " + $0 } ?? "")
        }
        return display.current.map { "Desktop · " + $0.summary } ?? "Current mode unavailable"
    }
}

private struct DisplayDetails: View {
    @ObservedObject var store: DisplayStore
    let display: Display
    @State private var copied = false

    var body: some View {
        let limit = display.connectionLimit
        VStack(alignment: .leading, spacing: 16) {
            if let limit { ConnectionLimitDetails(limit: limit) }
            if let link = display.link {
                section("Connection") {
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
                            .foregroundStyle(.supporting).font(.callout)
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
                }
            }
            section("Display and Desktop") {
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
                LabeledContent("Render scale", value: display.current?.scaling ?? "Unknown")
                LabeledContent("Desktop refresh rate", value: display.adaptiveRate?.label ?? display.current?.rate ?? "Unknown")
                LabeledContent("Desktop modes", value: "\(display.choices.count)")
                if !display.id.simulated {
                    LabeledContent("Vendor / model", value: display.id.vendor == 0 ? "Unknown" : String(format: "%04X / %04X", display.id.vendor, display.id.model))
                }
            }
            section("Color and Video") {
                if !display.builtIn || display.profiles != nil {
                    LabeledContent("Color profile", value: display.profiles?.active.name ?? "Unknown")
                }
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
            }
            Text(display.builtIn ? "Backing pixels describe rendering. The panel’s native resolution stays fixed when you change text size." :
                 "Backing pixels describe rendering. Neither pixel count nor headroom confirms the cable format or whether HDR is on.")
                .foregroundStyle(.supporting).font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(copied ? "Copied" : "Copy Display Report", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(store.report(for: display), forType: .string)
                }
                Spacer()
                Text("Serial numbers excluded").foregroundStyle(.supporting).font(.callout)
            }
        }
        .labeledContentStyle(DisplayDetailRow())
        .textSelection(.enabled)
    }

    private func section<Fields: View>(_ title: String, @ViewBuilder fields: () -> Fields) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 11, content: fields)
                .displayGroup()
        }
    }
}

private struct DisplayDetailRow: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            configuration.label.foregroundStyle(.supporting).layoutPriority(1)
            Spacer(minLength: 0)
            configuration.content.multilineTextAlignment(.trailing)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

#if DEBUG
extension ContentView {
    init(hiddenSidebar store: DisplayStore) {
        self.init(store: store)
        _columns = State(initialValue: .detailOnly)
    }

    /// Start the offscreen preview on the same Details page as the segmented control.
    init(previewDetails store: DisplayStore) {
        self.init(store: store)
        _page = State(initialValue: .details)
    }
}
#endif
