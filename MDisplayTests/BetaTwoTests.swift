import SwiftUI
import XCTest

final class BetaTwoLayoutTests: XCTestCase {
    func testNotebookGeometryMatchesEnclosureAndPanelAtMultipleSizes() throws {
        let models: [(String, Double, Double, Double)] = [
            ("Mac18,1", 312.6, 221.2, 3024/1964),
            ("MacBookPro18,2", 355.7, 248.1, 3456/2234),
            ("MacBookPro17,1", 304.1, 212.4, 2560/1600),
            ("MacBookAir10,1", 304.1, 212.4, 2560/1600),
            ("Mac17,3", 304.1, 215, 2560/1664),
            ("Mac17,4", 340.4, 237.6, 2880/1864),
            ("Mac17,5", 297.5, 206.4, 2408/1506)
        ]
        for (model, width, depth, panelRatio) in models {
            let mac = MacProfile.identify(model)
            let design = try XCTUnwrap(NotebookGeometry(mac: mac))
            XCTAssertEqual(design.deck.width/design.deck.height, width/depth, accuracy: 0.00001, model)
            XCTAssertEqual(design.panel.width/design.panel.height, panelRatio, accuracy: 0.00001, model)
            XCTAssertTrue(design.lid.contains(design.panel), model)
            XCTAssertEqual(design.lid.size, design.deck.size)
            XCTAssertGreaterThan(design.deck.minY, design.lid.maxY)
            for size in [CGSize(width: 420, height: 235), CGSize(width: 735, height: 492),
                         CGSize(width: 1440, height: 900)] {
                let map = ConnectionMap(size: size, profile: mac, screens: [])
                let scale = map.computer.width/design.size.width
                XCTAssertEqual(map.computer.height, scale * design.size.height, accuracy: 0.01)
                XCTAssertTrue(CGRect(origin: .zero, size: size).contains(map.computer))
                for socket in mac.sockets {
                    let point = try XCTUnwrap(map.sockets[socket.id])
                    let edge = socket.side == .left ? design.deck.minX : design.deck.maxX
                    XCTAssertEqual(point.x, map.computer.minX + scale * edge, accuracy: 0.01)
                    XCTAssertGreaterThan(point.y, map.computer.minY + scale * design.deck.minY)
                    XCTAssertLessThan(point.y, map.computer.minY + scale * design.deck.maxY)
                    XCTAssertEqual(map.part(at: point), .port(socket.id))
                }
            }
        }
    }

    func testResolutionMenuDoesNotDuplicateScalingOrRate() throws {
        var screen = testMonitor(730_010)
        let one = Mode(id: 3, width: 1920, height: 1080, pixelsWide: 1920, pixelsHigh: 1080, hz: 60)
        let other = Mode(id: 4, width: 2560, height: 1440, pixelsWide: 5120, pixelsHigh: 2880, hz: 120)
        screen.modes += [one, other, one]
        let menu = try XCTUnwrap(DesktopOptions(display: screen))
        XCTAssertEqual(menu.resolutions.map(\.label), ["2560 × 1440", "1920 × 1080"])
        XCTAssertEqual(menu.zooms.map(\.hiDPI), [true, false])
        XCTAssertEqual(menu.rates.map(\.hertz), [120, 60])
        let off = try XCTUnwrap(menu.zooms.first { !$0.hiDPI })
        let changed = try XCTUnwrap(menu.changingZoom(off))
        XCTAssertEqual(changed.mode, one)
        let low = menu.selecting(changed)
        XCTAssertEqual(low.rates.map(\.hertz), [60])
        XCTAssertEqual(low.size, menu.size)
        let high = try XCTUnwrap(low.changingResolution(OutputSize(width: other.width, height: other.height)))
        XCTAssertEqual(high.mode, other)
        let single = menu.selecting(high)
        XCTAssertEqual(single.zooms.count, 1)
        XCTAssertNil(single.changingZoom(off))
        XCTAssertEqual(single.changingResolution(menu.size)?.mode.hz, 120)
        XCTAssertTrue(single.changingResolution(menu.size)?.mode.hiDPI == true)
    }

