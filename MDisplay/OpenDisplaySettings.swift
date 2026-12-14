import AppIntents

enum MDisplayDestination: String, AppEnum {
    case settings
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "MDisplay Destination"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [.settings: "Display Settings"]
}

struct OpenDisplaySettings: OpenIntent {
    static var title: LocalizedStringResource = "Open MDisplay Settings"
    @Parameter(title: "Destination") var target: MDisplayDestination

    init() { target = .settings }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !CONTROL_EXTENSION
        SettingsWindow.present()
        #endif
        return .result()
    }
}
