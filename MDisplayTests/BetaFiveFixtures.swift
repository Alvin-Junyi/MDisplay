import Foundation

/// Test-only backend. Never touches Core Graphics, ColorSync or a physical monitor.
@MainActor
final class BetaFiveDisplays: DisplayService {
    static func row(width: Int = 3840, height: Int = 2160, hz: Double = 60, range: String = "SDR",
                    tag: String = "RGBFullRange", bits: Int = 10, virtual: Bool = false) -> [String: Any] {
        ["width": width, "height": height, "refreshRate": hz, "hdrMode": range, "bitDepth": bits,
         "colorMode": tag, "colorGamut": range == "SDR" ? "gamut_SRGB" : "gamut_ITU_R_2020",
         "colorModeIsYCbCr": !tag.contains("RGB"), "isVRR": false, "isVirtual": virtual]
    }

    let computer = MacProfile.identify("Mac18,1")
    var screen: Display
    var peers = [Display]()
    var rearrangements = [[DisplayLayout.Command]]()
    var rows = [[String: Any]]()
    var writes = [String]()
    var disconnected = false
    var failAfter: String?
    var refuseSignal = false
    var vanishTargetAfterDesktop = false
    var onWrite: ((String) -> Void)?
    var onRead: ((Display) -> Display)?
    let factory: DisplayColorProfile
    let p3 = DisplayColorProfile(id: "sample-p3", name: "Display P3", url: nil)

    init(rotation: DisplayRotation = .standard, identifiable: Bool = false, name: String = "4K monitor") {
        factory = DisplayColorProfile(id: "factory", name: name, url: nil)
        let id = Display.Identity(number: 881_015, vendor: 901, model: 777, serial: 54321, simulated: !identifiable)
        let profiles = [DisplayColorProfile(id: "sample-aces", name: "ACES CG Linear (Academy Color Encoding System AP1)", url: nil),
                        p3, DisplayColorProfile(id: "sample-srgb", name: "sRGB IEC61966-2.1", url: nil), factory]
        var modes = [Mode]()
        for rate in [60.0, 120.0, 165.0, 30.0] {
            for (w, h, hi) in [(1920,1080,true), (2560,1440,true), (3840,2160,false), (1536,864,true),
                               (2240,1260,true), (3200,1800,true), (1280,720,true), (2560,1440,false),
                               (1920,1080,false), (1600,900,false), (960,540,true)] {
                let mode = Mode(id: Int32(modes.count + 1), width: w, height: h, pixelsWide: hi ? w * 2 : w,
                                pixelsHigh: hi ? h * 2 : h, hz: rate, isDefault: modes.isEmpty,
                                isNative: w == 3840 || (w == 1920 && hi))
                modes.append(mode.oriented(from: .standard, to: rotation))
            }
        }
        screen = Display(id: id, name: name, diagonal: 27, headroom: 2, hdr: false, current: modes.first,
                         modes: modes, rotation: rotation, rotatable: true,
                         profiles: DisplayProfiles(active: factory, options: profiles))
        rows = [
            Self.row(), Self.row(tag: "YCbCr444LimitedRange"), Self.row(tag: "RGBFullRange", bits: 8),
            Self.row(hz: 120), Self.row(hz: 59.94), Self.row(hz: 30), Self.row(hz: 165),
            Self.row(range: "HDR10", tag: "HDR10_RGBFullRange"),
            Self.row(range: "Dolby-LLDV", tag: "DolbyVision_422LimitedRange", bits: 12),
            Self.row(hz: 165, range: "Dolby-LLDV", tag: "DolbyVision_422LimitedRange", bits: 12, virtual: true),
            Self.row(width: 2560, height: 1440, hz: 165), Self.row(width: 2560, height: 1440, hz: 60),
            Self.row(width: 2560, height: 1440, hz: 165, range: "HDR10"),
            Self.row(width: 2560, height: 1440, hz: 165, range: "Dolby-LLDV", tag: "422LimitedRange", bits: 12),
            Self.row(width: 1920, height: 1080, hz: 60), Self.row(width: 1600, height: 900, hz: 60),
            Self.row(width: 1600, height: 900, hz: 60, range: "HDR10", virtual: true),
            Self.row(width: 1600, height: 900, hz: 144, range: "HDR10"),
            Self.row(width: 7680, height: 4320, hz: 60, virtual: true)
        ]
        var link = DisplayLink.fixture(profile: computer, screen: screen)
        link.advertised?.dolbyVideoBlock = true
        link.advertised?.dolbyConfiguration = true
        screen.link = link
        install(rows[0])
    }

