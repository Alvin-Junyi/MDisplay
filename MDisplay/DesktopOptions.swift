import Foundation

/// A desktop that Core Graphics can actually select, independently of manual
/// color-format control. The optional timing is a read-back requirement. It
/// never authorizes a signal write or supplies a fabricated color description.
struct DesktopSelection: Hashable {
    let mode: Mode
    let size: OutputSize
    let timing: SignalTiming?
    var rate: OutputRate { mode.outputRate }
    var zoom: DesktopZoom {
        DesktopZoom(width: mode.width, height: mode.height, hiDPI: mode.hiDPI,
                    factor: Double(size.width) / Double(max(1, mode.width, mode.height)))
    }
    var summary: String {
        if timing == nil { return mode.summary }
        return size.label + " · " + rate.label + "\n" + zoom.description
    }

    func matchesTiming(_ timing: SignalTiming?) -> Bool {
        guard let required = self.timing else { return true }
        guard let timing, size == timing.outputSize else { return false }
        return abs(required.hz - timing.hz) < 0.01 || timing.rateMatches(mode)
    }
}

extension SignalTiming {
    var outputSize: OutputSize { OutputSize(width: width, height: height) }
    func rateMatches(_ mode: Mode) -> Bool {
        OutputRate(hertz: hz, variable: mode.adaptive != nil).canRender(mode.hz)
    }
}

private extension Mode {
    var logicalSize: OutputSize { OutputSize(width: width, height: height) }
    var backingSize: OutputSize { OutputSize(width: pixelsWide, height: pixelsHigh) }
    func fits(_ size: OutputSize) -> Bool {
        let logical = logicalSize
        return logical.width <= size.width && logical.height <= size.height &&
            abs(Double(logical.width) / Double(logical.height) * Double(size.height) / Double(size.width) - 1) < 0.004
    }
}

/// Group real desktop modes under a supported physical resolution. With no
/// timing table, use the native desktop as a scale reference, never as proof
/// of the resolution on the wire. The current mode must also be restorable.
struct DesktopOptions {
    let active: DesktopSelection
    private(set) var selection: DesktopSelection
    let entries: [DesktopSelection]
    let resolutions: [OutputSize]
    let recommended: DesktopSelection?
    let hasTimingList: Bool
    private let color: OutputFormat?
    private let colorsByMode: [Int32: Set<LinkColor>]

    init?(display: Display, preserving format: OutputFormat? = nil) {
        guard display.restriction == nil, let current = display.current else { return nil }
        let availableModes = display.choices
        let modes = availableModes.filter { mode in
            if let format { return display.link?.offers(format, on: mode) == true }
            // A supplemental VRR or HiDPI desktop can be SDR-only even when
            // the panel offers HDR at that resolution on another desktop ID.
            if display.hdr == true, mode != current, display.link?.currentRange != "Dolby Vision",
               let colors = display.link?.colorsByMode[mode.id] {
                return colors.contains(where: \.hdr)
            }
            return true
        }
        let now = display.link?.now
        var timings = display.link?.timings ?? []
        let hasList = !timings.isEmpty && now != nil
        if let now { timings.append(now) }
        if let maximum = display.link?.maximum { timings.append(maximum) }
        let grouped = Dictionary(grouping: timings, by: \.outputSize)
        let native = availableModes.filter(\.isNative).map(\.backingSize).max { $0.area < $1.area }
        let reference = display.link?.maximum?.outputSize
            ?? (hasList ? grouped.keys.max { $0.area < $1.area } : nil)
            ?? native ?? now?.outputSize
            ?? availableModes.filter { !$0.hiDPI }.map(\.logicalSize).max { $0.area < $1.area }

        func closest(_ mode: Mode, at size: OutputSize) -> SignalTiming? {
            grouped[size]?.filter { $0.rateMatches(mode) }.min { abs($0.hz - mode.hz) < abs($1.hz - mode.hz) }
        }
        func entry(_ mode: Mode) -> DesktopSelection? {
            if mode == current, let now {
                return DesktopSelection(mode: mode, size: now.outputSize, timing: now)
            }
            // A 2560 × 1440 HiDPI desktop can use a 5120 × 2880 backing
            // buffer on a 3840 × 2160 connection. Match by scale and aspect.
            if mode.hiDPI, let reference, mode.fits(reference) {
                let timing = closest(mode, at: reference)
                if !hasList || timing != nil {
                    return DesktopSelection(mode: mode, size: reference, timing: hasList ? timing : nil)
                }
            }
            if hasList {
                let size = mode.hiDPI ? mode.backingSize : mode.logicalSize
                guard let timing = closest(mode, at: size) else { return nil }
                return DesktopSelection(mode: mode, size: size, timing: timing)
            }
            // Without timing telemetry, the size picker describes macOS
            // desktop choices. Never promote a backing buffer to a signal.
            return DesktopSelection(mode: mode, size: mode.logicalSize, timing: nil)
        }
        guard let original = entry(current) else { return nil }
        let available = modes.compactMap(entry)
        guard available.contains(original) else { return nil }
        entries = available
        color = format ?? display.currentColor
        colorsByMode = display.link?.colorsByMode ?? [:]
        active = original
        selection = original
        hasTimingList = hasList
        resolutions = Set(available.map(\.size)).sorted {
            $0.area == $1.area ? $0.width > $1.width : $0.area > $1.area
        }
        let best = Advisor.recommend(for: display)?.mode
        recommended = available.first { $0.mode == best }
    }

