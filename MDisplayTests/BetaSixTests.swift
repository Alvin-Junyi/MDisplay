import XCTest
import SwiftUI

private extension OutputFormat {
    var isRGB10Full: Bool {
        encoding == "RGB" && bits == 10 && range == "Full" && chroma.isEmpty &&
        (dynamicRange == "SDR" || dynamicRange == "HDR10")
    }
}

final class BetaSixTests: XCTestCase {
    @MainActor func testNightShiftReadOnly() {
        if let current = MacNightShift().read() {
            XCTAssertEqual(NightShiftState(current.values), current)
            print("Native Night Shift availability",current.available)
        }
    }
    @MainActor func testReadOnlyRGBInventory() throws {
        for screen in try MacDisplays().scan() where screen.canConfigure {
            print("Detected display timings", screen.link?.advertisedTiming?.label ?? "unknown",
                  "available", screen.link?.reportedMaximum?.label ?? "unknown",
                  "notice", screen.connectionLimit?.summary ?? "none")
            guard let menu = OutputOptions(display: screen) else { continue }
            print("Current timing", menu.active.signal.timing.label, "color menu", menu.formats.map(\.format.label))
            var seen = Set<SystemSignal>()
            let full = menu.entries.filter { $0.signal.format.isRGB10Full && seen.insert($0.signal).inserted }
            for item in full {
                let settings = menu.selecting(item)
                XCTAssertTrue(settings.formats.contains(item.signal))
                XCTAssertEqual(settings.changingFormat(item.signal), item)
                XCTAssertTrue(screen.link?.physical?.options.contains(item.signal) == true)
                XCTAssertTrue(screen.link?.reports(item.signal) == true)
                if item != menu.active && (item.signal.refresh >= 120 || item.signal.timing.width >= 3840) {
                    let staged = try XCTUnwrap(OutputChange(display: screen, to: item))
                    XCTAssertTrue(staged.valid(on: screen))
                    XCTAssertTrue(staged.canRestore(from: screen))
                }
            }
            let accepted = Set(menu.entries.map(\.signal))
            let omitted = screen.link?.physical?.options.filter { !accepted.contains($0) } ?? []
            print("Wire choices without a desktop", Set(omitted.map { $0.timing.label }).sorted())
            print("Full 10-bit RGB timings", full.count,
                  Set(full.filter { $0.signal.refresh > 120 }.map { $0.signal.timing.label }).sorted())
        }
    }
}

extension BetaSixTests {
    @MainActor func testDragPositionsUseOriginsOnlyAndRollBack() async throws {
        let service = BetaFiveDisplays()
        service.attachPanel()
        var now = 100.0
        let store = betaFiveStore(service, clock: { now })
        store.showOverview()
        let original = try XCTUnwrap(DisplayLayout(service.scan()))
        let screen = service.screen.id
        let moved = try XCTUnwrap(original.moving(screen, near: CGPoint(x: -1930, y: 16)))
        XCTAssertTrue(moved.isConnected)
        XCTAssertEqual(moved.positions[screen]?.frame.origin, CGPoint(x: -1920, y: 0))
        XCTAssertEqual(try moved.commands(from: original), [.origin(screen.number, -1920, 0)])
        XCTAssertNil(original.moving(screen, near: CGPoint(x: CGFloat.nan, y: 50)))
        XCTAssertNil(original.rearranging(to: original))
        let change = try XCTUnwrap(original.rearranging(to: moved))
        XCTAssertTrue(service.writes.isEmpty)
        await store.applyArrangement(change)
        XCTAssertEqual(store.preview?.summary, "New display positions")
        XCTAssertTrue(store.confirmed)
        XCTAssertEqual(DisplayLayout(service.scan()), moved)
        now += 16
        store.tick()
        for _ in 0..<100 where store.busy != nil { await Task.yield() }
        XCTAssertNil(store.preview)
        XCTAssertEqual(DisplayLayout(service.scan()), original)
        XCTAssertEqual(service.writes, ["role","role"])
    }

