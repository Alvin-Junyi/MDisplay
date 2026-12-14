import WidgetKit
import SwiftUI
import AppIntents

@main
struct MDisplayControls: WidgetBundle {
    var body: some Widget { SettingsControl() }
}

struct SettingsControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "local.mdisplay.app.settings") {
            ControlWidgetButton(action: OpenDisplaySettings()) {
                Label("MDisplay", systemImage: "display")
            }
        }
        .displayName("MDisplay")
        .description("Open display settings and recommendations.")
    }
}