    func selecting(_ pending: DesktopSelection?) -> Self {
        var copy = self
        copy.selection = pending.flatMap { entries.contains($0) ? $0 : nil } ?? active
        return copy
    }

    var size: OutputSize { selection.size }
    private var matching: [DesktopSelection] { entries.filter { $0.size == size } }
    var zooms: [DesktopZoom] { DesktopZoom.ordered(matching.map(\.zoom)) }
    var rates: [OutputRate] {
        Set(matching.filter { $0.zoom == selection.zoom }.map(\.rate)).sorted(by: OutputRate.menuOrder)
    }

    func changingResolution(_ size: OutputSize) -> DesktopSelection? {
        preferred(entries.filter { $0.size == size })
    }
    func changingZoom(_ zoom: DesktopZoom) -> DesktopSelection? {
        preferred(matching.filter { $0.zoom == zoom })
    }
    func supportsPreview(_ candidate: DesktopSelection) -> Bool {
        guard candidate.mode.valid else { return false }
        guard let color, !colorsByMode.isEmpty else { return true }
        return colorsByMode[candidate.mode.id]?.contains { $0.matches(color) } == true
    }

    /// Without a writable physical table, first apply a compatible desktop
    /// and request color only from the newly selected desktop's live rows.
    var otherHDRRate: OutputRate? {
        guard hasTimingList, selection == active, color?.dynamicRange == "HDR10",
              let now = colorsByMode[active.mode.id] else { return nil }
        return matching.filter { item in
            guard item.zoom == active.zoom, item.rate != active.rate, item.timing != nil,
                  supportsPreview(item), let colors = colorsByMode[item.mode.id] else { return false }
            return colors.contains { $0.hdr && !now.contains($0) }
        }.map(\.rate).max { $0.hertz < $1.hertz }
    }
    func changingRate(_ rate: OutputRate) -> DesktopSelection? {
        matching.first { $0.zoom == selection.zoom && $0.rate == rate }
    }

    private func preferred(_ candidates: [DesktopSelection]) -> DesktopSelection? {
        var pool = candidates
        func prefer(_ test: (DesktopSelection) -> Bool) {
            let values = pool.filter(test)
            if !values.isEmpty { pool = values }
        }
        prefer { $0.mode.hiDPI == selection.mode.hiDPI }
        let distance = pool.map { abs($0.zoom.factor - selection.zoom.factor) }.min()
        if let distance { prefer { abs($0.zoom.factor - selection.zoom.factor) == distance } }
        prefer { $0.rate == selection.rate }
        prefer { $0.rate.variable == selection.rate.variable }
        if let fastest = pool.map(\.mode.hz).max() { prefer { $0.mode.hz == fastest } }
        return pool.contains(active) ? active : pool.first
    }
}

/// Both kinds of driver feed the same Resolution, HiDPI and Refresh rate
/// controls. Only a physical choice carries a selectable color signal.
enum OutputTarget: Hashable {
    case signal(OutputSelection)
    case desktop(DesktopSelection)

    var zoom: DesktopZoom {
        switch self { case .signal(let s): s.zoom; case .desktop(let d): d.zoom }
    }
    var rate: OutputRate {
        switch self { case .signal(let s): s.rate; case .desktop(let d): d.rate }
    }
    var summary: String {
        switch self { case .signal(let s): s.summary; case .desktop(let d): d.summary }
    }
}

