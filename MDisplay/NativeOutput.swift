import Foundation
import CoreGraphics

/// A validated, physical QuartzCore connection mode. Never identify a mode by an
/// index across reads. A display can reorder its list after a cable change.
struct SystemSignal: Hashable {
    let width: Int
    let height: Int
    let refresh: Double
    let variable: Bool
    let gamut: String
    let format: OutputFormat

    static func videoRange(_ mode: [String: Any]) -> String? {
        guard mode["isVirtual"] as? Bool == false, mode["isInterlaced"] as? Bool != true,
              let range = mode["hdrMode"] as? String else { return nil }
        switch range {
        case "SDR", "HDR10", "HLG": return range
        // Some drivers expose LLDV as its own transport. "Dolby" alone
        // does not identify the transport, chroma, or a usable video mode.
        case "Dolby" where isLowLatencyTransport(mode): return "Dolby Vision"
        case "Dolby-LLDV", "Dolby Vision", "DolbyVision", "LLDV", "DolbyVisionLowLatency",
             "DolbyVision-LLDV", "Dolby-Standard": return "Dolby Vision"
        default: return nil
        }
    }

    private static func isLowLatencyTransport(_ row: [String: Any]) -> Bool {
        row["colorMode"] as? String == "DolbyVisionLowLatency" &&
        row["bitDepth"] as? Int == 12 && row["colorModeIsYCbCr"] as? Bool == false
    }

    init?(_ raw: [String: Any]) {
        self.init(raw, allowDolby: false)
    }

    /// The ordinary color-only picker must never enter or leave Dolby Vision.
    /// An explicit physical request uses the complete, separately validated list.
    init?(_ raw: [String: Any], allowDolby: Bool) {
        guard let width = raw["width"] as? Int, (1...65535).contains(width),
              let height = raw["height"] as? Int, (1...65535).contains(height),
              let refresh = (raw["refreshRate"] as? NSNumber)?.doubleValue, (1...2000).contains(refresh),
              let variable = raw["isVRR"] as? Bool, raw["isVirtual"] as? Bool == false,
              let yuv = raw["colorModeIsYCbCr"] as? Bool,
              let bits = raw["bitDepth"] as? Int, [8,10,12,16].contains(bits),
              let tag = raw["colorMode"] as? String, let gamut = raw["colorGamut"] as? String,
              !gamut.isEmpty, gamut.count <= 100, !tag.contains(where: \.isWhitespace),
              let hdr = raw["hdrMode"] as? String, let range = Self.videoRange(raw),
              ["SDR","HDR10"].contains(range) || (allowDolby && range == "Dolby Vision") else { return nil }
        let encoding: String
        let decoded: (range: String, chroma: String)
        if range == "Dolby Vision", Self.isLowLatencyTransport(raw) {
            // This driver flag does not establish RGB or a quantization range.
            // Keep the actual LLDV mode intact on write and readback.
            encoding = "LLDV"
            decoded = ("", "")
        } else {
            encoding = yuv ? "YCbCr" : "RGB"
            guard let color = OutputFormat.decodeColor(tag, encoding: encoding, dynamicRange: range) else { return nil }
            decoded = color
        }
        let rate = String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), refresh)
        let timing = "\(width)x\(height) \(rate)Hz " + (variable ? "VRR" : "Fixed")
        self.width = width
        self.height = height
        self.refresh = refresh
        self.variable = variable
        self.gamut = gamut
        format = OutputFormat(id: "local|\(timing)|\(tag)|\(bits)|\(hdr)|\(gamut)", timing: timing,
                              encoding: encoding, bits: bits, dynamicRange: range,
                              range: decoded.range, chroma: decoded.chroma)
    }

    func compatible(with active: Self) -> Bool {
        width == active.width && height == active.height && refresh == active.refresh
            && variable == active.variable && gamut == active.gamut && format.dynamicRange == active.format.dynamicRange
    }

    /// Keep the current value readable even when a driver hides it in the mode list.
    /// A change requires an unambiguous path back to the exact current mode.
    static func catalog(for display: Display.Identity, current: [String: Any],
                        modes: [[String: Any]], writable: Bool) -> OutputCatalog? {
        guard let active = Self(current) else { return nil }
        let matching = modes.compactMap(Self.init).filter { $0.compatible(with: active) }.map(\.format)
        let groups = Dictionary(grouping: matching, by: \.id)
        let unique = matching.filter { groups[$0.id]?.count == 1 }
        let options = writable && unique.contains(active.format) ? unique : [active.format]
        return OutputCatalog(display: display, active: active.format, options: options)
    }
}

