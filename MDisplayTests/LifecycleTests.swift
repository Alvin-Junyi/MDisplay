import XCTest

/// Timing changes here are simulated, even during automatic first-connection tests.
@MainActor
private final class NoSignalControl: OutputService {
    private(set) var readCount = 0
    func read(_ id: Display.Identity) async throws -> OutputCatalog {
        readCount += 1
        throw FormatError.missing
    }
    func switchTo(_ target: OutputFormat, from catalog: OutputCatalog) async throws {
        XCTFail("No connection-mode changes should be attempted here")
    }
}

final class LifecycleTests: XCTestCase {
    @MainActor func testSaveCurrentDoesNotWriteToMonitorOrRememberIfDisabled() async throws {
        let backend = FakeDisplays()
        let monitor = testMonitor(123_456)
        backend.screens = [monitor]
        let store = DisplayStore(live: backend, observe: false)
        XCTAssertTrue(store.saveCurrent(monitor.id))
        let record = try XCTUnwrap(store.preferences.saved(monitor))
        XCTAssertEqual(record.mode?.hz, 60)
        XCTAssertEqual(record.hdr, false)
        XCTAssertNil(record.brightness)
        store.preferences.setRemember(false, for: record.id)
        XCTAssertFalse(store.saveCurrent(monitor.id))
        XCTAssertNil(store.preferences.saved(monitor))
        XCTAssertTrue(backend.writes.isEmpty)
    }

    @MainActor func testFirstConnectionSkipsLaunchAndRestoresOnlyWhenAllowed() async throws {
        let monitor = testMonitor(123_456)
        let token = try XCTUnwrap(FirstConnection.fingerprint(monitor))
        let planner = FirstConnection(defaults: nil)
        planner.observe([monitor], enabled: true)
        XCTAssertNil(planner.next(in: [monitor], restoring: [token]))
        planner.observe([], enabled: true)
        planner.observe([monitor], enabled: true)
        XCTAssertNil(planner.next(in: [monitor], allowNew: false))
        XCTAssertEqual(planner.next(in: [monitor])?.id, monitor.id)
        planner.markHandled(monitor)
        XCTAssertNil(planner.next(in: [monitor], restoring: [token]))
        planner.observe([], enabled: true)
        let recycledNumber = testMonitor(222_222)
        planner.observe([recycledNumber], enabled: true)
        XCTAssertNil(planner.next(in: [recycledNumber]))
        XCTAssertEqual(planner.next(in: [recycledNumber], restoring: [token], allowNew: false)?.id, recycledNumber.id)
        planner.observe([monitor,recycledNumber], enabled: true)
        XCTAssertNil(planner.next(in: [monitor,recycledNumber], restoring: [token]))
        planner.observe([monitor], enabled: true, baseline: true)
        XCTAssertNil(planner.next(in: [monitor], restoring: [token]))
    }

    @MainActor func testFirstSetupPreviewsOnlyAfterPlugInAndNeverSavesRejection() async throws {
        let backend = FakeDisplays()
        backend.screens = []
        let store = DisplayStore(live: backend, observe: false, signalService: NoSignalControl(), setupDelay: .milliseconds(5))
        var presentations = 0
        store.presentPreview = { presentations += 1 }
        let screen = testMonitor(123_456)
        backend.screens = [screen]
        store.refresh()
        XCTAssertTrue(backend.writes.isEmpty)
        try await Task.sleep(for: .milliseconds(70))
        XCTAssertEqual(backend.writes, [screen.id])
        XCTAssertEqual(presentations, 1)
        XCTAssertFalse(store.overview)
        XCTAssertEqual(store.preview?.id, screen.id)
        XCTAssertEqual(store.seconds, 15)
        XCTAssertTrue(store.confirmed)
        store.revert()
        XCTAssertNil(store.preferences.saved(screen))
        XCTAssertEqual(backend.screens.first?.current?.hz, 60)
        backend.screens = []
        store.refresh()
        backend.screens = [screen]
        store.refresh()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(store.preview)
        XCTAssertEqual(backend.writes, [screen.id, screen.id])
    }

    @MainActor func testRememberedMonitorRestoresIndependentlyOfNewSetup() async throws {
        let backend = FakeDisplays()
        let screen = testMonitor(123_456)
        backend.screens = [screen]
        let store = DisplayStore(live: backend, observe: false, signalService: NoSignalControl(), setupDelay: .milliseconds(5))
        store.autoSetup = false
        store.select(screen.id)
        store.tryMode()
        store.keep()
        XCTAssertEqual(store.preferences.saved(screen)?.mode?.hz, 120)
        backend.screens = []
        store.refresh()
        backend.screens = [screen]
        store.refresh()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(store.preview?.id, screen.id)
        XCTAssertEqual(backend.writes.count, 2)
        store.revert()
        store.preferences.remember = false
        backend.screens = []
        store.refresh()
        backend.screens = [screen]
        store.refresh()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(store.preview)
        XCTAssertEqual(backend.writes.count, 3)
    }