    @MainActor func testDragMainRebasesWithoutChangingDisplayRoles() throws {
        let service = BetaFiveDisplays()
        service.attachPanel()
        let old = try XCTUnwrap(DisplayLayout(service.scan()))
        let moved = try XCTUnwrap(old.moving(old.main, near: CGPoint(x: 1520, y: 960)))
        XCTAssertTrue(old.matchesRoles(moved))
        XCTAssertEqual(moved.positions[moved.main]?.frame.origin, .zero)
        XCTAssertEqual(moved.positions[service.screen.id]?.frame.origin, CGPoint(x: 0, y: -1080))
        XCTAssertTrue(moved.isConnected)
        XCTAssertFalse(moved.matchesFrames(old))
        let mirror = try XCTUnwrap(old.setting(.mirror(old.main), for: service.screen.id, alternateMain: nil))
        XCTAssertNil(old.rearranging(to: mirror))
        XCTAssertNil(mirror.moving(service.screen.id, near: .zero))
    }

    @MainActor func testMoveRejectsStaleGeometryAndNoopDriver() async throws {
        let service = BetaFiveDisplays()
        service.attachPanel()
        let original = try XCTUnwrap(DisplayLayout(service.scan()))
        let moved = try XCTUnwrap(original.moving(service.screen.id, near: CGPoint(x: 0, y: 1000)))
        let proposal = try XCTUnwrap(original.rearranging(to: moved))
        let tx = DisplayRoleTransaction(service: service, change: proposal, delay: .zero)
        let old = service.screen.placement
        service.onWrite = { [weak service] _ in service?.screen.placement = old }
        do { _ = try await tx.apply(); XCTFail("An unchanged layout is not a successful move") } catch {}
        XCTAssertEqual(service.writes.count, 1)
        service.screen.placement?.frame.origin.y += 10
        do { _ = try await tx.apply(); XCTFail("Changed positions invalidate the draft") } catch {}
        XCTAssertEqual(service.writes.count, 1)
    }
}

extension BetaSixTests {
    @MainActor private func mirrored() throws -> BetaFiveDisplays {
        let hardware = BetaFiveDisplays()
        hardware.attachPanel()
        let layout = try XCTUnwrap(DisplayLayout(hardware.scan()))
        let target = try XCTUnwrap(layout.setting(.mirror(layout.main), for: hardware.screen.id, alternateMain: nil))
        try hardware.arrange(target, expecting: layout)
        hardware.writes.removeAll()
        return hardware
    }

    @MainActor func testMirrorTargetsArePhysicalAndBelowSource() throws {
        let hardware = try mirrored()
        let menu = try XCTUnwrap(MirrorOutputOptions(hardware.scan(), for: hardware.screen.id))
        XCTAssertEqual(menu.source.resolution.label, "3024 × 1964")
        XCTAssertEqual(menu.active.resolution.label, "3840 × 2160")
        XCTAssertEqual(menu.targets.map(\.resolution.label), ["2560 × 1440","1920 × 1080","1600 × 900"])
        XCTAssertTrue(menu.targets.allSatisfy { $0.rate == menu.active.rate && $0.hasSameTransport(as: menu.active) })
        XCTAssertNil(MirrorOutputOptions(hardware.scan(), for: menu.source.id))
        XCTAssertNil(OutputOptions(display: hardware.screen))
        XCTAssertNil(MirrorOutputChange(menu, target: menu.active))
        hardware.install(hardware.rows[0], writable: false)
        XCTAssertNil(MirrorOutputOptions(hardware.scan(), for: hardware.screen.id))
    }

