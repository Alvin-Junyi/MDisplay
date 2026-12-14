import XCTest

final class SignalTests: XCTestCase {
    private let id = Display.Identity(number: 78, vendor: 0x6b5a, model: 0xb123, serial: 0x12345678)

    private func edid(_ payload: [UInt8]) -> [UInt8] {
        var base: [UInt8] = [0, 255, 255, 255, 255, 255, 255, 0, 0x6b, 0x5a, 0x23, 0xb1, 0x78, 0x56, 0x34, 0x12,
                             16, 31, 1, 4, 0xa0]
        base += [UInt8](repeating: 0, count: 128 - base.count)
        base[126] = 1
        base[127] = 0 &- base.reduce(UInt8(0), &+)
        var ext: [UInt8] = [2, 3, UInt8(4 + payload.count), 0x30]
        ext += payload
        ext += [UInt8](repeating: 0, count: 128 - ext.count)
        ext[127] = 0 &- ext.reduce(UInt8(0), &+)
        return base + ext
    }

    func testLegacyEDIDSupportsDetailsOnlyForOneUnambiguousMonitor() throws {
        let block = Data(edid([0x42, 97, 118]))
        let matching = PhysicalLinks.fallbackTimings([block], for: [id])
        let fast = SignalTiming(width: 3840, height: 2160, hz: 120)
        XCTAssertEqual(matching[id], fast)
        let link = DisplayLink(maximum: SignalTiming(width: 3840, height: 2160, hz: 60), fallbackTiming: matching[id])
        XCTAssertEqual(link.connectionLimit?.advertised, fast)
        XCTAssertNil(link.advertised)
        XCTAssertNil(link.physical)
        XCTAssertNil(link.port)
        XCTAssertTrue(PhysicalLinks.fallbackTimings([block, block], for: [id]).isEmpty)
        let other = Display.Identity(number: 79, vendor: id.vendor, model: id.model, serial: id.serial)
        XCTAssertTrue(PhysicalLinks.fallbackTimings([block], for: [id, other]).isEmpty)
        var damaged = block
        damaged[200] ^= 1
        XCTAssertTrue(PhysicalLinks.fallbackTimings([damaged], for: [id]).isEmpty)
        XCTAssertTrue(PhysicalLinks.fallbackTimings([block.prefix(128)], for: [id]).isEmpty)
    }

    func testDigitalEDIDAndDolbyVideoAreCapabilitiesOnly() throws {
        let block = edid([0xe3, 0x06, 0x0c, 1, 0xe5, 0x01, 0x46, 0xd0, 0x00, 0x40, 0xe2, 0x0e, 97])
        let flags = try XCTUnwrap(MonitorCapabilities.parse(block, for: id))
        XCTAssertTrue(flags.pq && flags.hlg && flags.dolbyVideoBlock)
        XCTAssertTrue(flags.y444 && flags.y422 && flags.y420)
        let audio = try XCTUnwrap(MonitorCapabilities.parse(edid([0xe5, 0x11, 0x46, 0xd0, 0x00, 0x40]), for: id))
        XCTAssertFalse(audio.dolbyVideoBlock)
        XCTAssertFalse(audio.pq)
    }

    func testCTAModesSeparateMonitorClaimsFromPhysicalChoices() throws {
        let hdmi = try XCTUnwrap(MonitorCapabilities.parse(edid([0x43, 0x90, 97, 118]), for: id))
        let maximum = SignalTiming(width: 3840, height: 2160, hz: 60)
        let fast = SignalTiming(width: 3840, height: 2160, hz: 120)
        XCTAssertEqual(hdmi.highTiming, fast)
        let link = DisplayLink(maximum: maximum, advertised: hdmi)
        XCTAssertEqual(link.connectionLimit?.advertised, fast)
        XCTAssertEqual(link.maximum, maximum)
        XCTAssertNil(link.physical)
        let only420 = try XCTUnwrap(MonitorCapabilities.parse(edid([0x41, 97, 0xe2, 0x0e, 120]), for: id))
        XCTAssertTrue(only420.y420)
        XCTAssertEqual(only420.highTiming, fast)
        XCTAssertNil(DisplayLink(maximum: maximum, advertised: only420).physical)
    }

