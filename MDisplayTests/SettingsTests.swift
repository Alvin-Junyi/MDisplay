import XCTest

/// Synthetic vendor, model and serial IDs. No display is looked up or modified.
func testMonitor(_ number: UInt32, serial: UInt32 = 93847561) -> Display {
    let first = Mode(id: 1, width: 1920, height: 1080, pixelsWide: 3840, pixelsHigh: 2160, hz: 60)
    let fast = Mode(id: 2, width: 1920, height: 1080, pixelsWide: 3840, pixelsHigh: 2160, hz: 120)
    let id = Display.Identity(number: number, vendor: 321, model: 987, serial: serial)
    return Display(id: id, name: "Test monitor", hdr: false, current: first, modes: [first, fast])
}

final class SettingsTests: XCTestCase {
    func testHardwareButtonsIgnoreVolumeKeyboardLightingAndOtherEvents() {
        func event(_ code: Int, _ status: Int, subtype: Int = 8, repeatFlag: Int = 0) -> MediaBrightness? {
            MediaBrightness(data: (code << 16) | (status << 8) | repeatFlag, subtype: subtype)
        }
        XCTAssertEqual(event(2, 10)?.direction, 1)
        XCTAssertTrue(event(3, 10)?.down == true)
        XCTAssertEqual(event(3, 10, repeatFlag: 1)?.direction, -1)
        XCTAssertFalse(event(2, 11)?.down == true)
        XCTAssertNil(event(2, 9))
        XCTAssertNil(event(3, 10, subtype: 0))
        for code in [0,1,4,5,6,7,8,16,17,18,21,22,65535] { XCTAssertNil(event(code, 10)) }
    }

    func testCalibrationAndSyncMapping() {
        let internalRange = BrightnessRange(lower: 10, upper: 90)
        let externalRange = BrightnessRange(lower: 30, upper: 70)
        XCTAssertEqual(internalRange.clamped(100), 90)
        XCTAssertEqual(externalRange.clamped(-1), 30)
        XCTAssertEqual(externalRange.percent(internalRange.fraction(30)), 40)
        XCTAssertEqual(externalRange.percent(internalRange.fraction(90)), 70)
        XCTAssertEqual(MediaBrightness.next(level: 80, limits: internalRange, steps: 3), 90)
        XCTAssertEqual(MediaBrightness.next(level: 30, limits: externalRange, steps: -1), 30)
        XCTAssertEqual(MediaBrightness.next(level: 75, limits: internalRange, steps: 1), 80)
        XCTAssertEqual(MediaBrightness.next(level: 40, limits: externalRange, steps: 1, maximum: 5), 60)
        XCTAssertEqual(BrightnessRange(lower: 100, upper: 55).normalized, BrightnessRange(lower: 99, upper: 100))
        XCTAssertEqual(BrightnessRange(lower: -10, upper: .infinity).normalized, BrightnessRange())
    }

    func testCoarseMonitorCannotRoundPastACap() {
        let coarse = Backlight(current: 5, maximum: 10)
        let range = BrightnessRange(lower: 22, upper: 75)
        XCTAssertEqual(coarse.value(at: 75, within: range), 7)
        XCTAssertEqual(coarse.value(at: 21, within: range), 3)
        XCTAssertEqual(coarse.value(at: 900, within: range), 7)
        XCTAssertNil(coarse.value(at: 34, within: .init(lower: 32, upper: 37)))
        XCTAssertNil(coarse.value(at: .nan, within: range))
        let fine = Backlight(current: 122, maximum: 255)
        XCTAssertEqual(fine.value(at: 100, within: .init(lower: 0, upper: 50)), 127)
        XCTAssertEqual(fine.value(at: 0, within: .init(lower: 50, upper: 100)), 128)
    }

    @MainActor func testBrightnessTargetsStayOnChosenScreen() async throws {
        let p = DisplayPreferences(nil)
        let first = testMonitor(111_111)
        let second = testMonitor(222_222, serial: 8844)
        var internalDisplay = testMonitor(333_333, serial: 1123)
        internalDisplay.builtIn = true
        let screens = [internalDisplay, first, second]
        p.register(screens)
        func chosen() -> [Display.Identity] { screens.filter(p.isTarget).map(\.id) }
        XCTAssertFalse(p.needsCustomKeys)
        XCTAssertEqual(chosen(), [internalDisplay.id])
        p.route = .custom
        XCTAssertTrue(chosen().isEmpty)
        p.custom.external = [try XCTUnwrap(p.record(second)?.id)]
        XCTAssertTrue(p.needsCustomKeys)
        XCTAssertEqual(chosen(), [second.id])
        p.register([first, internalDisplay])
        XCTAssertFalse(p.isTarget(first))
        p.route = .external
        XCTAssertEqual(chosen(), [first.id,second.id])
        p.route = .sync
        XCTAssertEqual(chosen(), screens.map(\.id))
        p.route = .internalOnly
        p.internalLimits = .init(lower: 5, upper: 75)
        XCTAssertTrue(p.needsCustomKeys)
        XCTAssertEqual(p.limits(internalDisplay).upper, 75)
        XCTAssertEqual(p.limits(first).upper, 100)
        p.internalLimits = BrightnessRange()
        XCTAssertFalse(p.needsCustomKeys)
    }

