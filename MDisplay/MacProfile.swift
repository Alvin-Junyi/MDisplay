import Foundation
import IOKit

/// Display-capable sockets only. See HARDWARE.md for model families and Apple references.
struct MacProfile: Equatable {
    enum Body: Equatable {
        case notebook, touchBar, air, neo, miniWide, mini, studio, iMac, tower, rack, unknown
        var isNotebook: Bool { [.notebook, .touchBar, .air, .neo].contains(self) }
    }
    enum Side: String { case left = "Left", right = "Right", rear = "Back", front = "Front", top = "Top" }
    enum Connector: String {
        case usb = "USB-C · DisplayPort", tb3 = "Thunderbolt / USB 4", tb4 = "Thunderbolt 4", tb5 = "Thunderbolt 5"
        case hdmi20 = "HDMI 2.0", hdmi21 = "HDMI 2.1", hdmi = "HDMI", usbUnknown = "USB-C"
        var isHDMI: Bool { self == .hdmi20 || self == .hdmi21 || self == .hdmi }
        var symbol: String {
            switch self {
            case .hdmi20, .hdmi21, .hdmi: "cable.connector.video"
            case .tb3, .tb4, .tb5: "bolt.fill"
            case .usb, .usbUnknown: "cable.connector"
            }
        }
        var transport: String {
            switch self {
            case .usb: return "DisplayPort 1.4 · USB 3"
            case .tb3: return "USB-C · up to 40 Gb/s"
            case .tb4: return "USB-C · up to 40 Gb/s"
            case .tb5: return "USB-C · up to 120 Gb/s"
            default: return "Built-in video output"
            }
        }
    }
    struct Socket: Identifiable, Equatable {
        let id: Int
        let type: Connector
        let side: Side
        let index: Int
        let limit: String
        var name: String { type.rawValue }
        var position: String {
            if side == .left && index == 1 { return "Upper left" }
            if side == .left && index == 2 { return "Lower left" }
            return side.rawValue + (index > 0 ? " · \(index)" : "")
        }
    }

