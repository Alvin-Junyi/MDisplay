import SwiftUI

/// Explicit shortcuts for controls Apple owns and an unavailable Night Shift service.
enum DisplaysSection: String, CaseIterable {
    case displays = "displaysSection"
    case lighting = "ambienceSection"
    case profiles = "profileSection"
    case advanced = "advancedSection"
    case nightShift = "nightShiftSection"
    case television = "tvDisplayModesSection"

    var url: URL {
        URL(string: ArrangementSettings.pane.absoluteString + "?" + rawValue) ?? ArrangementSettings.pane
    }
}

struct OpenDisplaysButton: View {
    var title: String
    var section: DisplaysSection
    @Environment(\.openURL) private var openURL
    @State private var failed = false

    var body: some View {
        Button(title) {
            openURL(section.url) { opened in
                if !opened {
                    openURL(ArrangementSettings.pane) { accepted in failed = !accepted }
                }
            }
        }
        .help("Open Displays in System Settings. Choose Built-in Display if needed.")
        .accessibilityIdentifier("native-" + section.rawValue)
        .alert("Couldn’t open Displays", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("In System Settings, select Displays, then choose the built-in display.")
        }
    }
}

struct PanelControls: View {
    @ObservedObject var store: DisplayStore
    let screen: Display
    @AppStorage(DisplayPresentation.listKey) private var showList = false
    @AppStorage(DisplayPresentation.allKey) private var showAll = false
    private var selected: PanelState? { store.pendingPanel?.target ?? PanelState(screen) }
    private var disabled: Bool { store.pendingRole != nil }
    private func stage(_ edit: PanelEdit) { store.stagePanel(edit, on: screen.id) }

