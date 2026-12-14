import Foundation
import CoreGraphics
import IOKit

// Undocumented entry points are optional, private to this file and never used for built-in displays.
// See THIRD_PARTY_NOTICES.txt for the DDC protocol references and acknowledgments.
private func symbol<T>(_ library: UnsafeMutableRawPointer?, _ name: String, as: T.Type) -> T? {
    guard let library, let pointer = dlsym(library, name) else { return nil }
    return unsafeBitCast(pointer, to: T.self)
}

extension Display.Identity {
    static func live(_ n: CGDirectDisplayID) -> Self {
        .init(number: n, vendor: CGDisplayVendorNumber(n), model: CGDisplayModelNumber(n),
              serial: CGDisplaySerialNumber(n), unit: CGDisplayUnitNumber(n))
    }

    var isCurrentExternal: Bool {
        !simulated && number != 0 && CGDisplayIsOnline(number) != 0 && CGDisplayIsActive(number) != 0
        && CGDisplayIsBuiltin(number) == 0 && CGDisplayIsAsleep(number) == 0
        && CGDisplayIsInMirrorSet(number) == 0 && Self.live(number) == self
    }
}

enum HDRControl {
    private typealias Query = @convention(c) (UInt32) -> Int32
    private typealias Change = @convention(c) (UInt32, Bool) -> Int32
    private static let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL)
    private static let supported = symbol(library, "SLSDisplaySupportsHDRMode", as: Query.self)
    private static let enabled = symbol(library, "SLSDisplayIsHDRModeEnabled", as: Query.self)
    private static let setEnabled = symbol(library, "SLSDisplaySetHDRModeEnabled", as: Change.self)
    static var available: Bool { supported != nil && enabled != nil && setEnabled != nil }

    static func read(_ id: Display.Identity) -> Bool? {
        guard id.isCurrentExternal, available, supported?(id.number) == 1,
              let result = enabled?(id.number), result == 0 || result == 1 else { return nil }
        return result == 1
    }

    static func change(_ id: Display.Identity, from previous: Bool) throws {
        guard read(id) == previous, let setEnabled else { throw DisplayFailure.changed }
        guard setEnabled(id.number, !previous) == 0 else { throw DisplayFailure.rejected }
    }
}

struct Backlight: Equatable {
    let current: UInt16
    let maximum: UInt16
    var percent: Double { 100 * Double(current) / Double(max(1, maximum)) }
    func value(at percent: Double) -> UInt16 {
        guard percent.isFinite else { return current }
        return UInt16((Double(maximum) * min(100, max(0, percent)) / 100).rounded())
    }

    /// A 75% cap on a 10-step monitor must stop at 7, never round up to 8.
    func value(at percent: Double, within range: BrightnessRange) -> UInt16? {
        guard maximum > 0, percent.isFinite else { return nil }
        let limits = range.normalized
        let low = UInt16(ceil(limits.lower * Double(maximum) / 100))
        let high = UInt16(floor(limits.upper * Double(maximum) / 100))
        guard low <= high else { return nil }
        return min(high, max(low, value(at: percent)))
    }
}

struct BrightnessReading: Equatable {
    enum Method { case ddc, system, simulated }
    let display: Display.Identity
    let port: UInt64
    let level: Backlight
    var method = Method.ddc
}

enum BrightnessError: LocalizedError {
    case noPort, noReply, changed, unconfirmed, locked, range
    var errorDescription: String? {
        switch self {
        case .noPort: return "No unique DDC connection. Try connecting directly and enable DDC/CI in the monitor menu."
        case .noReply: return "The monitor didn’t return a valid brightness value. Check DDC/CI and the cable or dock."
        case .changed: return "The display or brightness changed. Check brightness again before adjusting."
        case .unconfirmed: return "The change couldn’t be verified. Check the brightness on your monitor."
        case .locked: return "This build leaves the monitor’s backlight alone while HDR is on."
        case .range: return "No hardware brightness step fits these limits. Widen the range in Settings."
        }
    }
}

/// Validate the EDID base block and the complete VCP reply, including its feature code.
enum BrightnessCodec {
    static func matches(_ edid: [UInt8], _ id: Display.Identity) -> Bool {
        guard edid.count == 128, edid.prefix(8).elementsEqual([0,255,255,255,255,255,255,0]),
              edid.reduce(UInt8(0), &+) == 0, id.vendor != 0, id.model != 0 else { return false }
        let vendor = UInt32(edid[8]) << 8 | UInt32(edid[9])
        let model = UInt32(edid[10]) | UInt32(edid[11]) << 8
        let serial = edid[12..<16].reversed().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return vendor == id.vendor && model == id.model && serial == id.serial
    }

