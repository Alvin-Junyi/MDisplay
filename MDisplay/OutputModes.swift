import Foundation

/// The driver describes physical timings in connector order. Core Graphics
/// reports the desktop after rotation. Neither dimension here is a render buffer.
struct OutputSize: Hashable {
    let width: Int
    let height: Int
    init(width: Int, height: Int) {
        self.width = max(width, height)
        self.height = min(width, height)
    }
    var area: Int { width * height }
    var label: String { "\(width) × \(height)" }
}

/// Only created for an explicit per-mode Adaptive Sync flag. A missing lower
/// endpoint does not make a variable mode a fixed one.
struct AdaptiveRefresh: Hashable, Codable {
    let minimum: Double?
    init(minimum: Double?, maximum: Double) {
        self.minimum = minimum.flatMap { $0.isFinite && $0 >= 1 && $0 < maximum ? $0 : nil }
    }
}

struct OutputRate: Hashable {
    let hertz: Double
    let variable: Bool
    var minimum: Double? = nil
    var label: String {
        guard hertz > 0 else { return variable ? "Variable" : "System managed" }
        let top = hertz.formatted(.number.precision(.fractionLength(0...2))) + " Hz"
        guard variable else { return top }
        guard let minimum else { return "Variable (up to " + top + ")" }
        return "Variable (" + minimum.formatted(.number.precision(.fractionLength(0...2))) + "–" + top + ")"
    }

    static func menuOrder(_ lhs: Self, _ rhs: Self) -> Bool {
        if lhs.variable != rhs.variable { return lhs.variable }
        if lhs.hertz != rhs.hertz { return lhs.hertz > rhs.hertz }
        return (lhs.minimum ?? 0) < (rhs.minimum ?? 0)
    }

    /// CG often reports 60 for 59.94 or 59.95. Keep the exact connector timing
    /// for selection and verification. Never treat a rounded rate as a signal.
    func canRender(_ rate: Double) -> Bool {
        guard rate > 0 else { return variable }
        if abs(hertz - rate) < 0.01 { return true }
        // For example, the registry may report 164.9174,
        // QuartzCore 164.92 and Core Graphics exactly 165. Only relax the
        // desktop pairing for a rounded integer. The wire timing stays exact.
        let rounding = min(0.49, max(0.065, rate * 0.001))
        return rate == rate.rounded() &&
            (abs(hertz - rate) < rounding || abs(hertz - rate * 1000 / 1001) < 0.01)
    }
}

extension SystemSignal {
    var resolution: OutputSize { .init(width: width, height: height) }
    var rate: OutputRate { .init(hertz: refresh, variable: variable) }
    var timing: SignalTiming { .init(width: width, height: height, hz: refresh) }
    var dolby: Bool { format.dynamicRange == "Dolby Vision" }
    var hdr: Bool { format.dynamicRange != "SDR" }

    func hasSameTransport(as other: Self) -> Bool {
        variable == other.variable && gamut == other.gamut && format.dynamicRange == other.format.dynamicRange &&
        format.encoding == other.format.encoding && format.range == other.format.range &&
        format.bits == other.format.bits && format.chroma == other.format.chroma
    }

    func matches(_ timing: SignalTiming) -> Bool {
        width == timing.width && height == timing.height && abs(refresh - timing.hz) < 0.01
    }

    /// QuartzCore includes the display's current gamut in every mode ID.
    /// Changing dynamic range can relabel the entire table, including the
    /// return mode. Match only a unique row with the same signal on the wire.
    func sameOutput(as other: Self) -> Bool {
        width == other.width && height == other.height && variable == other.variable &&
        format.timing == other.format.timing && format.sameColor(as: other.format)
    }
}

/// Only unambiguous, nonvirtual, progressive signal descriptions are writable.
/// The original is required in the same list so that a preview can be reversed.
struct PhysicalModes: Equatable {
    private(set) var active: SystemSignal
    let options: [SystemSignal]
    let writable: Bool

    init?(current: [String: Any], modes: [[String: Any]], writable: Bool) {
        guard let signal = SystemSignal(current, allowDolby: true) else { return nil }
        let parsed = modes.compactMap { SystemSignal($0, allowDolby: true) }
        let counts = Dictionary(grouping: parsed, by: { $0.format.id })
        let unique = parsed.filter { counts[$0.format.id]?.count == 1 }
        active = signal
        self.writable = writable && unique.contains(signal)
        options = self.writable ? unique : [signal]
    }

