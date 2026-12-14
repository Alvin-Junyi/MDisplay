import Foundation

/// Test-only displays and signals never appear in the shipped application.
@MainActor
func fixtureStore(_ model: String = "Mac18,1", includePanel: Bool = false,
                  clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) -> DisplayStore {
    let fixture = FixtureDisplays(model)
    fixture.includePanel = includePanel
    return DisplayStore(live: fixture, observe: false, signalService: fixture.output,
                        backlight: FixtureLamp(), signalDelay: .zero, clock: clock)
}

@MainActor
final class FixtureLamp: BacklightDriver {
    var level = Backlight(current: 65, maximum: 100)
    func read(_ screen: Display) async throws -> BrightnessReading {
        guard screen.id.simulated else { throw BrightnessError.changed }
        return BrightnessReading(display: screen.id, port: 0, level: level, method: .simulated)
    }
    func set(_ percent: Double, on screen: Display, expecting previous: BrightnessReading,
             limits: BrightnessRange) async throws -> BrightnessReading {
        guard screen.id.simulated, previous.display == screen.id, previous.level == level,
              let value = level.value(at: percent, within: limits) else { throw BrightnessError.changed }
        level = .init(current: value, maximum: level.maximum)
        return try await read(screen)
    }
}

extension DisplayLink {
    @MainActor static func fixture(profile: MacProfile, screen: Display) -> Self {
        let port = profile.sockets.first(where: { $0.type.isHDMI }) ?? profile.sockets.first
        return Self(port: port, now: SignalTiming(width: 3840, height: 2160, hz: screen.current?.hz ?? 60),
                    maximum: SignalTiming(width: 3840, height: 2160, hz: 165), depth: 10,
                    advertised: MonitorCapabilities(y444: true, y422: true, pq: true),
                    route: port?.type.isHDMI == true ? "HDMI" : "USB-C",
                    cableInfo: port?.type.isHDMI == true ? "Ultra High Speed · 48 Gb/s (test)" : "USB-C · 40 Gb/s (test)")
    }
}

@MainActor
final class FixtureDisplays: DisplayService {
    var includePanel = false
    let output = SimulatedOutput()
    var onDesktopSwitch: ((Mode) -> Void)?
    let computer: MacProfile
    init(_ model: String) { computer = MacProfile.identify(model) }
    private let list = [
        Mode(id: 1, width: 1920, height: 1080, pixelsWide: 3840, pixelsHigh: 2160, hz: 60, isDefault: true),
        Mode(id: 2, width: 2560, height: 1440, pixelsWide: 5120, pixelsHigh: 2880, hz: 120),
        Mode(id: 3, width: 3840, height: 2160, pixelsWide: 3840, pixelsHigh: 2160, hz: 60, isNative: true),
        Mode(id: 4, width: 1920, height: 1080, pixelsWide: 3840, pixelsHigh: 2160, hz: 165),
        Mode(id: 5, width: 1920, height: 1080, pixelsWide: 1920, pixelsHigh: 1080, hz: 60)
    ]
    private var index = 0
    private var hdr = false
    func changeHDR(on id: Display.Identity, from previous: Bool) throws {
        guard id.simulated, previous == hdr else { throw DisplayFailure.changed }
        hdr.toggle()
    }
    func scan() -> [Display] {
        var screen = Display(id: .init(number: 0, simulated: true), name: "4K monitor", diagonal: 27,
                             headroom: 2, hdr: hdr, current: list[index], modes: list)
        output.hdr = hdr
        output.refreshRate = Int(list[index].hz)
        screen.link = .fixture(profile: computer, screen: screen)
        let catalog = try? output.read(screen.id)
        screen.link?.signal = catalog
        if includePanel && (computer.body.isNotebook || computer.body == .iMac) {
            return [screen, Display(id: .init(number: 991_009, simulated: true), name: "Built-in Display",
                                    builtIn: true, current: list.first, modes: list)]
        }
        return [screen]
    }
    func set(_ mode: Mode, on id: Display.Identity, expecting prior: Mode) throws {
        guard id.simulated, prior == list[index], let next = list.firstIndex(of: mode) else {
            throw DisplayFailure.changed
        }
        index = next
        onDesktopSwitch?(mode)
    }
}

