import SwiftUI

struct AppSettings: View {
    @ObservedObject var store: DisplayStore
    @ObservedObject var preferences: DisplayPreferences
    @ObservedObject var keys: BrightnessKeys
    @State private var confirmRemoval: RememberedDisplay?
    @State private var showIndicator = false
    @State private var saveResult: String?
    private var connectedIDs: Set<String> { Set(store.displays.compactMap(FirstConnection.fingerprint)) }
    private func name(_ record: RememberedDisplay) -> String {
        if !preferences.isAmbiguous(record.id),
           let current = store.displays.first(where: { FirstConnection.fingerprint($0) == record.id }) {
            return current.navigationName(in: store.displays)
        }
        let same = preferences.records.filter { $0.name == record.name }
        if same.count > 1, let index = same.firstIndex(of: record) { return record.name + " · \(index+1)" }
        return record.name
    }

    var body: some View {
        Form {
            GeneralSettingsSection(appearance: $preferences.appearance)
            Section {
                Picker("Brightness keys", selection: $preferences.route) {
                    ForEach(BrightnessRoute.allCases) { value in Text(value.rawValue).tag(value) }
                }
                if preferences.route == .custom {
                    combination
                }
                let targets = store.displays.filter(preferences.isTarget)
                let active = targets.filter { store.levels[$0.id].blocked == nil }
                if preferences.route == .custom && preferences.custom.isEmpty {
                    Text("Choose at least one display. Until then, macOS handles the brightness keys.")
                        .foregroundStyle(.supporting).fixedSize(horizontal: false, vertical: true)
                } else if active.isEmpty && preferences.needsCustomKeys {
                    Label(targets.first.flatMap { store.levels[$0.id].blocked } ??
                          "No assigned display is available. Reconnect it or change the assignment.",
                          systemImage: "exclamationmark.circle").foregroundStyle(.supporting)
                } else if !active.isEmpty && preferences.route != .internalOnly && preferences.route != .custom {
                    Text("Controls " + active.map { $0.navigationName(in: store.displays) }.joined(separator: ", "))
                        .font(.callout).foregroundStyle(.supporting).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button("Dimmer", systemImage: "sun.min") { keys.step(-1) }
                        .keyboardShortcut(preferences.shortcut == .off ?
                            KeyboardShortcut(.downArrow, modifiers: [.command, .option]) : nil)
                    Button("Brighter", systemImage: "sun.max") { keys.step(1) }
                        .keyboardShortcut(preferences.shortcut == .off ?
                            KeyboardShortcut(.upArrow, modifiers: [.command, .option]) : nil)
                    Spacer()
                    if let result = keys.lastPress {
                        Text(result).font(.callout).foregroundStyle(.supporting).lineLimit(2)
                    }
                }.disabled(store.locked || active.isEmpty)
                if preferences.needsCustomKeys {
                    keySetup
                } else if preferences.route != .custom || !preferences.custom.isEmpty {
                    Text(store.displays.contains(where: \.builtIn) ?
                         "macOS controls the built-in display and shows its usual brightness indicator." :
                         "macOS handles brightness keys by default. Choose an external display above to control it with MDisplay.")
                        .foregroundStyle(.supporting).fixedSize(horizontal: false, vertical: true)
                    if let status = keys.status { Text(status).foregroundStyle(.supporting) }
                }
                Picker("Global shortcuts", selection: Binding(get: { preferences.shortcut },
                                                             set: { keys.assignShortcut($0) })) {
                    ForEach(BrightnessShortcutPair.allCases, id: \.self) { pair in
                        Text(pair.title).tag(pair)
                    }
                }
                .help("Optionally assign a shortcut pair to dim and brighten the selected displays from any app.")
                if let issue = keys.shortcutIssue {
                    Text(issue).foregroundStyle(.supporting).fixedSize(horizontal: false, vertical: true)
                    if preferences.shortcut != .off {
                        Button("Retry Shortcuts") { keys.assignShortcut(preferences.shortcut) }
                    }
                } else if preferences.shortcut != .off {
                    Text("Down dims and Up brightens the assigned displays in any app. These shortcuts work without Accessibility.")
                        .font(.callout).foregroundStyle(.supporting).fixedSize(horizontal: false, vertical: true)
                }
                DisclosureGroup("Preview the external brightness indicator", isExpanded: $showIndicator) {
                    let external = store.displays.first { !$0.builtIn }?.navigationName(in: store.displays) ?? preferences.records.first?.name ?? "External display"
                    Toggle("Show display name", isOn: $preferences.showIndicatorNames)
                    IndicatorSample(name: preferences.showIndicatorNames ? external : nil)
                        .frame(width: BrightnessHUDLayout.size.width, height: BrightnessHUDLayout.size.height)
                        .padding(.vertical, 7)
                    Text("Hover and drag to try the slider. This preview won’t change your display.")
                        .font(.callout).foregroundStyle(.supporting).fixedSize(horizontal: false, vertical: true)
                }
            } header: { Label("Keyboard", systemImage: "keyboard") }
            Section {
                if store.displays.contains(where: \.builtIn) || store.computer.body.isNotebook || store.computer.body == .iMac {
                    RangeEditor(title: "Built-in display", bounds: $preferences.internalLimits)
                }
                ForEach(preferences.records) { record in
                    RangeEditor(title: name(record), bounds: Binding(
                        get: { preferences.records.first { $0.id == record.id }?.limits ?? record.limits },
                        set: { preferences.setLimits($0, external: record.id) }))
                }
                if preferences.records.isEmpty && !store.displays.contains(where: \.builtIn) {
                    Text("Connect a monitor to calibrate its brightness.").foregroundStyle(.supporting)
                }
            } header: { Label("Brightness Calibration", systemImage: "sun.max") } footer: {
                Text("Drag the handles or use the arrows to set limits. These apply only to MDisplay. Other apps and automatic brightness can still change the screen.")
            }
            Section {
                Toggle("Preview the best setup on first connection", isOn: $store.autoSetup)
                Toggle("Remember display settings", isOn: $preferences.remember)
                Text("New connections start with a 15-second preview. Remembered screens can restore accepted changes when reconnected. If you open MDisplay with a screen already attached, it stays as it is.")
                    .font(.callout).foregroundStyle(.supporting).fixedSize(horizontal: false, vertical: true)
            } header: { Label("Connections", systemImage: "cable.connector") }
            Section {
                if preferences.records.isEmpty {
                    Text("External displays will appear here when connected.").foregroundStyle(.supporting)
                }
                if let saveResult { Text(saveResult).foregroundStyle(.supporting) }
                ForEach(preferences.records) { item in
                    let online = connectedIDs.contains(item.id)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Image(systemName: "display")
                            Text(name(item)).fontWeight(.medium)
                            Spacer()
                            Text(online ? "Connected" : "Offline").foregroundStyle(.supporting).font(.caption)
                        }
                        Text(item.summary).font(.callout).foregroundStyle(.supporting).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Toggle("Remember", isOn: Binding(get: { item.remember },
                                set: { preferences.setRemember($0, for: item.id) }))
                                .disabled(!preferences.remember)
                            Spacer()
                            if let live = store.displays.first(where: { FirstConnection.fingerprint($0) == item.id }) {
                                Button("Save Current") {
                                    saveResult = store.saveCurrent(live.id) ? "Saved the current setup for \(name(item))." :
                                        "The connection changed. Refresh before saving."
                                }
                                .disabled(!item.remember || !preferences.remember || live.restriction != nil ||
                                          preferences.record(live) == nil)
                                if preferences.saved(live) != nil {
                                    Button("Restore…") {
                                        store.select(live.id)
                                        store.resumeSettings(item, on: live.id)
                                    }.disabled(live.restriction != nil)
                                }
                            } else {
                                Button("Forget…", role: .destructive) { confirmRemoval = item }
                            }
                        }
                    }.padding(.vertical, 4)
                }
            } header: { Label("Display History", systemImage: "clock.arrow.circlepath") } footer: {
                Text("Turning off Remember pauses saving and restoring. Forget removes an offline display, including its calibration. These preferences stay on this Mac.")
            }
        }
        .formStyle(.grouped)
        .onAppear { keys.recheckIfNeeded() }
        .task(id: preferences.needsCustomKeys) {
            guard preferences.needsCustomKeys else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                keys.recheckIfNeeded()
            }
        }
        .confirmationDialog("Forget this display?", isPresented: Binding(get: { confirmRemoval != nil },
                                                set: { if !$0 { confirmRemoval = nil } }), presenting: confirmRemoval) { item in
            Button("Forget " + name(item), role: .destructive) { store.forget(item.id) }
        } message: { _ in Text("This removes its saved settings and brightness range from this Mac.") }
    }

    private var keySetup: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let status = keys.status {
                Text(status).fixedSize(horizontal: false, vertical: true)
            }
            if keys.needsPermission {
                HStack {
                    Button("Allow Accessibility…") { keys.requestAccess() }.buttonStyle(.borderedProminent)
                    Button("Check Again") { keys.update() }
                }
                Text("MDisplay filters only brightness events. Dimmer and Brighter work without permission.")
                    .font(.callout).foregroundStyle(.supporting)
                DisclosureGroup("Accessibility Help") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("In Privacy & Security → Accessibility, enable this copy of MDisplay. Return here and choose Check Again.")
                            .fixedSize(horizontal: false, vertical: true)
                        HStack {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                Link("Open Accessibility Settings", destination: url)
                            }
                            Spacer()
                            Button("Show App in Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                            }.buttonStyle(.link)
                        }
                    }.font(.callout).padding(.top, 4)
                }
            } else if keys.enabled {
                Label("Custom brightness keys active", systemImage: "checkmark.circle.fill")
                Text("If F1 and F2 are function keys, hold Fn to adjust brightness.")
                    .font(.callout).foregroundStyle(.supporting)
            } else {
                Button("Reconnect Brightness Keys") { keys.update() }
            }
            if preferences.route == .sync {
                Text("The built-in screen sets the position within each display’s own range.")
                    .font(.callout).foregroundStyle(.supporting)
            }
        }.padding(.vertical, 3)
    }

    private var combination: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Choose displays").font(.callout.weight(.medium)).foregroundStyle(.supporting)
            let panel = store.displays.first(where: \.builtIn)
            if panel != nil || store.computer.body.isNotebook || store.computer.body == .iMac || preferences.custom.builtIn {
                Toggle(isOn: $preferences.custom.builtIn) {
                    Label(panel?.name ?? "Built-in display · Offline", systemImage: store.computer.body == .iMac ? "desktopcomputer" : "laptopcomputer")
                }.accessibilityIdentifier("combination-built-in")
            }
            ForEach(preferences.records.sorted { connectedIDs.contains($0.id) && !connectedIDs.contains($1.id) }) { item in
                let ambiguous = preferences.isAmbiguous(item.id)
                let included = preferences.custom.external.contains(item.id)
                let status = ambiguous ? " · Cannot distinguish displays" : (connectedIDs.contains(item.id) ? "" : " · Offline")
                Toggle(isOn: Binding(get: { preferences.custom.external.contains(item.id) },
                                     set: { preferences.selectExternal(item.id, included: $0) })) {
                    Label(name(item) + status, systemImage: "display").lineLimit(2)
                }
                .disabled(ambiguous && !included)
                .accessibilityIdentifier("combination-external")
            }
            if preferences.records.isEmpty {
                Text("Connect an external display to add it here.").font(.callout).foregroundStyle(.supporting)
            } else if !preferences.custom.isEmpty {
                Text("Each selected display moves one step within its own brightness range.")
                    .font(.callout).foregroundStyle(.supporting).fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.checkbox)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 3)
    }
}

