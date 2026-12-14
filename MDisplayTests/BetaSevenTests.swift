import SwiftUI
import XCTest

/// Inspect the sheet that SwiftUI asks AppKit to present. Never order either
/// window onscreen, activate the test process, or generate input events.
@MainActor
private final class SheetProbeWindow: NSWindow {
    // Allow SwiftUI to assemble presentations in this offscreen test window.
    override var isVisible: Bool { true }
    override var occlusionState: NSWindow.OcclusionState { [.visible] }
    var isOrderedOnscreen: Bool { super.isVisible }
    private(set) var initialSize: CGSize?
    private(set) var requestedSheet: NSWindow?
    private var completion: ((NSApplication.ModalResponse) -> Void)?

    override func beginSheet(_ sheetWindow: NSWindow,
                             completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        if initialSize == nil { initialSize = sheetWindow.contentView?.frame.size }
        requestedSheet = sheetWindow
        completion = handler
    }

    func finish() {
        let handler = completion
        completion = nil
        requestedSheet = nil
        handler?(.cancel)
    }
}

@MainActor
final class BetaSevenTests: XCTestCase {
    func testFirstArrangePresentationBuildsEditorWithoutReactivation() async throws {
        let backend = BetaFiveDisplays()
        backend.attachPanel()
        backend.attachPortraitDisplay()
        let store = betaFiveStore(backend)
        store.showOverview()
        let window = SheetProbeWindow(contentRect: NSRect(x: 0, y: 0, width: 1043, height: 738),
                                      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: ContentView(store: store))
        defer { window.finish(); window.close() }
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertNil(window.requestedSheet)
        let before = backend.scans
        let start = ContinuousClock.now
        store.openArrangement()
        XCTAssertEqual(store.arrangementSession?.layout.roots.count, 3)
        for _ in 0..<100 where window.requestedSheet == nil { try await Task.sleep(for: .milliseconds(10)) }
        let size = try XCTUnwrap(window.initialSize)
        print("First Arrange sheet", size, "after", start.duration(to: .now))
        XCTAssertGreaterThanOrEqual(size.width, 570)
        XCTAssertGreaterThanOrEqual(size.height, 380)
        XCTAssertLessThanOrEqual(size.height, 480)
        XCTAssertFalse(window.isOrderedOnscreen)
        XCTAssertFalse(window.requestedSheet?.isVisible ?? false)
        XCTAssertEqual(backend.scans, before)
        XCTAssertTrue(backend.writes.isEmpty)
    }

    func testArrangeRemainsClosedWithoutACompleteLayout() {
        let backend = BetaFiveDisplays()
        let store = betaFiveStore(backend)
        store.showOverview()
        store.openArrangement()
        XCTAssertNil(store.arrangementSession)
        backend.attachPanel()
        backend.screen.placement = nil
        store.refresh()
        store.openArrangement()
        XCTAssertNil(store.arrangementSession)
        XCTAssertNotNil(store.message)
        XCTAssertTrue(backend.writes.isEmpty)
    }

    func testArrangeDiscardedIfScreenDisconnectsOrWindowCloses() async throws {
        for disconnect in [true, false] {
            let backend = BetaFiveDisplays()
            backend.attachPanel()
            let store = betaFiveStore(backend)
            store.showOverview()
            store.openArrangement()
            let session = try XCTUnwrap(store.arrangementSession)
            let target = try XCTUnwrap(session.layout.moving(backend.screen.id, near: CGPoint(x: -1920, y: 0)))
            let change = try XCTUnwrap(session.layout.rearranging(to: target))
            store.proposeArrangement(change, from: session)
            if disconnect {
                backend.disconnected = true
                store.refresh()
                store.arrangementSession = nil
            } else {
                store.cancelChanges()
            }
            store.arrangementDismissed()
            for _ in 0..<5 { await Task.yield() }
            XCTAssertNil(store.preview)
            XCTAssertNil(store.arrangementSession)
            XCTAssertTrue(backend.writes.isEmpty)
        }
    }