    func testCTAExtendedCodesAndNativeBitHaveDifferentMeanings() {
        XCTAssertEqual(MonitorCapabilities.videoTiming(0x90), SignalTiming(width: 1920, height: 1080, hz: 60))
        XCTAssertEqual(MonitorCapabilities.videoTiming(192), SignalTiming(width: 1920, height: 1080, hz: 100))
        XCTAssertEqual(MonitorCapabilities.videoTiming(193), SignalTiming(width: 5120, height: 2160, hz: 120))
        XCTAssertEqual(MonitorCapabilities.videoTiming(201), SignalTiming(width: 7680, height: 4320, hz: 120))
        XCTAssertEqual(MonitorCapabilities.videoTiming(97), SignalTiming(width: 3840, height: 2160, hz: 60))
        XCTAssertNil(MonitorCapabilities.videoTiming(5)) // 1080i
        XCTAssertNil(MonitorCapabilities.videoTiming(255))
        for code in UInt8.min...UInt8.max {
            if let timing = MonitorCapabilities.videoTiming(code) {
                XCTAssertGreaterThan(timing.width, 0)
                XCTAssertGreaterThan(timing.hz, 0)
            }
        }
    }

    func testTruncationCorruptionAndIdentityAreRejected() {
        var bytes = edid([])
        XCTAssertNil(MonitorCapabilities.parse(Array(bytes.prefix(128)), for: id))
        var mismatch = id
        mismatch.serial += 1
        XCTAssertNil(MonitorCapabilities.parse(bytes, for: mismatch))
        bytes[200] ^= 1
        XCTAssertNil(MonitorCapabilities.parse(bytes, for: id))
        XCTAssertNil(MonitorCapabilities.parse(edid([0xe7, 0x01]), for: id))
        XCTAssertNil(MonitorCapabilities.parse([], for: id))
    }

    func testHighestAvailableRGBWithinExistingTimingAndRange() throws {
        let rows = [
            "1 - 3840x2160 60Hz Fixed YCbCr 12bpc SDR - YCbCr422LimitedRange",
            "2 - 3840x2160 60Hz Fixed RGB 8bpc SDR - RGBFullRange",
            "3 - 3840x2160 60Hz Fixed RGB 10bpc SDR - RGBLimitedRange",
            "4 - 3840x2160 60Hz Fixed RGB 10bpc SDR - RGBFullRange",
            "5 - 3840x2160 60Hz Fixed RGB 12bpc HDR10 - RGBFullRange",
            "6 - 3840x2160 30Hz Fixed RGB 12bpc SDR - RGBFullRange"]
        let catalog = try OutputCatalog(display: id, current: rows[0], list: rows.joined(separator: "\n"))
        XCTAssertEqual(catalog.best.id, "4")
        XCTAssertEqual(catalog.best.bits, 10)
        XCTAssertEqual(catalog.best.dynamicRange, catalog.active.dynamicRange)
        let saved = SavedSignal(catalog.best)
        let replacement = "77 - 3840x2160 60Hz Fixed RGB 10bpc SDR - RGBFullRange"
        let newList = try OutputCatalog(display: id, current: rows[0], list: [rows[0], replacement].joined(separator: "\n"))
        XCTAssertEqual(saved.match(newList)?.id, "77")
        let ambiguous = try OutputCatalog(display: id, current: rows[3], list: [rows[3], replacement].joined(separator: "\n"))
        XCTAssertNil(saved.match(ambiguous))
    }