    /// The system HDR switch and the per-desktop list can both advance
    /// before QuartzCore's currentMode. Only reuse a real, unique entry from
    /// this scan, with a separately measured wire timing and the same VRR flag.
    func reconcilingRange(_ format: OutputFormat, mode: Mode, measured: SignalTiming) -> Self? {
        guard writable, !active.dolby, active.format.dynamicRange != format.dynamicRange,
              measured.rateMatches(mode) else { return nil }
        let candidates = options.filter {
            !$0.dolby && $0.variable == (mode.adaptive != nil) && $0.matches(measured) &&
                $0.format.sameColor(as: format)
        }
        guard candidates.count == 1, let value = candidates.first else { return nil }
        var corrected = self
        corrected.active = value
        return corrected
    }
}

extension DisplayLink {
    func reports(_ signal: SystemSignal) -> Bool {
        timings.isEmpty || timings.contains(where: signal.matches)
    }

    func needsReview(_ signal: SystemSignal) -> Bool {
        if let now, signal.matches(now), flaggedDepths.contains(signal.format.bits) { return true }
        return warnings.contains { signal.matches($0.key) && $0.value.contains(signal.format.bits) }
    }
}

struct DesktopZoom: Hashable {
    let width: Int
    let height: Int
    let hiDPI: Bool
    let factor: Double

    var label: String { factor.formatted(.number.precision(.fractionLength(0...2))) + "×" }
    var menuLabel: String { hiDPI ? "On · " + label : "Off" }
    var equivalent: String { "\(width) × \(height)" }
    var description: String { (hiDPI ? label : "HiDPI off") + " · Looks like " + equivalent }

    static func ordered(_ items: [DesktopZoom]) -> [DesktopZoom] {
        Set(items).sorted {
            if $0.factor != $1.factor { return $0.factor > $1.factor }
            if $0.hiDPI != $1.hiDPI { return $0.hiDPI }
            return $0.equivalent < $1.equivalent
        }
    }

    static func menu(_ zooms: [DesktopZoom]) -> [DesktopZoom] {
        zooms.sorted {
            if $0.hiDPI != $1.hiDPI { return !$0.hiDPI }
            if $0.factor == $1.factor { return $0.equivalent < $1.equivalent }
            return $0.factor < $1.factor
        }
    }

    /// Stable recommendations for both automatic and explicitly selectable signals.
    static func previews(_ all: [DesktopZoom]) -> [DesktopZoom] {
        if all.count <= 5 { return all }
        let typical = all.filter { $0.factor <= 2.55 && $0.factor >= 1 }
        let pool = typical.count >= 5 ? typical : all
        var picked: Set<DesktopZoom> = [pool[0], pool[pool.count - 1]]
        for factor in [2.0, 1.5, 1.75, 1.25] where picked.count < 5 {
            if let next = pool.filter({ !picked.contains($0) })
                .min(by: { abs($0.factor - factor) < abs($1.factor - factor) }) {
                picked.insert(next)
            }
        }
        return all.filter(picked.contains)
    }
}

extension Display {
    /// A stale fixed-rate catalog cannot describe the colors available in
    /// a separate adaptive desktop mode, even at the same nominal frequency.
    var verifiedSignal: SystemSignal? {
        guard let link, let active = link.physical?.active,
              link.now.map(active.matches) != false, link.reports(active),
              hdr == nil || hdr == active.hdr,
              current?.adaptive == nil || active.variable else { return nil }
        return active
    }

    var canUseColorCatalog: Bool { link?.physical == nil || verifiedSignal != nil }

    /// The native HDR switch can work independently on a connection with
    /// a missing or read-only color list. Keep coupled changes in OutputOptions.
    var hasIndependentHDR: Bool {
        guard canConfigure, hdr != nil, link?.currentRange != "Dolby Vision" else { return false }
        if let mode = current, let colors = link?.colorsByMode[mode.id],
           !colors.contains(where: { $0.hdr != hdr }) { return false }
        guard let list = link?.physical else { return true }
        return !list.writable && !list.active.dolby && verifiedSignal != nil
    }

    var currentColor: OutputFormat? {
        guard canUseColorCatalog else { return nil }
        return verifiedSignal?.format ?? link?.signal?.active
    }