    @MainActor func testRememberSwitchesOfflineHistoryAndPrivacy() async throws {
        let domain = "local.mdisplay.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let screen = testMonitor(111_111)
        let other = testMonitor(111_112, serial: 5544)
        let p = DisplayPreferences(defaults)
        p.register([screen, other])
        let record = try XCTUnwrap(p.record(screen))
        XCTAssertTrue(p.remember)
        XCTAssertTrue(record.remember)
        XCTAssertEqual(p.records.count, 2)
        XCTAssertNotEqual(p.record(other)?.id, record.id)
        XCTAssertEqual(record.id.count, 64)
        XCTAssertEqual(record.id, FirstConnection.fingerprint(testMonitor(999_999)))
        p.setLimits(.init(lower: 12, upper: 75), external: record.id)
        p.save(screen) { item in item.brightness = 55; item.mode = SavedMode(screen.modes[1]) }
        XCTAssertTrue(p.restorable.contains(record.id))
        p.setRemember(false, for: record.id)
        p.save(screen) { $0.brightness = 99 }
        XCTAssertNil(p.saved(screen))
        XCTAssertTrue(p.restorable.isEmpty)
        p.setRemember(true, for: record.id)
        p.remember = false
        p.save(screen) { $0.brightness = 44 }
        XCTAssertNil(p.saved(screen))
        p.register([])
        XCTAssertEqual(p.records.count, 2)
        XCTAssertEqual(p.record(screen)?.brightness, 55)
        let fresh = DisplayPreferences(defaults)
        XCTAssertFalse(fresh.remember)
        fresh.remember = true
        XCTAssertEqual(fresh.saved(screen)?.brightness, 55)
        XCTAssertEqual(fresh.limits(screen), BrightnessRange(lower: 12, upper: 75))
        XCTAssertEqual(fresh.saved(screen)?.mode?.match(screen), screen.modes[1])
        XCTAssertFalse(screen.report.contains(String(screen.id.serial)))
        let file = try XCTUnwrap(defaults.data(forKey: "MDisplay.preferences.v1"))
        XCTAssertFalse(String(decoding: file, as: UTF8.self).contains(String(screen.id.serial)))
        fresh.selectExternal(record.id, included: true)
        fresh.forget(record.id)
        XCTAssertTrue(fresh.custom.external.isEmpty)
        XCTAssertNil(fresh.record(screen))
        XCTAssertEqual(DisplayPreferences(defaults).records.count, 1)
    }

    @MainActor func testAmbiguousMatchesCannotWriteOrRestore() async throws {
        let p = DisplayPreferences(nil)
        let a = testMonitor(111_111)
        let b = testMonitor(222_222)
        p.register([a])
        p.save(a) { $0.brightness = 55 }
        p.route = .custom
        p.custom.external = [try XCTUnwrap(p.record(a)?.id)]
        p.register([a,b])
        XCTAssertFalse(p.isTarget(b))
        XCTAssertNil(p.saved(a))
        XCTAssertNil(p.saved(b))
        XCTAssertTrue(p.restorable.isEmpty)
        p.save(b) { $0.brightness = 78 }
        XCTAssertEqual(p.records.first?.brightness, 55)
    }

    @MainActor func testFixtureNeverCreatesOrUpdatesRealProfiles() async {
        let store = fixtureStore()
        store.preferences.register([testMonitor(333_333)])
        let before = store.preferences.records
        await store.adjustBrightness()
        await store.adjustBrightness(to: 27)
        XCTAssertEqual(store.brightness?.level.current, 27)
        store.tryMode()
        store.keep()
        XCTAssertEqual(store.preferences.records, before)
        XCTAssertTrue(store.displays.allSatisfy { $0.id.simulated })
    }
}

@MainActor
private final class TestBacklights: BacklightDriver, BrightnessFeedback {
    var readings: [UInt32: Backlight]
    var writes: [UInt32] = []
    var indicators: [(UInt32, String, Double)] = []
    var notices: [String] = []
    var failOn: UInt32?
    var afterRead: (() -> Void)?
    init(_ values: [UInt32: Backlight]) { readings = values }
    func read(_ screen: Display) async throws -> BrightnessReading {
        guard let level = readings[screen.id.number] else { throw BrightnessError.noPort }
        afterRead?()
        return BrightnessReading(display: screen.id, port: 1, level: level)
    }
    func set(_ percent: Double, on screen: Display, expecting previous: BrightnessReading,
             limits: BrightnessRange) async throws -> BrightnessReading {
        guard screen.id.number != failOn, previous.display == screen.id, readings[screen.id.number] == previous.level,
              let value = previous.level.value(at: percent, within: limits) else { throw BrightnessError.changed }
        writes.append(screen.id.number)
        let updated = Backlight(current: value, maximum: previous.level.maximum)
        readings[screen.id.number] = updated
        return BrightnessReading(display: screen.id, port: 1, level: updated)
    }
    func show(name: String, value: Double?, display: UInt32) {
        if let value { indicators.append((display, name, value)) }
    }
    func notice(_ text: String) { notices.append(text) }
}