    func testArrangeReopensWithNewSnapshotAndIgnoresOldProposal() async throws {
        let backend = BetaFiveDisplays()
        backend.attachPanel()
        let store = betaFiveStore(backend)
        store.showOverview()
        store.openArrangement()
        let first = try XCTUnwrap(store.arrangementSession)
        let target = try XCTUnwrap(first.layout.moving(backend.screen.id, near: CGPoint(x: -1920, y: 0)))
        let change = try XCTUnwrap(first.layout.rearranging(to: target))
        store.openArrangement()
        XCTAssertEqual(store.arrangementSession?.id, first.id)
        store.arrangementSession = nil
        store.arrangementDismissed()
        backend.screen.placement?.frame.origin.y += 35
        store.refresh()
        store.openArrangement()
        let next = try XCTUnwrap(store.arrangementSession)
        XCTAssertNotEqual(next.id, first.id)
        XCTAssertNotEqual(next.layout, first.layout)
        XCTAssertEqual(next.layout, DisplayLayout(store.displays))
        store.proposeArrangement(change, from: first)
        store.arrangementSession = nil
        store.arrangementDismissed()
        await Task.yield()
        XCTAssertTrue(backend.writes.isEmpty)
        XCTAssertNil(store.preview)
        XCTAssertNil(store.message)
    }

    func testArrangeApplyWaitsForDismissalAndCanOnlyCommitOnce() async throws {
        let backend = BetaFiveDisplays()
        backend.attachPanel()
        let store = betaFiveStore(backend)
        store.showOverview()
        store.openArrangement()
        let session = try XCTUnwrap(store.arrangementSession)
        let target = try XCTUnwrap(session.layout.moving(backend.screen.id, near: CGPoint(x: -1920, y: 0)))
        let change = try XCTUnwrap(session.layout.rearranging(to: target))
        store.proposeArrangement(change, from: session)
        XCTAssertTrue(backend.writes.isEmpty)
        store.arrangementSession = nil
        store.arrangementDismissed()
        store.arrangementDismissed()
        for _ in 0..<100 where store.preview == nil { await Task.yield() }
        XCTAssertTrue(store.confirmed)
        XCTAssertEqual(backend.writes, ["role"])
        store.revert()
        for _ in 0..<100 where store.busy != nil { await Task.yield() }
        XCTAssertEqual(DisplayLayout(backend.scan()), session.layout)
        XCTAssertEqual(backend.writes, ["role", "role"])
    }
}

@MainActor
private extension BetaFiveDisplays {
    func attachPortraitDisplay() {
        let display = Display(id: .init(number: 300_003, simulated: true), name: "Portrait monitor",
                              modes: [], placement: DisplayPlacement(frame: CGRect(x: -1080, y: -420,
                                                                                    width: 1080, height: 1920), main: false))
        peers.append(display)
    }
}

extension BetaSevenTests {
    private func timing(_ width: Int, _ height: Int, _ refresh: Double) -> SignalTiming {
        SignalTiming(width: width, height: height, hz: refresh)
    }

    func testRefreshNoticesUseActualModesAcrossConnectorsAndResolutions() throws {
        let cases: [(Int, Int, Double, Double, String?)] = [
            (1920, 1080, 240, 120, "HDMI"),
            (2560, 1440, 165, 59.95, "USB-C → DisplayPort"),
            (3440, 1440, 144, 100, "Thunderbolt"),
            (3840, 2160, 164.99, 60, "USB-C → HDMI"),
            (5120, 2160, 120, 60, nil),
            (7680, 4320, 60, 30, "DisplayPort")
        ]
        for (w, h, high, rate, route) in cases {
            let advertised = timing(w, h, high)
            let available = timing(w, h, rate)
            let link = DisplayLink(now: timing(w, h, 24), maximum: available,
                                   advertised: MonitorCapabilities(highTiming: advertised), route: route)
            let gap = try XCTUnwrap(link.connectionLimit)
            XCTAssertEqual(gap.kind, .refreshRate)
            XCTAssertTrue(gap.summary.contains(advertised.label))
            XCTAssertTrue(gap.summary.contains(available.label))
            XCTAssertFalse(gap.summary.contains("RGB"))
            XCTAssertFalse(gap.summary.contains("MHz"))
            XCTAssertFalse(gap.summary.contains("converter"))
            XCTAssertFalse(gap.summary.contains("HDMI"))
        }
    }