struct RangeEditor: View {
    let title: String
    @Binding var bounds: BrightnessRange
    @State private var dragging: Handle?
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    @Environment(\.colorSchemeContrast) private var contrast
    enum Handle {
        case low, high

        func allowed(in bounds: BrightnessRange) -> ClosedRange<Double> {
            self == .low ? 0...(bounds.upper - 1) : (bounds.lower + 1)...100
        }

        func moving(to value: Double, in bounds: BrightnessRange) -> BrightnessRange {
            guard value.isFinite else { return bounds }
            let range = allowed(in: bounds)
            let clamped = max(range.lowerBound, min(range.upperBound, value.rounded()))
            return self == .low ? BrightnessRange(lower: clamped, upper: bounds.upper)
                                : BrightnessRange(lower: bounds.lower, upper: clamped)
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text(title).fontWeight(.medium).lineLimit(2).truncationMode(.middle).help(title)
                Spacer()
                Button("Reset") { bounds = BrightnessRange() }
                    .buttonStyle(.link).disabled(bounds == BrightnessRange()).accessibilityLabel("Reset \(title) limits")
            }
            GeometryReader { geo in
                let span = max(1, geo.size.width - 20)
                let low = 10 + span * bounds.lower / 100
                let high = 10 + span * bounds.upper / 100
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary).frame(height: 5).padding(.horizontal, 10)
                    Capsule().fill(Color.accentColor).frame(width: max(1,high-low), height: 5).offset(x: low)
                    thumb(.low).position(x: low, y: 14)
                    thumb(.high).position(x: high, y: 14)
                }.frame(height: 28)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { drag in
                        let middle = (low+high)/2
                        let handle = dragging ?? (drag.startLocation.x <= middle ? Handle.low : .high)
                        dragging = handle
                        let value = ((drag.location.x-10)/span*100).rounded()
                        move(handle, to: value)
                    }.onEnded { _ in dragging = nil })
            }.frame(height: 28)
            HStack {
                endpoint(.low)
                Spacer()
                endpoint(.high)
            }
            .font(.callout).monospacedDigit()
        }.padding(.vertical, 4)
    }

    /// Closely spaced handles can overlap. The native steppers keep both
    /// endpoints independently adjustable, including with the keyboard.
    private func endpoint(_ which: Handle) -> some View {
        let minimum = which == .low
        let value = minimum ? bounds.lower : bounds.upper
        let range = which.allowed(in: bounds)
        let description = minimum ? "Minimum" : "Maximum"
        return HStack(spacing: 6) {
            Text(description).foregroundStyle(.supporting).accessibilityHidden(true)
            Text("\(Int(value))%").frame(minWidth: 34, alignment: .trailing).accessibilityHidden(true)
            Stepper(description, value: Binding(get: { minimum ? bounds.lower : bounds.upper },
                                                 set: { move(which, to: $0) }), in: range, step: 1)
                .labelsHidden()
                .accessibilityLabel("\(title) \(description.lowercased()) brightness")
                .accessibilityValue("\(Int(value)) percent")
        }
    }

    private func thumb(_ which: Handle) -> some View {
        let value = which == .low ? bounds.lower : bounds.upper
        // Match the light knob of a native NSSlider in either appearance.
        return Circle().fill(.white)
            .overlay {
                Circle().strokeBorder(.black.opacity(contrast == .increased ? 0.85 : 0.46),
                                      lineWidth: contrast == .increased ? 1.5 : 1)
            }
            .overlay {
                if differentiate || dragging == which {
                    Image(systemName: which == .low ? "chevron.left" : "chevron.right")
                        .font(.caption2.weight(.bold)).foregroundStyle(.black)
                }
            }
            .frame(width: 20, height: 20).shadow(color: .black.opacity(0.2), radius: 1.3, y: 1)
            .focusable()
            .onMoveCommand { dir in
                if dir == .left || dir == .down { move(which, to: value-1) }
                if dir == .right || dir == .up { move(which, to: value+1) }
            }
            .accessibilityElement()
            .accessibilityLabel(title + (which == .low ? " minimum brightness" : " maximum brightness"))
            .accessibilityValue("\(Int(value)) percent")
            .accessibilityAdjustableAction { action in move(which, to: value + (action == .increment ? 1 : -1)) }
    }
    private func move(_ which: Handle, to value: Double) {
        bounds = which.moving(to: value, in: bounds)
    }
}