    @MainActor func testMirrorExternalSourceUsesSignalNotDesktopOrRenderSize() throws {
        let hardware = try mirrored()
        let original = hardware.peers[0]
        let source = Display(id: original.id, name: "4K source", mirrored: true,
                             current: Mode(id: 333, width: 2560, height: 1440, pixelsWide: 5120, pixelsHigh: 2880, hz: 60),
                             modes: [], link: DisplayLink(now: SignalTiming(width: 1920, height: 1080, hz: 60)),
                             placement: original.placement)
        hardware.peers[0] = source
        let result = try XCTUnwrap(MirrorOutputOptions(hardware.scan(), for: hardware.screen.id))
        XCTAssertEqual(result.targets.map(\.resolution.label), ["1920 × 1080","1600 × 900"])
        hardware.peers[0].link = nil
        XCTAssertNil(MirrorOutputOptions(hardware.scan(), for: hardware.screen.id))
    }

    @MainActor func testMirrorOnlyWritesReceiverAndSupportsKeepRevertTimeoutAndQuit() async throws {
        for scenario in ["keep","revert","timeout","quit","throwAfterCommit"] {
            let hardware = try mirrored()
            var now = 0.0
            let store = betaFiveStore(hardware, clock: { now })
            let menu = try XCTUnwrap(MirrorOutputOptions(store.displays, for: hardware.screen.id))
            let choice = try XCTUnwrap(menu.targets.first)
            let original = hardware.peers[0].current
            store.stageMirror(choice, on: menu.id)
            XCTAssertTrue(store.hasOutputEdits)
            store.stageRole(.extended, on: menu.id)
            XCTAssertNil(store.pendingRole)
            store.discardEdits()
            XCTAssertNil(store.pendingMirror)
            XCTAssertTrue(hardware.writes.isEmpty)
            store.stageMirror(choice, on: menu.id)
            if scenario == "throwAfterCommit" { hardware.failAfter = "signal" }
            await store.applyEdits(on: menu.id)
            if scenario == "throwAfterCommit" {
                XCTAssertNil(store.preview)
            } else {
                XCTAssertTrue(store.confirmed)
                XCTAssertEqual(store.seconds, 15)
                XCTAssertEqual(hardware.screen.link?.physical?.active, choice)
                switch scenario {
                case "keep": store.keep()
                case "quit": XCTAssertTrue(store.prepareToQuit {})
                case "timeout": now += 16; store.tick()
                default: store.revert()
                }
            }
            for _ in 0..<100 where store.busy != nil { await Task.yield() }
            XCTAssertNil(store.preview)
            XCTAssertEqual(hardware.screen.link?.physical?.active, scenario == "keep" ? choice : menu.active)
            XCTAssertEqual(hardware.writes, scenario == "keep" ? ["signal"] : ["signal","signal"])
            XCTAssertEqual(hardware.peers[0].current, original)
            XCTAssertEqual(DisplayLayout(hardware.scan()), menu.layout)
        }
    }

    @MainActor func testMirrorDraftAndRollbackRejectChangedSource() async throws {
        let hardware = try mirrored()
        let store = betaFiveStore(hardware)
        let menu = try XCTUnwrap(MirrorOutputOptions(store.displays, for: hardware.screen.id))
        let target = try XCTUnwrap(menu.targets.first)
        let change = try XCTUnwrap(MirrorOutputChange(menu, target: target))
        store.stageMirror(target, on: menu.id)
        hardware.peers[0].current = hardware.peers[0].modes.last
        store.refresh()
        XCTAssertNil(store.pendingMirror)
        await store.applyEdits(on: menu.id)
        XCTAssertTrue(hardware.writes.isEmpty)
        let transaction = MirrorTransaction(service: hardware, change: change, delay: .zero)
        let restored = await transaction.restore()
        XCTAssertFalse(restored)
        XCTAssertTrue(hardware.writes.isEmpty)
    }
}