@MainActor
final class NativeOutput: OutputService {
    static func inspect(_ id: Display.Identity) -> OutputCatalog? {
        guard id.isCurrentExternal else { return nil }
        // Use exactly the same reconciliation as an ordinary refresh.
        return try? MacDisplays().scan().first(where: { $0.id == id && $0.canUseColorCatalog })?.link?.signal
    }

    private static func quartzCatalog(_ id: Display.Identity) -> OutputCatalog? {
        guard id.isCurrentExternal, let snapshot = MDLinkSnapshot.read(id.number) else { return nil }
        let result = SystemSignal.catalog(for: id, current: snapshot.current,
                                          modes: snapshot.modes, writable: snapshot.writable)
        return id.isCurrentExternal ? result : nil
    }

    static func attach(to display: inout Display) {
        let id = display.id
        guard id.isCurrentExternal else { return }
        let snapshot = MDLinkSnapshot.read(id.number)
        let native = WindowServerFormats.read(id, screen: display)
        guard id.isCurrentExternal, snapshot != nil || native != nil else { return }
        var link = display.link ?? DisplayLink()
        if let snapshot {
            link.signal = SystemSignal.catalog(for: id, current: snapshot.current, modes: snapshot.modes, writable: snapshot.writable)
            link.currentRange = SystemSignal.videoRange(snapshot.current)
            link.reportedRanges = Set(snapshot.modes.compactMap(SystemSignal.videoRange))
            link.physical = PhysicalModes(current: snapshot.current, modes: snapshot.modes, writable: snapshot.writable)
        }
        display.link = link
        if let native {
            integrate(native.active.catalog, colors: native.colors, into: &display)
        }
        // A value inferred from the very same cached object is not an
        // independent timing measurement. Only fill this after reconciliation.
        if let active = display.link?.physical?.active {
            if let hdr = display.hdr, active.hdr != hdr {
                // A transient, unresolved conflict must never drive a second
                // signal write or make the old SDR color menu look current.
                display.link?.physical = nil
                display.link?.signal = nil
                display.link?.currentRange = nil
            } else if display.link?.now == nil {
                display.link?.now = active.timing
            }
        }
    }

    /// Keep the reversible physical list for coupled edits when it is available.
    /// A missing or stale list must not hide a separately verified desktop list.
    static func integrate(_ catalog: OutputCatalog, colors: [Int32: Set<LinkColor>], into display: inout Display) {
        guard display.canConfigure, let mode = display.current, mode.valid, catalog.display == display.id,
              catalog.source == .windowServer, let available = colors[mode.id],
              available.contains(where: { $0.format(for: mode) == catalog.active }),
              display.hdr == nil || display.hdr == (catalog.active.dynamicRange != "SDR") else { return }
        var link = display.link ?? DisplayLink()
        // A preferred index can differ from the actual encoding. It can only
        // correct a stale range when the independent HDR switch agrees with
        // the index and the measured timing selects exactly one physical row.
        if let physical = link.physical, let hdr = display.hdr, physical.active.hdr != hdr {
            guard !physical.active.dolby, link.currentRange != "Dolby Vision",
                  link.currentRange != "HLG", let timing = link.now, timing.rateMatches(mode) else { return }
            let corrected = physical.reconcilingRange(catalog.active, mode: mode, measured: timing)
            link.physical = corrected.flatMap { link.reports($0.active) ? $0 : nil }
            link.signal = nil
        } else if let signal = display.verifiedSignal {
            guard let current = available.first(where: { $0.matches(catalog.active) }),
                  current.matches(signal.format) else { return }
        } else {
            guard link.currentRange != "Dolby Vision", link.currentRange != "HLG",
                  link.now.map({ $0.rateMatches(mode) }) != false else { return }
            link.physical = nil
            link.signal = nil
        }
        link.windowServerSignal = catalog
        link.colorsByMode = colors
        let direct = link.signal?.options ?? []
        // Retain the physical list, including any formats known only to
        // QuartzCore. The second provider can supply additional color-only
        // choices for the active desktop, never for a different draft.
        let extra = catalog.options.contains { choice in
            !direct.contains { $0.sameColor(as: choice) }
        }
        if link.physical?.writable != true || extra {
            link.signal = catalog
            link.currentRange = catalog.active.dynamicRange
            link.reportedRanges.formUnion(available.map(\.dynamicRange))
        }
        display.link = link
    }

