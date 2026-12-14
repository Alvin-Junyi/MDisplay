import AppKit
import CoreGraphics
import IOKit.graphics

@MainActor
protocol DisplayService {
    var computer: MacProfile { get }
    func scan() throws -> [Display]
    func arrange(_ target: DisplayLayout, expecting previous: DisplayLayout) throws
    func changePanel(_ edit: PanelEdit, on id: Display.Identity, expecting previous: PanelState) throws
    func changeHDR(on id: Display.Identity, from previous: Bool) throws
    func set(_ mode: Mode, on identity: Display.Identity, expecting: Mode) throws
    func setSignal(_ signal: SystemSignal, on identity: Display.Identity, expecting: SystemSignal) throws
    func setMirrorSignal(_ signal: SystemSignal, on identity: Display.Identity, source: Display.Identity, expecting previous: SystemSignal) throws
    func rotate(_ angle: DisplayRotation, on identity: Display.Identity, expecting: DisplayRotation) throws
    func setProfile(_ profile: DisplayColorProfile, on identity: Display.Identity, expecting: DisplayColorProfile) throws
}

extension DisplayService {
    func setMirrorSignal(_ signal: SystemSignal, on identity: Display.Identity, source: Display.Identity, expecting previous: SystemSignal) throws {
        throw DisplayFailure.unavailable
    }
    func changePanel(_ edit: PanelEdit, on id: Display.Identity, expecting previous: PanelState) throws {
        throw DisplayFailure.unavailable
    }
    func arrange(_ target: DisplayLayout, expecting previous: DisplayLayout) throws {
        throw DisplayFailure.unavailable
    }
    var computer: MacProfile { PhysicalLinks.computer }
    func setSignal(_ signal: SystemSignal, on identity: Display.Identity, expecting: SystemSignal) throws {
        throw DisplayFailure.unavailable
    }
    func rotate(_ angle: DisplayRotation, on identity: Display.Identity, expecting: DisplayRotation) throws {
        throw DisplayFailure.unavailable
    }
    func setProfile(_ profile: DisplayColorProfile, on identity: Display.Identity, expecting: DisplayColorProfile) throws {
        throw DisplayFailure.unavailable
    }
}

enum DisplayFailure: LocalizedError {
    case unavailable, changed, rejected
    var errorDescription: String? {
        switch self {
        case .unavailable: return "macOS couldn’t list the displays. Try refreshing."
        case .changed: return "The display or its settings changed. Refresh and try again."
        case .rejected: return "macOS declined the change. Exit full screen or check Displays in System Settings."
        }
    }
}

/// Core Graphics reports the *ceiling* for both fixed and variable modes on
/// some Macs. These optional, read-only SkyLight queries distinguish the IDs.
/// Writes always use a real CGDisplayMode, including for previews and undo.
struct AdaptiveModeReader {
    private typealias Index = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Int32>) -> Int32
    private typealias Flag = @convention(c) (CGDirectDisplayID, Int32) -> Bool
    private typealias Minimum = @convention(c) (CGDirectDisplayID, Int32, UnsafeMutablePointer<Float>) -> Int32
    private struct Queries {
        let current: Index
        let count: Index
        let variable: Flag
        let minimum: Minimum?
    }
    private static let queries: Queries? = {
        guard let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL),
              let current = dlsym(sky, "SLSGetCurrentDisplayMode"),
              let count = dlsym(sky, "SLSGetNumberOfDisplayModes"),
              let flag = dlsym(sky, "SLSIsDisplayModeVRR") else { return nil }
        return Queries(current: unsafeBitCast(current, to: Index.self),
                       count: unsafeBitCast(count, to: Index.self),
                       variable: unsafeBitCast(flag, to: Flag.self),
                       minimum: dlsym(sky, "SLSGetDisplayModeMinRefreshRate").map { unsafeBitCast($0, to: Minimum.self) })
    }()

    private let display: CGDirectDisplayID
    let count: Int32

    init?(_ display: CGDirectDisplayID, current: CGDisplayMode?) {
        // Leave the built-in panel's ProMotion controls to PanelServices.
        guard let q = Self.queries, let current, CGDisplayIsBuiltin(display) == 0,
              CGDisplayIsOnline(display) != 0, CGDisplayIsActive(display) != 0 else { return nil }
        var active: Int32 = -1, count: Int32 = 0
        guard q.current(display, &active) == 0, active == current.ioDisplayModeID,
              q.count(display, &count) == 0, (1...65535).contains(count), (0..<count).contains(active) else { return nil }
        self.display = display
        self.count = count
    }

    func read(_ source: CGDisplayMode) -> AdaptiveRefresh? {
        let index = source.ioDisplayModeID
        guard let q = Self.queries, (0..<count).contains(index), q.variable(display, index) else { return nil }
        var minimum: Float = 0
        let reported = q.minimum?(display, index, &minimum) == 0 ? Double(minimum) : nil
        return AdaptiveRefresh(minimum: reported, maximum: source.refreshRate)
    }
}