    func testRotationFastestCompatibleAndOversizedBackingBuffer() {
        let portrait = Mode(id: 1, width: 1080, height: 1920, pixelsWide: 2160, pixelsHigh: 3840, hz: 60)
        let native = Mode(id: 2, width: 2160, height: 3840, pixelsWide: 2160, pixelsHigh: 3840, hz: 60, isNative: true)
        let big = Mode(id: 3, width: 1440, height: 2560, pixelsWide: 2880, pixelsHigh: 5120, hz: 120)
        let over = Mode(id: 4, width: 1080, height: 1920, pixelsWide: 2160, pixelsHigh: 3840, hz: 165)
        let low = Mode(id: 5, width: 1080, height: 1920, pixelsWide: 1080, pixelsHigh: 1920, hz: 240)
        var screen = Display(id: id, name: "Portrait", current: native, modes: [native,big,portrait,over,low],
                             link: DisplayLink(maximum: SignalTiming(width: 3840, height: 2160, hz: 60)))
        XCTAssertEqual(Advisor.recommend(for: screen)?.mode, portrait)
        screen.link?.maximum = SignalTiming(width: 3840, height: 2160, hz: 165)
        XCTAssertEqual(Advisor.recommend(for: screen)?.mode, over)
        screen.link?.maximum = SignalTiming(width: 3840, height: 2160, hz: 30)
        XCTAssertNil(Advisor.recommend(for: screen))
    }
}

final class NativeSignalTests: XCTestCase {
    private let id = Display.Identity(number: 123_456, vendor: 321, model: 987, serial: 999)
    private func row(_ tag: String = "RGBFullRange", _ bpc: Int = 8, _ changes: [String: Any] = [:]) -> [String: Any] {
        var raw: [String: Any] = [
            "width": 3840, "height": 2160, "refreshRate": 59.99999865889549, "hdrMode": "SDR",
            "bitDepth": bpc, "colorMode": tag, "colorGamut": "gamut_SRGB", "colorModeIsYCbCr": !tag.hasPrefix("RGB"),
            "isVRR": false, "isVirtual": false
        ]
        raw.merge(changes) { _, new in new }
        return raw
    }

    func testNativeModeFiltersOutVirtualDifferentRefreshGamutAndHDR() throws {
        let active = row("YCbCr444LimitedRange")
        let modes = [active, row(), row("RGBFullRange", 10, ["refreshRate": 59.94]),
                     row("RGBFullRange", 10, ["isVRR": true]), row("YCbCr422LimitedRange", 12, ["isVirtual": true]),
                     row("RGBFullRange", 12, ["colorGamut": "gamut_P3"]), row("RGBFullRange", 10, ["hdrMode": "HDR10"]),
                     row("RGBFullRange", 12, ["width": 4096]), row("RGBFullRange", 12, ["height": 2190])]
        let catalog = try XCTUnwrap(SystemSignal.catalog(for: id, current: active, modes: modes, writable: true))
        XCTAssertEqual(catalog.options.count, 2)
        XCTAssertEqual(catalog.active.chroma, "4:4:4")
        XCTAssertEqual(catalog.best.encoding, "RGB")
        XCTAssertEqual(catalog.source, .system)
    }

    func testNativeModeRequiresExactReturnPathAndUnambiguousTarget() throws {
        let active = row("YCbCr444LimitedRange")
        for (list, writable) in [([row()], true), ([active,active,row()],true), ([active,row()],false),
                                 ([active,row(),row()], true)] {
            let catalog = try XCTUnwrap(SystemSignal.catalog(for: id, current: active, modes: list, writable: writable))
            XCTAssertEqual(catalog.options, [catalog.active])
        }
    }

