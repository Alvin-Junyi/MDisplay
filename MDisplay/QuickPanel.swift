import SwiftUI

/// A window-style menu bar extra supports actual native sliders and keeps the
/// panel open while a monitor acknowledges a change.
struct QuickPanel: View {
    @ObservedObject var store: DisplayStore
    @Environment(\.openWindow) private var openWindow

    private func show(_ action: () -> Void) {
        action()
        openWindow(id: "settings")
        NSApp.activate(ignoringOtherApps: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 10) {
                Label("MDisplay", systemImage: "display")
                    .font(.headline).labelStyle(.titleAndIcon)
                Spacer()
                Button("Refresh displays", systemImage: "arrow.clockwise") { store.rescan() }
                    .help("Refresh displays and brightness")
                Button("Settings…", systemImage: "gearshape") { show { store.showSettings() } }
                    .help("Open MDisplay settings")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .disabled(store.locked)
            if let preview = store.preview {
                VStack(alignment: .leading, spacing: 7) {
                    Text(preview.title).font(.headline)
                    HStack {
                        Text("\(store.seconds)s left").monospacedDigit()
                        Spacer()
                        Button("Revert") { store.revert() }
                        Button("Keep") { store.keep() }.buttonStyle(.glassProminent).disabled(!store.confirmed)
                    }
                }
                Divider()
            } else if let busy = store.busy, !store.levels.entries.values.contains(where: { $0.requested != nil }) {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(busy).foregroundStyle(.secondary)
                }
            }
            if store.displays.isEmpty {
                Text("No connected displays").foregroundStyle(.secondary)
            } else if store.displays.count > 3 {
                ScrollView { displays }.frame(height: 283)
            } else {
                displays
            }
            Divider()
            HStack(spacing: 8) {
                Button {
                    show { store.showSettings() }
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Brightness keys").font(.callout.weight(.medium))
                        Text(store.preferences.routeDescription)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }.buttonStyle(.plain).help("Choose which displays the brightness keys control")
                Spacer()
                HStack(spacing: 8) {
                    Button("Dimmer", systemImage: "sun.min") { store.keys.step(-1) }.help("Dimmer")
                    Button("Brighter", systemImage: "sun.max") { store.keys.step(1) }.help("Brighter")
                }
                .labelStyle(.iconOnly).buttonStyle(.bordered)
                .disabled(!store.displays.contains(where: store.preferences.isTarget))
            }.disabled(store.locked)
            Divider()
            HStack {
                Button("Overview") { show { store.showOverview() } }.disabled(store.locked)
                Spacer()
                Button("Quit MDisplay") { NSApp.terminate(nil) }.keyboardShortcut("q")
            }.buttonStyle(.borderless)
        }
        .padding(16).frame(width: 346)
        .onAppear { if !store.locked { store.levels.refreshAll() } }
    }

    private var displays: some View {
        VStack(alignment: .leading, spacing: 11) {
            ForEach(store.displays) { display in
                let duplicate = store.displays.filter { $0.name == display.name }.count > 1
                let name = display.name + (duplicate ? " · \(display.id.number)" : "")
                VStack(alignment: .leading, spacing: 4) {
                    Button {
                        show { store.select(display.id) }
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: display.builtIn ? "laptopcomputer" : "display")
                                .foregroundStyle(.secondary)
                            Text(name).lineLimit(1).truncationMode(.middle).fontWeight(.medium)
                            Spacer(minLength: 5)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help("Open " + name).disabled(store.locked)
                    BrightnessControl(store: store, display: display, compact: true)
                }
            }
        }
    }
}