    @MainActor func testNoWriteForSavedModeMissingOnNewCable() async throws {
        let backend = FakeDisplays()
        let screen = testMonitor(123_456)
        var limited = screen
        limited.modes = [screen.modes[0]]
        backend.screens = [limited]
        let store = DisplayStore(live: backend, observe: false)
        store.preferences.save(screen) { $0.mode = SavedMode(screen.modes[1]) }
        let record = try XCTUnwrap(store.preferences.saved(limited))
        store.resumeSettings(record, on: limited.id)
        XCTAssertTrue(backend.writes.isEmpty)
        XCTAssertTrue(store.message?.contains("doesn’t offer") == true)
    }

    @MainActor func testTemporarySignalDropDoesNotRestartSetup() async throws {
        let backend = FakeDisplays()
        let screen = testMonitor(123_456)
        backend.screens = [screen]
        var now = 0.0
        let store = DisplayStore(live: backend, observe: false, signalService: NoSignalControl(),
                                 setupDelay: .milliseconds(5), clock: { now })
        store.select(screen.id)
        store.preferences.save(screen) { $0.mode = SavedMode(screen.modes[0]) }
        backend.temporaryDrop = true
        store.tryMode()
        XCTAssertFalse(store.confirmed)
        XCTAssertEqual(store.selection, screen.id)
        now = 1.1
        store.tick()
        XCTAssertTrue(store.confirmed)
        store.keep()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(backend.writes, [screen.id])
        XCTAssertNil(store.preview)
        XCTAssertEqual(store.preferences.saved(screen)?.mode?.hz, 120)
    }

    @MainActor func testQuitAndWindowCloseRestoreUnconfirmedModes() async {
        let backend = FakeDisplays()
        let store = DisplayStore(live: backend, observe: false)
        store.tryMode()
        store.cancelChanges()
        XCTAssertEqual(backend.screens[0].current?.hz, 60)
        XCTAssertNil(store.preview)
        store.tryMode()
        XCTAssertFalse(store.prepareToQuit { XCTFail("Synchronous restore does not need a callback") })
        XCTAssertNil(store.preview)
        XCTAssertEqual(backend.screens[0].current?.hz, 60)
    }

    @MainActor func testPreviewBlocksSelectionAndNavigation() async {
        let backend = FakeDisplays()
        let store = DisplayStore(live: backend, observe: false)
        store.select(backend.screens[0].id)
        store.tryMode()
        store.showOverview()
        store.showSettings()
        store.select(backend.screens[1].id)
        XCTAssertFalse(store.overview)
        XCTAssertFalse(store.showingSettings)
        XCTAssertEqual(store.selection, backend.screens[0].id)
        store.revert()
    }

    @MainActor func testCableAnnotationsLastOneConnection() async {
        let backend = FakeDisplays()
        let store = DisplayStore(live: backend, observe: false)
        let screen = backend.screens[0]
        store.portAssignments[screen.id] = 1
        store.cableLabels[screen.id] = "Thunderbolt 4"
        store.select(screen.id)
        store.showOverview()
        store.refresh()
        XCTAssertEqual(store.portAssignments[screen.id], 1)
        XCTAssertEqual(store.cableLabels[screen.id], "Thunderbolt 4")
        backend.screens.removeFirst()
        store.refresh()
        XCTAssertTrue(store.portAssignments.isEmpty)
        XCTAssertTrue(store.cableLabels.isEmpty)
    }

    @MainActor func testHDRAndSignalTimeoutOnFixture() async throws {
        var now = 0.0
        let store = fixtureStore(clock: { now })
        store.select(store.displays.first?.id)
        store.tryHDR()
        XCTAssertTrue(store.selected?.hdr == true)
        XCTAssertFalse(store.canProbeBrightness)
        now = 16
        store.tick()
        XCTAssertFalse(store.selected?.hdr == true)
        await store.inspectFormats()
        let catalog = try XCTUnwrap(store.formats)
        let next = try XCTUnwrap(catalog.options.last)
        await store.tryFormat(next)
        XCTAssertEqual(store.formats?.active, next)
        XCTAssertTrue(store.confirmed)
        now = 32
        store.tick()
        for _ in 0..<100 where store.busy != nil { await Task.yield() }
        XCTAssertNil(store.preview)
        XCTAssertNil(store.busy)
        XCTAssertEqual(store.formats?.active, catalog.active)
        XCTAssertTrue(store.displays.allSatisfy { $0.id.simulated })
    }
}

