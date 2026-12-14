import Foundation

/// Logical size and backing pixels describe the Mac desktop. Neither proves HDMI link timing.
struct Mode: Hashable, Identifiable {
    let id: Int32
    let width: Int
    let height: Int
    let pixelsWide: Int
    let pixelsHigh: Int
    let hz: Double
    var isDefault = false
    var isNative = false
    var allowed = true
    // A fixed mode and an adaptive mode can have the same dimensions and Hz.
    var adaptive: AdaptiveRefresh?

    var valid: Bool {
        allowed && width > 0 && height > 0 && pixelsWide > 0 && pixelsHigh > 0
            && hz.isFinite && hz >= 0
    }
    var hiDPI: Bool { pixelsWide >= 2 * width && pixelsHigh >= 2 * height }
    var scaling: String {
        guard width > 0, height > 0 else { return "Unknown" }
        let scale = Double(pixelsWide) / Double(width)
        return scale.formatted(.number.precision(.fractionLength(0...2))) + "×" + (hiDPI ? " HiDPI" : "")
    }
    var area: Double { Double(width) * Double(height) }
    var pixelArea: Double { Double(pixelsWide) * Double(pixelsHigh) }
    var ratio: Double { Double(width) / Double(max(1, height)) }
    var size: String { "\(width) × \(height)" }
    var outputRate: OutputRate { OutputRate(hertz: hz, variable: adaptive != nil, minimum: adaptive?.minimum) }
    var rate: String { outputRate.label }
    var summary: String { size + " · " + rate + (hiDPI ? " · HiDPI" : "") }

    /// Exclude aliases with identical user-visible settings, while retaining the active ID.
    func sameSize(as other: Mode) -> Bool {
        width == other.width && height == other.height &&
        pixelsWide == other.pixelsWide && pixelsHigh == other.pixelsHigh
    }
    func sameSettings(as other: Mode) -> Bool {
        sameSize(as: other) && abs(hz - other.hz) < 0.001 && adaptive == other.adaptive
    }
}

struct Display: Identifiable {
    // Match callbacks to the same connection. Never persist a CGDirectDisplayID across launches.
    struct Identity: Hashable {
        let number: UInt32
        var vendor: UInt32 = 0
        var model: UInt32 = 0
        var serial: UInt32 = 0
        var unit: UInt32 = 0
        var simulated = false
    }

    let id: Identity
    let name: String
    var builtIn = false
    var mirrored = false
    var inactive = false
    var diagonal: Double?
    var headroom: Double?
    var hdr: Bool?
    var current: Mode?
    var modes: [Mode]
    var link: DisplayLink?
    var rotation: DisplayRotation?
    var rotatable = false
    var profiles: DisplayProfiles?
    var placement: DisplayPlacement?
    var panel: BuiltInPanel?
    var axesSwapped: Bool? { rotation?.swapsAxes }
    var kind: String {
        if builtIn { return "Built-in" }
        return "External"
    }
    var canConfigure: Bool { !builtIn && !mirrored && !inactive }
    var hdrActive: Bool {
        if hdr == true { return true }
        let range = link?.currentRange ?? link?.signal?.active.dynamicRange
        return range.map { $0 != "SDR" } ?? false
    }
    var restriction: String? {
        if builtIn { return "Use the built-in display controls for this panel." }
        if mirrored { return "Mirroring is on. Extend the desktop to change this display independently." }
        if inactive { return "This display is inactive. Wake it to see available settings." }
        guard let current, current.valid else { return "macOS didn’t report a restorable desktop mode. Preview is unavailable." }
        if !modes.contains(where: { $0.valid && $0.id == current.id && $0.sameSettings(as: current) }) {
            return "The current mode isn’t in the available list. Preview is unavailable."
        }
        return nil
    }

    var choices: [Mode] {
        var result: [Mode] = []
        let ordered = modes.filter(\.valid).sorted {
            if $0.area != $1.area { return $0.area > $1.area }
            if $0.hiDPI != $1.hiDPI { return $0.hiDPI }
            if $0.hz != $1.hz { return $0.hz > $1.hz }
            if ($0.adaptive == nil) != ($1.adaptive == nil) { return $0.adaptive == nil }
            return $0.id < $1.id
        }
        for mode in ordered {
            if let index = result.firstIndex(where: { $0.sameSettings(as: mode) }) {
                if current?.id == mode.id { result[index] = mode }
            } else {
                result.append(mode)
            }
        }
        return result
    }
}

struct Suggestion {
    let mode: Mode
    let reason: String
}

