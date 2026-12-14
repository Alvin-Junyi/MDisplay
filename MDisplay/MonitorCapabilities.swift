import Foundation

/// Describes what the monitor advertises. No field is evidence of the active wire format.
/// Keep decoded capabilities only. Never retain the original EDID, which can contain serial numbers.
struct MonitorCapabilities: Equatable {
    var y444 = false
    var y422 = false
    var y420 = false
    var pq = false
    var hlg = false
    var dolbyVideoBlock = false
    // A vendor identifier alone (or a Dolby audio block) is insufficient.
    // Require a single complete, recognized CTA video configuration to switch.
    var dolbyConfiguration = false
    var hdmiForum: HDMIForumCapabilities?
    var highTiming: SignalTiming?

    private mutating func include(_ timing: SignalTiming) {
        if let highTiming, highTiming.area > timing.area ||
            (highTiming.area == timing.area && highTiming.hz >= timing.hz) { return }
        highTiming = timing
    }

    var colorSummary: String {
        var values = ["RGB"]
        if y444 { values.append("YCbCr 4:4:4") }
        if y422 { values.append("YCbCr 4:2:2") }
        if y420 { values.append("YCbCr 4:2:0") }
        return values.joined(separator: " · ")
    }

    var videoSummary: String {
        var values: [String] = []
        if pq { values.append("PQ") }
        if hlg { values.append("HLG") }
        if dolbyVideoBlock { values.append("Dolby Vision") }
        return values.isEmpty ? "No HDR formats reported" : values.joined(separator: " · ")
    }

    static func parse(_ bytes: [UInt8], for id: Display.Identity) -> Self? {
        guard (128...32768).contains(bytes.count), bytes.count.isMultiple(of: 128),
              BrightnessCodec.matches(Array(bytes.prefix(128)), id),
              bytes[18] == 1, bytes[20] & 0x80 != 0 else { return nil }
        var extensionCount = Int(bytes[126])
        var features = Self()
        var forumBlocks = 0
        for index in stride(from: 54, through: 108, by: 18) {
            if let timing = Self.detailedTiming(bytes, index) { features.include(timing) }
        }
        if bytes[19] == 4 {
            // EDID 1.4, digital input. The same bits mean something else on analog or older displays.
            features.y444 = bytes[24] & 0x08 != 0
            features.y422 = bytes[24] & 0x10 != 0
        }
        for offset in stride(from: 128, to: bytes.count, by: 128) {
            let block = Array(bytes[offset..<(offset + 128)])
            guard block.contains(where: { $0 != 0 }), block.reduce(UInt8(0), &+) == 0 else { return nil }
            if block[0] == 0x70 {
                for timing in Self.displayIDTimings(block) { features.include(timing) }
                continue
            }
            guard block[0] == 0x02, block[1] >= 3 else { continue } // CTA-861
            features.y444 = features.y444 || block[3] & 0x20 != 0
            features.y422 = features.y422 || block[3] & 0x10 != 0
            let end = Int(block[2])
            if end == 0 { continue }
            guard (4...127).contains(end) else { return nil }
            for index in stride(from: end, through: 109, by: 18) {
                if let timing = Self.detailedTiming(block, index) { features.include(timing) }
            }
            var start = 4
            while start < end {
                let header = block[start]
                let count = Int(header & 0x1f)
                start += 1
                guard start + count <= end else { return nil }
                let payload = Array(block[start..<(start + count)])
                start += count
                if (header >> 5 == 3 && payload.starts(with: [0xd8, 0x5d, 0xc4])) ||
                    (header >> 5 == 7 && payload.first == 0x79) {
                    forumBlocks += 1
                    features.hdmiForum = forumBlocks == 1 ? HDMIForumCapabilities(payload) : nil
                }
                if header >> 5 == 2 {
                    for code in payload {
                        if let timing = Self.videoTiming(code) { features.include(timing) }
                    }
                }
                guard header >> 5 == 7, let tag = payload.first else { continue }
                switch tag {
                case 0x78:
                    // HDMI Forum EEODB can declare extra 128-byte blocks.
                    // It must occupy bytes 4–6 of extension 1, exactly once.
                    guard offset == 128, start == 7, count == 2, bytes[126] == 1,
                          payload[1] > 1 else { return nil }
                    extensionCount = Int(payload[1])
                case 0x01 where count >= 5:
                    // The Dolby video vendor block is separate from Dolby audio metadata.
                    if payload[1...3].elementsEqual([0x46, 0xd0, 0x00]) {
                        let version = payload[4] >> 5
                        let complete: Bool
                        switch version {
                        case 0: complete = count == 25
                        case 1: complete = count == 11 || count == 14
                        case 2: complete = count >= 11
                        default: complete = false
                        }
                        features.dolbyConfiguration = !features.dolbyVideoBlock && complete
                            && payload.dropFirst(5).contains(where: { $0 != 0 })
                        features.dolbyVideoBlock = true
                    }
                case 0x06 where count >= 3:
                    features.pq = features.pq || payload[1] & 0x04 != 0
                    features.hlg = features.hlg || payload[1] & 0x08 != 0
                case 0x0e where count > 1:
                    if payload.dropFirst().contains(where: { $0 != 0 }) { features.y420 = true }
                    // A 4:2:0-only timing still belongs to the monitor's advertised
                    // list. Its presence never authorizes an RGB connection mode.
                    for code in payload.dropFirst() {
                        if let timing = Self.videoTiming(code) { features.include(timing) }
                    }
                case 0x0f:
                    if count == 1 || payload.dropFirst().contains(where: { $0 != 0 }) { features.y420 = true }
                default: break
                }
            }
        }
        return bytes.count == 128 * (1 + extensionCount) ? features : nil
    }
}