    var adaptiveRate: OutputRate? {
        if let current, current.adaptive != nil { return current.outputRate }
        if let signal = verifiedSignal, signal.variable { return signal.rate }
        return nil
    }
}

/// This is a pair of two real objects enumerated by macOS. An edit changes
/// the pair atomically. There are no independent free-form resolution fields.
struct OutputSelection: Hashable {
    let mode: Mode
    let signal: SystemSignal

    var zoom: DesktopZoom {
        let native = Double(max(signal.width, signal.height))
        let logical = Double(max(1, mode.width, mode.height))
        return DesktopZoom(width: mode.width, height: mode.height, hiDPI: mode.hiDPI, factor: native / logical)
    }
    var rate: OutputRate {
        OutputRate(hertz: signal.refresh, variable: signal.variable, minimum: mode.adaptive?.minimum)
    }
    var summary: String {
        signal.resolution.label + " · " + rate.label + "\n" + zoom.description + "\n" + signal.format.label
    }
}

/// Join verified physical timings to compatible CG desktops, never by the
/// largest pixelWidth. Core Graphics may oversample or downsample a HiDPI
/// desktop. The actual negotiated pair is checked again after every change.
struct OutputOptions {
    let active: OutputSelection
    private(set) var selection: OutputSelection
    let entries: [OutputSelection]
    let hasDolbyConfig: Bool
    let hasHDRControl: Bool
    let resolutions: [OutputSize]

    init?(display: Display, pending: OutputSelection? = nil) {
        guard display.restriction == nil, let desktop = display.current,
              let link = display.link, let list = link.physical, list.writable,
              display.canUseColorCatalog else { return nil }
        let current = OutputSelection(mode: desktop, signal: list.active)
        let dolbyAllowed = link.advertised?.dolbyConfiguration == true
        let swapped = display.axesSwapped ?? ((desktop.width > desktop.height) != (list.active.width > list.active.height))
        let largest = link.maximum.map { OutputSize(width: $0.width, height: $0.height) }
            ?? list.options.map(\.resolution).max { $0.area < $1.area }
        let choices = display.choices
        var entries = [current]
        for signal in list.options where link.reports(signal) {
            if signal.dolby && !dolbyAllowed { continue }
            if display.hdr == nil && signal.hdr != list.active.hdr { continue }
            let size = signal.resolution
            let w = swapped ? signal.height : signal.width
            let h = swapped ? signal.width : signal.height
            let panel = size == largest
            let usable = choices.filter { mode in
                // A desktop can have two distinct IDs with identical advertised Hz.
                // Never pair the fixed ID with a variable signal or vice versa.
                if mode.hz > 0 && signal.variable != (mode.adaptive != nil) { return false }
                guard signal.rate.canRender(mode.hz) || (mode.hz == 0 && signal.rate == list.active.rate &&
                      size == list.active.resolution) else { return false }
                // An oversampled desktop can have a smaller set of output
                // formats than the panel at the same nominal timing.
                if !signal.dolby, let colors = link.colorsByMode[mode.id],
                   !colors.contains(where: { $0.matches(signal.format) }) { return false }
                if !mode.hiDPI {
                    return mode.width == w && mode.height == h && mode.pixelsWide == w && mode.pixelsHigh == h
                }
                if mode.pixelsWide == w && mode.pixelsHigh == h { return true }
                // Only the panel's native timing gets the system's oversampled
                // zoom modes. Other timings require an exact backing match.
                return panel && mode.width <= w && mode.height <= h &&
                    abs(mode.ratio * Double(h) / Double(w) - 1) < 0.004
            }
            // A 59.94 Hz signal can match a specific 59.94 CG entry as well
            // as a rounded 60. Use the closest desktop for each size.
            var seen = Set<DesktopZoom>()
            if signal == current.signal { seen.insert(current.zoom) }
            for mode in usable.sorted(by: { abs($0.hz - signal.refresh) < abs($1.hz - signal.refresh) }) {
                let entry = OutputSelection(mode: mode, signal: signal)
                if seen.insert(entry.zoom).inserted { entries.append(entry) }
            }
        }
        // No Dolby Vision entry should strand the user at a resolution that
        // offers no conventional output when Dolby Vision is switched off.
        let conventional = Set(entries.filter { !$0.signal.dolby }.map(\.signal.resolution))
        entries.removeAll { $0.signal.dolby && $0 != current && !conventional.contains($0.signal.resolution) }
        self.entries = entries
        active = current
        selection = pending.flatMap { entries.contains($0) ? $0 : nil } ?? current
        hasDolbyConfig = dolbyAllowed
        hasHDRControl = display.hdr != nil
        resolutions = Set(entries.map(\.signal.resolution)).sorted {
            $0.area == $1.area ? $0.width > $1.width : $0.area > $1.area
        }
    }

