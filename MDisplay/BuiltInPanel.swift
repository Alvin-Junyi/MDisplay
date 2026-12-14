import CoreGraphics
import Foundation

extension Display.Identity {
    var isCurrentPanel: Bool {
        !simulated && number != 0 && CGDisplayIsOnline(number) != 0 && CGDisplayIsActive(number) != 0 &&
        CGDisplayIsBuiltin(number) != 0 && CGDisplayIsAsleep(number) == 0 &&
        CGDisplayIsInMirrorSet(number) == 0 && Self.live(number) == self
    }
}

/// Reference modes are distinct from ICC assignments. Preserve the driver’s
/// identity as well as the slot in case the user edits a preset in Settings.
struct ReferencePreset: Hashable, Identifiable {
    let id: Data
    let index: Int32
    let name: String
    var blocksAutomatic = false
    var blocksTone = false
    var blocksNightShift = false
    var blocksBrightness = false
}

struct BuiltInPanel: Equatable {
    var automatic: Bool?
    var trueTone: Bool?
    var preset: ReferencePreset?
    var presets: [ReferencePreset] = []
}

/// Optional facilities supplied by the OS. Only enumerated presets may be
/// selected. This bridge cannot create a preset, modify calibration or edit
/// the system's preferences database.
@MainActor
enum PanelServices {
    private typealias Supported = @convention(c) (UInt32) -> Bool
    private typealias Query = @convention(c) (UInt32, UnsafeMutablePointer<UInt8>) -> Int32
    private typealias Toggle = @convention(c) (UInt32, Bool) -> Void
    private typealias Valid = @convention(c) (UInt32, Int32) -> Bool
    private typealias CopyActive = @convention(c) (UInt32) -> Unmanaged<CFDictionary>?
    private typealias CopySlot = @convention(c) (UInt32, Int32) -> Unmanaged<CFDictionary>?
    private typealias Select = @convention(c) (UInt32, Int32) -> Void

    private static func entry<T>(_ lib: UnsafeMutableRawPointer?, _ symbol: String, _ type: T.Type) -> T? {
        guard let lib, let address = dlsym(lib, symbol) else { return nil }
        return unsafeBitCast(address, to: type)
    }
    private static let light = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LOCAL | RTLD_LAZY)
    private static let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LOCAL | RTLD_LAZY)
    private static let hasAmbient = entry(light, "DisplayServicesHasAmbientLightCompensation", Supported.self)
    private static let getAmbient = entry(light, "DisplayServicesAmbientLightCompensationEnabled", Query.self)
    private static let setAmbient = entry(light, "DisplayServicesEnableAmbientLightCompensation", Toggle.self)
    private static let valid = entry(sky, "SLSDisplayIsPresetValid", Valid.self)
    private static let active = entry(sky, "SLSDisplayCopyActivePreset", CopyActive.self)
    private static let slot = entry(sky, "SLSDisplayCopyPresetData", CopySlot.self)
    private static let choose = entry(sky, "SLSDisplaySetActivePresetIndex", Select.self)

    private static func automatic(_ number: UInt32) -> Bool? {
        var value = UInt8.max
        guard hasAmbient?(number) == true, let getAmbient, setAmbient != nil,
              getAmbient(number, &value) == 0, value <= 1 else { return nil }
        return value == 1
    }

    private static func referenceModes(_ number: UInt32, panel: inout BuiltInPanel) {
        guard let valid, let active, let slot, let data = active(number)?.takeRetainedValue() as NSDictionary?,
              let key = data["PresetUniqueID"] as? Data, !key.isEmpty, key.count <= 128 else { return }
        var supported = [ReferencePreset]()
        for index: Int32 in 0..<16 where valid(number, index) {
            guard let fields = slot(number, index)?.takeRetainedValue() as NSDictionary?,
                  fields["PresetValid"] as? Bool == true, let id = fields["PresetUniqueID"] as? Data,
                  !id.isEmpty, id.count <= 128, let title = fields["PresetName"] as? String,
                  !title.isEmpty, title.count <= 200 else { continue }
            let item = ReferencePreset(id: id, index: index, name: title,
                blocksAutomatic: fields["PresetHostDisableAutoBrightness"] as? Bool == true,
                blocksTone: fields["PresetHostDisableHarmony"] as? Bool == true,
                blocksNightShift: fields["PresetHostDisableNightShift"] as? Bool == true,
                blocksBrightness: fields["PresetHostDisableUserAdjustments"] as? Bool == true)
            supported.append(item)
        }
        let groups = Dictionary(grouping: supported, by: \.id)
        let unique = supported.filter { groups[$0.id]?.count == 1 }
        guard let current = unique.first(where: { $0.id == key && $0.name == data["PresetName"] as? String }) else { return }
        panel.preset = current
        panel.presets = choose == nil ? [current] : unique
    }

    static func read(_ id: Display.Identity) -> BuiltInPanel? {
        guard id.isCurrentPanel else { return nil }
        var panel = BuiltInPanel()
        referenceModes(id.number, panel: &panel)
        if panel.preset?.blocksAutomatic != true { panel.automatic = automatic(id.number) }
        if panel.preset?.blocksTone != true { panel.trueTone = MDReadTrueTone()?.boolValue }
        return id.isCurrentPanel ? panel : nil
    }

    static func request(_ action: PanelEdit, on id: Display.Identity, expecting previous: PanelState) throws {
        guard id.isCurrentPanel, let now = read(id), now.preset == previous.preset,
              now.automatic == previous.automatic, now.trueTone == previous.trueTone, id.isCurrentPanel else {
            throw DisplayFailure.changed
        }
        switch action {
        case .automatic(let enabled):
            guard now.automatic == !enabled, let setAmbient else { throw DisplayFailure.changed }
            setAmbient(id.number, enabled)
        case .trueTone(let enabled):
            guard now.trueTone == !enabled, MDRequestTrueTone(!enabled, enabled) else { throw DisplayFailure.rejected }
        case .preset(let target):
            guard now.preset != nil, now.presets.contains(target), now.preset != target, let choose else {
                throw DisplayFailure.changed
            }
            choose(id.number, target.index)
        case .profile(let profile):
            guard now.preset == nil, let old = previous.profile else { throw DisplayFailure.changed }
            try DisplayColorSync.set(profile, on: id, expecting: old, builtIn: true)
        case .desktop: throw DisplayFailure.changed
        }
    }
}