    func testNativeModesRejectUnknownAndVirtualValues() {
        XCTAssertEqual(SystemSignal.videoRange(row("RGBFullRange", 10, ["hdrMode": "Dolby-LLDV"])), "Dolby Vision")
        XCTAssertNil(SystemSignal.videoRange(row("RGBFullRange", 10, ["hdrMode": "HDR10", "isVirtual": true])))
        var screen = testMonitor(132_333)
        screen.hdr = nil
        screen.link = DisplayLink(currentRange: "HDR10")
        XCTAssertTrue(screen.hdrActive)
        XCTAssertNil(SystemSignal(row("RGBFullRange", 14)))
        XCTAssertNil(SystemSignal(row("RGBFullRange", 8, ["colorModeIsYCbCr": true])))
        XCTAssertNil(SystemSignal(row("RGBFullRange", 8, ["isVirtual": true])))
        XCTAssertNil(SystemSignal(row("RGBFullRange", 8, ["refreshRate": Double.infinity])))
        XCTAssertNil(SystemSignal(row("RGBFullRange", 8, ["hdrMode": "Dolby-LLDV"])))
        XCTAssertNil(SystemSignal(row("RGBFullRange", 8, ["bitDepth": "8"])))
        XCTAssertNil(SystemSignal([:]))
        XCTAssertNotNil(SystemSignal(row("HDR10_420LimitedRange", 10, ["hdrMode": "HDR10"])))
    }

    func testFlaggedDepthProtectsAutomaticSetupIncludingBridges() throws {
        let metadata: [String: Any] = ["UnsafeColorElementIDs": [1, 4, 5], "ColorModes": [
            ["ID": 1, "Depth": 8], ["ID": 2, "Depth": 16], ["ID": 4, "Depth": 12, "DownstreamFormat": ["Depth": 10]],
            ["ID": 5, "Depth": 12, "IsVirtual": true]
        ]]
        let flags = DisplayLink.flaggedDepths(at: metadata)
        XCTAssertEqual(flags, [8, 10])
        let link = DisplayLink(flaggedDepths: flags)
        let active = try XCTUnwrap(SystemSignal(row()))
        XCTAssertTrue(link.needsReview(active.format))
    }
}

extension SignalTests {
    func testHDMIForumExtensionOverrideRequiresTheEntireVerifiedEDID() throws {
        let override: [UInt8] = [0xe2, 0x78, 2]
        let video: [UInt8] = [0xeb, 0x01, 0x46, 0xd0, 0, 0x40, 1, 2, 3, 4, 5, 6]
        var displayID = [UInt8](repeating: 0, count: 128)
        displayID[0] = 0x70
        displayID[1] = 0x12
        displayID[127] = 0 &- displayID.reduce(UInt8(0), &+)
        let first = edid(override + video)
        let complete = first + displayID
        XCTAssertEqual(MonitorCapabilities.parse(complete, for: id)?.dolbyConfiguration, true)
        var corrupted = complete
        corrupted[262] ^= 1
        for invalid in [first, corrupted, edid(video) + displayID, edid(video + override) + displayID,
                        edid(override + override + video) + displayID, edid([0xe2, 0x78, 1] + video),
                        first + [UInt8](repeating: 0, count: 128), complete + [0]] {
            XCTAssertNil(MonitorCapabilities.parse(invalid, for: id))
        }
    }

    func testDolbySwitchNeedsOneCompleteChecksummedVideoConfiguration() throws {
        func block(_ version: UInt8, _ count: Int, data: UInt8 = 17) -> [UInt8] {
            [0xe0 | UInt8(count), 0x01, 0x46, 0xd0, 0, version << 5] + Array(repeating: data, count: count - 5)
        }
        for (version, size): (UInt8, Int) in [(0,25), (1,11), (1,14), (2,11)] {
            let valid = block(version, size)
            XCTAssertEqual(MonitorCapabilities.parse(edid(valid), for: id)?.dolbyConfiguration, true)
            XCTAssertEqual(MonitorCapabilities.parse(edid(valid + valid), for: id)?.dolbyConfiguration, false)
        }
        for invalid in [block(2,5), block(1,10), block(0,11), block(6,11), block(2,11,data: 0)] {
            XCTAssertEqual(MonitorCapabilities.parse(edid(invalid), for: id)?.dolbyConfiguration, false)
        }
        var corrupted = edid(block(2,11))
        corrupted[145] ^= 1
        XCTAssertNil(MonitorCapabilities.parse(corrupted, for: id))
    }
}