    func testPortraitChangesPreserveACompatibleRateAndNeverSynthesizeModes() throws {
        var screen = testMonitor(730_011)
        let off = Mode(id: 10, width: 1080, height: 1920, pixelsWide: 1080, pixelsHigh: 1920, hz: 59.94)
        let on = Mode(id: 11, width: 1080, height: 1920, pixelsWide: 2160, pixelsHigh: 3840, hz: 59.94)
        let fastest = Mode(id: 12, width: 1080, height: 1920, pixelsWide: 2160, pixelsHigh: 3840, hz: 144)
        screen.modes = [off,on,fastest]
        screen.current = off
        let menu = try XCTUnwrap(DesktopOptions(display: screen))
        XCTAssertEqual(menu.resolutions.map(\.label), ["1920 × 1080"])
        XCTAssertEqual(menu.selection.mode.size, "1080 × 1920")
        let dense = try XCTUnwrap(menu.zooms.first(where: \.hiDPI))
        XCTAssertEqual(menu.changingZoom(dense)?.mode, on)
        let pending = try XCTUnwrap(menu.entries.first { $0.mode == fastest })
        screen.modes = [off]
        let reduced = try XCTUnwrap(DesktopOptions(display: screen)).selecting(pending)
        XCTAssertEqual(reduced.selection.mode, off)
        XCTAssertNil(reduced.changingZoom(dense))
        screen.modes = []
        XCTAssertNil(DesktopOptions(display: screen))
    }

    func testSliderStreamsContinuousMovementAndHandlesDiscreteAdjustments() {
        var motion = BrightnessGesture()
        motion.begin()
        for percent in 10...70 { XCTAssertEqual(motion.move(Double(percent)), Double(percent)) }
        XCTAssertNil(motion.move(70))
        XCTAssertEqual(motion.draft, 70)
        XCTAssertEqual(motion.end(), 70)
        XCTAssertNil(motion.end())
        XCTAssertNil(motion.draft)
        XCTAssertEqual(motion.move(51.2), 51.2)
        XCTAssertNil(motion.move(.nan))
        motion.begin()
        XCTAssertNil(motion.end())
    }
}

@MainActor
private final class SimulatedBacklights: BacklightDriver, BrightnessFeedback {
    var levels: [Display.Identity: Backlight] = [:]
    var reads: [Display.Identity] = []
    var writes: [Display.Identity] = []
    var overlays: [String] = []
    var alerts: [String] = []
    var rejectWrite = false
    var slowRead = false
    var onRead: (() -> Void)?
    init(_ screens: [Display]) {
        for screen in screens { levels[screen.id] = .init(current: 60, maximum: 100) }
    }
    func read(_ screen: Display) async throws -> BrightnessReading {
        reads.append(screen.id)
        guard let value = levels[screen.id] else { throw BrightnessError.noReply }
        onRead?()
        if slowRead { try? await Task.sleep(for: .milliseconds(60)) }
        return BrightnessReading(display: screen.id, port: UInt64(screen.id.number),
                                 level: value, method: screen.builtIn ? .system : .ddc)
    }
    func set(_ percent: Double, on screen: Display, expecting previous: BrightnessReading,
             limits: BrightnessRange) async throws -> BrightnessReading {
        guard previous.display == screen.id, let value = levels[screen.id], previous.level == value,
              let step = value.value(at: percent, within: limits) else { throw BrightnessError.changed }
        writes.append(screen.id)
        if rejectWrite { throw BrightnessError.unconfirmed }
        let level = Backlight(current: step, maximum: value.maximum)
        levels[screen.id] = level
        return BrightnessReading(display: screen.id, port: previous.port, level: level, method: previous.method)
    }
    func show(name: String, value: Double?, display: UInt32) { overlays.append(name) }
    func notice(_ text: String) { alerts.append(text) }
}

@MainActor
private final class SimulatedKeySource: BrightnessKeySource {
    var trusted = false
    var running = false
    var allowRegistration = true
    var prompts = 0
    var registrations = 0
    private var receive: ((MediaBrightness) -> Bool)?
    var interrupted: (() -> Void)?
    func requestAccess() { prompts += 1 }
    func start(receive: @escaping (MediaBrightness) -> Bool, interrupted: @escaping () -> Void) -> Bool {
        guard allowRegistration, trusted else { return false }
        if !running { registrations += 1 }
        self.receive = receive
        self.interrupted = interrupted
        running = true
        return true
    }
    func stop() { running = false; receive = nil; interrupted = nil }
    func event(_ key: Int = 2, down: Bool = true, repeated: Bool = false,
               modifiers: NSEvent.ModifierFlags = []) -> Bool {
        let data = (key << 16) | ((down ? 10 : 11) << 8) | (repeated ? 1 : 0)
        guard let button = MediaBrightness(data: data, subtype: 8, modifiers: modifiers) else { return false }
        return receive?(button) ?? false
    }
}

final class BetaTwoBrightnessTests: XCTestCase {
    @MainActor
    private func settle(_ keys: BrightnessKeys) async throws {
        for _ in 0..<100 where keys.adjusting { try await Task.sleep(for: .milliseconds(3)) }
        XCTAssertFalse(keys.adjusting)
    }

