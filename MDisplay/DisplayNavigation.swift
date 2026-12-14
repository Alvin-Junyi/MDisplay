import SwiftUI

/// Keep Overview, all connected displays and Settings in the same stable sidebar.
struct DisplayNavigation: View {
    @ObservedObject var store: DisplayStore
    var onSelect: (Display.Identity) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    SideRow(title: "Overview", icon: "rectangle.connected.to.line.below", active: store.overview) {
                        store.showOverview()
                    }
                    Divider().padding(.horizontal, 9).padding(.vertical, 8)
                    Text("Displays")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 10).padding(.bottom, 2)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(store.displays) { display in
                        SideRow(title: display.name, icon: display.builtIn ? "laptopcomputer" : "display",
                                detail: subtitle(display),
                                active: !store.overview && !store.showingSettings && display.id == store.selection) {
                            onSelect(display.id)
                        }
                    }
                    if store.displays.isEmpty {
                        Text("No displays detected").font(.callout).foregroundStyle(.secondary)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                    }
                    Divider().padding(.horizontal, 9).padding(.vertical, 8)
                    SideRow(title: "Settings", icon: "gearshape", active: store.showingSettings) {
                        store.showSettings()
                    }
                }
                .padding(.horizontal, 9).padding(.top, 5).padding(.bottom, 10)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .scrollBounceBehavior(.basedOnSize)
            Text(MDisplayRelease.sidebarTitle).font(.caption).foregroundStyle(.secondary)
                .padding(.bottom, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .disabled(store.locked)
    }

    private func subtitle(_ display: Display) -> String? {
        if display.mirrored { return "Mirrored" }
        if display.inactive { return "Inactive" }
        let matches = store.displays.filter { $0.name == display.name }
        guard matches.count > 1, let index = matches.firstIndex(where: { $0.id == display.id }) else { return nil }
        return "Display \(index + 1) of \(matches.count)"
    }
}

private struct SideRow: View {
    let title: String
    let icon: String
    var detail: String?
    let active: Bool
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .medium)).frame(width: 19)
                    .foregroundStyle(Color.accentColor).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.body.weight(active ? .semibold : .medium)).lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, detail == nil ? 8 : 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if active {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.accentColor.opacity(contrast == .increased ? 0.24 : 0.14))
                        .strokeBorder(Color.accentColor.opacity(contrast == .increased ? 0.8 : 0.14))
                } else if hovered {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.primary.opacity(0.065))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(title)
        .accessibilityValue(detail ?? "")
        .accessibilityAddTraits(active ? [.isSelected] : [])
    }
}

enum MDisplayRelease {
    // The app and the offscreen layout tests both inherit Xcode's version settings.
    static let sidebarTitle: String = {
        let bundle = Bundle(for: DisplayStore.self)
        guard let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return "MDisplay" }
        return "MDisplay · \(version) · Build \(build)"
    }()

    @MainActor static func showAbout() {
        NSApp.orderFrontStandardAboutPanel(nil)
    }
}