enum Advisor {
    /// Resolution means the panel timing, not the largest virtual render surface.
    /// Choose a single supported combination, never a mix of incompatible maxima.
    static func recommend(for screen: Display) -> Suggestion? {
        let choices = screen.choices
        guard !choices.isEmpty else { return nil }
        let active = choices.first { $0.id == screen.current?.id && screen.current?.sameSettings(as: $0) == true }
        let native = choices.filter(\.isNative).max { $0.pixelArea < $1.pixelArea }
        let standard = choices.first(where: \.isDefault)
        guard let reference = native ?? standard ?? active else { return nil }
        let compatible = choices.filter { abs($0.ratio / reference.ratio - 1) <= 0.025 }
        guard !compatible.isEmpty else { return nil }

        // A rotated monitor advertises its landscape timing but renders a portrait desktop.
        let input = screen.link?.maximum
        let target = input.map { [min($0.width, $0.height), max($0.width, $0.height)] } ??
            native.map { [min($0.pixelsWide, $0.pixelsHigh), max($0.pixelsWide, $0.pixelsHigh)] }
        var pool = compatible
        if let target {
            let exact = compatible.filter {
                [min($0.pixelsWide, $0.pixelsHigh), max($0.pixelsWide, $0.pixelsHigh)] == target
            }
            if !exact.isEmpty { pool = exact }
            else if let native { pool = compatible.filter { $0.pixelArea == native.pixelArea } }
            else if let active {
                return Suggestion(mode: active, reason: "macOS didn’t expose an exact match for the maximum input. Keeping the current desktop.")
            } else { return nil }
        } else {
            // With no panel metadata, a compatible HiDPI or default mode is safer than
            // guessing which oversized backing buffer represents the physical panel.
            let hiDPI = compatible.filter(\.hiDPI)
            if !hiDPI.isEmpty { pool = hiDPI }
            else if let maxArea = compatible.map(\.area).max() { pool = compatible.filter { $0.area == maxArea } }
        }
        if let limit = input?.hz {
            let available = pool.filter { $0.hz <= limit + 0.1 }
            guard !available.isEmpty else { return nil }
            pool = available
        }
        let fastest = pool.map(\.hz).max() ?? 0
        if fastest == 0, let active, pool.contains(active) {
            return Suggestion(mode: active, reason: "macOS manages the refresh rate. Keeping the current timing.")
        }
        guard fastest > 0 || pool.contains(where: \.isNative) else { return nil }
        let atSpeed = pool.filter { $0.hz == fastest }
        func score(_ option: Mode) -> Int {
            (option.hiDPI ? 32 : 0) + (option.id == active?.id ? 16 : 0)
                + ((option.adaptive != nil) == (active?.adaptive != nil) ? 8 : 0)
                + (option.isNative ? 4 : 0) + (option.isDefault ? 2 : 0)
        }
        guard let chosen = atSpeed.max(by: { score($0) < score($1) }) else { return nil }
        var text = target == nil ? "Best matching desktop from the available modes." :
            "Uses the highest matching resolution and the fastest listed refresh rate at that resolution."
        if chosen.hiDPI { text += " HiDPI keeps text sharp." }
        else { text += " HiDPI isn’t listed for this combination." }
        if let active, active.hz == 0, chosen.hz > 0 {
            text += " This changes the system-managed refresh rate to " + chosen.rate + "."
        }
        return Suggestion(mode: chosen, reason: text)
    }
}

extension Display {
    var outputSummary: String {
        if let now = link?.now {
            if let adaptiveRate { return now.size + " · " + adaptiveRate.label }
            return now.label
        }
        return current.map { "Desktop · " + $0.summary } ?? "Output unknown"
    }
    var inputSummary: String {
        if let value = connectionLimit?.advertised ?? link?.reportedMaximum { return value.label }
        if let best = Advisor.recommend(for: self) { return "Best desktop · " + best.mode.summary }
        return "Maximum input unknown"
    }
    var report: String {
        var rows = [
            "MDisplay • " + name,
            "Display: " + kind,
            "Reported diagonal: " + (diagonal.map { String(format: "%.1f in", $0) } ?? "Unknown"),
            "Port: " + (link?.port.map { $0.name + " · " + $0.position } ?? "Unknown"),
            "Signal timing: " + (link?.now?.label ?? "Unknown"),
            "Reported signal range: " + (link?.currentRange ?? "Unknown"),
            "Highest timing on this connection: " + (link?.reportedMaximum?.label ?? "Unknown"),
            "Desktop: " + (current?.summary ?? "Unknown"),
            "Render scale: " + (current?.scaling ?? "Unknown"),
            "Rotation: " + (rotation?.label ?? "Unknown"),
            "Backing pixels: " + (current.map { "\($0.pixelsWide) × \($0.pixelsHigh)" } ?? "Unknown"),
            "System HDR switch: " + (hdr.map { $0 ? "On" : "Off" } ?? "Unknown"),
            "Available desktop modes: \(choices.count)"
        ]
        if let timing = link?.advertisedTiming { rows.append("Display timing advertised · " + timing.label) }
        if let speed = link?.driverRate { rows.append("Upstream · " + speed) }
        if let info = link?.advertised?.hdmiForum { rows.append("HDMI · " + info.label) }
        if let limit = connectionLimit { rows.append(limit.summary) }
        if let signal = verifiedSignal, let current {
            rows.append("Desktop zoom: " + OutputSelection(mode: current, signal: signal).zoom.label)
            rows.append("Verified physical mode list: " + (link?.physical?.writable == true ? "Available" : "Read only"))
        } else if let now = link?.now, let current, current.valid {
            let zoom = DesktopSelection(mode: current, size: now.outputSize, timing: now).zoom
            rows.append("Desktop zoom: " + zoom.label)
        }
        if !builtIn, let menu = OutputMenu(physical: OutputOptions(display: self), desktop: DesktopOptions(display: self)) {
            rows.append("Refresh choices at current scale: " + menu.rates.map(\.label).joined(separator: ", "))
        }
        if let profiles {
            // Profile filenames and custom descriptions can contain identifying data.
            rows.append("ColorSync profile: " + (profiles.active.factory ? "Factory" : "Custom"))
        }
        if let restriction { rows.append(restriction) }
        if canConfigure, let answer = Advisor.recommend(for: self) {
            rows.append("Best matching desktop: " + answer.mode.summary)
        }
        return rows.joined(separator: "\n")
    }
}
