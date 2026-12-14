import XCTest
import Foundation
import SwiftUI

final class AdvisorTests: XCTestCase {
    private let standard = Mode(id: 1, width: 1920, height: 1080, pixelsWide: 3840, pixelsHigh: 2160,
                                hz: 60, isDefault: true)
    private let fast = Mode(id: 2, width: 1920, height: 1080, pixelsWide: 3840, pixelsHigh: 2160, hz: 165)
    private let native = Mode(id: 3, width: 3840, height: 2160, pixelsWide: 3840, pixelsHigh: 2160,
                              hz: 60, isNative: true)
    private func sample(_ modes: [Mode]) -> Display {
        Display(id: .init(number: 1), name: "Anonymous", diagonal: 27, current: modes.first, modes: modes)
    }

    func testHighDensity() {
        let display = sample([standard, fast, native])
        XCTAssertEqual(Advisor.recommend(for: display)?.mode, fast)
    }

    func testConnectionLosesHighRefresh() {
        var screen = sample([standard, fast])
        XCTAssertEqual(Advisor.recommend(for: screen)?.mode, fast)
        screen.modes = [standard]
        XCTAssertEqual(Advisor.recommend(for: screen)?.mode, standard)
    }

    func testUnknownMetadata() {
        let mode = Mode(id: 9, width: 1024, height: 768, pixelsWide: 1024, pixelsHigh: 768, hz: 0)
        var screen = sample([mode])
        screen.diagonal = nil
        XCTAssertEqual(Advisor.recommend(for: screen)?.mode, mode)
        screen.current = nil
        XCTAssertNil(Advisor.recommend(for: screen))
        XCTAssertNotNil(screen.restriction)
        XCTAssertNil(Advisor.recommend(for: sample([])))
    }

    func testPortraitUltraWideProjectorAnd5K() {
        for (w, h) in [(1080, 1920), (3440, 1440), (1280, 800), (5120, 2880), (1920, 1080)] {
            let current = Mode(id: 4, width: w, height: h, pixelsWide: w, pixelsHigh: h, hz: 59.94, isNative: true)
            let wrongRatio = Mode(id: 9, width: 1024, height: 768, pixelsWide: 1024, pixelsHigh: 768, hz: 360)
            let screen = sample([current, wrongRatio])
            XCTAssertEqual(Advisor.recommend(for: screen)?.mode, current)
        }
    }

    func testUnsafeAndDuplicateModes() {
        var excluded = fast
        excluded.allowed = false
        let alias = Mode(id: 0, width: 1920, height: 1080, pixelsWide: 3840, pixelsHigh: 2160, hz: 60)
        let malformed = Mode(id: 13, width: 0, height: 0, pixelsWide: 0, pixelsHigh: 0, hz: .nan)
        let screen = sample([standard, alias, excluded, malformed])
        XCTAssertEqual(screen.choices, [standard])
        XCTAssertEqual(Advisor.recommend(for: screen)?.mode, standard)
    }

    func testReadOnlyStates() {
        var display = sample([standard])
        XCTAssertNil(display.restriction)
        display.mirrored = true
        XCTAssertNotNil(display.restriction)
        display.mirrored = false
        display.builtIn = true
        XCTAssertNotNil(display.restriction)
        display.builtIn = false
        display.inactive = true
        XCTAssertNotNil(display.restriction)
    }

    func testRateAndScalingTradeoffs() {
        let variable = Mode(id: 7, width: 1920, height: 1080, pixelsWide: 3840, pixelsHigh: 2160, hz: 0)
        let display = sample([variable, native])
        let faster = Advisor.recommend(for: display)
        XCTAssertTrue(faster?.reason.contains("system-managed") == true)
        XCTAssertTrue(faster?.reason.contains("HiDPI") == true)
        XCTAssertEqual(faster?.mode, native)
    }
}

@MainActor
final class FakeDisplays: DisplayService {
    var screens: [Display]
    var writes: [Display.Identity] = []
    var fail = false
    var temporaryDrop = false

    init() {
        let first = Mode(id: 101, width: 1920, height: 1080, pixelsWide: 1920, pixelsHigh: 1080, hz: 60)
        let fast = Mode(id: 102, width: 1920, height: 1080, pixelsWide: 1920, pixelsHigh: 1080, hz: 120)
        screens = [1, 2].map {
            Display(id: .init(number: $0), name: "Identical", current: first, modes: [first, fast])
        }
    }