    func testResolutionNoticesCompareCompletePairsAndIgnoreRenderScale() throws {
        let advertised = timing(5120, 2880, 60)
        let offered = timing(3840, 2160, 120)
        let fast = timing(1920, 1080, 240)
        let link = DisplayLink(now: fast, advertised: MonitorCapabilities(highTiming: advertised),
                               timings: [fast, offered, timing(3840, 2160, 59.94)])
        var screen = BetaFiveDisplays(rotation: .left).screen
        screen.link = link
        let gap = try XCTUnwrap(screen.connectionLimit)
        XCTAssertEqual(gap.kind, .resolution)
        XCTAssertEqual(gap.offered, offered)
        XCTAssertTrue(screen.report.contains(gap.summary))
        XCTAssertFalse(gap.summary.contains("240 Hz"))
        XCTAssertFalse(screen.report.contains("4K RGB 10-bit Full"))
        screen.mirrored = true
        XCTAssertNil(screen.connectionLimit)
        XCTAssertFalse(screen.report.contains(gap.summary))
        screen.mirrored = false
        screen.inactive = true
        XCTAssertNil(screen.connectionLimit)
        screen.inactive = false
        screen.builtIn = true
        XCTAssertNil(screen.connectionLimit)
    }

    func testComparisonUsesFastestAtTheAdvertisedSizeAcrossUnrelatedModes() throws {
        let advertised = timing(3840, 2160, 144)
        let available = timing(3840, 2160, 120)
        let alternative = timing(4096, 2160, 60)
        var link = DisplayLink(maximum: alternative, advertised: MonitorCapabilities(highTiming: advertised),
                               timings: [timing(3840, 2160, 60), alternative, available])
        XCTAssertEqual(link.connectionLimit?.offered, available)
        link.timings.append(advertised)
        XCTAssertNil(link.connectionLimit)
        link.timings = [timing(2160, 3840, 144)]
        XCTAssertNil(link.connectionLimit)
        link.timings = [timing(2160, 3840, 60)]
        XCTAssertEqual(link.connectionLimit?.kind, .refreshRate)
        link.timings.removeAll()
        link.advertised?.highTiming = timing(5120, 1440, 240)
        XCTAssertNil(link.connectionLimit, "These dimensions are not directly comparable.")
    }

    func testNoWarningForAChosenLowerModeFractionalRatesOrMissingEvidence() {
        let high = timing(3840, 2160, 60)
        var link = DisplayLink(now: timing(1920, 1080, 30), maximum: high,
                               advertised: MonitorCapabilities(highTiming: high), route: "HDMI")
        XCTAssertNil(link.connectionLimit)
        link.maximum = timing(3840, 2160, 59.94)
        XCTAssertNil(link.connectionLimit)
        link.advertised?.highTiming = timing(3840, 2160, 240)
        link.maximum = timing(3840, 2160, 239.76)
        XCTAssertNil(link.connectionLimit)
        link.maximum = nil
        XCTAssertNil(link.connectionLimit)
        link.maximum = high
        link.now = timing(3840, 2160, 240)
        XCTAssertNil(link.connectionLimit)
        link.now = nil
        link.advertised?.highTiming = timing(3840, 2160, .infinity)
        XCTAssertNil(link.connectionLimit)
        link.advertised = nil
        XCTAssertNil(link.connectionLimit)
    }