extension Mode {
    init(_ source: CGDisplayMode, reader: AdaptiveModeReader?) {
        let excluded = UInt32(kDisplayModeInterlacedFlag | kDisplayModeStretchedFlag |
                              kDisplayModeNeverShowFlag | kDisplayModeRequiresPanFlag |
                              kDisplayModeNotGraphicsQualityFlag)
        let flags = source.ioFlags
        self.init(id: source.ioDisplayModeID, width: source.width, height: source.height,
                  pixelsWide: source.pixelWidth, pixelsHigh: source.pixelHeight, hz: source.refreshRate,
                  isDefault: flags & UInt32(kDisplayModeDefaultFlag) != 0,
                  isNative: flags & UInt32(kDisplayModeNativeFlag) != 0,
                  allowed: source.isUsableForDesktopGUI() && flags & excluded == 0,
                  adaptive: reader?.read(source))
    }
}

@MainActor
struct MacDisplays: DisplayService {
    func rotate(_ angle: DisplayRotation, on id: Display.Identity, expecting previous: DisplayRotation) throws {
        try DisplayRotation.set(angle, on: id, expecting: previous)
    }

    func setProfile(_ profile: DisplayColorProfile, on id: Display.Identity, expecting previous: DisplayColorProfile) throws {
        try DisplayColorSync.set(profile, on: id, expecting: previous)
    }

    func setSignal(_ signal: SystemSignal, on identity: Display.Identity, expecting previous: SystemSignal) throws {
        try NativeOutput.setPhysical(signal, on: identity, expecting: previous)
    }

    func changeHDR(on id: Display.Identity, from previous: Bool) throws {
        try HDRControl.change(id, from: previous)
    }

    private func catalog(_ number: CGDirectDisplayID) -> [CGDisplayMode] {
        // macOS can omit the active HiDPI mode in favor of a 1× mode of the same
        // logical size. Request both, then filter by desktop usability and flags.
        let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
        if let modes = CGDisplayCopyAllDisplayModes(number, options) as? [CGDisplayMode], !modes.isEmpty {
            return modes
        }
        return CGDisplayCopyAllDisplayModes(number, nil) as? [CGDisplayMode] ?? []
    }