    func scan() -> [Display] {
        if temporaryDrop {
            temporaryDrop = false
            return []
        }
        return screens
    }
    func changeHDR(on id: Display.Identity, from previous: Bool) throws {
        guard let index = screens.firstIndex(where: { $0.id == id }), screens[index].hdr == previous else {
            throw DisplayFailure.changed
        }
        writes.append(id)
        screens[index].hdr = !previous
    }
    func set(_ mode: Mode, on id: Display.Identity, expecting prior: Mode) throws {
        if fail { throw DisplayFailure.rejected }
        guard let index = screens.firstIndex(where: { $0.id == id }), screens[index].current == prior else {
            throw DisplayFailure.changed
        }
        writes.append(id)
        screens[index].current = mode
    }
}

final class PreviewTests: XCTestCase {
    @MainActor func testTimeoutAndDuplicateNames() async {
        var now = 0.0
        let backend = FakeDisplays()
        let store = DisplayStore(live: backend, observe: false, clock: { now })
        XCTAssertTrue(backend.writes.isEmpty)
        let second = backend.screens[1].id
        store.select(second)
        store.tryMode()
        XCTAssertEqual(store.seconds, 15)
        XCTAssertEqual(backend.screens[0].current?.hz, 60)
        XCTAssertEqual(backend.screens[1].current?.hz, 120)
        now = 14.5
        store.tick()
        XCTAssertEqual(store.seconds, 1)
        now = 15
        store.tick()
        XCTAssertNil(store.preview)
        XCTAssertEqual(backend.screens[1].current?.hz, 60)
        XCTAssertEqual(backend.writes, [second, second])
    }

    @MainActor func testKeepAndManualOverride() async {
        let backend = FakeDisplays()
        let store = DisplayStore(live: backend, observe: false)
        store.manual = backend.screens[0].modes[1]
        store.tryMode()
        store.keep()
        store.revert()
        XCTAssertEqual(backend.writes.count, 1)
        XCTAssertEqual(backend.screens[0].current?.hz, 120)
    }

    @MainActor func testUnplugDuringPreview() async {
        let backend = FakeDisplays()
        let store = DisplayStore(live: backend, observe: false)
        store.tryMode()
        backend.screens.removeFirst()
        store.refresh()
        store.revert()
        XCTAssertNil(store.preview)
        XCTAssertEqual(backend.writes.count, 1)
        XCTAssertEqual(backend.screens[0].current?.hz, 60)
    }

    @MainActor func testFailureIsVisible() async {
        let backend = FakeDisplays()
        backend.fail = true
        let store = DisplayStore(live: backend, observe: false)
        store.tryMode()
        XCTAssertNil(store.preview)
        XCTAssertNotNil(store.message)
        XCTAssertTrue(backend.writes.isEmpty)
    }

    @MainActor func testSyntheticDisplayIsIsolatedFromSystemAPIs() async throws {
        let store = fixtureStore()
        let monitor = try XCTUnwrap(store.selected)
        XCTAssertTrue(monitor.id.simulated)
        XCTAssertFalse(SystemBacklight.available(monitor))
        XCTAssertNil(FirstConnection.fingerprint(monitor))
        store.tryMode()
        XCTAssertNotNil(store.preview)
        store.revert()
        XCTAssertEqual(store.selected?.current, monitor.current)
    }

    @MainActor func testNewExternalScreenIsSelectedWithoutWriting() async {
        let backend = FakeDisplays()
        let external = backend.screens.removeLast()
        backend.screens[0].builtIn = true
        let store = DisplayStore(live: backend, observe: false)
        store.tryMode()
        XCTAssertNil(store.preview)
        backend.screens.insert(external, at: 0)
        store.refresh()
        XCTAssertEqual(store.selection, external.id)
        XCTAssertTrue(backend.writes.isEmpty)
    }

    @MainActor func testExternalChangeEndsCountdownWithoutOverwrite() async {
        let backend = FakeDisplays()
        let store = DisplayStore(live: backend, observe: false)
        store.tryMode()
        backend.screens[0].current = backend.screens[0].modes[0]
        store.refresh()
        store.revert()
        XCTAssertNil(store.preview)
        XCTAssertEqual(backend.writes.count, 1)
    }

