import SwiftUI

/// Native brightness sliders keep working while a monitor acknowledges a change.
struct QuickPanel: View {
    @ObservedObject var store: DisplayStore
    @Environment(\.openWindow) private var openWindow

    private func show(_ destination: DisplayDestination) {
        store.navigate(to: destination)
        openWindow(id: "settings")
        NSApp.activate(ignoringOtherApps: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Text("MDisplay").font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                iconButton("Refresh Displays", "arrow.clockwise") { store.rescan() }
                    .help("Refresh displays and brightness")
                iconButton("Settings…", "gearshape") { show(.settings) }
                    .help("Open MDisplay settings")
            }
            .disabled(!store.canNavigate)

            if let preview = store.preview {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Text(preview.title).font(.headline)
                        Spacer()
                        Text("\(store.seconds)s left").monospacedDigit()
                    }
                    HStack {
                        Button { store.revert() } label: { Text("Revert").frame(maxWidth: .infinity) }
                        Button { store.keep() } label: { Text("Keep").frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent)
                            .disabled(!store.confirmed || store.seconds <= 0)
                    }
                }.displayGroup(inset: 12)
            } else if let busy = store.busy, !store.levels.entries.values.contains(where: { $0.requested != nil }) {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(busy).foregroundStyle(.supporting)
                }
            }

            if store.displays.isEmpty {
                Label("No connected displays", systemImage: "display")
                    .foregroundStyle(.supporting).displayGroup(inset: 12)
            } else if store.displays.count > 3 {
                ScrollView { displays }.frame(height: 275)
            } else {
                displays
            }

            HStack(spacing: 8) {
                Button { show(.settings) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Brightness keys").fontWeight(.medium)
                        Text(store.preferences.routeDescription)
                            .font(.callout).foregroundStyle(.supporting)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Choose which displays the brightness keys control")
                Spacer(minLength: 0)
                HStack(spacing: 7) {
                    Button("Dimmer", systemImage: "sun.min") { store.keys.step(-1) }.help("Dimmer")
                    Button("Brighter", systemImage: "sun.max") { store.keys.step(1) }.help("Brighter")
                }
                .labelStyle(.iconOnly).buttonStyle(.bordered).controlSize(.large)
                .disabled(!store.displays.contains(where: store.preferences.isTarget))
            }.disabled(!store.canNavigate)

            Divider()
            HStack {
                Button("Overview", systemImage: store.computer.overviewSymbol) { show(.overview) }
                    .disabled(!store.canNavigate)
                Spacer()
                Button("Quit MDisplay") { NSApp.terminate(nil) }.keyboardShortcut("q")
            }.buttonStyle(.borderless)
        }
        .padding(16).frame(width: 346)
        .onAppear { if !store.locked { store.levels.refreshAll() } }
    }

    private func iconButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).labelStyle(.iconOnly)
                .font(.title3).frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
    }

    private var displays: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(store.displays) { display in
                if display.id != store.displays.first?.id { Divider() }
                let name = display.navigationName(in: store.displays)
                VStack(alignment: .leading, spacing: 2) {
                    Button { show(.display(display.id)) } label: {
                        HStack(spacing: 7) {
                            Image(systemName: display.symbol(on: store.computer))
                                .foregroundStyle(Color.accentColor).frame(width: 20)
                            Text(name).lineLimit(1).truncationMode(.middle).fontWeight(.medium)
                            Spacer(minLength: 5)
                            Image(systemName: "chevron.right").font(.subheadline.weight(.semibold))
                                .foregroundStyle(.supporting)
                        }
                        .frame(minHeight: 28).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help("Open " + name)
                    .accessibilityLabel("Open " + name).disabled(!store.canNavigate)
                    BrightnessControl(store: store, display: display, compact: true)
                }
            }
        }.displayGroup(inset: 12)
    }
}