    @MainActor
    func testAutomaticReadsIndependentSlidersLimitsAndStaleDrags() async throws {
        let a = testMonitor(730_001), b = testMonitor(730_002, serial: 222)
        let backend = FakeDisplays()
        backend.screens = [a, b]
        let hardware = SimulatedBacklights(backend.screens)
        let store = DisplayStore(live: backend, observe: false, backlight: hardware)
        store.autoSetup = false
        for d in backend.screens { await store.levels.probe(d.id)?.value }
        XCTAssertEqual(Set(hardware.reads), [a.id, b.id])
        XCTAssertEqual(hardware.reads.count, 2)
        XCTAssertTrue(hardware.writes.isEmpty)
        XCTAssertNil(store.preferences.saved(b))
        store.select(a.id)
        let initial = try XCTUnwrap(store.levels[b.id].reading)
        let result = await store.commitBrightness(37, expecting: initial)
        XCTAssertTrue(result)
        XCTAssertEqual(hardware.writes, [b.id])
        XCTAssertEqual(store.selected?.id, a.id)
        XCTAssertEqual(store.brightness?.level.current, 60)
        XCTAssertEqual(store.preferences.saved(b)?.brightness, 37)
        let stale = await store.commitBrightness(10, expecting: initial)
        XCTAssertFalse(stale)
        let second = try XCTUnwrap(store.levels[b.id].reading)
        store.preferences.setLimits(.init(lower: 20, upper: 78), external: try XCTUnwrap(store.preferences.record(b)?.id))
        let capped = await store.commitBrightness(99, expecting: second)
        XCTAssertTrue(capped)
        XCTAssertEqual(store.levels[b.id].reading?.level.current, 78)
        let third = try XCTUnwrap(store.levels[b.id].reading)
        hardware.levels[b.id] = .init(current: 50, maximum: 100)
        let outdated = await store.commitBrightness(25, expecting: third)
        XCTAssertFalse(outdated)
        XCTAssertNotNil(store.levels[b.id].error)
        XCTAssertEqual(store.levels[b.id].reading?.level.current, 50)
        XCTAssertEqual(store.preferences.saved(b)?.brightness, 78)
        let unplugged = try XCTUnwrap(store.levels[b.id].reading)
        let replacement = testMonitor(b.id.number, serial: 789)
        backend.screens = [a, replacement]
        store.refresh()
        let wrong = await store.commitBrightness(24, expecting: unplugged)
        XCTAssertFalse(wrong)
        XCTAssertNil(store.levels[b.id].reading)
        XCTAssertEqual(hardware.writes, [b.id, b.id])
        XCTAssertTrue(backend.writes.isEmpty)
    }

    @MainActor
    func testNoDDCReplyRetryRestrictionsAndLateReplies() async throws {
        let a = testMonitor(735_920)
        let hardware = SimulatedBacklights([])
        let center = DisplayBrightness(driver: hardware, preferences: DisplayPreferences(nil), live: true)
        center.synchronize([a])
        await center.probe(a.id)?.value
        XCTAssertNotNil(center[a.id].error)
        hardware.levels[a.id] = .init(current: 61, maximum: 120)
        await center.probe(a.id, force: true)?.value
        XCTAssertEqual(center[a.id].reading?.level.maximum, 120)
        XCTAssertNil(center[a.id].error)
        var mirror = a, sleeping = a, hdr = a
        mirror.mirrored = true
        sleeping.inactive = true
        hdr.hdr = true
        for unsafe in [[a, testMonitor(735_921)], [mirror], [sleeping], [hdr]] {
            center.synchronize(unsafe)
            for screen in unsafe {
                XCTAssertNotNil(center[screen.id].blocked)
                XCTAssertNil(center[screen.id].reading)
                XCTAssertNil(center.probe(screen.id, force: true))
            }
        }
        XCTAssertEqual(hardware.reads.count, 2)
        hardware.slowRead = true
        center.synchronize([a])
        let task = try XCTUnwrap(center.probe(a.id))
        try await Task.sleep(for: .milliseconds(10))
        center.synchronize([])
        await task.value
        XCTAssertTrue(center.entries.isEmpty)
        XCTAssertTrue(hardware.writes.isEmpty)
        let detached = DisplayBrightness(driver: hardware, preferences: DisplayPreferences(nil), live: false)
        detached.synchronize([a])
        XCTAssertNil(detached.probe(a.id))
    }