@MainActor
final class SimulatedOutput: OutputService {
    var hdr = false
    var refreshRate = 60
    var rgbOnlyAtHighRate = false
    var failNextSwitchAfterWriting = false
    private(set) var writes = [OutputFormat]()
    var selection = 0
    func read(_ id: Display.Identity) throws -> OutputCatalog {
        guard id.simulated else { throw FormatError.changed }
        let tag = hdr ? "HDR10" : "SDR"
        let timing = "3840x2160 \(refreshRate)Hz Fixed"
        let rows = [
            "10 - \(timing) RGB 10bpc \(tag) - RGBFullRange",
            "11 - \(timing) YCbCr 10bpc \(tag) - YCbCr444LimitedRange",
            "12 - \(timing) YCbCr 10bpc \(tag) - YCbCr422LimitedRange"
        ]
        let available = rgbOnlyAtHighRate && refreshRate > 60 ? [rows[0]] : rows
        return try OutputCatalog(display: id, current: rows[selection], list: available.joined(separator: "\n"))
    }
    func switchTo(_ target: OutputFormat, from catalog: OutputCatalog) async throws {
        guard catalog.display.simulated, let index = catalog.options.firstIndex(of: target) else { throw FormatError.changed }
        selection = index
        writes.append(target)
        if failNextSwitchAfterWriting {
            failNextSwitchAfterWriting = false
            throw FormatError.timeout
        }
    }
}

// Legacy text fixtures only. The app reads typed physical modes from macOS.
extension OutputFormat {
    static func parse(_ line: String) -> Self? {
        // Unknown formats or future protocol changes disable the picker instead of guessing.
        let parts = line.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: " - ")
        guard parts.count == 3, let value = UInt64(parts[0]), value > 0,
              String(value) == parts[0] else { return nil }
        let words = parts[1].split(whereSeparator: \.isWhitespace).map(String.init)
        guard let index = words.firstIndex(where: { $0 == "RGB" || $0 == "YCbCr" }),
              index >= 2, words.count == index + 3, words[index + 1].hasSuffix("bpc"),
              let bits = Int(words[index + 1].dropLast(3)), [8, 10, 12, 16].contains(bits),
              ["SDR", "HDR10"].contains(words[index + 2]) else { return nil }
        let timing = words[..<index].joined(separator: " ")
        let size = words[0].split(omittingEmptySubsequences: false) { $0 == "x" || $0 == "×" }
        guard size.count == 2, size.allSatisfy({ (Int($0) ?? 0) > 0 }),
              words[1].hasSuffix("Hz"), let hz = Double(words[1].dropLast(2)),
              hz.isFinite, hz > 0 else { return nil }
        // Parse the format tag itself. Gamut names and any future suffixes cannot identify chroma.
        guard let token = parts[2].split(whereSeparator: \.isWhitespace).first,
              let color = decodeColor(String(token), encoding: words[index], dynamicRange: words[index + 2]) else { return nil }
        return Self(id: parts[0], timing: timing, encoding: words[index], bits: bits,
                    dynamicRange: words[index + 2], range: color.range, chroma: color.chroma)
    }
}

extension OutputCatalog {
    init(display: Display.Identity, current: String, list: String) throws {
        let lines = current.split(whereSeparator: \.isNewline)
        guard lines.count == 1, let actual = OutputFormat.parse(String(lines[0])) else { throw FormatError.unknown }
        let rows = list.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let candidates = rows.compactMap(OutputFormat.parse)
        // Reject duplicate IDs even if one occurrence has an unrecognized format.
        let unique = Dictionary(grouping: rows, by: { $0.components(separatedBy: " - ")[0] })
        let matches = candidates.filter {
            unique[$0.id]?.count == 1 && $0.timing == actual.timing && $0.dynamicRange == actual.dynamicRange
        }
        guard matches.contains(actual) else { throw FormatError.unknown }
        self.display = display
        active = actual
        options = matches
        source = .simulation
    }
}