    func install(_ row: [String: Any], writable: Bool = true) {
        let id = screen.id
        let physical = PhysicalModes(current: row, modes: rows, writable: writable)
        let catalog = SystemSignal.catalog(for: id, current: row, modes: rows, writable: writable)
        screen.link?.signal = catalog
        screen.link?.physical = physical
        screen.link?.currentRange = SystemSignal.videoRange(row)
        screen.link?.now = physical?.active.timing
        screen.link?.reportedRanges = Set(rows.compactMap(SystemSignal.videoRange))
        screen.hdr = physical?.active.hdr
    }

    private(set) var scans = 0
    func scan() -> [Display] {
        scans += 1
        return (disconnected ? [] : [onRead?(screen) ?? screen]) + peers
    }

    func attachPanel() {
        var modes: [Mode] = []
        for (w, h) in [(1512,982), (1024,665), (1147,745), (1352,878), (1800,1169), (1512,945)] {
            for hz in [120.0, 60.0, 59.939987, 50, 48, 47.949997] {
                modes.append(Mode(id: 600 + Int32(modes.count), width: w, height: h,
                                  pixelsWide: w * 2, pixelsHigh: h * 2, hz: hz,
                                  isDefault: modes.isEmpty, isNative: h == 982))
            }
        }
        let xdr = ReferencePreset(id: Data([1]), index: 0, name: "Apple XDR Display (P3-1600 nits)")
        let sdr = ReferencePreset(id: Data([2]), index: 1, name: "Apple Display (P3-600 nits)")
        let reference = ReferencePreset(id: Data([3]), index: 8, name: "Design & Print (P3-D50)",
                                        blocksAutomatic: true, blocksTone: true, blocksNightShift: true)
        let settings = BuiltInPanel(automatic: true, trueTone: true, preset: xdr, presets: [xdr, sdr, reference])
        let slot = DisplayPlacement(frame: CGRect(x: 0, y: 0, width: 1512, height: 982), main: true)
        let panel = Display(id: .init(number: 772_055, simulated: true), name: "Built-in Display",
                            builtIn: true, diagonal: 14.2, current: modes.first, modes: modes,
                            placement: slot, panel: settings)
        peers = [panel]
        screen.placement = DisplayPlacement(frame: CGRect(x: 1512, y: -120, width: 1920, height: 1080), main: false)
    }

    func changePanel(_ edit: PanelEdit, on id: Display.Identity, expecting previous: PanelState) throws {
        guard id.simulated, let i = peers.firstIndex(where: { $0.id == id }),
              PanelState(peers[i]) == previous, previous.accepts(edit, on: peers[i]) else {
            throw DisplayFailure.changed
        }
        switch edit {
        case .desktop(let mode):
            peers[i].current = mode
            peers[i].placement?.frame.size = CGSize(width: mode.width, height: mode.height)
            try record("panel mode")
        case .preset(let value):
            peers[i].panel?.preset = value
            peers[i].panel?.automatic = value.blocksAutomatic ? nil : true
            peers[i].panel?.trueTone = value.blocksTone ? nil : true
            try record("panel preset")
        case .profile(let value):
            guard let options = peers[i].profiles?.options else { throw DisplayFailure.changed }
            peers[i].profiles = DisplayProfiles(active: value, options: options)
            try record("panel ICC")
        case .automatic(let value):
            peers[i].panel?.automatic = value
            try record("automatic")
        case .trueTone(let value):
            peers[i].panel?.trueTone = value
            try record("tone")
        }
    }

    func arrange(_ target: DisplayLayout, expecting previous: DisplayLayout) throws {
        guard previous.positions.keys.allSatisfy(\.simulated), DisplayLayout(scan()) == previous else {
            throw DisplayFailure.changed
        }
        let commands = try target.commands(from: previous)
        rearrangements.append(commands)
        func update(_ item: inout Display) {
            item.placement = target.positions[item.id]
            item.mirrored = item.placement?.source != nil || target.positions.values.contains { $0.source == item.id.number }
            item.inactive = item.placement?.source != nil
            if let mirror = item.placement?.source {
                item.placement?.frame = target.positions.first { $0.key.number == mirror }?.value.frame ?? .zero
            }
        }
        update(&screen)
        for index in peers.indices { update(&peers[index]) }
        try record("role")
    }