extension BetaSixTests {
    @MainActor func testHigherFractionalTimingNeedsActualSignalAndMatchingDesktop() throws {
        let hardware = BetaFiveDisplays()
        let high = BetaFiveDisplays.row(width: 1920, height: 1080, hz: 164.9199963)
        hardware.rows.append(high)
        hardware.install(hardware.rows[0])
        let options = try XCTUnwrap(OutputOptions(display: hardware.screen))
        let highMode = try XCTUnwrap(options.entries.first { $0.signal.refresh == 164.9199963 && $0.signal.format.isRGB10Full })
        XCTAssertEqual(highMode.mode.hz, 165)
        XCTAssertEqual(highMode.signal.rate.label, "164.92 Hz")
        XCTAssertFalse(highMode.signal.rate.canRender(164.5))
        XCTAssertFalse(highMode.signal.rate.canRender(166))
        XCTAssertFalse(OutputRate(hertz: 60.45, variable: false).canRender(60))
        let menu = options.selecting(highMode)
        XCTAssertTrue(menu.rates.contains(highMode.signal.rate))
        XCTAssertEqual(menu.changingRate(highMode.signal.rate), highMode)
        hardware.screen.link?.timings = [options.active.signal.timing]
        let restricted = try XCTUnwrap(OutputOptions(display: hardware.screen))
        XCTAssertTrue(restricted.entries.allSatisfy { $0.signal.refresh != 164.9199963 })
    }

    @MainActor func testStandardColorMenuKeepsTimingAndStagesOnlyListedCombinations() async throws {
        for angle in DisplayRotation.allCases {
            let hardware = BetaFiveDisplays(rotation: angle)
            let yuv = BetaFiveDisplays.row(tag: "YCbCr444LimitedRange", bits: 8)
            hardware.rows.append(yuv)
            hardware.install(yuv)
            let original = try XCTUnwrap(OutputOptions(display: hardware.screen))
            let full = try XCTUnwrap(original.formats.first { $0.format.isRGB10Full })
            let exact = try XCTUnwrap(original.changingFormat(full))
            XCTAssertEqual(exact.zoom, original.active.zoom)
            XCTAssertEqual(exact.signal.rate, original.active.signal.rate)
            XCTAssertTrue(exact.signal.format.isRGB10Full)
            // Restrict 4K RGB 10-bit Full to 30Hz with deliberate decoys.
            hardware.rows = [yuv, BetaFiveDisplays.row(hz: 30), BetaFiveDisplays.row(bits: 8),
                             BetaFiveDisplays.row(tag: "RGBLimitedRange"), BetaFiveDisplays.row(virtual: true),
                             BetaFiveDisplays.row(tag: "YCbCr444LimitedRange", bits: 10),
                             BetaFiveDisplays.row(width: 1920, height: 1080, hz: 120)]
            hardware.install(yuv)
            let options = try XCTUnwrap(OutputOptions(display: hardware.screen))
            XCTAssertFalse(options.formats.contains { $0.format.isRGB10Full })
            XCTAssertTrue(options.formats.contains { $0.format.encoding == "RGB" && $0.format.bits == 8 })
            XCTAssertNil(options.changingFormat(full))
            let slower = try XCTUnwrap(options.changingRate(.init(hertz: 30, variable: false)))
            let menu = options.selecting(slower)
            let rgb = try XCTUnwrap(menu.formats.first { $0.format.isRGB10Full })
            let draft = try XCTUnwrap(menu.changingFormat(rgb))
            XCTAssertEqual(draft.zoom, options.active.zoom)
            XCTAssertEqual(draft.signal.refresh, 30)
            XCTAssertEqual(draft.signal.resolution, options.active.signal.resolution)
            let store = betaFiveStore(hardware)
            store.stageOutput(draft, on: hardware.screen.id)
            XCTAssertEqual(store.pendingOutput?.after.signal, draft.signal)
            XCTAssertTrue(hardware.writes.isEmpty)
            await store.applyEdits(on: hardware.screen.id)
            XCTAssertTrue(store.confirmed)
            XCTAssertEqual(hardware.screen.link?.physical?.active, draft.signal)
            store.revert()
            for _ in 0..<100 where store.busy != nil { await Task.yield() }
            XCTAssertEqual(hardware.screen.link?.physical?.active, options.active.signal)
            XCTAssertEqual(hardware.screen.current, options.active.mode)
        }
    }