    static func setPhysical(_ target: SystemSignal, on id: Display.Identity, expecting prior: SystemSignal) throws {
        guard id.isCurrentExternal, target != prior, let snapshot = MDLinkSnapshot.read(id.number),
              let list = PhysicalModes(current: snapshot.current, modes: snapshot.modes, writable: snapshot.writable),
              list.writable, list.options.contains(target), list.options.contains(prior),
              id.isCurrentExternal else { throw FormatError.changed }
        if list.active != prior {
            // After a range change the first HDR color may be known only
            // through the independently confirmed desktop list. Do not send
            // the wrong cached QuartzCore mode back to the display.
            guard list.active.hdr != prior.hdr, !list.active.dolby, !target.dolby, !prior.dolby,
                  target.compatible(with: prior),
                  let current = try MacDisplays().scan().first(where: { $0.id == id && $0.canConfigure }),
                  current.verifiedSignal == prior, current.link?.physical?.options.contains(target) == true,
                  let catalog = current.link?.windowServerSignal,
                  catalog.active.sameColor(as: prior.format),
                  let choice = catalog.options.first(where: { $0.sameColor(as: target.format) }) else {
                throw FormatError.changed
            }
            try WindowServerFormats.change(to: choice, from: catalog)
            return
        }
        guard let index = snapshot.modes.firstIndex(where: { SystemSignal($0, allowDolby: true) == target }),
              id.isCurrentExternal else { throw FormatError.changed }
        guard snapshot.requestPhysical(UInt(index)) else { throw FormatError.rejected }
    }

    func read(_ id: Display.Identity) async throws -> OutputCatalog {
        guard let result = Self.inspect(id) else { throw FormatError.missing }
        return result
    }

    func read(_ id: Display.Identity, using source: OutputCatalog.Source) async throws -> OutputCatalog {
        let catalog: OutputCatalog?
        switch source {
        case .system: catalog = Self.quartzCatalog(id)
        case .windowServer: catalog = WindowServerFormats.read(id)?.active.catalog
        case .simulation: catalog = nil
        }
        guard let catalog, catalog.display == id, catalog.source == source else { throw FormatError.changed }
        return catalog
    }

    func switchTo(_ target: OutputFormat, from catalog: OutputCatalog) async throws {
        if catalog.source == .windowServer {
            try WindowServerFormats.change(to: target, from: catalog)
            return
        }
        let id = catalog.display
        guard catalog.source == .system, id.isCurrentExternal, catalog.options.contains(target),
              target != catalog.active, let snapshot = MDLinkSnapshot.read(id.number), snapshot.writable,
              let fresh = SystemSignal.catalog(for: id, current: snapshot.current,
                                                modes: snapshot.modes, writable: true),
              fresh.active == catalog.active, fresh.options.contains(target) else { throw FormatError.changed }
        let indices = snapshot.modes.indices.filter { SystemSignal(snapshot.modes[$0])?.format == target }
        guard indices.count == 1, let index = indices.first, id.isCurrentExternal else { throw FormatError.changed }
        guard snapshot.request(UInt(index)) else { throw FormatError.rejected }
    }
}