    func testModeCatalogCanFillMissingRegistryButTheActiveSignalAloneCannot() throws {
        let high = timing(2560, 1440, 144)
        let current = BetaFiveDisplays.row(width: 2560, height: 1440, hz: 60)
        let second = BetaFiveDisplays.row(width: 2560, height: 1440, hz: 120)
        let virtual = BetaFiveDisplays.row(width: 2560, height: 1440, hz: 144, virtual: true)
        let same = BetaFiveDisplays.row(width: 2560, height: 1440, hz: 60, bits: 8)
        var link = DisplayLink(advertised: MonitorCapabilities(highTiming: high))
        link.physical = try XCTUnwrap(PhysicalModes(current: current, modes: [current, same, virtual], writable: true))
        XCTAssertNil(link.connectionLimit)
        link.physical = try XCTUnwrap(PhysicalModes(current: current, modes: [current, second], writable: false))
        XCTAssertNil(link.connectionLimit)
        link.physical = try XCTUnwrap(PhysicalModes(current: current, modes: [current, second, virtual], writable: true))
        XCTAssertEqual(link.connectionLimit?.offered, timing(2560, 1440, 120))
        link.maximum = timing(2560, 1440, 60)
        XCTAssertEqual(link.reportedMaximum, timing(2560, 1440, 120))
        XCTAssertEqual(link.connectionLimit?.offered, timing(2560, 1440, 120))
        link.advertised?.highTiming = timing(2560, 1440, 120)
        XCTAssertNil(link.connectionLimit, "A partial registry list cannot hide a faster physical mode.")
    }
}

extension BetaFourLayoutTests {
    @MainActor func testBetaSevenFirstSheetAndStandardOutputInDarkMode() async throws {
        let backend = BetaFiveDisplays()
        backend.attachPanel()
        backend.attachPortraitDisplay()
        let current = BetaFiveDisplays.row(bits: 8)
        backend.rows = [current, BetaFiveDisplays.row(hz: 30), BetaFiveDisplays.row(tag: "YCbCr444LimitedRange", bits: 8)]
        backend.install(current)
        backend.screen.link?.maximum = .init(width: 3840, height: 2160, hz: 60)
        backend.screen.link?.advertised = .init(y444: true, highTiming: .init(width: 3840, height: 2160, hz: 144))
        backend.screen.hdr = nil
        let store = betaFiveStore(backend)
        try await render(ContentView(store: store), size: .init(width: 945, height: 860),
                         title: "Standard Color Output", scheme: .dark)
        store.showOverview()
        store.openArrangement()
        let session = try XCTUnwrap(store.arrangementSession)
        let editor = ArrangementEditor(layout: session.layout, displays: store.displays) { _ in XCTFail() }
        let dimensions = NSHostingView(rootView: editor).fittingSize
        try await render(editor, size: dimensions, title: "Arrange Three", scheme: .dark)
        XCTAssertTrue(backend.writes.isEmpty)
    }

    #if DEBUG
    @MainActor func testBetaSevenDetailsShowsActualLimitsAndFitsCompactWindows() async throws {
        let backend = BetaFiveDisplays(name: "External monitor")
        backend.attachPanel()
        let row = BetaFiveDisplays.row(bits: 8)
        backend.rows = [row, BetaFiveDisplays.row(hz: 30)]
        backend.install(row)
        backend.screen.link?.maximum = .init(width: 3840, height: 2160, hz: 60)
        backend.screen.link?.advertised = .init(y444: true, highTiming: .init(width: 3840, height: 2160, hz: 144))
        let store = betaFiveStore(backend)
        try await render(ContentView(previewDetails: store), size: .init(width: 945, height: 910),
                         title: "Details Rate", scheme: .dark)
        try await render(ContentView(previewDetails: store), size: .init(width: 710, height: 480),
                         title: "Compact Details")
        backend.screen.link?.advertised?.highTiming = .init(width: 5120, height: 2880, hz: 60)
        store.refresh()
        try await render(ContentView(previewDetails: store), size: .init(width: 945, height: 910),
                         title: "Details Resolution")
        let maximum = backend.screen.link?.maximum
        backend.screen.link?.advertised?.highTiming = maximum
        store.refresh()
        try await render(ContentView(previewDetails: store), size: .init(width: 945, height: 910),
                         title: "Details Matched")
        XCTAssertTrue(backend.writes.isEmpty)
    }
    #endif
}