/// The upstream adapter can change these bytes. They describe what the Mac
/// was told, not the monitor's certification or the instantaneous link speed.
struct HDMIForumCapabilities: Equatable {
    let maxTMDSMHz: Int?
    let frlCode: Int
    var frlGbps: Int { [0, 9, 18, 24, 32, 40, 48][frlCode] }

    init?(_ payload: [UInt8]) {
        guard payload.count >= 7, payload[3] == 1,
              payload.starts(with: [0xd8, 0x5d, 0xc4]) || payload.starts(with: [0x79, 0, 0]) else { return nil }
        let tmds = Int(payload[4]) * 5
        let frl = Int(payload[6] >> 4)
        guard frl <= 6, tmds == 0 || (345...600).contains(tmds) else { return nil }
        maxTMDSMHz = tmds > 0 ? tmds : nil
        frlCode = frl
    }

    var label: String {
        let frl = frlCode == 0 ? "No FRL advertised" : "FRL up to \(frlGbps) Gb/s"
        if let maxTMDSMHz { return "TMDS \(maxTMDSMHz) MHz · " + frl }
        return frl
    }
}

extension MonitorCapabilities {
    /// Common progressive HD and UHD CTA-861 video identification codes.
    /// The high bit is a native-mode flag only for VICs 1 through 64.
    /// Keep this descriptive table separate from every selectable output.
    static func videoTiming(_ descriptor: UInt8) -> SignalTiming? {
        let vic = Int((129...192).contains(descriptor) ? descriptor & 0x7f : descriptor)
        let film: [Double] = [24, 25, 30, 50, 60, 100, 120]
        let wide: [Double] = [24, 25, 30, 48, 50, 60, 100, 120]
        func mode(_ w: Int, _ h: Int, _ hz: Double) -> SignalTiming {
            SignalTiming(width: w, height: h, hz: hz)
        }
        switch vic {
        case 4, 19: return mode(1280, 720, vic == 4 ? 60 : 50)
        case 16, 31: return mode(1920, 1080, vic == 16 ? 60 : 50)
        case 32...34: return mode(1920, 1080, film[vic - 32])
        case 60...62: return mode(1280, 720, film[vic - 60])
        case 63, 64: return mode(1920, 1080, vic == 63 ? 120 : 100)
        case 65...71: return mode(1280, 720, film[vic - 65])
        case 72...78: return mode(1920, 1080, film[vic - 72])
        case 79...85: return mode(1680, 720, film[vic - 79])
        case 86...92: return mode(2560, 1080, film[vic - 86])
        case 93...107: return mode((98...102).contains(vic) ? 4096 : 3840, 2160, film[(vic - 93) % 5])
        case 108, 109: return mode(1280, 720, 48)
        case 110: return mode(1680, 720, 48)
        case 111, 112: return mode(1920, 1080, 48)
        case 113: return mode(2560, 1080, 48)
        case 114...116: return mode(vic == 115 ? 4096 : 3840, 2160, 48)
        case 117...120: return mode(3840, 2160, vic.isMultiple(of: 2) ? 120 : 100)
        case 121...127: return mode(5120, 2160, wide[vic - 121])
        case 193: return mode(5120, 2160, 120)
        case 194...209: return mode(7680, 4320, wide[(vic - 194) % 8])
        case 210...217: return mode(10240, 4320, wide[vic - 210])
        case 218, 219: return mode(4096, 2160, vic == 219 ? 120 : 100)
        default: return nil
        }
    }