extension Display {
    var panelPixels: OutputSize? {
        guard builtIn else { return nil }
        let native = modes.filter { $0.valid && $0.isNative }.max { $0.pixelArea < $1.pixelArea }
        guard let mode = native ?? modes.first(where: { $0.valid && $0.isDefault && $0.hiDPI }) else { return nil }
        return OutputSize(width: mode.pixelsWide, height: mode.pixelsHigh)
    }

    func panelRate(_ mode: Mode, mac: MacProfile) -> String {
        if builtIn, mac.body == .notebook, mac.size == 14 || mac.size == 16, abs(mode.hz - 120) < 0.01 {
            return "ProMotion"
        }
        return mode.rate
    }

    var panelAvailable: Bool {
        guard builtIn, !inactive, !mirrored, let current, current.valid else { return false }
        return modes.contains { $0.valid && $0.id == current.id && $0.sameSettings(as: current) }
    }
}

/// Select only matching desktops reported by Core Graphics, excluding the
/// letterboxed modes below the notch unless that is the current desktop.
struct PanelSizes {
    let selected: Mode
    let sizes: [Mode]
    let rates: [Mode]
    let standard: Mode?
    let nativeWidth: Int
    let previews: [Mode]

    init?(_ display: Display, selection: Mode? = nil, showAll: Bool = false) {
        guard display.panelAvailable, let selected = selection ?? display.current else { return nil }
        let catalog = display.choices
        guard catalog.contains(selected) else { return nil }
        let standard = catalog.first { $0.isDefault && $0.hiDPI } ?? catalog.first { $0.isNative && $0.hiDPI }
        let ratio = standard?.ratio ?? display.current?.ratio ?? selected.ratio
        let defaults = catalog.filter { $0.hiDPI && abs($0.ratio / ratio - 1) < 0.004 }
        let candidates = defaults.isEmpty ? catalog : defaults
        let pool = catalog.filter { showAll || candidates.contains($0) || $0.sameSize(as: selected) ||
            display.current?.sameSize(as: $0) == true }
        var sizes: [Mode] = []
        for mode in pool.sorted(by: { $0.area < $1.area }) where !sizes.contains(where: { $0.sameSize(as: mode) }) {
            let similar = pool.filter { $0.sameSize(as: mode) }
            sizes.append(similar.first { abs($0.hz - selected.hz) < 0.001 } ?? similar.max { $0.hz < $1.hz } ?? mode)
        }
        self.sizes = sizes
        self.selected = selected
        self.standard = standard
        self.rates = catalog.filter { $0.sameSize(as: selected) }.sorted { $0.hz > $1.hz }
        self.nativeWidth = display.panelPixels?.width ?? standard?.pixelsWide ?? selected.pixelsWide
        // An atypical active size is still offered in More sizes but does
        // not take the place of a standard thumbnail.
        let suggestions = sizes.filter { size in
            size.outputRate == selected.outputRate && candidates.contains { $0.sameSize(as: size) }
        }
        if suggestions.count <= 5 {
            previews = suggestions
        } else {
            var keep = Set([0, suggestions.count - 1])
            for i in suggestions.indices where standard?.sameSize(as: suggestions[i]) == true {
                keep.insert(i)
            }
            while keep.count < 5 {
                let distance: (Int) -> Int = { index in keep.map { abs($0 - index) }.min() ?? 0 }
                guard let next = suggestions.indices.max(by: { distance($0) < distance($1) }) else { break }
                keep.insert(next)
            }
            previews = suggestions.indices.filter(keep.contains).map { suggestions[$0] }
        }
    }

    func zoom(_ mode: Mode) -> DesktopZoom {
        DesktopZoom(width: mode.width, height: mode.height, hiDPI: mode.hiDPI, factor: Double(nativeWidth) / Double(mode.width))
    }

    func label(_ mode: Mode) -> String {
        mode.size + (standard?.sameSize(as: mode) == true ? " (Default)" : "") +
            (!mode.hiDPI && sizes.contains { $0.hiDPI && $0.size == mode.size } ? " (1×)" : "")
    }
}
