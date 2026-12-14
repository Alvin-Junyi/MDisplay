import ServiceManagement
import SwiftUI

/// Use the current app as a user login item. Opening Settings only reads status.
@MainActor
protocol LoginItemService {
    var status: SMAppService.Status { get }
    func enable() throws
    func disable() throws
    func openSettings()
}

@MainActor
private struct MainLoginItem: LoginItemService {
    var status: SMAppService.Status { SMAppService.mainApp.status }
    func enable() throws { try SMAppService.mainApp.register() }
    func disable() throws { try SMAppService.mainApp.unregister() }
    func openSettings() { SMAppService.openSystemSettingsLoginItems() }
}

@MainActor
final class LaunchAtLogin: ObservableObject {
    @Published private(set) var status: SMAppService.Status
    @Published private(set) var error: String?
    private let service: LoginItemService

    init(service: LoginItemService? = nil) {
        let source = service ?? MainLoginItem()
        self.service = source
        status = source.status
    }

    var registered: Bool { status == .enabled || status == .requiresApproval }
    var needsApproval: Bool { status == .requiresApproval }

    func refresh() {
        let current = service.status
        if status != current {
            status = current
            error = nil
        }
    }

    func setEnabled(_ enabled: Bool) {
        refresh()
        guard registered != enabled else { return }
        error = nil
        do {
            if enabled { try service.enable() } else { try service.disable() }
            refresh()
            if registered != enabled { error = "macOS hasn’t confirmed the change. Check Login Items." }
        } catch {
            refresh()
            if registered != enabled {
                self.error = "Couldn’t change launch at login. " + error.localizedDescription
            }
        }
    }

    func openSettings() { service.openSettings() }
}

struct GeneralSettingsSection: View {
    @Binding var appearance: AppAppearance
    @StateObject private var item = LaunchAtLogin()

    private var appearancePicker: some View {
        Picker("App appearance", selection: $appearance) {
            Text("Light").tag(AppAppearance.light)
            Text("Dark").tag(AppAppearance.dark)
            Text("Follow System").tag(AppAppearance.system)
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .fixedSize()
        .accessibilityIdentifier("app-appearance")
        .help("Choose how MDisplay looks or follow the appearance set in macOS.")
    }

    var body: some View {
        Section {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text("App appearance").fixedSize()
                    Spacer(minLength: 12)
                    appearancePicker
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("App appearance")
                    appearancePicker
                }
            }
            Toggle("Launch at login", isOn: Binding(get: { item.registered }, set: item.setEnabled))
                .accessibilityIdentifier("launch-at-login")
            if let error = item.error {
                Text(error).foregroundStyle(.supporting).fixedSize(horizontal: false, vertical: true)
            }
            if item.needsApproval {
                Label("Allow MDisplay in Login Items to finish setup.", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.supporting)
            }
            if item.needsApproval || item.error != nil {
                Button("Open Login Items…") { item.openSettings() }
            }
        } header: {
            Label("General", systemImage: "gearshape")
        }
        .onAppear { item.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            item.refresh()
        }
    }
}
