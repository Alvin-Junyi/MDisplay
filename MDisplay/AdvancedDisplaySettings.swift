import SwiftUI

/// Presentation preferences belong to this app. They never write to Apple's
/// Displays preference domain, change the monitor or create a custom mode.
enum DisplayPresentation {
    static let listKey = "MDisplay.resolutionList"
    static let allKey = "MDisplay.allPanelSizes"
}

struct MoreDisplayControls: View {
    let nightShiftBlocked: Bool
    @State private var advanced = false
    @State private var nightShift = false

    var body: some View {
        HStack(spacing: 10) {
            Button("Advanced…") { advanced = true }
                .accessibilityIdentifier("display-advanced")
                .sheet(isPresented: $advanced) { AdvancedDisplaySettings() }
            Button("Night Shift…") { nightShift = true }
                .accessibilityIdentifier("display-night-shift")
                .disabled(nightShiftBlocked)
                .help(nightShiftBlocked ? "The current display preset disables Night Shift." : "Adjust Night Shift on this Mac.")
                .sheet(isPresented: $nightShift) { NightShiftSheet() }
        }.fixedSize()
    }
}

struct AdvancedDisplaySettings: View {
    @AppStorage(DisplayPresentation.listKey) private var list = false
    @AppStorage(DisplayPresentation.allKey) private var all = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Label("Advanced", systemImage: "slider.horizontal.3")
                .font(.title2.weight(.semibold))
            Text("Resolution choices in MDisplay").font(.headline)
            preference("Show resolutions as a list", isOn: $list, id: "display-resolution-list",
                       detail: "Use a list for the built-in display and hide the zoom thumbnails on external displays.")
            preference("Show all built-in resolutions", isOn: $all, id: "display-all-panel-sizes",
                       detail: "Include additional sizes reported by macOS. Some use lower pixel density or add black bars.")
            Divider()
            Text("Link to Mac or iPad").font(.headline)
            Text("Apple manages which nearby devices can share your keyboard and pointer through Universal Control.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                OpenDisplaysButton(title: "Universal Control in System Settings…", section: .advanced)
                    .buttonStyle(.link)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .toggleStyle(.switch)
        .fixedSize(horizontal: false, vertical: true).padding(22).frame(width: 440)
    }

    private func preference(_ title: String, isOn: Binding<Bool>, id: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Toggle(title, isOn: isOn).labelsHidden().accessibilityIdentifier(id).accessibilityHint(detail)
        }
    }
}