    static func request(_ value: UInt16? = nil, feature: MonitorFeature? = nil) -> [UInt8] {
        let code = feature?.rawValue ?? 0x10
        var bytes: [UInt8] = [0x82, 1, code]
        if let value { bytes = [0x84, 3, code, UInt8(value >> 8), UInt8(value & 255)] }
        return bytes + [bytes.reduce(UInt8(0x6e ^ 0x51), ^)]
    }

    static func parse(_ bytes: [UInt8], feature: MonitorFeature? = nil) -> Backlight? {
        guard bytes.count >= 11, bytes[0] == 0x6e, [0x88,0x51].contains(bytes[1]),
              bytes[2] == 2, bytes[3] == 0, bytes[4] == (feature?.rawValue ?? 0x10),
              feature == nil || bytes[5] == 0,
              bytes[2...9].reduce(UInt8(0x50 ^ 0x6e ^ 0x88), ^) == bytes[10] else { return nil }
        let maximum = UInt16(bytes[6]) << 8 | UInt16(bytes[7])
        let current = UInt16(bytes[8]) << 8 | UInt16(bytes[9])
        guard maximum > 0, current <= maximum else { return nil }
        if let feature, !feature.valid(current: current, maximum: maximum) { return nil }
        return Backlight(current: current, maximum: maximum)
    }
}