@MainActor
private final class FakeSignals: OutputService {
    let backend: FakeDisplays
    let original = OutputFormat(id: "native-Y", timing: "3840x2160 120Hz", encoding: "YCbCr", bits: 10,
                                dynamicRange: "SDR", range: "Limited", chroma: "4:2:2")
    let target = OutputFormat(id: "native-RGB", timing: "3840x2160 120Hz", encoding: "RGB", bits: 10,
                              dynamicRange: "SDR", range: "Full", chroma: "")
    var writes: [OutputFormat] = []
    var failAfterSwitch = false
    var unreadableChecks = 0
    var onChange: (() -> Void)?

    init(_ screen: Display) {
        backend = FakeDisplays()
        backend.screens = [screen]
        publish(original)
    }
    func publish(_ mode: OutputFormat) {
        guard var live = backend.screens.first else { return }
        live.link = DisplayLink(advertised: MonitorCapabilities(y422: true),
            signal: OutputCatalog(display: live.id, active: mode, options: [original, target]))
        backend.screens[0] = live
    }
    func read(_ id: Display.Identity) async throws -> OutputCatalog {
        if unreadableChecks > 0 { unreadableChecks -= 1; throw FormatError.changed }
        guard let screen = backend.screens.first, screen.id == id, let signal = screen.link?.signal else {
            throw FormatError.changed
        }
        return signal
    }
    func switchTo(_ target: OutputFormat, from catalog: OutputCatalog) async throws {
        guard try await read(catalog.display) == catalog, catalog.options.contains(target) else {
            throw FormatError.changed
        }
        writes.append(target)
        publish(target)
        onChange?()
        if failAfterSwitch { failAfterSwitch = false; throw FormatError.timeout }
    }
}

