import Foundation
import CoreGraphics

/// Only the four conventional SDR/HDR10 encodings have a known mapping here.
/// Dolby Vision, virtual signals and future encodings stay on their own paths.
struct LinkColor: Hashable {
    enum Encoding: UInt32 {
        case rgb, y444, y422, y420
        var chroma: String {
            switch self {
            case .rgb: ""
            case .y444: "4:4:4"
            case .y422: "4:2:2"
            case .y420: "4:2:0"
            }
        }
    }

    let encoding: Encoding
    let bits: Int
    let full: Bool
    let hdr: Bool

    init?(_ row: MDLinkDescription) {
        guard [8, 10, 12, 16].contains(row.bitDepth), row.range <= 1,
              row.eotf == 0 || (row.eotf == 2 && row.bitDepth >= 10),
              let encoding = Encoding(rawValue: row.pixelEncoding) else { return nil }
        self.encoding = encoding
        bits = Int(row.bitDepth)
        full = row.range == 1
        hdr = row.eotf == 2
    }

    var name: String { encoding == .rgb ? "RGB" : "YCbCr" }
    var dynamicRange: String { hdr ? "HDR10" : "SDR" }
    var range: String { full ? "Full" : "Limited" }

    func matches(_ format: OutputFormat) -> Bool {
        format.encoding == name && format.chroma == encoding.chroma && format.bits == bits &&
            format.range == range && format.dynamicRange == dynamicRange
    }

    func format(for mode: Mode) -> OutputFormat {
        // The CG desktop dimensions identify a desktop, never a measured wire
        // resolution. Keep the transient ID out of remembered preferences.
        let rate = String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), mode.hz)
        let timing = "Desktop \(mode.width)x\(mode.height) \(mode.pixelsWide)x\(mode.pixelsHigh) \(rate)Hz " +
            (mode.adaptive.map { "VRR " + ($0.minimum.map { String($0) } ?? "unknown") } ?? "Fixed")
        return OutputFormat(id: "link|\(mode.id)|\(timing)|\(encoding.rawValue)|\(bits)|\(range)|\(dynamicRange)",
                            timing: timing, encoding: name, bits: bits, dynamicRange: dynamicRange,
                            range: range, chroma: encoding.chroma)
    }

    static func menuOrder(_ lhs: Self, _ rhs: Self) -> Bool {
        if lhs.encoding != rhs.encoding { return lhs.encoding.rawValue < rhs.encoding.rawValue }
        if lhs.bits != rhs.bits { return lhs.bits > rhs.bits }
        return lhs.full && !rhs.full
    }
}

/// Snapshot of the output descriptions for one exact Core Graphics desktop ID.
/// An inactive desktop has a list, but its returned index refers to the active
/// desktop. Never interpret that index as an active color on another mode.
struct WindowServerFormats {
    let catalog: OutputCatalog
    private let rows: [OutputFormat: MDLinkDescription]

    static func colors(_ rows: [MDLinkDescription]) -> Set<LinkColor> {
        let groups = Dictionary(grouping: rows.compactMap(LinkColor.init), by: { $0 })
        return Set(groups.compactMap { $0.value.count == 1 ? $0.key : nil })
    }

    init?(id: Display.Identity, mode: Mode, rows: [MDLinkDescription], index: Int,
          hdr: Bool?, writable: Bool) {
        guard mode.valid, mode.id >= 0, rows.indices.contains(index), rows.count <= Self.limit,
              let active = LinkColor(rows[index]), hdr == nil || active.hdr == hdr else { return nil }
        let current = active.format(for: mode)
        let unique = Self.colors(rows)
        var choices: [OutputFormat: MDLinkDescription] = [:]
        if writable && unique.contains(active) {
            for row in rows {
                guard let color = LinkColor(row), color.hdr == active.hdr, unique.contains(color) else { continue }
                choices[color.format(for: mode)] = row
            }
        }
        self.rows = choices
        let options = unique.filter { $0.hdr == active.hdr }.sorted(by: LinkColor.menuOrder)
            .map { $0.format(for: mode) }
        catalog = OutputCatalog(display: id, active: current, options: choices.isEmpty ? [current] : options,
                                source: .windowServer)
    }

    /// Only return the driver's own bytes, freshly enumerated and reversible.
    func request(_ target: OutputFormat, from previous: OutputCatalog) throws -> MDLinkDescription {
        guard previous.source == .windowServer, previous.display == catalog.display,
              previous.active == catalog.active, previous.options.contains(target), target != catalog.active,
              rows[catalog.active] != nil, let row = rows[target] else { throw FormatError.changed }
        return row
    }