    func selecting(_ pending: OutputSelection?) -> Self {
        var result = self
        result.selection = pending.flatMap { entries.contains($0) ? $0 : nil } ?? active
        return result
    }

    var size: OutputSize { selection.signal.resolution }
    var recommended: OutputSelection? {
        let pool = entries.filter { $0.signal.resolution == resolutions.first && $0.signal.hdr == active.signal.hdr &&
            $0.signal.dolby == active.signal.dolby }
        guard let top = pool.map(\.signal.refresh).max() else { return nil }
        return pool.filter { $0.signal.refresh == top }.max { a, b in
            if a.mode.hiDPI != b.mode.hiDPI { return b.mode.hiDPI }
            if a.signal.variable != b.signal.variable { return b.signal.variable == active.signal.variable }
            let first = abs(a.zoom.factor - 2)
            let second = abs(b.zoom.factor - 2)
            if first != second { return first > second }
            return Self.colorScore(a.signal) < Self.colorScore(b.signal)
        }
    }
    var atSize: [OutputSelection] { entries.filter { $0.signal.resolution == size } }
    private var sameRange: [OutputSelection] {
        atSize.filter { $0.signal.format.dynamicRange == selection.signal.format.dynamicRange }
    }
    var zooms: [DesktopZoom] { DesktopZoom.ordered(sameRange.map(\.zoom)) }
    // Keep Off distinct from a real 1× HiDPI desktop when both exist.
    // Thumbnails run from large to small text, the menu runs from low to high zoom.
    var densityMenu: [DesktopZoom] { DesktopZoom.menu(zooms) }
    var rates: [OutputRate] {
        Set(sameRange.filter { $0.zoom == selection.zoom }.map(\.rate)).sorted(by: OutputRate.menuOrder)
    }
    var formats: [SystemSignal] {
        sameRange.filter {
            $0.zoom == selection.zoom && $0.rate == selection.rate &&
            $0.signal.gamut == selection.signal.gamut
        }.map(\.signal).sorted { Self.colorScore($0) > Self.colorScore($1) }
    }

    /// Offer the fastest verified timing for each missing HDR format. Keep
    /// resolution and scale untouched. Other compatible rates remain in the
    /// main refresh picker once a format has been selected.
    func alternativeHDRFormats(excluding existing: [OutputFormat]) -> [OutputSelection] {
        guard selection.signal.format.dynamicRange == "HDR10" else { return [] }
        let candidates = sameRange.filter { item in
            item.zoom == selection.zoom && item.signal.gamut == selection.signal.gamut &&
            item.rate != selection.rate && !existing.contains { $0.sameColor(as: item.signal.format) }
        }.sorted {
            if $0.rate.hertz != $1.rate.hertz { return $0.rate.hertz > $1.rate.hertz }
            if $0.rate.variable != $1.rate.variable { return $0.rate.variable == selection.rate.variable }
            return Self.colorScore($0.signal) > Self.colorScore($1.signal)
        }
        var choices: [OutputSelection] = []
        for entry in candidates where !choices.contains(where: { $0.signal.format.sameColor(as: entry.signal.format) }) {
            choices.append(entry)
        }
        return choices
    }
    var canSwitchDensity: Bool { zooms.contains { $0.hiDPI != selection.zoom.hiDPI } }
    var canSwitchHDR: Bool { !selection.signal.dolby && hasHDRControl && changingHDR(!selection.signal.hdr) != nil }
    var canSwitchDolby: Bool {
        hasDolbyConfig && changingDolby(!selection.signal.dolby) != nil
    }