    func scan() throws -> [Display] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success else { throw DisplayFailure.unavailable }
        var numbers = [CGDirectDisplayID](repeating: 0, count: Int(count) + 4)
        let capacity = UInt32(numbers.count)
        guard CGGetOnlineDisplayList(capacity, &numbers, &count) == .success else { throw DisplayFailure.unavailable }
        let screens = NSScreen.screens
        var result = numbers.prefix(Int(count)).map { number in
            let screen = screens.first { ($0.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value == number }
            let size = CGDisplayScreenSize(number)
            let inches = hypot(size.width, size.height) / 25.4
            let fallback = CGDisplayIsBuiltin(number) != 0 ? "Built-in display" : "Display \(CGDisplayUnitNumber(number))"
            let name = screen?.localizedName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let id = Display.Identity.live(number)
            let current = CGDisplayCopyDisplayMode(number)
            let reader = AdaptiveModeReader(number, current: current)
            return Display(id: id, name: name.isEmpty ? fallback : name,
                           builtIn: CGDisplayIsBuiltin(number) != 0,
                           mirrored: CGDisplayIsInMirrorSet(number) != 0,
                           inactive: CGDisplayIsActive(number) == 0 || CGDisplayIsAsleep(number) != 0,
                           diagonal: size.width > 0 && size.height > 0 && (3...160).contains(inches) ? inches : nil,
                           headroom: screen.map { Double($0.maximumPotentialExtendedDynamicRangeColorComponentValue) },
                           hdr: HDRControl.read(id),
                           current: current.map { Mode($0, reader: reader) },
                           modes: catalog(number).map { Mode($0, reader: reader) },
                           rotation: DisplayRotation.read(id), placement: DisplayPlacement.read(number))
        }.sorted {
            if $0.builtIn != $1.builtIn { return !$0.builtIn }
            return $0.id.number < $1.id.number
        }
        PhysicalLinks.attach(to: &result)
        let participants = result
        for index in result.indices where result[index].mirrored && !result[index].builtIn {
            let source = result[index].placement?.source ?? result[index].id.number
            if let root = participants.first(where: { $0.id.number == source && $0.placement?.source == nil && $0.mirrored }) {
                NativeOutput.attachMirror(to: &result[index], source: root.id)
            }
        }
        for index in result.indices where result[index].builtIn {
            result[index].panel = PanelServices.read(result[index].id)
        }
        let needsProfiles = result.contains { $0.canConfigure || ($0.panelAvailable && $0.panel?.preset == nil) }
        let profiles = needsProfiles ? DisplayColorSync.installed() : []
        for index in result.indices where result[index].panelAvailable && result[index].panel?.preset == nil {
            result[index].profiles = DisplayColorSync.read(result[index].id, installed: profiles, builtIn: true)
        }
        for index in result.indices where result[index].canConfigure {
            NativeOutput.attach(to: &result[index])
            let display = result[index]
            result[index].rotatable = display.rotation != nil && DisplayRotation.available &&
                (display.link?.now != nil || display.link?.port != nil || display.rotation != .standard)
            result[index].profiles = DisplayColorSync.read(display.id, installed: profiles)
        }
        return result
    }

    func set(_ mode: Mode, on id: Display.Identity, expecting prior: Mode) throws {
        try setDesktop(mode, on: id, expecting: prior, builtIn: false)
    }

    func changePanel(_ edit: PanelEdit, on id: Display.Identity, expecting previous: PanelState) throws {
        guard id.isCurrentPanel, let display = try scan().first(where: { $0.id == id }),
              PanelState(display) == previous, previous.accepts(edit, on: display) else { throw DisplayFailure.changed }
        if case .desktop(let mode) = edit {
            try setDesktop(mode, on: id, expecting: previous.mode, builtIn: true)
        } else {
            try PanelServices.request(edit, on: id, expecting: previous)
        }
    }

    private func setDesktop(_ mode: Mode, on id: Display.Identity, expecting prior: Mode, builtIn: Bool) throws {
        let n = id.number
        guard !id.simulated, CGDisplayIsOnline(n) != 0, CGDisplayIsActive(n) != 0,
              (CGDisplayIsBuiltin(n) != 0) == builtIn, CGDisplayIsInMirrorSet(n) == 0, CGDisplayIsAsleep(n) == 0,
              Display.Identity.live(n) == id, let raw = CGDisplayCopyDisplayMode(n) else { throw DisplayFailure.changed }
        let reader = AdaptiveModeReader(n, current: raw)
        let current = Mode(raw, reader: reader)
        guard current.id == prior.id, current.sameSettings(as: prior), mode.valid,
              let target = catalog(n).first(where: {
                  guard $0.ioDisplayModeID == mode.id else { return false }
                  let candidate = Mode($0, reader: reader)
                  return candidate.valid && candidate.id == mode.id && candidate.sameSettings(as: mode)
              }) else { throw DisplayFailure.changed }
        // App-lifetime changes only. macOS also restores its saved configuration on quit.
        guard CGDisplaySetDisplayMode(n, target, nil) == .success else { throw DisplayFailure.rejected }
    }
}