    @MainActor
    func testPhysicalButtonRegistrationRecoveryOptOutAndTargetChanges() async throws {
        let a = testMonitor(730_090), b = testMonitor(730_092, serial: 992)
        var panel = testMonitor(730_091, serial: 11)
        panel.builtIn = true
        var connected = [a, panel]
        let p = DisplayPreferences(nil)
        p.register(connected)
        let tap = SimulatedKeySource(), h = SimulatedBacklights(connected + [b])
        let keys = BrightnessKeys(preferences: p, driver: h, feedback: h, source: tap)
        keys.screens = { connected }
        keys.connect()
        XCTAssertFalse(keys.enabled)
        XCTAssertFalse(tap.event())
        XCTAssertEqual(tap.registrations, 0)
        p.route = .custom
        let firstID = try XCTUnwrap(p.record(a)?.id)
        p.selectExternal(firstID, included: true)
        XCTAssertEqual(p.custom.external, [firstID])
        XCTAssertTrue(keys.needsPermission)
        XCTAssertEqual(tap.prompts, 0)
        keys.requestAccess()
        XCTAssertEqual(tap.prompts, 1)
        tap.trusted = true
        keys.recheckIfNeeded()
        XCTAssertTrue(keys.enabled)
        XCTAssertFalse(keys.needsPermission)
        XCTAssertFalse(tap.event(0))
        for flag: NSEvent.ModifierFlags in [.shift,.option,.control,.command] {
            XCTAssertFalse(tap.event(modifiers: flag))
        }
        XCTAssertTrue(tap.event())
        XCTAssertTrue(tap.event(repeated: true))
        XCTAssertTrue(tap.event(down: false))
        try await settle(keys)
        XCTAssertEqual(h.writes, [a.id])
        XCTAssertEqual(h.levels[a.id]?.current, 73)
        XCTAssertEqual(h.levels[panel.id]?.current, 60)
        XCTAssertEqual(h.overlays, [a.name + " · \(a.id.number)"])
        XCTAssertNotNil(keys.lastPress)
        connected = [b, panel]
        p.register(connected)
        p.route = .custom
        XCTAssertEqual(p.custom.external, [firstID])
        XCTAssertTrue(tap.event(3))
        try await settle(keys)
        XCTAssertEqual(h.writes, [a.id])
        XCTAssertFalse(h.alerts.isEmpty)
        p.custom.external = [try XCTUnwrap(p.record(b)?.id)]
        XCTAssertTrue(tap.event(3))
        try await settle(keys)
        XCTAssertEqual(h.writes, [a.id, b.id])
        XCTAssertEqual(h.levels[b.id]?.current, 54)
        tap.running = false
        tap.interrupted?()
        XCTAssertTrue(tap.running)
        XCTAssertEqual(tap.registrations, 2)
        tap.trusted = false
        keys.recheckIfNeeded()
        XCTAssertFalse(keys.enabled)
        XCTAssertTrue(keys.needsPermission)
        tap.trusted = true
        tap.allowRegistration = false
        keys.recheckIfNeeded()
        XCTAssertFalse(keys.enabled)
        XCTAssertNotNil(keys.status)
        tap.allowRegistration = true
        keys.update()
        XCTAssertTrue(keys.enabled)
        keys.suspended = true
        XCTAssertFalse(tap.event())
        keys.suspended = false
        XCTAssertTrue(tap.running)
        p.route = .internalOnly
        XCTAssertFalse(tap.running)
        XCTAssertFalse(keys.needsPermission)
        XCTAssertEqual(tap.prompts, 1)
    }

    @MainActor
    func testAllTargetsSyncWithDifferentLimitsAndCancelOnReassignment() async throws {
        let a = testMonitor(730_075), b = testMonitor(730_076, serial: 76)
        var panel = testMonitor(730_077, serial: 77)
        panel.builtIn = true
        let all = [a,b,panel]
        let p = DisplayPreferences(nil)
        p.register(all)
        let tap = SimulatedKeySource(), h = SimulatedBacklights(all)
        tap.trusted = true
        let keys = BrightnessKeys(preferences: p, driver: h, feedback: h, source: tap)
        keys.screens = { all }
        keys.connect()
        p.route = .external
        XCTAssertTrue(tap.event())
        try await settle(keys)
        XCTAssertEqual(Set(h.writes), [a.id, b.id])
        XCTAssertEqual(h.levels[panel.id]?.current, 60)
        p.route = .sync
        p.internalLimits = .init(lower: 20, upper: 100)
        p.setLimits(.init(lower: 10, upper: 90), external: try XCTUnwrap(p.record(a)?.id))
        p.setLimits(.init(lower: 5, upper: 45), external: try XCTUnwrap(p.record(b)?.id))
        h.writes = []
        XCTAssertTrue(tap.event(3))
        try await settle(keys)
        XCTAssertEqual(Set(h.writes), [panel.id, a.id, b.id])
        XCTAssertEqual(h.levels[panel.id]?.current, 55)
        XCTAssertEqual(h.levels[a.id]?.current, 45)
        XCTAssertEqual(h.levels[b.id]?.current, 23)
        p.route = .internalOnly
        XCTAssertTrue(tap.running)
        h.writes = []
        XCTAssertTrue(tap.event())
        try await settle(keys)
        XCTAssertEqual(h.writes, [panel.id])
        p.internalLimits = .init()
        XCTAssertFalse(tap.running)
        p.route = .external
        h.onRead = { p.route = .internalOnly }
        XCTAssertTrue(tap.event())
        try await settle(keys)
        XCTAssertEqual(h.writes, [panel.id])
        XCTAssertFalse(tap.running)
    }
}


