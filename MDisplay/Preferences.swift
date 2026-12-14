import AppKit
import Combine
import Foundation

enum AppAppearance: String {
    case system, light, dark

    var native: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

struct BrightnessRange: Codable, Equatable {
    var lower: Double = 0
    var upper: Double = 100
    var normalized: Self {
        let low = min(99, max(0, lower.isFinite ? lower.rounded() : 0))
        return Self(lower: low, upper: min(100, max(low+1, upper.isFinite ? upper.rounded() : 100)))
    }
    func clamped(_ percent: Double) -> Double {
        min(upper, max(lower, percent.isFinite ? percent : lower))
    }
    func fraction(_ percent: Double) -> Double { (clamped(percent)-lower)/max(1,upper-lower) }
    func percent(_ fraction: Double) -> Double { clamped(lower + (upper-lower)*fraction) }
    var label: String { "\(Int(lower))–\(Int(upper))%" }
}

enum BrightnessRoute: String, CaseIterable, Identifiable, Codable {
    case internalOnly = "Built-in display only"
    case external = "All external displays"
    case sync = "Sync built-in and external displays"
    case custom = "Custom Combination"
    var id: String { rawValue }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let saved = try container.decode(String.self)
        if saved == "One external display" { self = .custom; return }
        guard let value = Self(rawValue: saved) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown brightness assignment")
        }
        self = value
    }
}

/// Store descriptive values instead of transient display, desktop or connection mode IDs.
struct SavedMode: Codable, Equatable {
    let w: Int
    let h: Int
    let pw: Int
    let ph: Int
    let hz: Double
    // Pre-Beta 8 profiles did not distinguish Adaptive Sync from fixed Hz.
    let adaptive: AdaptiveRefresh?

    init(_ mode: Mode) {
        w = mode.width; h = mode.height; pw = mode.pixelsWide; ph = mode.pixelsHigh; hz = mode.hz
        adaptive = mode.adaptive
    }
    var label: String {
        Mode(id: 0, width: w, height: h, pixelsWide: pw, pixelsHigh: ph, hz: hz, adaptive: adaptive).summary
    }
    func match(_ screen: Display, rotation: DisplayRotation? = nil) -> Mode? {
        screen.choices.first {
            let expected = $0.oriented(from: screen.rotation, to: rotation)
            return expected.width == w && expected.height == h && expected.pixelsWide == pw &&
                expected.pixelsHigh == ph && abs(expected.hz-hz) < 0.01 && expected.adaptive == adaptive
        }
    }
}

struct SavedSignal: Codable, Equatable {
    let timing: String
    let encoding: String
    let bits: Int
    let dynamicRange: String
    let range: String
    let chroma: String
    init(_ value: OutputFormat) {
        timing = value.timing; encoding = value.encoding; bits = value.bits
        dynamicRange = value.dynamicRange; range = value.range; chroma = value.chroma
    }
    func match(_ catalog: OutputCatalog) -> OutputFormat? {
        let choices = catalog.options.filter { Self($0) == self }
        return choices.count == 1 ? choices.first : nil
    }
}

struct RememberedDisplay: Codable, Identifiable, Equatable {
    let id: String
    var name: String
    var remember = true
    var limits = BrightnessRange()
    var mode: SavedMode?
    var hdr: Bool?
    var signal: SavedSignal?
    var verifiedOutput: Bool?
    var rotation: DisplayRotation?
    var profileID: String?
    var brightness: Double?
    var hasSettings: Bool { mode != nil || hdr != nil || signal != nil || brightness != nil || rotation != nil || profileID != nil }
    var summary: String {
        var pieces: [String] = []
        if let mode { pieces.append(mode.label) }
        if let signal { pieces.append(signal.encoding + " \(signal.bits)-bit · " + signal.dynamicRange) }
        if let rotation, rotation != .standard { pieces.append(rotation.label) }
        if let profileID { pieces.append(profileID == "factory" ? "Default profile" : "Custom profile") }
        if let hdr { pieces.append(hdr ? "HDR on" : "HDR off") }
        if let brightness { pieces.append("\(Int(brightness.rounded()))% brightness") }
        return pieces.isEmpty ? "No saved changes" : pieces.joined(separator: " · ")
    }
}

@MainActor
final class DisplayPreferences: ObservableObject {
    private struct DataModel: Codable, Equatable {
        var remember = true
        var internalLimits = BrightnessRange()
        var route = BrightnessRoute.internalOnly
        var target: String?  // Beta 1–3 migration only
        var custom: Combination?
        var shortcut: BrightnessShortcutPair?
        var showIndicatorNames: Bool?
        var records: [RememberedDisplay] = []
    }
    struct Combination: Codable, Equatable {
        var builtIn = false
        var external = Set<String>()
        var isEmpty: Bool { !builtIn && external.isEmpty }
    }
    private static let key = "MDisplay.preferences.v1"
    private static let appearanceKey = "MDisplay.appearance"
    private let defaults: UserDefaults?
    @Published var appearance: AppAppearance {
        didSet {
            if appearance != oldValue { defaults?.set(appearance.rawValue, forKey: Self.appearanceKey) }
        }
    }

    // Apply the saved choice immediately, including launches with only the
    // menu bar panel. Clearing the override lets macOS track Auto changes.
    func bindAppearance(to app: NSApplication) -> AnyCancellable {
        $appearance.removeDuplicates().sink { app.appearance = $0.native }
    }