    @MainActor func testScanOnly() async throws {
        let screens = try MacDisplays().scan()
        print("Live display scan: \(screens.count) reported, \(screens.filter { !$0.builtIn }.count) external")
        print("Local API lookup only: HDR \(HDRControl.available), DDC \(MonitorHardware.available)")
        for screen in screens {
            XCTAssertFalse(screen.id.simulated)
            if !screen.builtIn {
                let bounds = CGDisplayBounds(screen.id.number)
                print("External screen check: rotation \(CGDisplayRotation(screen.id.number)), bounds \(bounds.size), " +
                      "mode \(screen.current?.summary ?? "unavailable"), modes \(screen.choices.count), " +
                      "HDR \(String(describing: screen.hdr)), desktop \(screen.restriction ?? "available")")
                print("External recommendations: " + (Advisor.recommend(for: screen)?.mode.summary ?? "None"))
                print("Registry: \(screen.link?.port?.name ?? "unresolved"), signal \(screen.outputSummary), max \(screen.inputSummary), depth \(screen.link?.depth ?? 0)")
                if let list = screen.link?.signal {
                    print("System signal: \(list.active.label). \(list.options.count) modes. Best: \(list.best.label). Review: \(screen.link?.needsReview(list.best) == true)")
                    XCTAssertEqual(list.display, screen.id)
                    XCTAssertTrue(list.options.contains(list.active))
                    XCTAssertTrue(list.options.allSatisfy { $0.timing == list.active.timing && $0.dynamicRange == list.active.dynamicRange })
                }
            } else {
                print("Internal brightness API can read: \(SystemBacklight.level(screen) != nil)")
            }
            if let proposed = Advisor.recommend(for: screen) {
                XCTAssertTrue(screen.choices.contains(proposed.mode))
            }
        }
    }
}

