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
            store.showSettings()
        }
    }

    static func present() {
        // An OpenIntent can arrive before the SwiftUI window's first onAppear.
        if let model { model.showSettings() }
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
            CommandGroup(replacing: .appInfo) {
                Button("About MDisplay") { MDisplayRelease.showAbout() }
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { SettingsWindow.present() }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
        MenuBarExtra("MDisplay", systemImage: "display") {
            QuickPanel(store: store)
        }
        .menuBarExtraStyle(.window)
    }
}
