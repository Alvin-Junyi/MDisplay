import Foundation
import CoreGraphics
import IOKit

struct SignalTiming: Equatable, Hashable {
    let width: Int
    let height: Int
    let hz: Double
    var area: Int { width * height }
    var size: String { "\(width) × \(height)" }
    var rate: String { hz.formatted(.number.precision(.fractionLength(0...2))) + " Hz" }
    var label: String { size + " · " + rate }
    var short: String {
        let resolution: String
        switch (width, height) {
        case (3840, 2160): resolution = "4K"
        case (7680, 4320): resolution = "8K"
        case (1920, 1080): resolution = "1080p"
        default: resolution = "\(width)×\(height)"
        }
        return resolution + " · " + rate
    }
    static func parse(_ row: [String: Any]) -> Self? {
        guard row["IsInterlaced"] as? Bool != true, row["IsVirtual"] as? Bool != true,
              let horizontal = row["HorizontalAttributes"] as? [String: Any],
              let vertical = row["VerticalAttributes"] as? [String: Any],
              let w = horizontal["Active"] as? Int, (1...65535).contains(w),
              let h = vertical["Active"] as? Int, (1...65535).contains(h),
              let raw = (vertical["PreciseSyncRate"] ?? vertical["SyncRate"]) as? NSNumber else { return nil }
        let hz = raw.doubleValue / 65536
        guard (1...2000).contains(hz) else { return nil }
        return SignalTiming(width: w, height: h, hz: hz)
    }
}

struct DisplayLink: Equatable {
    var port: MacProfile.Socket?
    var connector: ObservedSocket?
    // A cable move matters even when neither socket can be drawn reliably.
    struct Connection: Equatable {
        let connector: ObservedSocket?
        let port: MacProfile.Socket?
        let route: String?
    }
    var connection: Connection {
        Connection(connector: connector, port: port, route: route)
    }
    var now: SignalTiming?
    var maximum: SignalTiming?
    var depth: Int?
    var advertised: MonitorCapabilities?
    // A legacy registry match can describe an input, never a writable route.
    var fallbackTiming: SignalTiming?
    var route: String?
    var cableInfo: String?
    var driverRate: String?
    var tunneled = false
    var signal: OutputCatalog?
    // Per-desktop lists can be available even when QuartzCore returns no
    // connection modes. The selected index only applies to the live desktop.
    var windowServerSignal: OutputCatalog?
    var colorsByMode: [Int32: Set<LinkColor>] = [:]

    func offers(_ format: OutputFormat, on mode: Mode) -> Bool {
        colorsByMode[mode.id]?.contains { $0.matches(format) } == true
    }

    func catalog(from source: OutputCatalog.Source) -> OutputCatalog? {
        if signal?.source == source { return signal }
        return source == .windowServer ? windowServerSignal : nil
    }
    var flaggedDepths = Set<Int>()
    var currentRange: String?
    var reportedRanges = Set<String>()
    var physical: PhysicalModes?
    var timings: [SignalTiming] = []
    var warnings: [SignalTiming: Set<Int>] = [:]

    /// The optional driver safety list uses internal color IDs, not selectable mode
    /// IDs. Treat any matching depth conservatively. Never auto-switch a flagged depth.
    static func flaggedDepths(at timing: [String: Any]) -> Set<Int> {
        guard let flags = timing["UnsafeColorElementIDs"] as? [Int],
              let colors = timing["ColorModes"] as? [[String: Any]] else { return [] }
        return Set(colors.compactMap { color in
            guard color["IsVirtual"] as? Bool != true, let index = color["ID"] as? Int,
                  flags.contains(index) else { return nil }
            let sink = color["DownstreamFormat"] as? [String: Any] ?? color
            return sink["Depth"] as? Int
        })
    }

    func needsReview(_ value: OutputFormat) -> Bool { flaggedDepths.contains(value.bits) }
}

/// These registry properties are optional. The graph is read-only. An unidentified display
/// stays available in the UI without inventing a physical cable or a current signal.
enum PhysicalLinks {
    private typealias Row = [String: Any]