// The actor serializes I²C off the main actor. A verified port can be leased for
// one drag. It is released on confirmation, disconnection, failure or cancellation.
actor MonitorHardware: MonitorControlDriver {
    private typealias Create = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias IO = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    private typealias CopyEDID = @convention(c) (CFTypeRef, UnsafeMutablePointer<Unmanaged<CFData>?>) -> IOReturn
    private static let library = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY | RTLD_LOCAL)
    private static let create = symbol(library, "IOAVServiceCreateWithService", as: Create.self)
    private static let readI2C = symbol(library, "IOAVServiceReadI2C", as: IO.self)
    private static let writeI2C = symbol(library, "IOAVServiceWriteI2C", as: IO.self)
    private static let copyEDID = symbol(library, "IOAVServiceCopyEDID", as: CopyEDID.self)
    static var available: Bool {
        #if arch(arm64)
        create != nil && readI2C != nil && writeI2C != nil
        #else
        false
        #endif
    }
    private struct Port {
        let service: CFTypeRef
        let address: UInt32
        let token: UInt64
        let baseBlock: [UInt8]
    }

    struct DragLease: Equatable {
        let id: Display.Identity
        let token = UUID()
        let spacing: Duration
    }

    private struct ActiveDrag {
        let lease: DragLease
        let port: Port
        let limits: BrightnessRange
        var last: Backlight
        var ready = ContinuousClock.now
    }

    private var drags = [Display.Identity: ActiveDrag]()
    private var pacing = [UInt64: DDCWritePacing]()

    private func usesBridge(_ proxy: io_service_t) -> Bool {
        var parent: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(proxy, kIOServicePlane, &parent) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(parent) }
        let driver = IORegistryEntryCreateCFProperty(parent, "EPICProviderClass" as CFString, nil, 0)?.takeRetainedValue()
        return driver as? String == "AppleDCPMCDP29XX"
    }

    private func locate(_ id: Display.Identity) throws -> Port {
        guard Self.available, id.isCurrentExternal, let create = Self.create, let read = Self.readI2C else {
            throw BrightnessError.noPort
        }
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("DCPAVServiceProxy"),
              IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            throw BrightnessError.noPort
        }
        defer { IOObjectRelease(iterator) }
        var candidates: [Port] = []
        while true {
            let proxy = IOIteratorNext(iterator)
            guard proxy != 0 else { break }
            defer { IOObjectRelease(proxy) }
            var token: UInt64 = 0
            guard let location = IORegistryEntryCreateCFProperty(proxy, "Location" as CFString, nil, 0)?.takeRetainedValue(),
                  location as? String == "External",
                  IORegistryEntryGetRegistryEntryID(proxy, &token) == KERN_SUCCESS,
                  let service = create(nil, proxy)?.takeRetainedValue() else { continue }
            var block = [UInt8](repeating: 0, count: 128)
            let status = block.withUnsafeMutableBytes { read(service, 0x50, 0, $0.baseAddress!, 128) }
            if status == kIOReturnSuccess, BrightnessCodec.matches(block, id) {
                candidates.append(Port(service: service, address: usesBridge(proxy) ? 0xb7 : 0x37,
                                       token: token, baseBlock: block))
            }
        }
        guard candidates.count == 1, let port = candidates.first else { throw BrightnessError.noPort }
        return port
    }

    func capabilities(_ id: Display.Identity) -> MonitorCapabilities? {
        guard let port = try? locate(id) else { return nil }
        var bytes = port.baseBlock
        let count = bytes[126]
        if count > 0 {
            var storage: Unmanaged<CFData>?
            if Self.copyEDID?(port.service, &storage) == kIOReturnSuccess,
               let data = storage?.takeRetainedValue() as Data?,
               data.count == (1 + Int(count)) * 128, data.prefix(128).elementsEqual(bytes) {
                bytes = Array(data)
            } else {
                // The first extension can be read without a segment-pointer write.
                guard count == 1, let read = Self.readI2C else { return nil }
                var extra = [UInt8](repeating: 0, count: 128)
                let status = extra.withUnsafeMutableBytes { read(port.service, 0x50, 128, $0.baseAddress!, 128) }
                guard status == kIOReturnSuccess, !extra.elementsEqual(bytes), extra[0] != 0 else { return nil }
                bytes += extra
            }
        }
        guard id.isCurrentExternal else { return nil }
        return MonitorCapabilities.parse(bytes, for: id)
    }

    private func send(_ bytes: [UInt8], to port: Port) throws {
        var payload = bytes
        guard let write = Self.writeI2C else { throw BrightnessError.noPort }
        let result = payload.withUnsafeMutableBytes { write(port.service, port.address, 0x51, $0.baseAddress!, UInt32($0.count)) }
        guard result == kIOReturnSuccess else { throw BrightnessError.noReply }
    }

    private func value(_ port: Port, feature: MonitorFeature? = nil, attempts: Int = 3) throws -> Backlight {
        guard let read = Self.readI2C else { throw BrightnessError.noPort }
        for _ in 0..<attempts {
            try Task.checkCancellation()
            usleep(15_000)
            try send(BrightnessCodec.request(feature: feature), to: port)
            usleep(55_000)
            var bytes = [UInt8](repeating: 0, count: 12)
            let code = bytes.withUnsafeMutableBytes { read(port.service, port.address, 0x51, $0.baseAddress!, 12) }
            if code == kIOReturnSuccess, let parsed = BrightnessCodec.parse(bytes, feature: feature) { return parsed }
        }
        throw BrightnessError.noReply
    }

    func check(_ id: Display.Identity) throws -> BrightnessReading {
        guard drags[id] == nil else { throw BrightnessError.changed }
        guard HDRControl.read(id) != true else { throw BrightnessError.locked }
        let port = try locate(id)
        return try BrightnessReading(display: id, port: port.token, level: value(port))
    }

    /// Probe only continuous, non-disruptive controls. Some monitors advertise
    /// controls they cannot actually read in the current picture preset.
    func discover(_ id: Display.Identity) async throws -> [MonitorReading] {
        try Task.checkCancellation()
        let port = try locate(id)
        var readings: [MonitorReading] = []
        for feature in MonitorFeature.allCases {
            await Task.yield()
            try Task.checkCancellation()
            guard id.isCurrentExternal, drags[id] == nil, HDRControl.read(id) != true else { throw MonitorError.changed }
            if let level = try? value(port, feature: feature, attempts: 2) {
                readings.append(MonitorReading(display: id, port: port.token, feature: feature, level: level))
            }
        }
        try Task.checkCancellation()
        guard id.isCurrentExternal, try locate(id).token == port.token else { throw MonitorError.changed }
        return readings
    }

    func adjust(_ target: UInt16, expecting previous: MonitorReading) throws -> MonitorReading {
        let id = previous.display
        let feature = previous.feature
        guard drags[id] == nil, id.isCurrentExternal, HDRControl.read(id) != true,
              feature.valid(current: target, maximum: previous.level.maximum) else { throw MonitorError.changed }
        let port = try locate(id)
        guard port.token == previous.port, try value(port, feature: feature) == previous.level,
              id.isCurrentExternal, HDRControl.read(id) != true else { throw MonitorError.changed }
        if target == previous.level.current { return previous }
        try Task.checkCancellation()
        try send(BrightnessCodec.request(target, feature: feature), to: port)
        usleep(100_000)
        guard let actual = try? value(port, feature: feature), actual.current == target,
              actual.maximum == previous.level.maximum, id.isCurrentExternal,
              (try? locate(id))?.token == port.token else { throw MonitorError.unconfirmed }
        return MonitorReading(display: id, port: port.token, feature: feature, level: actual)
    }

    func apply(_ percent: Double, expecting previous: BrightnessReading,
               limits: BrightnessRange = BrightnessRange()) throws -> BrightnessReading {
        let id = previous.display
        guard drags[id] == nil else { throw BrightnessError.changed }
        let port = try locate(id)
        guard previous.method == .ddc, port.token == previous.port, try value(port) == previous.level,
              id.isCurrentExternal else { throw BrightnessError.changed }
        guard HDRControl.read(id) != true else { throw BrightnessError.locked }
        guard let target = previous.level.value(at: percent, within: limits) else { throw BrightnessError.range }
        if target == previous.level.current { return previous }
        try Task.checkCancellation()
        try send(BrightnessCodec.request(target), to: port)
        usleep(100_000)
        guard let result = try? value(port), result.current == target,
              result.maximum == previous.level.maximum, id.isCurrentExternal else { throw BrightnessError.unconfirmed }
        return BrightnessReading(display: id, port: port.token, level: result)
    }

    func beginDrag(_ previous: BrightnessReading, limits: BrightnessRange) throws -> DragLease {
        let id = previous.display
        try Task.checkCancellation()
        guard previous.method == .ddc, drags[id] == nil, id.isCurrentExternal else { throw BrightnessError.changed }
        guard HDRControl.read(id) != true else { throw BrightnessError.locked }
        let port = try locate(id)
        guard port.token == previous.port, try value(port) == previous.level else { throw BrightnessError.changed }
        try Task.checkCancellation()
        let lease = DragLease(id: id, spacing: (pacing[port.token] ?? DDCWritePacing()).spacing)
        drags[id] = ActiveDrag(lease: lease, port: port, limits: limits, last: previous.level)
        return lease
    }

    private func validated(_ lease: DragLease) throws -> ActiveDrag {
        try Task.checkCancellation()
        guard let drag = drags[lease.id], drag.lease == lease, lease.id.isCurrentExternal,
              let match = IORegistryEntryIDMatching(drag.port.token) else { throw BrightnessError.changed }
        let proxy = IOServiceGetMatchingService(kIOMainPortDefault, match)
        guard proxy != 0 else { throw BrightnessError.changed }
        IOObjectRelease(proxy)
        guard HDRControl.read(lease.id) != true else { throw BrightnessError.locked }
        return drag
    }

    func moveDrag(_ lease: DragLease, to percent: Double) async throws {
        guard let previous = drags[lease.id], previous.lease == lease else { throw BrightnessError.changed }
        if previous.ready > .now { try await Task.sleep(until: previous.ready, clock: .continuous) }
        var drag = try validated(lease)
        guard let next = drag.last.value(at: percent, within: drag.limits) else { throw BrightnessError.range }
        guard next != drag.last.current else { return }
        try Task.checkCancellation()
        do {
            try send(BrightnessCodec.request(next), to: drag.port)
        } catch {
            pacing[drag.port.token, default: DDCWritePacing()].noteSlowMonitor()
            throw error
        }
        drag.last = Backlight(current: next, maximum: drag.last.maximum)
        drag.ready = .now.advanced(by: lease.spacing)
        drags[lease.id] = drag
    }

    func confirmDrag(_ lease: DragLease) async throws -> BrightnessReading {
        guard let pending = drags[lease.id], pending.lease == lease else { throw BrightnessError.changed }
        defer { endDrag(lease) }
        if pending.ready > .now { try await Task.sleep(until: pending.ready, clock: .continuous) }
        let drag = try validated(lease)
        let port = try locate(lease.id)
        guard port.token == drag.port.token, port.baseBlock == drag.port.baseBlock else { throw BrightnessError.changed }
        // Some monitors report the penultimate level briefly. Retry a read,
        // never a write. The next gesture will use that display's slower pace.
        var result = try? value(port)
        if result != drag.last {
            try Task.checkCancellation()
            pacing[port.token, default: DDCWritePacing()].noteSlowMonitor()
            try await Task.sleep(for: .milliseconds(85))
            _ = try validated(lease)
            result = try value(port)
        } else {
            pacing[port.token, default: DDCWritePacing()].noteSuccess()
        }
        guard let result, result == drag.last, lease.id.isCurrentExternal else { throw BrightnessError.unconfirmed }
        return BrightnessReading(display: lease.id, port: port.token, level: result)
    }

    func endDrag(_ lease: DragLease) {
        if drags[lease.id]?.lease == lease { drags.removeValue(forKey: lease.id) }
    }
}