extension BetaTwoBrightnessTests {
    @MainActor
    func testUnverifiedRestoreDoesNotOverwriteFailureWithSuccess() async throws {
        let backend = FakeDisplays()
        let a = testMonitor(729_998)
        backend.screens = [a]
        let h = SimulatedBacklights([a])
        let store = DisplayStore(live: backend, observe: false, backlight: h)
        store.select(a.id)
        store.preferences.save(a) { $0.brightness = 26 }
        let saved = try XCTUnwrap(store.preferences.saved(a))
        h.rejectWrite = true
        store.resumeSettings(saved, on: a.id)
        for _ in 0..<100 where store.message == nil { try await Task.sleep(for: .milliseconds(3)) }
        XCTAssertEqual(h.writes, [a.id])
        XCTAssertEqual(store.levels[a.id].reading?.level.current, 60)
        XCTAssertNotNil(store.levels[a.id].error)
        XCTAssertTrue(store.message?.contains("Couldn’t restore brightness") == true)
        XCTAssertEqual(store.preferences.saved(a)?.brightness, 26)
        store.select(a.id)
        h.rejectWrite = false
        store.resumeSettings(saved, on: a.id)
        for _ in 0..<100 where store.message == nil { try await Task.sleep(for: .milliseconds(3)) }
        XCTAssertEqual(h.writes, [a.id, a.id])
        XCTAssertNil(store.levels[a.id].error)
        XCTAssertEqual(store.levels[a.id].reading?.level.current, 26)
        XCTAssertTrue(store.message?.hasPrefix("Saved settings checked") == true)
    }

    @MainActor
    func testMenuBarSlidersReachTheirOwnDisplaysAndShowVerifiedLevels() async throws {
        let a = testMonitor(730_841), b = testMonitor(730_842, serial: 74)
        let panel = Display(id: a.id, name: "Built-in Retina Display", builtIn: true, current: a.current, modes: a.modes)
        let external = Display(id: b.id, name: "4K monitor", current: b.current, modes: b.modes)
        let backend = FakeDisplays()
        backend.screens = [panel,external]
        let hardware = SimulatedBacklights(backend.screens)
        hardware.levels[external.id] = .init(current: 34, maximum: 100)
        let store = DisplayStore(live: backend, observe: false, backlight: hardware)
        store.select(panel.id)
        for screen in backend.screens { await store.levels.probe(screen.id)?.value }
        let host = NSHostingView(rootView: QuickPanel(store: store)
            .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .light))
        let size = host.fittingSize
        XCTAssertEqual(size.width, 346, accuracy: 1)
        XCTAssertGreaterThan(size.height, 200)
        XCTAssertLessThan(size.height, 480)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: .aqua)
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        try await Task.sleep(for: .milliseconds(175))
        window.displayIfNeeded()
        host.layoutSubtreeIfNeeded()
        func sliders(_ root: NSView) -> [BacklightSlider] {
            if let control = root as? BacklightSlider { return [control] }
            return root.subviews.flatMap(sliders)
        }
        let controls = sliders(host)
        XCTAssertEqual(controls.count, 2)
        let slider = try XCTUnwrap(controls.first { $0.accessibilityLabel() == external.name + " brightness" })
        XCTAssertTrue(slider.isEnabled)
        XCTAssertGreaterThan(slider.bounds.width, 125)
        XCTAssertEqual(slider.doubleValue, 34)
        XCTAssertTrue(hardware.writes.isEmpty)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        // Keep the local display profile out of shareable UI examples.
        let rgb = try XCTUnwrap(bitmap.converting(to: .sRGB, renderingIntent: .default))
        let png = try XCTUnwrap(rgb.representation(using: .png, properties: [:]))
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = "Quick Panel"
        attachment.lifetime = .keepAlways
        add(attachment)

        // Send a value directly to the test control. No hardware or keyboard events.
        slider.doubleValue = 42
        slider.changed()
        try await Task.sleep(for: .milliseconds(85))
        XCTAssertEqual(hardware.writes, [external.id])
        XCTAssertEqual(store.levels[external.id].reading?.level.current, 42)
        XCTAssertEqual(store.selected?.id, panel.id)
        XCTAssertEqual(store.brightness?.level.current, 60)
        hardware.rejectWrite = true
        slider.doubleValue = 82
        slider.changed()
        try await Task.sleep(for: .milliseconds(100))
        window.displayIfNeeded()
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(hardware.writes, [external.id, external.id])
        XCTAssertEqual(slider.doubleValue, 42)
        XCTAssertNotNil(store.levels[external.id].error)
        XCTAssertEqual(store.preferences.saved(external)?.brightness, 42)
        XCTAssertTrue(backend.writes.isEmpty)
    }
}