    // EDID detailed timing descriptors. Exclude text descriptors and interlaced timings.
    fileprivate static func detailedTiming(_ bytes: [UInt8], _ index: Int) -> SignalTiming? {
        guard index >= 0, index + 18 <= bytes.count, bytes[index+17] & 0x80 == 0 else { return nil }
        let clock = Int(bytes[index]) + Int(bytes[index+1]) * 256
        guard clock > 0 else { return nil }
        func dimension(_ base: Int) -> (active: Int, blank: Int) {
            let high = Int(bytes[base+2])
            return (Int(bytes[base]) + (high >> 4) * 256, Int(bytes[base+1]) + (high & 15) * 256)
        }
        let x = dimension(index + 2), y = dimension(index + 5)
        return timing(x.active, y.active, x.blank, y.blank, clock: clock * 10_000)
    }

    private static func timing(_ x: Int, _ y: Int, _ dx: Int, _ dy: Int, clock: Int) -> SignalTiming? {
        guard (1...65535).contains(x), (1...65535).contains(y), dx > 0, dy > 0 else { return nil }
        let rate = Double(clock) / Double((x + dx) * (y + dy))
        guard (1...2000).contains(rate) else { return nil }
        return SignalTiming(width: x, height: y, hz: rate)
    }

    // DisplayID 1.x type I and 2.x type VII use the same 20-byte core but
    // different pixel clock units. Do not use an advertised timing as a setter.
    static func displayIDTimings(_ block: [UInt8]) -> [SignalTiming] {
        guard block.count == 128, block[0] == 0x70, block[2] <= 121,
              block.reduce(UInt8(0), &+) == 0 else { return [] }
        let end = 5 + Int(block[2])
        guard block[1...end].reduce(UInt8(0), &+) == 0 else { return [] }
        var result: [SignalTiming] = []
        var i = 5
        while i + 3 <= end {
            let type = block[i], flags = block[i+1], count = Int(block[i+2])
            i += 3
            guard i + count <= end else { return [] }
            if type == 0 && count == 0 { break }
            defer { i += count }
            guard (type == 0x03 && block[1] >> 4 == 1) || (type == 0x22 && block[1] >> 4 == 2) else { continue }
            let length = type == 0x22 ? 20 + Int((flags >> 4) & 7) : 20
            guard count > 0, count.isMultiple(of: length) else { continue }
            for j in stride(from: i, to: i + count, by: length) {
                guard block[j+3] & 0x10 == 0 else { continue }
                func field(_ n: Int) -> Int { Int(block[j+n]) + Int(block[j+n+1]) * 256 + 1 }
                let clock = (field(0) + Int(block[j+2]) * 65536) * (type == 0x22 ? 1_000 : 10_000)
                if let timing = timing(field(4), field(12), field(6), field(14), clock: clock) {
                    result.append(timing)
                }
            }
        }
        return result
    }
}