final class LayoutTests: XCTestCase {
    @MainActor func testSmallWindowSettingsAndPreviewRecovery() async throws {
        let backend = FakeDisplays()
        let first = testMonitor(123_450)
        let second = testMonitor(123_451, serial: 246_810)
        let longName = Display(id: second.id, name: "External UltraWide Studio Monitor USB-C DisplayPort",
                               hdr: false, current: second.current, modes: second.modes)
        backend.screens = [first, longName]
        let store = DisplayStore(live: backend, observe: false)
        store.showSettings()
        // One offline entry and one connected display exercise both forms of the history row.
        backend.screens.removeFirst()
        store.refresh()
        XCTAssertEqual(store.preferences.records.count, 2)
        let bounds = NSRect(x: 0, y: 0, width: 710, height: 480)
        let host = NSHostingView(rootView: ContentView(store: store))
        let window = NSWindow(contentRect: bounds, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        host.frame = bounds
        window.contentView = host
        func checkLayout(_ screen: String) async throws {
            try await Task.sleep(for: .milliseconds(90))
            window.displayIfNeeded()
            host.layoutSubtreeIfNeeded()
            XCTAssertFalse(window.isVisible)
            XCTAssertLessThanOrEqual(host.fittingSize.width, bounds.width + 1, screen)
            XCTAssertLessThanOrEqual(host.fittingSize.height, bounds.height + 1, screen)
        }
        try await checkLayout("Keyboard settings and history")
        store.select(longName.id)
        try await checkLayout("Long display name")
        let fixture = fixtureStore()
        host.rootView = ContentView(store: fixture)
        fixture.select(fixture.displays.first?.id)
        fixture.tryMode()
        XCTAssertTrue(fixture.confirmed)
        try await checkLayout("Desktop recovery")
        fixture.revert()
        fixture.tryHDR()
        XCTAssertTrue(fixture.confirmed)
        try await checkLayout("HDR preview and Revert")
        fixture.revert()
        XCTAssertTrue(backend.writes.isEmpty)
    }

    // Render only our synthetic SwiftUI view offscreen. No window is presented.
    @MainActor func testSidebarAndOverviewLayout() async throws {
        let store = fixtureStore("Mac14,2", includePanel: true)
        store.showOverview()
        for (scheme, size) in [(ColorScheme.light, NSSize(width: 840, height: 580)),
                               (.dark, NSSize(width: 740, height: 510))] {
            let host = NSHostingView(rootView: ContentView(store: store)
                .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, scheme))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            host.frame = NSRect(origin: .zero, size: size)
            window.contentView = host
            try await Task.sleep(for: .milliseconds(150))
            window.displayIfNeeded()
            host.layoutSubtreeIfNeeded()
            XCTAssertLessThanOrEqual(host.fittingSize.width, size.width + 1)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            // Sample only the title of the first selected row. SF Symbols, dividers and
            // subtitles can still paint correctly while every title is black on black.
            let sx = CGFloat(bitmap.pixelsWide) / host.bounds.width
            let sy = CGFloat(bitmap.pixelsHigh) / host.bounds.height
            var ink = 0
            for x in stride(from: Int(52 * sx), to: Int(155 * sx), by: 2) {
                for y in stride(from: Int(13 * sy), to: Int(43 * sy), by: 2) {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    let light = color.redComponent * 0.213 + color.greenComponent * 0.715 + color.blueComponent * 0.072
                    if color.alphaComponent > 0.6 && (scheme == .dark ? light > 0.62 : light < 0.44) {
                        ink += 1
                    }
                }
            }
            XCTAssertGreaterThan(ink, 12, "The \(scheme) sidebar title must be legible before navigation.")
            // Keep the host display's color profile out of shareable screenshots.
            let rgb = try XCTUnwrap(bitmap.converting(to: .sRGB, renderingIntent: .default))
            let png = try XCTUnwrap(rgb.representation(using: .png, properties: [:]))
            let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
            attachment.name = scheme == .light ? "Window Light" : "Window Dark"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}

final class BrightnessTests: XCTestCase {
    func testOnlyExactChecksummedMonitorMatches() {
        let identity = Display.Identity(number: 3, vendor: 0x6b5a, model: 0xb123, serial: 0x12345678)
        var block: [UInt8] = [0, 255, 255, 255, 255, 255, 255, 0, 0x6b, 0x5a, 0x23, 0xb1, 0x78, 0x56, 0x34, 0x12]
        block += [UInt8](repeating: 0, count: 112)
        block[127] = 0 &- block.reduce(UInt8(0), &+)
        XCTAssertTrue(BrightnessCodec.matches(block, identity))
        var other = identity
        other.serial = 0
        XCTAssertFalse(BrightnessCodec.matches(block, other))
        other = identity
        other.vendor = 0x5a6b
        XCTAssertFalse(BrightnessCodec.matches(block, other))
        XCTAssertFalse(BrightnessCodec.matches(Array(block.dropLast()), identity))
        block[100] ^= 1
        XCTAssertFalse(BrightnessCodec.matches(block, identity))
    }

    func testLuminancePacketsAndReply() throws {
        XCTAssertEqual(BrightnessCodec.request(), [0x82, 1, 0x10, 0xac])
        XCTAssertEqual(BrightnessCodec.request(0x123), [0x84, 3, 0x10, 1, 0x23, 0x8a])
        var bytes: [UInt8] = [0x6e, 0x88, 2, 0, 0x10, 0, 1, 244, 0, 250, 0xab, 0]
        let valid = try XCTUnwrap(BrightnessCodec.parse(bytes))
        XCTAssertEqual(valid, Backlight(current: 250, maximum: 500))
        XCTAssertEqual(valid.percent, 50)
        bytes[1] = 0x51
        XCTAssertEqual(BrightnessCodec.parse(bytes), valid)
        bytes[10] ^= 1
        XCTAssertNil(BrightnessCodec.parse(bytes))
        XCTAssertNil(BrightnessCodec.parse([0x82, 1, 0x10, 0xac]))
    }

    func testInvalidValuesRejectedEvenWithValidChecksum() {
        for (status, code, max, level): (UInt8, UInt8, UInt8, UInt8) in
            [(1, 0x10, 100, 30), (0, 0x12, 100, 30), (0, 0x10, 0, 0), (0, 0x10, 100, 101)] {
            var bytes: [UInt8] = [0x6e, 0x88, 2, status, code, 0, 0, max, 0, level]
            bytes.append(bytes.reduce(UInt8(0x50), ^))
            XCTAssertNil(BrightnessCodec.parse(bytes))
        }
    }

    func testSliderNormalizesAndClamps() {
        let level = Backlight(current: 10, maximum: 255)
        XCTAssertEqual(level.value(at: -10), 0)
        XCTAssertEqual(level.value(at: 50), 128)
        XCTAssertEqual(level.value(at: 200), 255)
        XCTAssertEqual(level.value(at: .nan), 10)
        XCTAssertEqual(level.value(at: .infinity), 10)
    }
}

final class OutputFormatTests: XCTestCase {
    private let device = Display.Identity(number: 77)
    private let rgb = "1194572082602315520 - 3840x2160 159.78Hz Fixed RGB 8bpc SDR - RGBFullRange gamut_SRGB"
    private let y444 = "2707781557398802176 - 3840x2160 159.78Hz Fixed YCbCr 10bpc SDR - YCbCr444LimitedRange gamut_SRGB"
    private let y422 = "2563666369322946304 - 3840x2160 159.78Hz Fixed YCbCr 8bpc SDR - YCbCr422LimitedRange gamut_SRGB"
    private let hdr = "2887925542493622016 - 3840x2160 159.78Hz Fixed YCbCr 10bpc HDR10 - HDR10_444LimitedRange gamut_SRGB"

    func testCurrentTimingAndDynamicRangeOnly() throws {
        let other = "91 - 3840x2160 120Hz Fixed RGB 8bpc SDR - RGBFullRange"
        let variable = "92 - 3840x2160 159.78Hz VRR RGB 8bpc SDR - RGBFullRange"
        let input = [rgb, y444, y422, hdr, other, variable].joined(separator: "\n")
        let catalog = try OutputCatalog(display: device, current: rgb, list: input)
        XCTAssertEqual(catalog.active.id, "1194572082602315520")
        XCTAssertEqual(catalog.options.count, 3)
        XCTAssertEqual(catalog.options[1].chroma, "4:4:4")
        XCTAssertTrue(catalog.options[1].fullDetail)
        XCTAssertFalse(catalog.options[2].fullDetail)
        let hdrCatalog = try OutputCatalog(display: device, current: hdr, list: input)
        XCTAssertEqual(hdrCatalog.options.count, 1)
        XCTAssertEqual(hdrCatalog.active.dynamicRange, "HDR10")
        XCTAssertEqual(hdrCatalog.active.range, "Limited")
    }

    func testTextRecommendationPreservesRangeAndBitDepth() throws {
        let input = [rgb, y444, y422].joined(separator: "\n")
        let catalog = try OutputCatalog(display: device, current: y422, list: input)
        XCTAssertEqual(catalog.textRecommendation, OutputFormat.parse(y444))
        let noMatch = try OutputCatalog(display: device, current: y422, list: rgb + "\n" + y422)
        XCTAssertNil(noMatch.textRecommendation)
        let high = y422.replacingOccurrences(of: "8bpc", with: "12bpc")
        let highOnly = try OutputCatalog(display: device, current: high, list: high + "\n" + y444)
        XCTAssertNil(highOnly.textRecommendation)
    }

    func testUnknownOrAmbiguousFormatsAreBlocked() {
        XCTAssertThrowsError(try OutputCatalog(display: device, current: rgb, list: y444))
        XCTAssertThrowsError(try OutputCatalog(display: device, current: rgb + "\n" + y444, list: rgb))
        XCTAssertThrowsError(try OutputCatalog(display: device, current: rgb, list: rgb + "\n" + rgb))
        XCTAssertThrowsError(try OutputCatalog(display: device, current: rgb, list: rgb + "\n1194572082602315520 - unknown"))
        for bad in ["", "0 - 1920x1080 60Hz Fixed RGB 8bpc SDR - RGBFullRange",
                    rgb.replacingOccurrences(of: "SDR", with: "Dolby-LLDV"),
                    rgb.replacingOccurrences(of: "159.78Hz", with: "unknownHz"),
                    rgb.replacingOccurrences(of: "RGBFullRange", with: "YCbCr422LimitedRange"),
                    y422.replacingOccurrences(of: "422", with: "unknown"),
                    y444.replacingOccurrences(of: "10bpc", with: "64bpc")] {
            XCTAssertNil(OutputFormat.parse(bad), bad)
        }
    }
}