    private static let limit = 256
    private typealias Count = @convention(c) (CGDirectDisplayID, Int32, UnsafeMutablePointer<Int32>) -> Int32
    private typealias List = @convention(c) (CGDirectDisplayID, Int32, UnsafeMutablePointer<MDLinkDescription>,
                                            UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Int32
    private typealias Configure = @convention(c) (CGDisplayConfigRef, CGDirectDisplayID, MDLinkDescription) -> Int32
    private struct API {
        let count: Count
        let list: List
        let configure: Configure?
    }
    private static let api: API? = {
        guard MemoryLayout<MDLinkDescription>.stride == 16,
              let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL),
              let count = dlsym(library, "SLSGetDisplayOutputModeCount"),
              let list = dlsym(library, "SLSGetDisplayOutputModeLinkDescriptions") else { return nil }
        return API(count: unsafeBitCast(count, to: Count.self), list: unsafeBitCast(list, to: List.self),
                   configure: dlsym(library, "SLSConfigureDisplayOutputMode").map { unsafeBitCast($0, to: Configure.self) })
    }()

    private static func descriptions(_ number: CGDirectDisplayID, mode: Int32, api: API)
        -> (rows: [MDLinkDescription], index: Int)? {
        var count: Int32 = 0
        guard api.count(number, mode, &count) == 0, (1...Int32(limit)).contains(count) else { return nil }
        var rows = [MDLinkDescription](repeating: MDLinkDescription(), count: limit)
        var length = count
        var active: Int32 = -1
        guard api.list(number, mode, &rows, &length, &active) == 0, length == count,
              api.count(number, mode, &count) == 0, count == length else { return nil }
        return (Array(rows.prefix(Int(length))), Int(active))
    }

    /// Read the active catalog and, during a scan, the color constraints for
    /// each usable desktop. Never carry an index or a raw row across scans.
    @MainActor static func read(_ id: Display.Identity, screen: Display? = nil)
        -> (active: Self, colors: [Int32: Set<LinkColor>])? {
        guard let api, id.isCurrentExternal, let raw = CGDisplayCopyDisplayMode(id.number),
              let reader = AdaptiveModeReader(id.number, current: raw) else { return nil }
        let mode = Mode(raw, reader: reader)
        guard mode.valid, screen == nil || (screen?.id == id && screen?.current == mode),
              let result = descriptions(id.number, mode: mode.id, api: api),
              let active = Self(id: id, mode: mode, rows: result.rows, index: result.index,
                                hdr: HDRControl.read(id), writable: api.configure != nil) else { return nil }
        var colors = [mode.id: Self.colors(result.rows)]
        if let screen {
            for candidate in screen.modes where candidate.valid && (0..<reader.count).contains(candidate.id) &&
                colors[candidate.id] == nil {
                guard let rows = descriptions(id.number, mode: candidate.id, api: api)?.rows else { continue }
                colors[candidate.id] = Self.colors(rows)
            }
        }
        guard id.isCurrentExternal, let verify = CGDisplayCopyDisplayMode(id.number),
              let latest = AdaptiveModeReader(id.number, current: verify),
              Mode(verify, reader: latest) == mode, latest.count == reader.count,
              // HDR and color changes can leave the desktop ID unchanged.
              // Re-read the live row after enumerating the inactive desktops.
              let final = descriptions(id.number, mode: mode.id, api: api),
              let check = Self(id: id, mode: mode, rows: final.rows, index: final.index,
                               hdr: HDRControl.read(id), writable: api.configure != nil),
              check.catalog == active.catalog, Self.colors(final.rows) == colors[mode.id] else { return nil }
        return (active, colors)
    }

    /// Stage a single connection format, with no desktop, HDR or profile edits.
    /// The same path is used for rollback. Completion still requires readback.
    @MainActor static func change(to target: OutputFormat, from previous: OutputCatalog) throws {
        let id = previous.display
        guard let configure = api?.configure, let fresh = read(id)?.active else { throw FormatError.changed }
        let row = try fresh.request(target, from: previous)
        var request: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&request) == .success, let config = request else { throw FormatError.rejected }
        guard id.isCurrentExternal, configure(config, id.number, row) == 0,
              let final = read(id)?.active, (try? final.request(target, from: previous)) != nil else {
            CGCancelDisplayConfiguration(config)
            throw FormatError.changed
        }
        // App-lifetime configuration, like MDisplay's desktop and arrangement previews.
        guard CGCompleteDisplayConfiguration(config, CGConfigureOption(rawValue: 0)) == .success else {
            throw FormatError.rejected
        }
    }
}