    var body: some View {
        if let state = selected, let sizes = PanelSizes(screen, selection: state.mode, showAll: showAll) {
            VStack(alignment: .leading, spacing: 14) {
                if let roles = DisplayRoleMenu(store.displays, for: screen.id) {
                    DisplayRolePicker(store: store, menu: roles)
                    Divider()
                }
                resolution(sizes).disabled(disabled)
            }.displayGroup()
            VStack(alignment: .leading, spacing: 12) {
                lighting(state)
                Divider()
                profile(state)
                HStack {
                    Text("Refresh rate")
                    Spacer(minLength: 10)
                    Picker("Refresh rate", selection: Binding(get: { state.mode }, set: { stage(.desktop($0)) })) {
                        ForEach(sizes.rates) { mode in
                            Text(screen.panelRate(mode, mac: store.computer)).tag(mode)
                        }
                    }
                    .labelsHidden().frame(width: 160, alignment: .trailing)
                    .disabled(sizes.rates.count < 2)
                    .accessibilityIdentifier("built-in-rate")
                }
            }.displayGroup().disabled(disabled)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 9) {
                    tvButton
                    Spacer(minLength: 10)
                    moreControls(state)
                }
                VStack(alignment: .trailing, spacing: 12) {
                    tvButton
                    moreControls(state)
                }.frame(maxWidth: .infinity, alignment: .trailing)
            }
            .disabled(store.hasOutputEdits)
        }
    }

    private var tvButton: some View {
        OpenDisplaysButton(title: "When connecting to a TV…", section: .television).buttonStyle(.link)
    }

    private func moreControls(_ state: PanelState) -> some View {
        MoreDisplayControls(nightShiftBlocked: state.preset?.blocksNightShift == true)
    }

    private func resolution(_ sizes: PanelSizes) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("Looks like " + sizes.label(sizes.selected)).font(.headline).monospacedDigit()
                    .accessibilityIdentifier("built-in-equivalent")
                Spacer(minLength: 8)
                if !showList && sizes.sizes.count > sizes.previews.count {
                    Menu("More Sizes") {
                        ForEach(sizes.sizes) { size in
                            Button(sizes.label(size)) { stage(.desktop(size)) }
                        }
                    }
                    .fixedSize()
                } else if let standard = sizes.standard, !standard.sameSize(as: sizes.selected),
                          let best = sizes.sizes.first(where: { $0.sameSize(as: standard) }) {
                    Button("Use Default") { stage(.desktop(best)) }.buttonStyle(.link).font(.callout)
                }
            }
            if showList {
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(sizes.sizes, id: \.self) { mode in
                                let chosen = mode.sameSize(as: sizes.selected)
                                Button { stage(.desktop(mode)) } label: {
                                    HStack {
                                        Text(sizes.label(mode)).monospacedDigit()
                                        Spacer()
                                        if !mode.hiDPI { Text("Low resolution").font(.callout).foregroundStyle(.supporting) }
                                        if chosen { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                                    }
                                    .padding(.horizontal, 9).padding(.vertical, 5).contentShape(Rectangle())
                                    .background(chosen ? Color.accentColor.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 7))
                                }
                                .id(mode).buttonStyle(.plain)
                                .accessibilityAddTraits(chosen ? .isSelected : [])
                            }
                        }
                    }
                    .frame(height: min(160, CGFloat(sizes.sizes.count) * 33))
                    .onAppear { reader.scrollTo(sizes.selected, anchor: .center) }
                    .accessibilityIdentifier("built-in-size-list")
                }
            } else if sizes.previews.count > 1 {
                ZoomStrip(choices: sizes.previews.map(sizes.zoom), selection: sizes.zoom(sizes.selected),
                          swap: false) { zoom in
                    if let mode = sizes.previews.first(where: { sizes.zoom($0) == zoom }) {
                        stage(.desktop(mode))
                    }
                }
            }
            if let standard = sizes.standard, !standard.sameSize(as: sizes.selected) {
                Text("Using a scaled resolution may affect performance.")
                    .font(.callout).foregroundStyle(.supporting)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Built-in display size")
    }

    @ViewBuilder private func lighting(_ state: PanelState) -> some View {
        if let enabled = state.automatic {
            HStack {
                Text("Automatically adjust brightness")
                Spacer(minLength: 10)
                Toggle("Automatically adjust brightness", isOn: Binding(get: { enabled }, set: { stage(.automatic($0)) }))
                    .labelsHidden().toggleStyle(.switch).accessibilityIdentifier("panel-auto-brightness")
            }
        }
        if let enabled = state.trueTone {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("True Tone")
                    Text("Adjust colors to the light around you. This can also affect compatible external displays.")
                        .font(.callout).foregroundStyle(.supporting).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Toggle("True Tone", isOn: Binding(get: { enabled }, set: { stage(.trueTone($0)) }))
                    .labelsHidden().toggleStyle(.switch).accessibilityIdentifier("panel-true-tone")
            }
        }
        if let preset = state.preset, preset.blocksAutomatic || preset.blocksTone || preset.blocksNightShift {
            let items = [preset.blocksAutomatic ? "automatic brightness" : nil,
                         preset.blocksTone ? "True Tone" : nil, preset.blocksNightShift ? "Night Shift" : nil].compactMap { $0 }
            Text("This preset disables " + items.formatted(.list(type: .and)) + ".")
                .font(.callout).foregroundStyle(.supporting).fixedSize(horizontal: false, vertical: true)
        } else if state.automatic == nil || state.trueTone == nil {
            OpenDisplaysButton(title: "Brightness and color in System Settings…", section: .lighting)
                .buttonStyle(.link).disabled(store.hasOutputEdits)
        }
    }

    @ViewBuilder private func profile(_ state: PanelState) -> some View {
        if let current = state.preset, let presets = screen.panel?.presets {
            HStack {
                Text("Preset")
                Spacer(minLength: 12)
                Picker("Preset", selection: Binding(get: { current }, set: { stage(.preset($0)) })) {
                    ForEach(presets) { item in Text(item.name).tag(item) }
                }
                .labelsHidden().frame(maxWidth: 315, alignment: .trailing)
                .disabled(presets.count < 2).accessibilityIdentifier("panel-preset")
            }
            OpenDisplaysButton(title: "Customize presets or calibrate…", section: .profiles)
                .buttonStyle(.link).font(.callout).disabled(store.hasOutputEdits)
        } else if let current = state.profile, let profiles = screen.profiles {
            HStack {
                Text("Color profile")
                Spacer(minLength: 12)
                Picker("Color profile", selection: Binding(get: { current }, set: { stage(.profile($0)) })) {
                    ForEach(profiles.options) { profile in
                        if profile.factory, profiles.options.count > 1 { Divider() }
                        Text(profile.name).tag(profile)
                    }
                }
                .labelsHidden().frame(maxWidth: 290, alignment: .trailing)
                .disabled(profiles.options.count < 2).accessibilityIdentifier("panel-color-profile")
            }
        } else {
            OpenDisplaysButton(title: "Color settings…", section: .profiles).disabled(store.hasOutputEdits)
        }
    }
}