    @MainActor func testFiveZoomChoicesStayFixedWhenUnlistedScaleIsChosenOrKept() throws {
        let hardware = BetaFiveDisplays()
        let menu = try XCTUnwrap(OutputOptions(display: hardware.screen))
        let unlisted = try XCTUnwrap(menu.zooms.first { !menu.previews.contains($0) })
        let selection = try XCTUnwrap(menu.changingZoom(unlisted))
        XCTAssertFalse(menu.selecting(selection).previews.contains(selection.zoom))
        hardware.screen.current = selection.mode
        let refreshed = try XCTUnwrap(OutputOptions(display: hardware.screen))
        XCTAssertEqual(refreshed.active.zoom, unlisted)
        XCTAssertEqual(refreshed.previews, menu.previews)
        XCTAssertFalse(refreshed.previews.contains(unlisted))
        XCTAssertTrue(refreshed.densityMenu.contains(unlisted))
        hardware.attachPanel()
        let panel = try XCTUnwrap(hardware.peers.first)
        let list = try XCTUnwrap(PanelSizes(panel, showAll: true))
        let short = try XCTUnwrap(PanelSizes(panel))
        XCTAssertTrue(list.sizes.count > short.sizes.count)
        XCTAssertEqual(list.previews, short.previews)
    }

    @MainActor func testHDMILimitsAreReportedSeparatelyFromAPanelTiming() throws {
        let tmds = try XCTUnwrap(HDMIForumCapabilities([0xd8, 0x5d, 0xc4, 1, 120, 0x88, 0x0b]))
        XCTAssertEqual(tmds.frlGbps, 0)
        XCTAssertEqual(tmds.maxTMDSMHz, 600)
        let frl = try XCTUnwrap(HDMIForumCapabilities([0x79, 0, 0, 1, 120, 0x88, 0x6b]))
        XCTAssertEqual(frl.frlGbps, 48)
        XCTAssertNil(HDMIForumCapabilities([0xd8, 0x5d, 0xc4, 1, 120, 0x88]))
        XCTAssertNil(HDMIForumCapabilities([0xd8, 0x5d, 0xc4, 1, 120, 0x88, 0xf0]))
        let slow = SignalTiming(width: 3840, height: 2160, hz: 60)
        let high = SignalTiming(width: 3840, height: 2160, hz: 164.99)
        let row = BetaFiveDisplays.row(hz: 30)
        let real = PhysicalModes(current: row, modes: [row], writable: true)
        var link = DisplayLink(maximum: slow, advertised: MonitorCapabilities(hdmiForum: tmds, highTiming: high),
                               route: "USB-C → HDMI", physical: real)
        XCTAssertEqual(link.connectionLimit?.advertised, high)
        XCTAssertEqual(link.connectionLimit?.kind, .refreshRate)
        link.advertised?.hdmiForum = frl
        XCTAssertEqual(link.connectionLimit?.offered, slow)
        link.maximum = high
        XCTAssertNil(link.connectionLimit)
    }
}

@MainActor
private final class NightFixture: NightShiftDriver {
    var value: NightShiftState
    var calls = [NightShiftEdit]()
    var refuse: NightShiftEdit?
    var failAfter: NightShiftEdit?
    var acceptWithoutChange = false
    init() {
        value = NightShiftState(["enabled": 0, "strength": 450, "mode": 2, "start": 1320, "end": 420,
                                 "sun": 1, "available": 1])!
    }
    func read() -> NightShiftState? { value }
    func write(_ edit: NightShiftEdit, expecting previous: NightShiftState) -> Bool {
        guard previous == value else { return false }
        calls.append(edit)
        if edit == refuse { return false }
        if acceptWithoutChange { return true }
        switch edit {
        case .mode(let mode): value.schedule = mode
        case .enabled(let enabled): value.enabled = enabled
        case .strength(let warmth): value.strength = warmth
        case .hours(let start, let end): value.start = start; value.end = end
        }
        return failAfter != edit
    }
}