final class BrightnessRoutingTests: XCTestCase {
    @MainActor private func waitUntilIdle(_ keys: BrightnessKeys) async throws {
        for _ in 0..<80 where keys.adjusting { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertFalse(keys.adjusting)
    }

    @MainActor func testSynchronizedKeysUseEachRangeAndReportReadBackOnEachDisplay() async throws {
        let prefs = DisplayPreferences(nil)
        var panel = testMonitor(101_101)
        panel.builtIn = true
        let external = testMonitor(202_202, serial: 111)
        let screens = [external,panel]
        prefs.register(screens)
        prefs.route = .sync
        prefs.internalLimits = .init(lower: 10, upper: 90)
        prefs.setLimits(.init(lower: 30, upper: 70), external: try XCTUnwrap(prefs.record(external)?.id))
        let hardware = TestBacklights([panel.id.number: Backlight(current: 50, maximum: 100),
                                       external.id.number: Backlight(current: 79, maximum: 200)])
        let keys = BrightnessKeys(preferences: prefs, driver: hardware, feedback: hardware)
        keys.screens = { screens }
        // Two quick presses are coalesced. Built-in becomes 60%, or 62.5% through its range.
        keys.step(1)
        keys.step(1)
        try await waitUntilIdle(keys)
        XCTAssertEqual(hardware.writes, [panel.id.number, external.id.number])
        XCTAssertEqual(hardware.readings[panel.id.number]?.current, 60)
        XCTAssertEqual(hardware.readings[external.id.number]?.current, 110)
        XCTAssertEqual(hardware.indicators.map { $0.2 }, [60,55])
        XCTAssertTrue(hardware.indicators[1].1.contains(external.name))
        XCTAssertEqual(prefs.saved(external)?.brightness, 55)
    }

    @MainActor func testCustomAllExternalAndOfflineCannotRedirect() async throws {
        let a = testMonitor(111_111)
        let b = testMonitor(222_222, serial: 1421)
        let p = DisplayPreferences(nil)
        p.register([a,b])
        p.route = .custom
        p.custom.external = [try XCTUnwrap(p.record(b)?.id)]
        let hardware = TestBacklights([a.id.number: .init(current: 10, maximum: 100),
                                       b.id.number: .init(current: 80, maximum: 100)])
        let keys = BrightnessKeys(preferences: p, driver: hardware, feedback: hardware)
        keys.screens = { [a,b] }
        keys.step(-1)
        try await waitUntilIdle(keys)
        XCTAssertEqual(hardware.writes, [b.id.number])
        XCTAssertEqual(hardware.readings[b.id.number]?.current, 74)
        XCTAssertTrue(hardware.indicators.first?.1.contains(String(b.id.number)) == true)
        keys.screens = { [a] }
        keys.step(1)
        try await waitUntilIdle(keys)
        XCTAssertEqual(hardware.writes.count, 1)
        XCTAssertEqual(hardware.notices.count, 1)
        p.route = .external
        keys.screens = { [a,b] }
        keys.step(1)
        try await waitUntilIdle(keys)
        XCTAssertEqual(hardware.writes, [b.id.number,a.id.number,b.id.number])
        XCTAssertEqual(hardware.readings[a.id.number]?.current, 16)
        XCTAssertEqual(hardware.readings[b.id.number]?.current, 80)
    }

    @MainActor func testNoIndicatorForFailedWriteOrDisconnectedScreen() async throws {
        let a = testMonitor(123_456)
        let p = DisplayPreferences(nil)
        p.register([a])
        p.route = .external
        let hardware = TestBacklights([a.id.number: .init(current: 50, maximum: 100)])
        let keys = BrightnessKeys(preferences: p, driver: hardware, feedback: hardware)
        keys.screens = { [a] }
        hardware.failOn = a.id.number
        keys.step(-1)
        try await waitUntilIdle(keys)
        hardware.failOn = nil
        hardware.afterRead = { [weak keys] in keys?.screens = { [] } }
        keys.step(1)
        try await waitUntilIdle(keys)
        XCTAssertNil(p.saved(a))
        XCTAssertTrue(hardware.indicators.isEmpty)
        XCTAssertTrue(hardware.writes.isEmpty)
    }

    @MainActor func testSuspendedAndDefaultKeysAreNeverConsumed() async throws {
        let p = DisplayPreferences(nil)
        let hardware = TestBacklights([:])
        let keys = BrightnessKeys(preferences: p, driver: hardware, feedback: hardware)
        let key = try XCTUnwrap(MediaBrightness(data: (2 << 16) | (10 << 8), subtype: 8))
        XCTAssertFalse(keys.consume(key))
        p.route = .external
        keys.suspended = true
        XCTAssertFalse(keys.consume(key))
        keys.step(1)
        XCTAssertFalse(keys.adjusting)
        XCTAssertTrue(hardware.writes.isEmpty)
    }
}