    /// Rank only scales that preserve the entire draft, including the VRR
    /// floor. The long menu can still deliberately move to another rate.
    private var previewEntries: [OutputSelection] {
        entries.filter { $0.signal == selection.signal && $0.rate == selection.rate && $0.mode.valid }
    }
    var previews: [DesktopZoom] {
        DesktopZoom.previews(DesktopZoom.ordered(previewEntries.map(\.zoom)))
    }
    func previewTarget(_ zoom: DesktopZoom) -> OutputSelection? {
        previewEntries.first { $0.zoom == zoom }
    }

    /// Keep the ordinary fixed choices available while a separately
    /// enumerated variable desktop is selected at this size and scale.
    func matching(_ desktop: DesktopSelection) -> OutputSelection? {
        preferred(entries.filter {
            $0.signal.resolution == desktop.size && $0.zoom == desktop.zoom &&
            $0.signal.hasSameTransport(as: active.signal)
        })
    }

    func changingResolution(_ size: OutputSize) -> OutputSelection? {
        preferred(entries.filter { $0.signal.resolution == size })
    }
    func changingDensity(_ hiDPI: Bool) -> OutputSelection? {
        preferred(sameRange.filter { $0.mode.hiDPI == hiDPI }, desiredZoom: hiDPI ? 2 : 1)
    }
    func changingZoom(_ zoom: DesktopZoom) -> OutputSelection? {
        preferred(sameRange.filter { $0.zoom == zoom })
    }
    func changingRate(_ rate: OutputRate) -> OutputSelection? {
        preferred(sameRange.filter { $0.zoom == selection.zoom && $0.rate == rate })
    }
    func changingFormat(_ signal: SystemSignal) -> OutputSelection? {
        guard formats.contains(signal) else { return nil }
        return sameRange.first { $0.zoom == selection.zoom && $0.signal == signal }
    }
    func changingHDR(_ enabled: Bool) -> OutputSelection? {
        guard !selection.signal.dolby, hasHDRControl else { return nil }
        return preferred(atSize.filter { !$0.signal.dolby && $0.signal.hdr == enabled })
    }
    func changingDolby(_ enabled: Bool, returningTo previous: OutputSelection? = nil) -> OutputSelection? {
        guard hasDolbyConfig else { return nil }
        if !enabled, let previous, !previous.signal.dolby,
           previous.signal.resolution == size {
            if entries.contains(previous) { return previous }
            let matches = atSize.filter {
                $0.mode.id == previous.mode.id && $0.mode.sameSettings(as: previous.mode) &&
                    $0.signal.sameOutput(as: previous.signal)
            }
            if matches.count == 1 { return matches.first }
        }
        return preferred(atSize.filter { $0.signal.dolby == enabled })
    }

    private static func colorScore(_ signal: SystemSignal) -> Int {
        let format = signal.format
        let detail = format.encoding == "RGB" ? 4 : (format.chroma == "4:4:4" ? 3 : (format.chroma == "4:2:2" ? 2 : 1))
        return detail * 1000 + format.bits * 10 + (format.range == "Full" ? 1 : 0)
    }

    private func preferred(_ choices: [OutputSelection], desiredZoom: Double? = nil) -> OutputSelection? {
        guard !choices.isEmpty else { return nil }
        var pool = choices
        func prefer(_ test: (OutputSelection) -> Bool) {
            let matching = pool.filter(test)
            if !matching.isEmpty { pool = matching }
        }
        let current = selection.signal
        prefer { $0.signal.format.dynamicRange == current.format.dynamicRange }
        // Changing resolution must never silently opt into Dolby Vision.
        if !current.dolby { prefer { !$0.signal.dolby } }
        prefer { $0.mode.hiDPI == selection.mode.hiDPI }
        let factor = desiredZoom ?? selection.zoom.factor
        let distance = pool.map { abs($0.zoom.factor - factor) }.min() ?? 0
        prefer { abs($0.zoom.factor - factor) == distance }
        prefer { $0.signal.rate == current.rate }
        prefer { $0.signal.variable == current.variable }
        let fastest = pool.map(\.signal.refresh).max() ?? 0
        prefer { $0.signal.refresh == fastest }
        prefer { $0.signal.gamut == current.gamut }
        prefer { $0.signal.format.encoding == current.format.encoding &&
            $0.signal.format.chroma == current.format.chroma && $0.signal.format.range == current.format.range &&
            $0.signal.format.bits == current.format.bits }
        if pool.contains(active) { return active }
        return pool.max { Self.colorScore($0.signal) < Self.colorScore($1.signal) }
    }
}