extension BetaSixTests {
    @MainActor func testNightShiftValidatesAndReadsBackIndividualEdits() async {
        let driver = NightFixture()
        let transaction = NightShiftTransaction(driver: driver, delay: .zero)
        var new = driver.value
        new.start = 1110
        new.strength = 615
        new.enabled = true
        let applied = await transaction.apply(new, from: driver.value)
        XCTAssertTrue(applied)
        XCTAssertEqual(driver.calls, [.hours(1110,420),.strength(615),.enabled(true)])
        XCTAssertEqual(driver.value, new)
        driver.calls.removeAll()
        var other = new
        other.schedule = .sun
        let rescheduled = await transaction.apply(other, from: new)
        XCTAssertTrue(rescheduled)
        XCTAssertEqual(driver.calls,[.mode(.sun)])
        driver.calls.removeAll()
        let stale = await transaction.apply(other, from: new)
        XCTAssertFalse(stale)
        let invalid = await transaction.apply(new, from: new)
        XCTAssertFalse(invalid)
        XCTAssertTrue(driver.calls.isEmpty)
        new.end = new.start
        XCTAssertFalse(new.valid)
        new.end = 1440
        XCTAssertFalse(new.valid)
        var denied = driver.value.values
        denied["sun"] = 0
        XCTAssertEqual(NightShiftState(denied)?.valid, false)
        denied["strength"] = 2000
        XCTAssertNil(NightShiftState(denied))
        XCTAssertNil(NightShiftState([:]))
    }

    @MainActor func testNightShiftRejectsSilentFailuresAndRestoresPartialChanges() async {
        for scenario in ["rejection","after","ignored"] {
            let driver = NightFixture()
            let transaction = NightShiftTransaction(driver: driver, delay: .zero)
            if scenario == "after" { driver.failAfter = .strength(600) }
            if scenario == "rejection" { driver.refuse = .strength(600) }
            if scenario == "ignored" { driver.acceptWithoutChange = true }
            let before = driver.value
            var draft = before
            draft.end = 480
            draft.strength = 600
            draft.enabled = true
            let ok = await transaction.apply(draft, from: before)
            XCTAssertFalse(ok)
            XCTAssertEqual(driver.value, before)
            XCTAssertFalse(driver.calls.contains(.enabled(true)))
        }
    }

    func testDisplayIDChecksBothChecksumsAndBounds() {
        var block = [UInt8](repeating: 0, count: 128)
        func checksum() {
            block[28] = 0
            block[28] = 0 &- block[1..<28].reduce(UInt8(0), &+)
            block[127] = 0
            block[127] = 0 &- block.reduce(UInt8(0), &+)
        }
        block.replaceSubrange(0..<8, with: [0x70,0x12,23,3,0,3,1,20] as [UInt8])
        func number(_ offset: Int, _ value: Int) {
            block[8+offset] = UInt8(truncatingIfNeeded: value-1)
            block[9+offset] = UInt8(truncatingIfNeeded: (value-1)>>8)
        }
        let clock = 154300
        number(0, clock)
        block[10] = UInt8((clock-1)>>16)
        number(4,3840); number(6,160); number(12,2160); number(14,178)
        checksum()
        let decoded = MonitorCapabilities.displayIDTimings(block)
        XCTAssertEqual(decoded.count, 1)
        XCTAssertEqual(decoded.first?.width,3840)
        XCTAssertEqual(decoded.first?.height,2160)
        XCTAssertEqual(decoded.first?.hz ?? 0,165,accuracy: 0.05)
        block[4] ^= 1
        block[127] = 0 &- block.prefix(127).reduce(UInt8(0), &+)
        XCTAssertTrue(MonitorCapabilities.displayIDTimings(block).isEmpty)
        block[7] = 80
        checksum()
        XCTAssertTrue(MonitorCapabilities.displayIDTimings(block).isEmpty)
        block[7] = 20
        block[11] = 0x10
        checksum()
        XCTAssertTrue(MonitorCapabilities.displayIDTimings(block).isEmpty)
        XCTAssertTrue(MonitorCapabilities.displayIDTimings(Array(block.prefix(78))).isEmpty)
    }
}