    private func record(_ kind: String) throws {
        writes.append(kind)
        onWrite?(kind)
        if failAfter == kind {
            failAfter = nil
            throw DisplayFailure.rejected
        }
    }

    func set(_ mode: Mode, on identity: Display.Identity, expecting prior: Mode) throws {
        guard screen.id == identity, screen.current == prior, screen.modes.contains(mode) else { throw DisplayFailure.changed }
        screen.current = mode
        if vanishTargetAfterDesktop {
            rows.removeAll { SystemSignal.videoRange($0) == "Dolby Vision" }
            install(rows[0])
        }
        try record("desktop")
    }

    func changeHDR(on id: Display.Identity, from previous: Bool) throws {
        guard id == screen.id, screen.hdr == previous else { throw DisplayFailure.changed }
        screen.hdr = !previous
        try record("hdr")
    }

    func setMirrorSignal(_ next: SystemSignal, on id: Display.Identity, source: Display.Identity, expecting previous: SystemSignal) throws {
        guard id.simulated, source.simulated, screen.mirrored, screen.placement?.source == source.number,
              peers.contains(where: { $0.id == source && $0.mirrored }), next.hasSameTransport(as: previous) else {
            throw FormatError.changed
        }
        try setSignal(next, on: id, expecting: previous)
    }

    func setSignal(_ next: SystemSignal, on id: Display.Identity, expecting previous: SystemSignal) throws {
        guard !refuseSignal, id == screen.id, screen.link?.physical?.active == previous,
              let row = rows.first(where: { SystemSignal($0, allowDolby: true) == next }) else { throw FormatError.rejected }
        install(row)
        try record("signal")
    }

    func rotate(_ angle: DisplayRotation, on id: Display.Identity, expecting previous: DisplayRotation) throws {
        guard id == screen.id, screen.rotation == previous, let current = screen.current else { throw DisplayFailure.changed }
        let target = current.oriented(from: previous, to: angle)
        screen.modes = screen.modes.map {
            let m = $0.oriented(from: previous, to: angle)
            return Mode(id: m.id + 100, width: m.width, height: m.height, pixelsWide: m.pixelsWide,
                        pixelsHigh: m.pixelsHigh, hz: m.hz, isDefault: m.isDefault, isNative: m.isNative,
                        allowed: m.allowed, adaptive: m.adaptive)
        }
        screen.current = screen.modes.first { $0.sameSettings(as: target) }
        screen.rotation = angle
        try record("rotation")
    }

    func setProfile(_ profile: DisplayColorProfile, on id: Display.Identity, expecting prior: DisplayColorProfile) throws {
        guard id == screen.id, let profiles = screen.profiles, profiles.active == prior,
              profiles.options.contains(profile) else { throw DisplayFailure.changed }
        screen.profiles = DisplayProfiles(active: profile, options: profiles.options)
        try record("profile")
    }
}

actor FixtureControls: MonitorControlDriver {
    var values: [MonitorFeature: UInt16] = [.contrast: 75, .sharpness: 50, .volume: 25]
    var scans = 0
    var writes = [MonitorFeature]()
    func discover(_ id: Display.Identity) async throws -> [MonitorReading] {
        guard id.simulated else { throw MonitorError.changed }
        scans += 1
        return MonitorFeature.allCases.compactMap { feature in
            values[feature].map { MonitorReading(display: id, port: 44, feature: feature,
                                                level: Backlight(current: $0, maximum: 100)) }
        }
    }
    func adjust(_ target: UInt16, expecting prior: MonitorReading) async throws -> MonitorReading {
        guard prior.display.simulated, prior.port == 44, prior.level.current == values[prior.feature] else {
            throw MonitorError.changed
        }
        values[prior.feature] = target
        writes.append(prior.feature)
        return MonitorReading(display: prior.display, port: 44, feature: prior.feature,
                              level: Backlight(current: target, maximum: 100))
    }
}

@MainActor
func betaFiveStore(_ backend: BetaFiveDisplays? = nil, controls: FixtureControls = FixtureControls(),
                   clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) -> DisplayStore {
    let service = backend ?? BetaFiveDisplays()
    if backend == nil { service.attachPanel() }
    let store = DisplayStore(live: service, observe: false, backlight: FixtureLamp(),
                             signalDelay: .zero, controls: controls, clock: clock)
    store.select(service.screen.id)
    return store
}