    private var ambiguous = Set<String>()
    var onKeyConfigurationChanged: (() -> Void)?
    @Published private var data: DataModel {
        didSet {
            guard data != oldValue else { return }
            if let encoded = try? JSONEncoder().encode(data) { defaults?.set(encoded, forKey: Self.key) }
            if data.route != oldValue.route || data.custom != oldValue.custom ||
                data.internalLimits != oldValue.internalLimits ||
                data.records.map(\.limits) != oldValue.records.map(\.limits) {
                onKeyConfigurationChanged?()
            }
        }
    }

    init(_ defaults: UserDefaults?) {
        self.defaults = defaults
        appearance = defaults?.string(forKey: Self.appearanceKey).flatMap(AppAppearance.init(rawValue:)) ?? .system
        var state = defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(DataModel.self, from: $0) } ?? DataModel()
        if let legacy = state.target, state.custom == nil {
            state.custom = Combination(external: [legacy])
        }
        state.target = nil
        state.internalLimits = state.internalLimits.normalized
        for i in state.records.indices { state.records[i].limits = state.records[i].limits.normalized }
        data = state
    }

    var remember: Bool { get { data.remember } set { data.remember = newValue } }
    var records: [RememberedDisplay] { data.records }
    var route: BrightnessRoute { get { data.route } set { data.route = newValue } }
    var showIndicatorNames: Bool {
        get { data.showIndicatorNames ?? true }
        set { data.showIndicatorNames = newValue }
    }
    var custom: Combination {
        get { data.custom ?? Combination() }
        set { if newValue != custom { data.custom = newValue } }
    }

    func selectExternal(_ id: String, included: Bool) {
        guard records.contains(where: { $0.id == id }) else { return }
        var selection = custom
        if included { selection.external.insert(id) }
        else { selection.external.remove(id) }
        custom = selection
    }

    func isAmbiguous(_ id: String) -> Bool { ambiguous.contains(id) }
    var shortcut: BrightnessShortcutPair {
        get { data.shortcut ?? .off }
        set { data.shortcut = newValue == .off ? nil : newValue }
    }
    var internalLimits: BrightnessRange {
        get { data.internalLimits }
        set { data.internalLimits = newValue.normalized }
    }
    var routeDescription: String {
        guard route == .custom else { return route.rawValue }
        let count = custom.external.count + (custom.builtIn ? 1 : 0)
        if count == 0 { return "Choose displays" }
        if count == 1 {
            return custom.builtIn ? "Built-in display" :
                records.first { custom.external.contains($0.id) }?.name ?? "Offline display"
        }
        return "Custom Combination · \(count) displays"
    }
    var needsCustomKeys: Bool {
        if route == .custom {
            return !custom.external.isEmpty || (custom.builtIn && internalLimits != BrightnessRange())
        }
        return route != .internalOnly || internalLimits != BrightnessRange()
    }
    var restorable: Set<String> {
        remember ? Set(records.filter { $0.remember && $0.hasSettings }.map(\.id)).subtracting(ambiguous) : []
    }

    func register(_ screens: [Display]) {
        var next = data
        let fingerprints = screens.compactMap(FirstConnection.fingerprint)
        ambiguous = Set(Dictionary(grouping: fingerprints, by: { $0 }).filter { $0.value.count > 1 }.keys)
        for display in screens where !display.builtIn && !display.id.simulated {
            guard let token = FirstConnection.fingerprint(display) else { continue }
            if let index = next.records.firstIndex(where: { $0.id == token }) {
                next.records[index].name = display.name
            } else {
                next.records.append(RememberedDisplay(id: token, name: display.name))
            }
        }
        if next != data { data = next }
    }

    func record(_ screen: Display) -> RememberedDisplay? {
        guard let token = FirstConnection.fingerprint(screen), !ambiguous.contains(token) else { return nil }
        return records.first { $0.id == token }
    }
    func saved(_ screen: Display) -> RememberedDisplay? {
        guard remember, let item = record(screen), item.remember && item.hasSettings else { return nil }
        return item
    }
    func limits(_ screen: Display) -> BrightnessRange {
        screen.builtIn ? internalLimits : record(screen)?.limits ?? BrightnessRange()
    }
    func setLimits(_ range: BrightnessRange, external id: String) {
        if let i = records.firstIndex(where: { $0.id == id }) { data.records[i].limits = range.normalized }
    }
    func setRemember(_ value: Bool, for id: String) {
        if let i = records.firstIndex(where: { $0.id == id }) { data.records[i].remember = value }
    }
    func forget(_ id: String) {
        var next = data
        next.custom?.external.remove(id)
        next.records.removeAll { $0.id == id }
        data = next
    }
    func save(_ screen: Display, update: (inout RememberedDisplay) -> Void) {
        guard remember, let key = FirstConnection.fingerprint(screen), !ambiguous.contains(key),
              let i = records.firstIndex(where: { $0.id == key }), records[i].remember else { return }
        var result = data.records[i]
        update(&result)
        if result != data.records[i] { data.records[i] = result }
    }
    func isTarget(_ screen: Display) -> Bool {
        switch route {
        case .internalOnly: return screen.builtIn
        case .external: return !screen.builtIn
        case .custom:
            if screen.builtIn { return custom.builtIn }
            guard let key = record(screen)?.id else { return false }
            return custom.external.contains(key)
        case .sync: return true
        }
    }
}