extension BetaTwoBrightnessTests {
    @MainActor
    func testOptionalArrowsAreOptInPairedReversibleAndIndependentOfPermission() async throws {
        let domain = "local.mdisplay.shortcuts." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let a = testMonitor(735_101)
        let tap = SimulatedKeySource(), hardware = SimulatedBacklights([a])
        let p = DisplayPreferences(defaults)
        p.register([a])
        p.route = .custom
        p.selectExternal(try XCTUnwrap(p.record(a)?.id), included: true)
        XCTAssertEqual(DisplayPreferences(defaults).shortcut, .off)
        var registrations: [UInt32] = []
        var bindings: [Int: () -> Void] = [:]
        var failAt = 0
        let shortcuts = BrightnessShortcuts { code, modifiers, callback in
            XCTAssertNotEqual(modifiers, 0)
            registrations.append(code)
            let id = registrations.count
            if failAt == id { return nil }
            bindings[id] = callback
            return { bindings[id] = nil }
        }
        let keys = BrightnessKeys(preferences: p, driver: hardware, feedback: hardware, source: tap,
                                  shortcuts: shortcuts)
        keys.screens = { [a] }
        keys.connect()
        XCTAssertTrue(keys.needsPermission)
        XCTAssertTrue(registrations.isEmpty)
        keys.assignShortcut(.optionCommand)
        XCTAssertEqual(bindings.count, 2)
        XCTAssertNotEqual(registrations.first, registrations.last)
        XCTAssertEqual(shortcuts.active, .optionCommand)
        XCTAssertEqual(DisplayPreferences(defaults).shortcut, .optionCommand)
        XCTAssertEqual(DisplayPreferences(defaults).custom.external, [try XCTUnwrap(p.record(a)?.id)])
        keys.update()
        XCTAssertEqual(bindings.count, 2)
        bindings[1]?()
        try await settle(keys)
        XCTAssertEqual(hardware.levels[a.id]?.current, 54)
        failAt = 4
        keys.assignShortcut(.shiftOptionCommand)
        XCTAssertNotNil(keys.shortcutIssue)
        XCTAssertEqual(Set(bindings.keys), [1,2])
        XCTAssertEqual(p.shortcut, .optionCommand)
        bindings[2]?()
        try await settle(keys)
        XCTAssertEqual(hardware.levels[a.id]?.current, 60)
        keys.assignShortcut(.shiftOptionCommand)
        XCTAssertNil(keys.shortcutIssue)
        XCTAssertEqual(Set(bindings.keys), [5,6])
        XCTAssertEqual(p.shortcut, .shiftOptionCommand)
        keys.suspended = true
        XCTAssertTrue(bindings.isEmpty)
        keys.suspended = false
        XCTAssertEqual(bindings.count, 2)
        XCTAssertFalse(keys.enabled)
        keys.assignShortcut(.off)
        XCTAssertTrue(bindings.isEmpty)
        XCTAssertEqual(DisplayPreferences(defaults).shortcut, .off)
        XCTAssertEqual(tap.prompts, 0)
        XCTAssertEqual(tap.registrations, 0)
        XCTAssertEqual(hardware.writes, [a.id,a.id])
    }
}