    private static func property(_ entry: io_registry_entry_t, _ name: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, name as CFString, nil, 0)?.takeRetainedValue()
    }
    private static func entries(_ name: String, use: (io_service_t) -> Void) {
        guard let query = IOServiceMatching(name) else { return }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, query, &iterator) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterator) }
        while true {
            let entry = IOIteratorNext(iterator)
            guard entry != 0 else { break }
            use(entry)
            IOObjectRelease(entry)
        }
    }

    private static func deviceProperty(_ path: String, _ key: String) -> String {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, path)
        guard entry != 0 else { return "" }
        defer { IOObjectRelease(entry) }
        let value = property(entry, key)
        if let data = value as? Data { return String(decoding: data.prefix { $0 != 0 }, as: UTF8.self) }
        return value as? String ?? ""
    }

    static let computer: MacProfile = {
        var model = deviceProperty("IODeviceTree:/", "model")
        if model.isEmpty {
            var size = 0
            if sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 1 && size < 200 {
                var buffer = [CChar](repeating: 0, count: size)
                if sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 { model = String(cString: buffer) }
            }
        }
        return MacProfile.identify(model, product: deviceProperty("IODeviceTree:/product", "product-name"),
                                   soc: deviceProperty("IODeviceTree:/product", "product-soc-name"),
                                   registry: ports())
    }()

    /// Location is static hardware metadata. Read it once, independently of
    /// the active transport list, including sockets without a monitor attached.
    static let locations: PortLocations = {
        var result = PortLocations()
        var iterator: io_iterator_t = 0
        guard IORegistryCreateIterator(kIOMainPortDefault, kIODeviceTreePlane,
                                       IOOptionBits(kIORegistryIterateRecursively), &iterator) == KERN_SUCCESS else { return result }
        defer { IOObjectRelease(iterator) }
        while true {
            let entry = IOIteratorNext(iterator)
            guard entry != 0 else { break }
            defer { IOObjectRelease(entry) }
            guard let location = property(entry, "port-location") else { continue }
            result.record(number: property(entry, "port-number"), type: property(entry, "port-type"), location: location)
        }
        return IOIteratorIsValid(iterator) != 0 ? result : PortLocations()
    }()

    static func ports() -> [ObservedSocket] {
        var result = Set<ObservedSocket>()
        entries("IOPort") { entry in
            guard property(entry, "BuiltIn") as? Bool == true, let number = property(entry, "PortNumber") as? Int,
                  let name = property(entry, "PortTypeDescription") as? String,
                  ["USB-C", "HDMI"].contains(name) else { return }
            result.insert(ObservedSocket(number: number, hdmi: name == "HDMI"))
        }
        return Array(result)
    }

    private struct Attachment {
        let id: Display.Identity
        let connector: ObservedSocket
        let route: String
        let advertised: MonitorCapabilities?
        let cable: String?
        let rate: String?
        let tunneled: Bool
        let depth: Int?
    }

    /// Some drivers publish EDID only under IODisplayConnect. Require a single
    /// display and a single valid record. Never derive a port or enable a
    /// control from this descriptive fallback.
    static func fallbackTimings(_ records: [Data], for ids: [Display.Identity]) -> [Display.Identity: SignalTiming] {
        var candidates: [Display.Identity: [Data]] = [:]
        for data in records where (128...32768).contains(data.count) {
            let base = Array(data.prefix(128))
            let matches = ids.filter { BrightnessCodec.matches(base, $0) }
            guard matches.count == 1, let id = matches.first else { continue }
            candidates[id, default: []].append(data)
        }
        var result: [Display.Identity: SignalTiming] = [:]
        for (id, copies) in candidates where copies.count == 1 {
            result[id] = MonitorCapabilities.parse(Array(copies[0]), for: id)?.highTiming
        }
        return result
    }

    static func attach(to screens: inout [Display]) {
        let ids = screens.filter { !$0.builtIn }.map(\.id)
        guard !ids.isEmpty else { return }
        let sockets = ports()
        var attachments: [Attachment] = []
        var cables: [Int: String] = [:]
        entries("IOPort") { entry in
            guard property(entry, "BuiltIn") as? Bool == true,
                  property(entry, "PortTypeDescription") as? String == "USB-C",
                  let n = property(entry, "PortNumber") as? Int,
                  property(entry, "ConnectionActive") as? Bool == true else { return }
            let info = [
                property(entry, "OpticalCable") as? Bool == true ? "Optical" : nil,
                property(entry, "ActiveCable") as? Bool == true ? "Active cable" : nil,
                property(entry, "CableSpeedDescription") as? String
            ].compactMap { $0 }.filter { !$0.isEmpty }
            if !info.isEmpty { cables[n] = info.joined(separator: " · ") }
        }
        var depthByEDID: [String: Set<Int>] = [:]
        for name in ["AppleATCDPHDMIPort", "AppleATCDPAltModePort", "AppleATCDPINAdapterPort"] {
            entries(name) { entry in
                guard let hints = property(entry, "DisplayHints") as? Row,
                      let key = hints["EDID UUID"] as? String, let bpc = hints["MaxBpc"] as? Int,
                      [6, 8, 10, 12, 14, 16].contains(bpc) else { return }
                depthByEDID[key.replacingOccurrences(of: "-", with: "").uppercased(), default: []].insert(bpc)
            }
        }
        entries("IOPortTransportStateDisplayPort") { entry in
            guard property(entry, "Active") as? Bool == true,
                  let kind = property(entry, "ParentBuiltInPortTypeDescription") as? String,
                  ["HDMI", "USB-C"].contains(kind),
                  let number = property(entry, "ParentBuiltInPortNumber") as? Int,
                  let raw = property(entry, "EDID") as? Data, raw.count >= 128, raw.count <= 32768 else { return }
            let bytes = Array(raw)
            let block = Array(bytes.prefix(128))
            let possible = ids.filter { BrightnessCodec.matches(block, $0) }
            guard possible.count == 1, let id = possible.first else { return }
            let socket = ObservedSocket(number: number, hdmi: kind == "HDMI")
            let metadata = property(entry, "Metadata") as? Row
            let sink = metadata?["DFP Type Description"] as? String
            let route = socket.hdmi ? "HDMI" : ("USB-C → " + (sink ?? "DisplayPort"))
            let key = bytes[8..<24].map { String(format: "%02X", $0) }.joined()
            // Some display controllers mask the four serial bytes in their capability hints.
            // Only associate unambiguous values, after the exact port match above.
            let masked = String(key.prefix(8)) + "00000000" + String(key.suffix(16))
            let depths = depthByEDID[key] ?? depthByEDID[masked] ?? []
            // An HDMI bridge's upstream DP link rate says nothing about the HDMI cable.
            var rate: String?
            if !socket.hdmi, let speed = property(entry, "LinkRateDescription") as? String,
               let lanes = property(entry, "LaneCount") as? Int, lanes > 0 {
                rate = "DP link · \(lanes) lanes × " + speed
            }
            attachments.append(Attachment(id: id, connector: socket, route: route,
                                          advertised: MonitorCapabilities.parse(bytes, for: id),
                                          cable: socket.hdmi ? nil : cables[number], rate: rate,
                                          tunneled: property(entry, "Tunneled") as? Bool == true,
                                          depth: depths.count == 1 ? depths.first : nil))
        }

        var legacyEDIDs: [Data] = []
        if ids.contains(where: { id in !attachments.contains { $0.id == id } }) {
            entries("IODisplayConnect") { entry in
                if let data = property(entry, "IODisplayEDID") as? Data { legacyEDIDs.append(data) }
            }
        }
        let fallback = fallbackTimings(legacyEDIDs, for: ids)
        var signals: [Display.Identity: [DisplayLink]] = [:]
        entries("IOMobileFramebuffer") { entry in
            guard let attributes = property(entry, "DisplayAttributes") as? Row,
                  let product = attributes["ProductAttributes"] as? Row,
                  let vendor = product["LegacyManufacturerID"] as? NSNumber,
                  let model = product["ProductID"] as? NSNumber,
                  let serial = product["SerialNumber"] as? NSNumber else { return }
            let possible = ids.filter {
                $0.vendor != 0 && $0.model != 0 && $0.vendor == vendor.uint32Value &&
                $0.model == model.uint32Value && $0.serial == serial.uint32Value
            }
            guard possible.count == 1, let id = possible.first,
                  let timings = property(entry, "TimingElements") as? [Row] else { return }
            let activeID = property(entry, "DPTimingModeId") as? Int
            let activeRow = activeID.flatMap { modeID in timings.first { $0["ID"] as? Int == modeID } }
            let current = activeRow.flatMap(SignalTiming.parse)
            let highest = timings.compactMap(SignalTiming.parse).max {
                $0.area == $1.area ? $0.hz < $1.hz : $0.area < $1.area
            }
            var link = DisplayLink(now: current, maximum: highest,
                                   flaggedDepths: activeRow.map(DisplayLink.flaggedDepths) ?? [])
            for row in timings {
                guard let timing = SignalTiming.parse(row) else { continue }
                link.timings.append(timing)
                link.warnings[timing, default: []].formUnion(DisplayLink.flaggedDepths(at: row))
            }
            signals[id, default: []].append(link)
        }

        for index in screens.indices where !screens[index].builtIn {
            let id = screens[index].id
            let options = attachments.filter { $0.id == id }
            var link = signals[id]?.count == 1 ? signals[id]![0] : DisplayLink()
            if options.count == 1, let match = options.first {
                link.connector = match.connector
                link.port = computer.socket(for: match.connector, all: sockets, locations: locations)
                link.advertised = match.advertised
                link.depth = match.depth
                link.route = match.route
                link.driverRate = match.rate
                link.cableInfo = match.cable
                link.tunneled = match.tunneled
            } else if options.isEmpty {
                link.fallbackTiming = fallback[id]
            }
            screens[index].link = link
        }
    }
}