final class SignalLifecycleTests: XCTestCase {
    @MainActor private func settle(_ store: DisplayStore) async throws {
        for _ in 0..<15 { await Task.yield() }
        for _ in 0..<100 where store.busy != nil { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertNil(store.busy)
    }

    @MainActor func testDesktopThenSignalNeedSeparateAcceptance() async throws {
        let screen = testMonitor(100_100)
        let hardware = FakeSignals(screen)
        let store = DisplayStore(live: hardware.backend, observe: false, signalService: hardware, signalDelay: .zero)
        store.select(screen.id)
        store.useBest()
        XCTAssertTrue(hardware.writes.isEmpty)
        XCTAssertEqual(store.preview?.title, "Desktop preview")
        store.keep()
        try await settle(store)
        XCTAssertEqual(store.preview?.title, "Signal preview")
        XCTAssertTrue(store.confirmed)
        XCTAssertEqual(hardware.writes, [hardware.target])
        XCTAssertEqual(store.preferences.saved(screen)?.mode?.hz, 120)
        XCTAssertNil(store.preferences.saved(screen)?.signal)
        store.keep()
        XCTAssertEqual(store.preferences.saved(screen)?.signal, SavedSignal(hardware.target))
        XCTAssertNil(store.preview)
    }

    @MainActor func testFlaggedSignalRequiresReviewEvenWhenRecommended() async throws {
        var screen = testMonitor(100_100)
        screen.current = screen.modes[1]
        let hardware = FakeSignals(screen)
        hardware.backend.screens[0].link?.flaggedDepths = [10]
        let store = DisplayStore(live: hardware.backend, observe: false, signalService: hardware, signalDelay: .zero)
        var presented = 0
        store.presentPreview = { presented += 1 }
        store.useBest()
        try await settle(store)
        XCTAssertEqual(presented, 1)
        XCTAssertTrue(hardware.writes.isEmpty)
        XCTAssertNil(store.preview)
        XCTAssertTrue(store.message?.contains("manually") == true)
        XCTAssertTrue(store.message?.contains("Apply") == true)
    }

    @MainActor func testAlreadyBestRequiresBothDesktopAndSignal() async throws {
        var screen = testMonitor(100_100)
        let hardware = FakeSignals(screen)
        let store = DisplayStore(live: hardware.backend, observe: false, signalService: hardware, signalDelay: .zero)
        XCTAssertFalse(store.bestSetupActive)
        hardware.publish(hardware.target)
        store.refresh()
        XCTAssertFalse(store.bestSetupActive)
        screen.current = screen.modes[1]
        hardware.backend.screens[0] = screen
        hardware.publish(hardware.original)
        store.refresh()
        XCTAssertFalse(store.bestSetupActive)
        hardware.publish(hardware.target)
        store.refresh()
        XCTAssertTrue(store.bestSetupActive)
        store.useBest()
        try await settle(store)
        XCTAssertTrue(hardware.writes.isEmpty)
        XCTAssertTrue(hardware.backend.writes.isEmpty)
        XCTAssertNil(store.preview)
    }

    @MainActor func testTemporaryDropDuringSignalChangeAndRevertKeepsExactTarget() async throws {
        let screen = testMonitor(100_100)
        let hardware = FakeSignals(screen)
        let store = DisplayStore(live: hardware.backend, observe: false, signalService: hardware, signalDelay: .zero)
        store.select(screen.id)
        hardware.onChange = { [weak store, weak hardware] in
            guard let hardware else { return }
            let live = hardware.backend.screens
            hardware.backend.screens = []
            store?.refresh()
            hardware.backend.screens = live
            hardware.unreadableChecks = 2
        }
        await store.tryFormat(hardware.target)
        XCTAssertEqual(store.selection, screen.id)
        XCTAssertEqual(store.preview?.title, "Signal preview")
        XCTAssertTrue(store.confirmed)
        XCTAssertEqual(hardware.writes, [hardware.target])
        store.revert()
        try await settle(store)
        XCTAssertEqual(hardware.writes, [hardware.target, hardware.original])
        XCTAssertEqual(store.formats?.active, hardware.original)
        XCTAssertNil(store.preview)
        XCTAssertTrue(hardware.backend.writes.isEmpty)
        XCTAssertNil(store.preferences.saved(screen))
    }

    @MainActor func testDifferentMonitorWithRecycledNumberNeverReceivesRecoveryWrite() async throws {
        let screen = testMonitor(100_100)
        let replacement = testMonitor(screen.id.number, serial: 123)
        let hardware = FakeSignals(screen)
        let store = DisplayStore(live: hardware.backend, observe: false, signalService: hardware, signalDelay: .zero)
        store.autoSetup = false
        hardware.onChange = { [weak hardware] in
            guard let hardware else { return }
            hardware.backend.screens = [replacement]
            hardware.publish(hardware.target)
        }
        await store.tryFormat(hardware.target)
        XCTAssertEqual(store.selection, replacement.id)
        XCTAssertEqual(hardware.writes, [hardware.target])
        XCTAssertTrue(hardware.backend.writes.isEmpty)
        XCTAssertNil(store.preview)
        XCTAssertNotNil(store.message)
        XCTAssertNil(store.preferences.saved(replacement))
    }

    @MainActor func testTimeoutAfterSignalWriteRollsBackAndNeverSaves() async throws {
        let screen = testMonitor(100_100)
        let hardware = FakeSignals(screen)
        let store = DisplayStore(live: hardware.backend, observe: false, signalService: hardware, signalDelay: .zero)
        hardware.failAfterSwitch = true
        await store.tryFormat(hardware.target)
        XCTAssertEqual(hardware.writes, [hardware.target, hardware.original])
        XCTAssertEqual(store.formats?.active, hardware.original)
        XCTAssertNil(store.preferences.saved(screen))
        XCTAssertNil(store.preview)
        XCTAssertNotNil(store.message)
    }

    @MainActor func testExternalChangeCancelsSignalWithoutWritingOverIt() async throws {
        let screen = testMonitor(100_100)
        let hardware = FakeSignals(screen)
        let store = DisplayStore(live: hardware.backend, observe: false, signalService: hardware, signalDelay: .zero)
        await store.tryFormat(hardware.target)
        XCTAssertNotNil(store.preview)
        hardware.publish(hardware.original)
        store.keep()
        XCTAssertNil(store.preview)
        XCTAssertNil(store.preferences.saved(screen))
        XCTAssertEqual(hardware.writes, [hardware.target])
        XCTAssertEqual(store.formats?.active, hardware.original)
    }

    @MainActor func testQuitWaitsForAsynchronousSignalRestore() async throws {
        let screen = testMonitor(100_100)
        let hardware = FakeSignals(screen)
        let store = DisplayStore(live: hardware.backend, observe: false, signalService: hardware, signalDelay: .zero)
        await store.tryFormat(hardware.target)
        var done = false
        XCTAssertTrue(store.prepareToQuit { done = true })
        try await settle(store)
        XCTAssertTrue(done)
        XCTAssertEqual(hardware.writes, [hardware.target, hardware.original])
        XCTAssertEqual(store.formats?.active, hardware.original)
    }
}