    let identifier: String
    let name: String
    let chip: String
    let size: Int?
    let body: Body
    let sockets: [Socket]
    let multiLimit: String?
    var viewDescription: String? {
        switch body {
        case .iMac: return "Top view"
        case .mini, .miniWide: return "Rear view"
        case .studio, .rack: return "Rear and front"
        case .tower: return "Rear and top"
        case .unknown: return "Port positions unknown"
        default: return nil
        }
    }
    var detail: String {
        [size.map { "\($0)-inch" }, chip.isEmpty ? nil : chip, body == .rack ? "Rack" : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private static let six = "Up to 6K at 60 Hz"
    private static let eight = "8K at 60 Hz or 4K at 240 Hz"
    private static let fast = "8K at 60 Hz, 5K at 120 Hz or 4K at 240 Hz"
    private static let four = "Up to 4K at 60 Hz"

    /// Model lookup never grants access or enables modes. The actual port transport and
    /// enumerated desktop modes remain authoritative.
    static func identify(_ id: String, product: String = "", soc: String = "",
                         registry: [ObservedSocket] = []) -> MacProfile {
        let chip = soc.replacingOccurrences(of: "Apple ", with: "")
        func profile(_ name: String, _ silicon: String, _ size: Int?, _ kind: Body,
                     _ layout: [(Side, Connector, Int, String)], multi: String? = nil) -> MacProfile {
            var sockets: [Socket] = []
            for (side, type, count, limit) in layout {
                for n in 0..<count {
                    sockets.append(Socket(id: sockets.count, type: type, side: side,
                                          index: count > 1 ? n + 1 : 0, limit: limit))
                }
            }
            return MacProfile(identifier: id, name: name, chip: chip.isEmpty ? silicon : chip, size: size,
                              body: kind, sockets: sockets, multiLimit: multi)
        }
        func pro(_ inches: Int, _ silicon: String, _ gen: Connector, _ speed: String,
                 _ hdmi: Connector, _ hdmiLimit: String, right: Bool = true) -> Self {
            let version = chip.isEmpty ? silicon : chip
            let two: String?
            switch version {
            case "M6": two = "Two displays · 6K at 60 Hz or 4K at 165 Hz each"
            case "M4", "M4 Pro", "M5": two = "Two displays · 6K at 60 Hz or 4K at 144 Hz each"
            case "M3": two = "A second external display requires the lid closed"
            case "M1 Pro": two = "Up to two external displays"
            case "M2 Pro", "M3 Pro": two = "Two displays · up to 6K at 60 Hz over Thunderbolt and 4K at 144 Hz over HDMI"
            case "M5 Pro": two = "Up to three external displays. Maximum rates depend on the combination."
            default: two = "Maximum rates depend on the other connected displays."
            }
            return profile("MacBook Pro", silicon, inches, .notebook,
                [(.left, gen, 2, speed), (.right, hdmi, 1, hdmiLimit), (.right, gen, right ? 1 : 0, speed)], multi: two)
        }
        func air(_ size: Int, _ chip: String, _ modern: Bool) -> Self {
            profile("MacBook Air", chip, size, .air, [(.left, modern ? .tb4 : .tb3, 2, modern ? fast : six)],
                    multi: modern ? "Two displays · 6K at 60 Hz or 4K at 144 Hz each" :
                        (chip == "M3" ? "A second external display requires the lid closed" : "One native external display"))
        }
        func mini(_ chip: String, count: Int, tb: Connector, hdmi: Connector, compact: Bool) -> Self {
            let usb: (Side, Connector, Int, String) = (.rear, tb, count, compact ? fast : six)
            let video: (Side, Connector, Int, String) = (.rear, hdmi, 1, hdmi == .hdmi20 ? four : (compact ? fast : eight))
            return profile("Mac mini", chip, nil, compact ? .mini : .miniWide, compact ? [video, usb] : [usb, video],
                           multi: ["M1", "M2"].contains(chip) ? "One display over Thunderbolt and one over HDMI" :
                                "Up to three displays. Maximum rates depend on the combination.")
        }
        func studio(_ chip: String, ultra: Bool, first: Bool = false, modern: Bool = false) -> Self {
            let tb: Connector = modern ? .tb5 : .tb4
            return profile("Mac Studio", chip, nil, .studio, [
                (.rear, tb, 4, modern ? fast : six),
                (.rear, first ? .hdmi20 : .hdmi21, 1, first ? four : (modern ? fast : eight)),
                (.front, tb, ultra ? 2 : 0, modern ? fast : six)
            ], multi: "Display limits depend on the number of screens and port groups.")
        }
        func imac(_ chip: String, _ count: Int, _ type: Connector, _ limit: String) -> Self {
            profile("iMac", chip, 24, .iMac, [(.rear, type, count, limit)],
                    multi: count == 4 ? "Two displays · 6K at 60 Hz or 4K at \(chip == "M6" ? 165 : 144) Hz each" :
                          "One native external display")
        }
        switch id {
        case "MacBookAir10,1": return air(13, "M1", false)
        case "Mac14,2": return air(13, "M2", false)
        case "Mac14,15": return air(15, "M2", false)
        case "Mac15,12", "Mac15,13": return air(id == "Mac15,12" ? 13 : 15, "M3", false)
        case "Mac16,12", "Mac16,13": return air(id == "Mac16,12" ? 13 : 15, "M4", true)
        case "Mac17,3", "Mac17,4": return air(id == "Mac17,3" ? 13 : 15, "M5", true)
        case "Mac17,5": return profile("MacBook Neo", "A18 Pro", 13, .neo, [(.left, .usb, 1, four)])
        case "MacBookPro17,1", "Mac14,7":
            return profile("MacBook Pro", id == "Mac14,7" ? "M2" : "M1", 13, .touchBar, [(.left, .tb3, 2, six)])
        case "MacBookPro18,1", "MacBookPro18,2", "MacBookPro18,3", "MacBookPro18,4":
            return pro(["MacBookPro18,1", "MacBookPro18,2"].contains(id) ? 16 : 14, "M1 Pro / Max", .tb4, six, .hdmi20, four)
        case "Mac14,5", "Mac14,6", "Mac14,9", "Mac14,10":
            return pro(["Mac14,6", "Mac14,10"].contains(id) ? 16 : 14, "M2 Pro / Max", .tb4, six, .hdmi21, eight)
        case "Mac15,3": return pro(14, "M3", .tb3, six, .hdmi21, "Up to 4K at 120 Hz", right: false)
        case "Mac15,6", "Mac15,7", "Mac15,8", "Mac15,9", "Mac15,10", "Mac15,11":
            return pro(["Mac15,7", "Mac15,9", "Mac15,11"].contains(id) ? 16 : 14, "M3 Pro / Max", .tb4, six, .hdmi21, eight)
        case "Mac16,1": return pro(14, "M4", .tb4, fast, .hdmi21, fast)
        case "Mac16,5", "Mac16,6", "Mac16,7", "Mac16,8":
            return pro(["Mac16,5", "Mac16,7"].contains(id) ? 16 : 14, "M4 Pro / Max", .tb5, fast, .hdmi21, fast)
        case "Mac17,2": return pro(14, "M5", .tb4, fast, .hdmi21, fast)
        case "Mac17,6", "Mac17,7", "Mac17,8", "Mac17,9", "Mac17,10", "Mac17,11", "Mac17,12", "Mac17,13":
            return pro(["Mac17,6", "Mac17,8", "Mac17,10", "Mac17,12"].contains(id) ? 16 : 14, "M5 Pro / Max", .tb5, fast, .hdmi21, fast)
        case "Mac18,1": return pro(14, "M6", .tb4, fast, .hdmi21, fast)
        case "Macmini9,1": return mini("M1", count: 2, tb: .tb3, hdmi: .hdmi20, compact: false)
        case "Mac14,3": return mini("M2", count: 2, tb: .tb4, hdmi: .hdmi20, compact: false)
        case "Mac14,12": return mini("M2 Pro", count: 4, tb: .tb4, hdmi: .hdmi21, compact: false)
        case "Mac16,10": return mini("M4", count: 3, tb: .tb4, hdmi: .hdmi21, compact: true)
        case "Mac16,11": return mini("M4 Pro", count: 3, tb: .tb5, hdmi: .hdmi21, compact: true)
        case "Mac17,16": return mini("M5 Pro", count: 3, tb: .tb5, hdmi: .hdmi21, compact: true)
        case "Mac18,5": return mini("M6", count: 3, tb: .tb4, hdmi: .hdmi21, compact: true)
        case "Mac13,1": return studio("M1 Max", ultra: false, first: true)
        case "Mac13,2": return studio("M1 Ultra", ultra: true, first: true)
        case "Mac14,13": return studio("M2 Max", ultra: false)
        case "Mac14,14": return studio("M2 Ultra", ultra: true)
        case "Mac16,9": return studio("M4 Max", ultra: false, modern: true)
        case "Mac15,14": return studio("M3 Ultra", ultra: true, modern: true)
        case "Mac17,14": return studio("M5 Max", ultra: false, modern: true)
        case "Mac17,15": return studio("M5 Ultra", ultra: true, modern: true)
        case "iMac21,1", "iMac21,2": return imac("M1", 2, .tb3, six)
        case "Mac15,4", "Mac15,5": return imac("M3", 2, .tb3, six)
        case "Mac16,2": return imac("M4", 2, .tb3, six)
        case "Mac16,3": return imac("M4", 4, .tb4, fast)
        case "Mac18,2", "Mac18,3", "Mac18,4":
            let fourPorts = product.localizedCaseInsensitiveContains("four ports") ||
                (id == "Mac18,4" && !product.localizedCaseInsensitiveContains("two ports"))
            return imac("M6", fourPorts ? 4 : 2, fourPorts ? .tb4 : .tb3, fourPorts ? fast : "6K at 60 Hz or 4K at 165 Hz")
        case "Mac14,8":
            let rack = product.localizedCaseInsensitiveContains("rack")
            return profile("Mac Pro", "M2 Ultra", nil, rack ? .rack : .tower,
                           [(.rear, .tb4, 6, six), (.rear, .hdmi21, 2, eight), (rack ? .front : .top, .tb4, 2, six)])
        default:
            let usb = registry.filter { !$0.hdmi }.count
            let hdmi = registry.filter(\.hdmi).count
            return profile(product.isEmpty ? "Mac" : product, chip, nil, .unknown,
                           [(.rear, .usbUnknown, usb, "Output limit unknown"), (.rear, .hdmi, hdmi, "Output limit unknown")])
        }
    }

    /// PortNumber identifies the controller. It has no ordering relationship
    /// to the drawing. A dock can send several displays through one controller.
    func socket(for observed: ObservedSocket, all: [ObservedSocket], locations: PortLocations) -> Socket? {
        guard body != .unknown, all.contains(observed) else { return nil }
        let candidates = sockets.filter { $0.type.isHDMI == observed.hdmi }
        let peers = Set(all.filter { $0.hdmi == observed.hdmi })
        if candidates.count == 1, locations.labels(for: observed).isEmpty,
           peers.count == 1 || body == .neo {
            return candidates.first
        }
        guard let label = locations.label(for: observed),
              let match = socket(at: label, among: candidates) else { return nil }
        // Conflicting firmware labels may have different spellings. Reject
        // any other controller which resolves to this same physical socket.
        for peer in peers where peer != observed {
            if locations.labels(for: peer).contains(where: { socket(at: $0, among: candidates) == match }) {
                return nil
            }
        }
        return match
    }

    private func socket(at label: String, among candidates: [Socket]) -> Socket? {
        let parts = label.components(separatedBy: "-")
        guard (1...2).contains(parts.count), !parts.contains("") else { return nil }
        let face: Side
        let coordinate = parts.count == 2 ? parts[1] : nil
        if body.isNotebook {
            // Our top view puts the hinge at the top and the trackpad at
            // the bottom. USB-C and HDMI on the same side are distinct.
            switch parts[0] {
            case "left": face = .left
            case "right": face = .right
            default: return nil
            }
            let row = candidates.filter { $0.side == face }
            if coordinate == nil { return row.count == 1 ? row.first : nil }
            if row.count == 1, let coordinate, ["front", "rear", "back"].contains(coordinate) { return row.first }
            guard row.count == 2 else { return nil }
            switch coordinate {
            case "rear", "back", "upper": return row.first
            case "front", "bottom", "lower": return row.last
            default: return nil
            }
        }
        switch parts[0] {
        case "front": face = .front
        case "top": face = .top
        case "back", "rear": face = .rear
        default: return nil
        }
        let row = candidates.filter { $0.side == face }
        if coordinate == nil { return row.count == 1 ? row.first : nil }
        // Do not flatten the Mac Pro grid or guess which USB-only ports
        // share a row with video ports. The iMac faces away from the viewer.
        guard !row.isEmpty, !(face == .rear && (body == .rack || body == .tower)) else { return nil }
        switch coordinate {
        case "left": return body == .iMac ? row.last : row.first
        case "right": return body == .iMac ? row.first : row.last
        case "middle", "center": return row.count == 3 ? row[1] : (row.count == 1 ? row.first : nil)
        default: return nil
        }
    }
}

struct ObservedSocket: Hashable {
    let number: Int
    let hdmi: Bool
}

/// Index only location, connector type and controller number.
/// Never use an HPM node's suffix, enumeration order or a monitor's name.
struct PortLocations {
    private var values: [ObservedSocket: Set<String>] = [:]

    mutating func record(number: Any?, type: Any?, location: Any?) {
        guard let number = Self.integer(number), (0...65535).contains(number),
              let kind = Self.integer(type), kind == 2 || kind == 6 else { return }
        let text: String
        if let raw = location as? Data, (1...64).contains(raw.count),
           let decoded = String(data: raw, encoding: .ascii) {
            text = decoded.trimmingCharacters(in: .controlCharacters)
        } else if let name = location as? String, name.utf8.count <= 64 {
            text = name
        } else { return }
        let label = text.lowercased().replacingOccurrences(of: "_", with: "-")
        guard !label.isEmpty, label.utf8.allSatisfy({ $0 == 45 || (97...122).contains($0) }) else { return }
        let socket = ObservedSocket(number: number, hdmi: kind == 6)
        values[socket, default: []].insert(label)
    }

    private static func integer(_ raw: Any?) -> Int? {
        if let integer = raw as? Int { return integer }
        guard let data = raw as? Data, data.count == 4 else { return nil }
        return data.reversed().reduce(0) { ($0 << 8) | Int($1) }
    }

    func labels(for socket: ObservedSocket) -> Set<String> { values[socket] ?? [] }
    func label(for socket: ObservedSocket) -> String? {
        let found = labels(for: socket)
        return found.count == 1 ? found.first : nil
    }
}