extension BetaTwoLayoutTests {
    @MainActor
    func testOutputVisibleAtStartupOnAnExternalDisplay() async throws {
        let store = betaFiveStore()
        let screen = try XCTUnwrap(store.displays.first)
        store.select(screen.id)
        XCTAssertFalse(store.overview)
        XCTAssertEqual(store.formats?.source, .system)
        XCTAssertEqual(store.formats?.options.count, 3)
        XCTAssertEqual(store.formats?.active.encoding, "RGB")
        let size = CGSize(width: 945, height: 866)
        let host = NSHostingView(rootView: ContentView(store: store)
            .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .light))
        let window = NSWindow(contentRect: .init(origin: .zero, size: size), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: .aqua)
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        try await Task.sleep(for: .milliseconds(150))
        window.displayIfNeeded()
        host.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(host.fittingSize.width, size.width + 1)
        XCTAssertNil(store.manual)
        XCTAssertNil(store.preview)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        // Keep the local display profile out of shareable UI examples.
        let rgb = try XCTUnwrap(bitmap.converting(to: .sRGB, renderingIntent: .default))
        let png = try XCTUnwrap(rgb.representation(using: .png, properties: [:]))
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = "Display Output"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testDDCEnabledWhilePictureIsOpenAutomaticallyShowsTheSlider() async throws {
        let backend = FakeDisplays(), a = testMonitor(731_001)
        backend.screens = [a]
        let h = SimulatedBacklights([])
        let store = DisplayStore(live: backend, observe: false, backlight: h)
        await store.levels.probe(a.id)?.value
        XCTAssertNotNil(store.levels[a.id].error)
        let host = NSHostingView(rootView: BrightnessControl(store: store, display: a).frame(width: 422))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 422, height: 160),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        window.displayIfNeeded()
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertNil(store.levels[a.id].reading)
        h.levels[a.id] = .init(current: 53, maximum: 100)
        for _ in 0..<100 where store.levels[a.id].reading == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(store.levels[a.id].reading?.level.current, 53)
        XCTAssertNil(store.levels[a.id].error)
        XCTAssertTrue(h.writes.isEmpty)
        XCTAssertTrue(backend.writes.isEmpty)
    }
}


extension BetaTwoBrightnessTests {
    @MainActor func testNativeSyncLeavesBothKeyEventsAndPanelOverlayToMacOS() async throws {
        let a = testMonitor(730_801)
        let b = testMonitor(730_802, serial: 88)
        let panel = Display(id: b.id, name: "Built-in display", builtIn: true, current: b.current, modes: b.modes)
        let all = [a, panel]
        let p = DisplayPreferences(nil)
        p.register(all)
        p.route = .sync
        p.setLimits(.init(lower: 10, upper: 90), external: try XCTUnwrap(p.record(a)?.id))
        let tap = SimulatedKeySource(), h = SimulatedBacklights(all)
        tap.trusted = true
        let keys = BrightnessKeys(preferences: p, driver: h, feedback: h, source: tap)
        keys.screens = { all }
        keys.nativePanel = { screens in screens.first(where: \.builtIn)?.id }
        var updates = [Display.Identity]()
        keys.onReading = { updates.append($0.display) }
        keys.connect()
        defer { keys.stop() }
        XCTAssertFalse(tap.event())
        XCTAssertFalse(tap.event(repeated: true))
        XCTAssertFalse(tap.event(down: false))
        XCTAssertTrue(h.reads.isEmpty)
        // The OS selects 75% irrespective of the number of presses.
        h.levels[panel.id] = .init(current: 75, maximum: 100)
        try await settle(keys)
        XCTAssertEqual(updates, [panel.id, a.id])
        XCTAssertEqual(h.writes, [a.id])
        XCTAssertEqual(h.overlays, [a.name])
        XCTAssertEqual(h.levels[a.id]?.current, 70)
        XCTAssertTrue(h.alerts.isEmpty)

        // A delayed follow must never use a new routing assignment or a stale source.
        XCTAssertFalse(tap.event())
        p.route = .custom
        try await settle(keys)
        XCTAssertEqual(h.writes, [a.id])
        p.route = .sync
        XCTAssertFalse(tap.event())
        keys.screens = { [a] }
        try await settle(keys)
        XCTAssertEqual(h.writes, [a.id])
        keys.screens = { all }
        h.levels[panel.id] = nil
        XCTAssertFalse(tap.event())
        try await settle(keys)
        XCTAssertEqual(h.writes, [a.id])
        XCTAssertTrue(keys.status?.contains("built-in") == true)

        // The capped route must retain direct control so the key can't overshoot.
        h.levels[panel.id] = .init(current: 75, maximum: 100)
        p.internalLimits = .init(lower: 0, upper: 76)
        XCTAssertTrue(tap.event())
        XCTAssertTrue(tap.event(down: false))
        try await settle(keys)
        XCTAssertEqual(h.writes, [a.id, panel.id, a.id])
        XCTAssertEqual(h.levels[panel.id]?.current, 76)
        XCTAssertEqual(h.levels[a.id]?.current, 90)
    }
}

