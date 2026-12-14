import SwiftUI

@MainActor
enum SettingsWindow {
    static var open: OpenWindowAction?
    static weak var model: DisplayStore?
    static private var pendingRequest = false

    static func connect(to store: DisplayStore, openWindow: OpenWindowAction) {
        model = store
        open = openWindow
        if pendingRequest {
            pendingRequest = false
            store.navigate(to: .settings)
        }
    }

    static func present() {
        // An OpenIntent can arrive before the SwiftUI window's first onAppear.
        if let model { model.navigate(to: .settings) }
        else { pendingRequest = true }
        NSApp.activate(ignoringOtherApps: true)
        open?(id: "settings")
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var store: DisplayStore?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        store?.keys.stop()
        let needsWait = store?.prepareToQuit { sender.reply(toApplicationShouldTerminate: true) } ?? false
        return needsWait ? .terminateLater : .terminateNow
    }
}

@main
struct MDisplayApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var store = DisplayStore(live: MacDisplays())
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("MDisplay", id: "settings") {
            ContentView(store: store)
                .onAppear {
                    delegate.store = store
                    SettingsWindow.connect(to: store, openWindow: openWindow)
                    store.presentPreview = {
                        SettingsWindow.open?(id: "settings")
                    }
                    store.refresh()
                }
                .onDisappear { store.cancelChanges() }
        }
        .defaultSize(width: 945, height: 790)
        .commands {
            SidebarCommands()
            DisplayCommands(store: store, openWindow: openWindow)
            CommandGroup(replacing: .appInfo) {
                Button("About MDisplay") {
                    NSApp.orderFrontStandardAboutPanel(options: [.applicationName: "MDisplay", .applicationVersion: "1.1"])
                }
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { SettingsWindow.present() }
                    .keyboardShortcut(",", modifiers: .command)
                    .disabled(!store.canNavigate)
            }
        }
        MenuBarExtra("MDisplay", systemImage: "display") {
            QuickPanel(store: store)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct DisplayCommands: Commands {
    @ObservedObject var store: DisplayStore
    let openWindow: OpenWindowAction

    private func show(_ destination: DisplayDestination) {
        store.navigate(to: destination)
        openWindow(id: "settings")
    }

    var body: some Commands {
        CommandMenu("Displays") {
            Group {
                Button("Back") { store.travel(forward: false) }
                    .keyboardShortcut("[").disabled(!store.canGoBack)
                Button("Forward") { store.travel(forward: true) }
                    .keyboardShortcut("]").disabled(!store.canGoForward)
                Divider()
                Button("Overview") { show(.overview) }.keyboardShortcut("1")
                ForEach(store.displays) { screen in
                    Button(screen.navigationName(in: store.displays)) { show(.display(screen.id)) }
                }
                Divider()
                Button("Arrange Displays…") {
                    show(.overview)
                    store.openArrangement()
                }
                .disabled(store.hasOutputEdits || !ArrangementSettings.available(store.displays))
                Button("Refresh Displays") {
                    store.message = nil
                    store.rescan()
                }.keyboardShortcut("r")
            }
            .disabled(!store.canNavigate)
        }
    }
}