extension BetaFourLayoutTests {
    @MainActor func testBetaSixSheetsAndMirrorLayout() async throws {
        let service = BetaFiveDisplays()
        service.attachPanel()
        let layout = try XCTUnwrap(DisplayLayout(service.scan()))
        let arrange = ArrangementEditor(layout: layout, displays: service.scan()) { _ in XCTFail() }
        let arrangeSize = NSHostingView(rootView: arrange).fittingSize
        XCTAssertEqual(arrangeSize.width, 580, accuracy: 1)
        XCTAssertLessThanOrEqual(arrangeSize.height, 446)
        try await render(arrange, size: arrangeSize, title: "Arrange")
        let driver = NightFixture()
        let night = NightShiftSheet(driver: driver)
        let advanced = AdvancedDisplaySettings()
        let nightSize = NSHostingView(rootView: night).fittingSize
        let advancedSize = NSHostingView(rootView: advanced).fittingSize
        XCTAssertLessThanOrEqual(nightSize.height, 460)
        XCTAssertLessThanOrEqual(advancedSize.height, 460)
        try await render(night, size: nightSize, title: "Night Shift")
        try await render(advanced, size: advancedSize, title: "Advanced")
        XCTAssertTrue(driver.calls.isEmpty)
        let target = try XCTUnwrap(layout.setting(.mirror(layout.main), for: service.screen.id, alternateMain: nil))
        try service.arrange(target, expecting: layout)
        let store = betaFiveStore(service)
        let mirror = try XCTUnwrap(MirrorOutputOptions(store.displays, for: service.screen.id))
        store.stageMirror(try XCTUnwrap(mirror.targets.first), on: service.screen.id)
        try await render(ContentView(store: store), size: .init(width: 945, height: 885), title: "Mirror Output")
        try await render(ContentView(store: store), size: .init(width: 710, height: 480), title: "Compact Mirror")
        XCTAssertEqual(service.writes,["role"])
    }

    @MainActor func testUnselectedZoomWithStandardColorFormatMenu() async throws {
        let hardware = BetaFiveDisplays()
        hardware.attachPanel()
        let current = BetaFiveDisplays.row(tag: "YCbCr444LimitedRange", bits: 8)
        hardware.rows = [current,BetaFiveDisplays.row(bits: 8), BetaFiveDisplays.row(hz: 30),
                         BetaFiveDisplays.row(width: 1920, height: 1080, hz: 120)]
        hardware.install(current)
        hardware.screen.link?.maximum = SignalTiming(width: 3840, height: 2160, hz: 60)
        hardware.screen.link?.warnings[SignalTiming(width: 3840, height: 2160, hz: 30)] = [10]
        let store = betaFiveStore(hardware)
        let options = try XCTUnwrap(OutputOptions(display: hardware.screen))
        let other = try XCTUnwrap(options.zooms.first { !options.previews.contains($0) && $0.factor < 2 })
        store.stageOutput(options.changingZoom(other), on: hardware.screen.id)
        try await render(ContentView(store: store), size: .init(width: 945, height: 938), title: "Unlisted Scale")
        try await render(ContentView(store: store), size: .init(width: 710, height: 480), title: "Compact Unlisted")
        XCTAssertTrue(hardware.writes.isEmpty)
    }
}