extension BetaTwoBrightnessTests {
    @MainActor func testCustomCombinationRoutesOnlyCheckedScreensAndCancelsWhenReassigned() async throws {
        var panel = testMonitor(883_001, serial: 40)
        panel.builtIn = true
        let a = testMonitor(883_002), b = testMonitor(883_003, serial: 42), c = testMonitor(883_004, serial: 43)
        var screens = [a,b,c,panel]
        let p = DisplayPreferences(nil)
        p.register(screens)
        let tap = SimulatedKeySource(), light = SimulatedBacklights(screens)
        tap.trusted = true
        let keys = BrightnessKeys(preferences: p, driver: light, feedback: light, source: tap)
        keys.screens = { screens }
        keys.connect()
        defer { keys.stop() }
        p.route = .custom
        XCTAssertFalse(tap.running)
        XCTAssertFalse(tap.event())
        p.custom.builtIn = true
        XCTAssertFalse(tap.running, "An uncapped built-in display alone should use macOS")
        let first = try XCTUnwrap(p.record(a)?.id)
        let third = try XCTUnwrap(p.record(c)?.id)
        p.custom = .init(builtIn: true, external: [first, third])
        p.setLimits(.init(lower: 40, upper: 62), external: first)
        p.setLimits(.init(lower: 15, upper: 80), external: third)
        light.levels[c.id] = .init(current: 24, maximum: 100)
        let connectedTargets = [panel,a,c]
        XCTAssertTrue(tap.event())
        XCTAssertTrue(tap.event(down: false))
        try await settle(keys)
        XCTAssertEqual(Set(light.writes), Set(connectedTargets.map(\.id)))
        XCTAssertEqual(light.writes.count, 3)
        XCTAssertEqual(light.levels[b.id]?.current, 60)
        for screen in connectedTargets {
            let expected = MediaBrightness.next(level: screen.id == c.id ? 24 : 60,
                                                limits: p.limits(screen), steps: 1, maximum: 100)
            XCTAssertEqual(light.levels[screen.id]?.current, UInt16(expected.rounded()))
        }
        screens = [b,c]
        p.register(screens)
        light.writes.removeAll()
        XCTAssertTrue(tap.event(3))
        try await settle(keys)
        XCTAssertEqual(light.writes, [c.id])
        light.writes.removeAll()
        light.onRead = { p.selectExternal(third, included: false) }
        XCTAssertTrue(tap.event())
        try await settle(keys)
        XCTAssertTrue(light.writes.isEmpty)
        XCTAssertFalse(p.isTarget(b))
        p.custom = .init()
        XCTAssertFalse(tap.running)
        XCTAssertFalse(tap.event())
        XCTAssertEqual(tap.prompts, 0)
    }
}

extension BetaTwoBrightnessTests {
    @MainActor func testPointerDuringGroupKeyPressWaitsAndKeepsTheLastPosition() async throws {
        let a = testMonitor(886_001), b = testMonitor(886_002, serial: 59)
        let backend = FakeDisplays()
        backend.screens = [a,b]
        let light = SimulatedBacklights(backend.screens)
        let store = DisplayStore(live: backend, observe: false, backlight: light)
        for screen in backend.screens { await store.levels.probe(screen.id)?.value }
        store.preferences.route = .external
        let state = IndicatorInteraction()
        state.configure(name: a.name, level: 60, store: store, target: a)
        XCTAssertTrue(state.canAdjust)
        light.slowRead = true
        store.keys.step(1)
        XCTAssertTrue(store.keys.adjusting)
        state.begin(at: 142, width: 256)
        state.move(to: 124, width: 256)
        state.move(to: 97, width: 256)
        state.end()
        XCTAssertTrue(state.held)
        XCTAssertEqual(state.level, 25)
        XCTAssertTrue(light.writes.isEmpty)
        try await settle(store.keys)
        for _ in 0..<100 where state.held || store.levels.isSliding {
            try await Task.sleep(for: .milliseconds(3))
        }
        XCTAssertFalse(state.held)
        XCTAssertFalse(store.levels.isSliding)
        XCTAssertEqual(light.writes.count, 3)
        XCTAssertEqual(light.writes.last, a.id)
        XCTAssertEqual(light.levels[a.id]?.current, 25)
        XCTAssertEqual(light.levels[b.id]?.current, 66)
        XCTAssertEqual(store.preferences.saved(a)?.brightness, 25)
    }
}