struct OutputMenu {
    let physical: OutputOptions?
    private let desktop: DesktopOptions?
    private let additionalRates: [DesktopSelection]
    let selection: OutputTarget
    let size: OutputSize
    let resolutions: [OutputSize]
    let zooms: [DesktopZoom]
    let rates: [OutputRate]
    let recommended: OutputTarget?
    var previews: [DesktopZoom] {
        if case .signal = selection, let physical { return physical.previews }
        return DesktopZoom.previews(zooms.filter { previewTarget($0) != nil })
    }
    /// Use the same resolution path for rendering and for clicks. In
    /// particular, supplemental adaptive modes must survive re-selection.
    func previewTarget(_ zoom: DesktopZoom) -> OutputTarget? {
        switch selection {
        case .signal:
            return physical?.previewTarget(zoom).map(OutputTarget.signal)
        case .desktop(let current):
            guard let desktop, case .desktop(let candidate) = changingZoom(zoom),
                  candidate.size == current.size, candidate.zoom == zoom, candidate.rate == current.rate,
                  desktop.supportsPreview(candidate) else { return nil }
            if let physical, OutputMenu(physical: physical, desktop: desktop.selecting(candidate))?.selection != .desktop(candidate) {
                return nil
            }
            return .desktop(candidate)
        }
    }
    var densityMenu: [DesktopZoom] { DesktopZoom.menu(zooms) }
    var activeRate: OutputRate? { physical?.active.rate ?? desktop?.active.rate }
    var showsDesktopSizes: Bool { physical == nil && desktop?.hasTimingList == false }
    var otherManagedHDRRate: OutputRate? { physical == nil ? desktop?.otherHDRRate : nil }

    init?(physical: OutputOptions?, desktop: DesktopOptions?) {
        self.desktop = desktop
        if var physical {
            let staged = desktop.flatMap { $0.selection != $0.active ? $0.selection : nil }
            if let staged, staged.rate.variable, let match = physical.matching(staged) {
                physical = physical.selecting(match)
            }
            self.physical = physical
            size = physical.size
            resolutions = physical.resolutions
            zooms = physical.zooms
            recommended = physical.recommended.map(OutputTarget.signal)
            let verified = physical.rates
            let extras = Self.additionalRates(physical, desktop, excluding: verified)
            additionalRates = extras
            if let staged, extras.contains(staged) {
                selection = .desktop(staged)
            } else {
                selection = .signal(physical.selection)
            }
            rates = Set(verified + extras.map(\.rate)).sorted(by: OutputRate.menuOrder)
        } else if let desktop {
            self.physical = nil
            additionalRates = []
            selection = .desktop(desktop.selection)
            size = desktop.size
            resolutions = desktop.resolutions
            zooms = desktop.zooms
            rates = desktop.rates
            recommended = desktop.recommended.map(OutputTarget.desktop)
        } else { return nil }
    }

    /// Core Graphics can offer a separate adaptive desktop even if the
    /// color catalog lists only fixed refresh. Never lose a staged color,
    /// HDR or Dolby change to use this route.
    private static func additionalRates(_ physical: OutputOptions, _ desktop: DesktopOptions?,
                                        excluding verified: [OutputRate]) -> [DesktopSelection] {
        guard let desktop, !physical.active.signal.dolby,
              physical.selection.signal.hasSameTransport(as: physical.active.signal) else { return [] }
        return desktop.entries.filter { choice in
            choice.rate.variable && choice.size == physical.size && choice.zoom == physical.selection.zoom &&
                (choice.size == desktop.active.size || choice.timing != nil) &&
                (!physical.selection.signal.hdr || desktop.supportsPreview(choice)) &&
                !verified.contains { $0.variable && $0.canRender(choice.rate.hertz) }
        }
    }

    private func changingGeometry(_ next: OutputSelection?) -> OutputTarget? {
        guard let next, let physical else { return nil }
        if selection.rate.variable, !next.rate.variable {
            let changed = physical.selecting(next)
            let extras = Self.additionalRates(changed, desktop, excluding: changed.rates)
            if let same = extras.first(where: { $0.rate == selection.rate }) { return .desktop(same) }
            if let other = extras.max(by: { $0.rate.hertz < $1.rate.hertz }) { return .desktop(other) }
        }
        return .signal(next)
    }

    func changingResolution(_ value: OutputSize) -> OutputTarget? {
        if let physical { return changingGeometry(physical.changingResolution(value)) }
        return desktop?.changingResolution(value).map(OutputTarget.desktop)
    }
    func changingZoom(_ value: DesktopZoom) -> OutputTarget? {
        if let physical { return changingGeometry(physical.changingZoom(value)) }
        return desktop?.changingZoom(value).map(OutputTarget.desktop)
    }
    func changingRate(_ value: OutputRate) -> OutputTarget? {
        guard rates.contains(value) else { return nil }
        if let physical {
            if let choice = physical.changingRate(value) { return .signal(choice) }
            return additionalRates.first { $0.rate == value }.map(OutputTarget.desktop)
        }
        return desktop?.changingRate(value).map(OutputTarget.desktop)
    }
}
