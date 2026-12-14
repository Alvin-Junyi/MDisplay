import AppKit
import SwiftUI
import XCTest

final class BetaFourAssignmentTests: XCTestCase {
    @MainActor func testMenuOrderAndMigrationFromSingleTargetRetainEverythingElse() throws {
        XCTAssertEqual(BrightnessRoute.allCases.map(\.rawValue), [
            "Built-in display only", "All external displays", "Sync built-in and external displays", "Custom Combination"
        ])
        let domain = "local.mdisplay.beta4." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let key = "MDisplay.preferences.v1"
        let a = testMonitor(880_110)
        let p = DisplayPreferences(defaults)
        p.register([a])
        let token = try XCTUnwrap(p.record(a)?.id)
        p.setLimits(.init(lower: 16, upper: 77), external: token)
        p.save(a) { $0.brightness = 44 }
        p.showIndicatorNames = false
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(defaults.data(forKey: key))) as? [String: Any])
        old["route"] = "One external display"
        old["target"] = token
        defaults.set(try JSONSerialization.data(withJSONObject: old), forKey: key)
        let migrated = DisplayPreferences(defaults)
        XCTAssertEqual(migrated.route, .custom)
        XCTAssertTrue(migrated.isTarget(a))
        XCTAssertFalse(migrated.custom.builtIn)
        XCTAssertEqual(migrated.limits(a), .init(lower: 16, upper: 77))
        XCTAssertEqual(migrated.saved(a)?.brightness, 44)
        XCTAssertFalse(migrated.showIndicatorNames)
        migrated.custom.builtIn = true
        let reloaded = DisplayPreferences(defaults)
        XCTAssertEqual(reloaded.custom, .init(builtIn: true, external: [token]))
        let encoded = try XCTUnwrap(defaults.data(forKey: key))
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("One external display"))
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains(String(a.id.serial)))
    }

    @MainActor func testCustomMatchesOnlyExplicitSelectionsEvenAcrossReconnects() throws {
        let a = testMonitor(881_001)
        let b = testMonitor(881_002, serial: 87)
        let c = testMonitor(881_003, serial: 88)
        var panel = testMonitor(881_004, serial: 89)
        panel.builtIn = true
        let p = DisplayPreferences(nil)
        let screens = [a, b, panel, c]
        p.register(screens)
        p.route = .custom
        XCTAssertTrue(screens.filter(p.isTarget).isEmpty)
        XCTAssertFalse(p.needsCustomKeys)
        let first = try XCTUnwrap(p.record(a)?.id)
        let second = try XCTUnwrap(p.record(b)?.id)
        p.selectExternal(first, included: true)
        p.selectExternal(second, included: true)
        XCTAssertTrue(p.needsCustomKeys)
        XCTAssertEqual(screens.filter(p.isTarget).map(\.id), [a.id, b.id])
        p.custom.builtIn = true
        XCTAssertEqual(screens.filter(p.isTarget).map(\.id), [a.id, b.id, panel.id])
        p.route = .sync
        XCTAssertTrue(p.isTarget(c))
        p.route = .custom
        p.register([panel,c])
        XCTAssertFalse(p.isTarget(c))
        let pluggedBackIn = testMonitor(884_140, serial: 87)
        p.register([panel, pluggedBackIn,c])
        XCTAssertTrue(p.isTarget(pluggedBackIn))
        p.forget(first)
        XCTAssertEqual(p.custom.external, [second])
        p.selectExternal(second, included: false)
        XCTAssertFalse(p.needsCustomKeys)
        XCTAssertTrue(p.isTarget(panel))
        p.internalLimits = .init(lower: 10, upper: 80)
        XCTAssertTrue(p.needsCustomKeys)
    }
}

final class BetaFourIndicatorTests: XCTestCase {
    private let frame = CGRect(origin: .init(x: 80, y: 100), size: BrightnessHUDLayout.size)

    @MainActor func testExternalRailHoldsWhileHoveredStreamsOnlyToItsOwnDisplayAndReleasesOutside() async throws {
        let a = testMonitor(881_100), b = testMonitor(881_101, serial: 88)
        let backend = FakeDisplays()
        backend.screens = [a,b]
        let light = StreamProbe([a,b])
        let store = DisplayStore(live: backend, observe: false, backlight: light)
        store.select(b.id)
        store.preferences.route = .sync
        let key = try XCTUnwrap(store.preferences.record(a)?.id)
        store.preferences.setLimits(.init(lower: 20, upper: 80), external: key)
        await store.levels.probe(a.id)?.value
        await store.levels.probe(b.id)?.value
        var presented: NSPanel?
        let hud = LevelHUD(preferences: store.preferences, store: store, present: { presented = $0 })
        hud.show(name: a.name, value: 60, display: a.id.number, frame: frame)
        let panel = try XCTUnwrap(presented)
        XCTAssertFalse(panel.isVisible)
        XCTAssertTrue(panel.becomesKeyOnlyIfNeeded)
        XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        let host = try XCTUnwrap(panel.contentView as? IndicatorHostingView)
        XCTAssertTrue(host.acceptsFirstMouse(for: nil))
        let state = host.interaction
        XCTAssertEqual(state.name, a.name)
        XCTAssertFalse(state.showsRail)
        state.hover(true)
        XCTAssertTrue(state.showsRail)
        XCTAssertTrue(state.held)
        hud.show(name: a.name, value: 60, display: a.id.number, frame: frame)
        XCTAssertTrue(panel === presented)
        XCTAssertTrue(host === presented?.contentView)
        try await Task.sleep(for: .milliseconds(1450))
        XCTAssertFalse(state.fading)
        XCTAssertTrue(state.showsRail)
        let y = host.bounds.midY + (host.isFlipped ? 9 : -9)
        host.press(at: .init(x: 29, y: y))
        XCTAssertFalse(state.dragging, "The sun is not a jump-to-minimum button")
        host.press(at: .init(x: 142, y: y))
        XCTAssertTrue(state.dragging)
        XCTAssertEqual(state.level, 50)
        for _ in 0..<100 where light.writes.isEmpty { try await Task.sleep(for: .milliseconds(3)) }
        XCTAssertEqual(light.writes.map(\.1), [50], "A first click writes before the user lets go")
        host.drag(to: .init(x: -12, y: y))
        XCTAssertFalse(state.hovered)
        XCTAssertTrue(state.held)
        XCTAssertTrue(state.showsRail)
        XCTAssertEqual(state.level, 20)
        host.drag(to: .init(x: 400, y: y), release: true)
        XCTAssertFalse(state.held)
        XCTAssertFalse(state.dragging)
        XCTAssertFalse(state.showsRail)
        for task in store.levels.finishSlides() { await task.value }
        XCTAssertEqual(state.level, 80)
        XCTAssertEqual(light.confirmations, 1)
        XCTAssertEqual(light.starts, [a.id])
        XCTAssertTrue(light.writes.allSatisfy { $0.0 == a.id && (20...80).contains($0.1) })
        XCTAssertEqual(light.levels[b.id]?.current, 60)
        XCTAssertEqual(store.preferences.saved(a)?.brightness, 80)
        XCTAssertNil(store.preferences.saved(b))
        try await Task.sleep(for: .milliseconds(1500))
        XCTAssertFalse(state.canAdjust)
        XCTAssertTrue(panel.ignoresMouseEvents)
    }

    @MainActor func testHUDClickAndThumbGrabWithNoLabelAndChangedConnection() async throws {
        let a = testMonitor(881_102)
        let backend = FakeDisplays()
        backend.screens = [a]
        let light = StreamProbe([a])
        let store = DisplayStore(live: backend, observe: false, backlight: light)
        store.preferences.showIndicatorNames = false
        await store.levels.probe(a.id)?.value
        var panel: NSPanel?
        let hud = LevelHUD(preferences: store.preferences, store: store, present: { panel = $0 })
        hud.show(name: a.name, value: 60, display: a.id.number, frame: frame)
        let host = try XCTUnwrap(panel?.contentView as? IndicatorHostingView)
        let state = host.interaction
        XCTAssertNil(state.name)
        let y = host.bounds.midY
        host.press(at: .init(x: 164, y: y))
        host.drag(to: .init(x: 164, y: y), release: true)
        XCTAssertTrue(light.writes.isEmpty)
        XCTAssertEqual(state.level, 60)
        host.press(at: .init(x: 97, y: y))
        host.drag(to: .init(x: 97, y: y), release: true)
        for task in store.levels.finishSlides() { await task.value }
        XCTAssertEqual(state.level, 25)
        XCTAssertTrue(state.held)
        XCTAssertEqual(light.writes.map(\.1), [25])
        store.levels.receive(.init(display: a.id, port: 888, level: .init(current: 40, maximum: 100)))
        XCTAssertFalse(state.canAdjust)
        XCTAssertFalse(state.held)
        XCTAssertEqual(panel?.ignoresMouseEvents, true)
        host.press(at: .init(x: 195, y: y))
        host.drag(to: .init(x: 205, y: y), release: true)
        XCTAssertEqual(light.writes.map(\.1), [25])
    }

    @MainActor func testDisconnectBuiltInAndNoticesCannotTrapMouseOrSendChanges() async throws {
        let a = testMonitor(881_103)
        var panel = testMonitor(881_104, serial: 991)
        panel.builtIn = true
        let backend = FakeDisplays()
        backend.screens = [a,panel]
        let light = StreamProbe(backend.screens)
        let store = DisplayStore(live: backend, observe: false, backlight: light)
        for item in backend.screens { await store.levels.probe(item.id)?.value }
        var last: NSPanel?
        let hud = LevelHUD(preferences: store.preferences, store: store, present: { last = $0 })
        hud.show(name: panel.name, value: 60, display: panel.id.number, frame: frame)
        XCTAssertEqual(last?.ignoresMouseEvents, true)
        hud.show(name: "No display", value: nil, display: a.id.number, frame: frame)
        XCTAssertEqual(last?.ignoresMouseEvents, true)
        hud.show(name: a.name, value: 60, display: a.id.number, frame: frame)
        let state = try XCTUnwrap((last?.contentView as? IndicatorHostingView)?.interaction)
        state.hover(true)
        XCTAssertEqual(last?.ignoresMouseEvents, false)
        backend.screens = [panel]
        store.refresh()
        XCTAssertEqual(last?.ignoresMouseEvents, true)
        XCTAssertFalse(state.held)
        state.step(1)
        XCTAssertTrue(light.writes.isEmpty)
    }

    @MainActor func testSampleIsLocalAndDoesNotJumpOnGrabbingTheThumb() throws {
        let state = IndicatorInteraction(sample: true)
        XCTAssertNil(state.reading)
        state.hover(true)
        state.begin(at: 202.25, width: 256)
        state.move(to: 202.25, width: 256)
        XCTAssertEqual(state.level, 81.25)
        state.move(to: 146, width: 256)
        state.end()
        XCTAssertEqual(state.level, 50)
        state.step(1)
        XCTAssertEqual(state.level, 56.25)
        state.hover(false)
        XCTAssertFalse(state.held)
        XCTAssertNil(state.reading)
    }
}

final class BetaFourEditorTests: XCTestCase {
    @MainActor private func settled(_ store: DisplayStore, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<300 where store.busy != nil { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertNil(store.busy, file: file, line: line)
    }

    @MainActor func testARecommendationIsNotAnEditAndDiscardNeverWrites() async throws {
        let screen = testMonitor(882_001)
        let backend = FakeDisplays()
        backend.screens = [screen]
        let store = DisplayStore(live: backend, observe: false)
        store.select(screen.id)
        XCTAssertNotNil(store.suggestion)
        XCTAssertFalse(store.hasOutputEdits)
        await store.applyEdits(on: screen.id)
        XCTAssertNil(store.preview)
        let fast = try XCTUnwrap(screen.choices.first { $0.hz == 120 })
        store.stageDesktop(fast)
        XCTAssertTrue(store.hasOutputEdits)
        XCTAssertEqual(store.manual, fast)
        await store.applyEdits(on: testMonitor(882_002).id)
        XCTAssertNil(store.preview)
        store.discardEdits()
        XCTAssertFalse(store.hasOutputEdits)
        XCTAssertNil(store.manual)
        store.stageDesktop(fast)
        store.stageDesktop(try XCTUnwrap(screen.current))
        XCTAssertFalse(store.hasOutputEdits)
        XCTAssertNil(store.manual)
        XCTAssertTrue(backend.writes.isEmpty)
        XCTAssertEqual(backend.screens[0].current, screen.current)
    }

    @MainActor func testApplyRevertKeepThenReturnToKeptModeOnTimeout() async throws {
        let screen = testMonitor(882_003)
        let backend = FakeDisplays()
        backend.screens = [screen]
        var now = 50.0
        let store = DisplayStore(live: backend, observe: false, clock: { now })
        store.select(screen.id)
        var requests = 0
        store.presentPreview = { requests += 1 }
        let fast = try XCTUnwrap(screen.choices.first { $0.hz == 120 })
        store.stageDesktop(fast)
        await store.applyEdits(on: screen.id)
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(backend.writes, [screen.id])
        XCTAssertFalse(store.hasOutputEdits)
        XCTAssertTrue(store.confirmed)
        XCTAssertEqual(store.seconds, 15)
        XCTAssertEqual(store.preview?.deadline, 65)
        XCTAssertNil(store.preferences.saved(screen))
        store.revert()
        XCTAssertNil(store.preview)
        XCTAssertEqual(store.selected?.current, screen.current)
        XCTAssertFalse(store.hasOutputEdits)
        XCTAssertEqual(backend.writes.count, 2)
        store.stageDesktop(fast)
        await store.applyEdits(on: screen.id)
        now = 57
        store.tick()
        XCTAssertEqual(store.seconds, 8)
        store.keep()
        XCTAssertEqual(store.selected?.current, fast)
        XCTAssertEqual(store.preferences.saved(screen)?.mode, SavedMode(fast))
        XCTAssertNil(store.preview)
        XCTAssertFalse(store.hasOutputEdits)
        store.stageDesktop(try XCTUnwrap(screen.current))
        store.discardEdits()
        XCTAssertEqual(backend.writes.count, 3)
        XCTAssertEqual(store.selected?.current, fast)
        store.stageDesktop(try XCTUnwrap(screen.current))
        await store.applyEdits(on: screen.id)
        XCTAssertEqual(requests, 3)
        now = 71.99
        store.tick()
        XCTAssertEqual(store.seconds, 1)
        now = 72.0
        store.keep()
        XCTAssertNil(store.preview)
        XCTAssertEqual(store.selected?.current, fast)
        XCTAssertEqual(backend.writes.count, 5)
        XCTAssertEqual(store.preferences.saved(screen)?.mode, SavedMode(fast))
    }

    @MainActor func testStaleOrRejectedDesktopCannotOpenConfirmation() async throws {
        let screen = testMonitor(882_004)
        let backend = FakeDisplays()
        backend.screens = [screen]
        let store = DisplayStore(live: backend, observe: false)
        store.select(screen.id)
        let fast = try XCTUnwrap(screen.choices.first { $0.hz == 120 })
        store.stageDesktop(fast)
        backend.fail = true
        await store.applyEdits(on: screen.id)
        XCTAssertNil(store.preview)
        XCTAssertNotNil(store.message)
        XCTAssertTrue(store.hasOutputEdits)
        backend.fail = false
        backend.screens[0].current = fast
        store.refresh()
        XCTAssertFalse(store.hasOutputEdits)
        store.stageDesktop(try XCTUnwrap(screen.current))
        backend.screens = [testMonitor(882_005, serial: 17)]
        await store.applyEdits(on: screen.id)
        XCTAssertNil(store.preview)
        XCTAssertFalse(store.hasOutputEdits)
        XCTAssertTrue(backend.writes.isEmpty)
    }

    @MainActor func testFallbackHDRIsStagedOnOutputWithTheSameDeadline() async throws {
        let screen = testMonitor(882_006)
        let backend = FakeDisplays()
        backend.screens = [screen]
        var now = 0.0
        let store = DisplayStore(live: backend, observe: false, clock: { now })
        store.select(screen.id)
        store.stageHDR(true)
        XCTAssertTrue(store.hasOutputEdits)
        store.discardEdits()
        XCTAssertNil(store.stagedHDR)
        store.stageHDR(true)
        store.stageHDR(false)
        XCTAssertFalse(store.hasOutputEdits)
        XCTAssertTrue(backend.writes.isEmpty)
        store.stageHDR(true)
        await store.applyEdits(on: screen.id)
        XCTAssertEqual(store.preview?.summary, "HDR on")
        XCTAssertEqual(store.selected?.hdr, true)
        XCTAssertTrue(store.confirmed)
        XCTAssertFalse(store.hasOutputEdits)
        now = 15
        store.tick()
        XCTAssertNil(store.preview)
        XCTAssertEqual(store.selected?.hdr, false)
        XCTAssertEqual(backend.writes.count, 2)
        store.stageHDR(true)
        await store.applyEdits(on: screen.id)
        store.keep()
        XCTAssertEqual(store.preferences.saved(screen)?.hdr, true)
    }

    @MainActor func testSignalAloneCanBeClearedAppliedAndRestored() async throws {
        let store = fixtureStore()
        let screen = try XCTUnwrap(store.displays.first)
        store.select(screen.id)
        let catalog = try XCTUnwrap(store.formats)
        let alternate = try XCTUnwrap(catalog.options.first { $0 != catalog.active })
        store.stageFormat(alternate)
        XCTAssertTrue(store.hasOutputEdits)
        store.stageFormat(catalog.active)
        XCTAssertFalse(store.hasOutputEdits)
        store.stageFormat(alternate)
        store.discardEdits()
        XCTAssertEqual(store.formats?.active, catalog.active)
        XCTAssertNil(store.stagedFormat)
        store.stageFormat(alternate)
        await store.applyEdits(on: screen.id)
        XCTAssertEqual(store.preview?.summary, alternate.label)
        XCTAssertEqual(store.seconds, 15)
        XCTAssertTrue(store.confirmed)
        XCTAssertFalse(store.hasOutputEdits)
        store.revert()
        try await settled(store)
        XCTAssertEqual(store.formats?.active, catalog.active)
        XCTAssertEqual(store.selected?.current, screen.current)
    }

    @MainActor func testOneSheetForDesktopAndSignalWithRevertTimeoutOrKeep() async throws {
        for action in ["revert", "timeout", "keep"] {
            var now = 0.0
            let service = FixtureDisplays("Mac18,1")
            let store = DisplayStore(live: service, observe: false, signalService: service.output,
                                     signalDelay: .zero, clock: { now })
            let screen = try XCTUnwrap(store.displays.first)
            store.select(screen.id)
            let catalog = try XCTUnwrap(store.formats)
            let alternate = try XCTUnwrap(catalog.options.first { $0.chroma == "4:4:4" && $0.encoding != "RGB" })
            let target = try XCTUnwrap(screen.choices.first { $0.hz == 120 })
            var sheets = 0
            store.presentPreview = { sheets += 1 }
            store.stageDesktop(target)
            store.stageFormat(alternate)
            store.discardEdits()
            XCTAssertFalse(store.hasOutputEdits)
            XCTAssertTrue(service.output.writes.isEmpty)
            XCTAssertEqual(service.scan().first?.current, screen.current)
            store.stageDesktop(target)
            store.stageFormat(alternate)
            await store.applyEdits(on: screen.id)
            guard case .combined(let pair) = store.preview?.change else {
                return XCTFail(store.message ?? "Missing combined preview")
            }
            XCTAssertNotEqual(pair.signal.timing, alternate.timing)
            XCTAssertEqual(pair.signal.chroma, alternate.chroma)
            XCTAssertEqual(store.selected?.current, target)
            XCTAssertEqual(store.formats?.active, pair.signal)
            XCTAssertEqual(store.seconds, 15)
            XCTAssertTrue(store.confirmed)
            XCTAssertFalse(store.hasOutputEdits)
            XCTAssertEqual(sheets, 1)
            switch action {
            case "revert": store.revert()
            case "timeout": now = 15; store.tick()
            default: store.keep()
            }
            try await settled(store)
            XCTAssertNil(store.preview)
            XCTAssertEqual(store.selected?.current, action == "keep" ? target : screen.current)
            XCTAssertEqual(store.formats?.active, action == "keep" ? pair.signal : catalog.active)
            XCTAssertEqual(service.output.writes.count, action == "keep" ? 1 : 2)
        }
    }

    @MainActor func testMissingSignalAfterTimingSwitchAndFailedWriteBothRestoreOriginalSetup() async throws {
        for missing in [true, false] {
            let service = FixtureDisplays("Mac18,1")
            service.output.rgbOnlyAtHighRate = missing
            service.output.failNextSwitchAfterWriting = !missing
            let store = DisplayStore(live: service, observe: false, signalService: service.output, signalDelay: .zero)
            let screen = try XCTUnwrap(store.displays.first)
            store.select(screen.id)
            let catalog = try XCTUnwrap(store.formats)
            let alternate = try XCTUnwrap(catalog.options.first { $0.encoding != "RGB" })
            store.stageDesktop(try XCTUnwrap(screen.choices.first { $0.hz == 120 }))
            store.stageFormat(alternate)
            await store.applyEdits(on: screen.id)
            XCTAssertFalse(store.locked)
            XCTAssertFalse(store.confirmed)
            XCTAssertTrue(store.message?.hasPrefix("Couldn’t apply") == true, store.message ?? "")
            XCTAssertEqual(service.scan().first?.current, screen.current)
            XCTAssertEqual(store.formats?.active, catalog.active)
            XCTAssertEqual(service.output.writes.count, missing ? 0 : 2)
        }
    }
}

extension XCTestCase {
    /// Render the actual app views with synthetic data and an offscreen host.
    @MainActor func render<V: View>(_ view: V, size: CGSize, title: String, scheme: ColorScheme = .light,
                                            file: StaticString = #filePath, line: UInt = #line) async throws {
        let content = view.background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, scheme).environment(\.controlActiveState, .key)
        let host = NSHostingView(rootView: content)
        let frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        host.frame = frame
        window.contentView = host
        try await Task.sleep(for: .milliseconds(150))
        window.displayIfNeeded()
        host.layoutSubtreeIfNeeded()
        XCTAssertFalse(window.isVisible, file: file, line: line)
        XCTAssertEqual(host.bounds.width, size.width, accuracy: 1, file: file, line: line)
        XCTAssertEqual(host.bounds.height, size.height, accuracy: 1, file: file, line: line)
        XCTAssertLessThanOrEqual(host.fittingSize.width, size.width + 1, file: file, line: line)
        XCTAssertLessThanOrEqual(host.fittingSize.height, size.height + 1, file: file, line: line)
        try attachImage(of: host, title: title)
    }

    @MainActor func attachImage(of host: NSView, title: String) throws {
        let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        // Keep the local display profile out of shareable UI examples.
        let rgb = try XCTUnwrap(image.converting(to: .sRGB, renderingIntent: .default))
        let png = try XCTUnwrap(rgb.representation(using: .png, properties: [:]))
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = title
        attachment.lifetime = .keepAlways
        add(attachment)
    }

}

final class BetaFourLayoutTests: XCTestCase {
    @MainActor func testBuiltInControlsAndCardLayout() async throws {
        let store = betaFiveStore()
        let panel = try XCTUnwrap(store.displays.first(where: \.builtIn))
        store.select(panel.id)
        try await render(ContentView(store: store), size: .init(width: 945, height: 766), title: "Built-in Output")
        try await render(ContentView(store: store), size: .init(width: 710, height: 480), title: "Compact Built-in")
        #if DEBUG
        let view = Overview(store: store, inspecting: .panel(panel.id), pointer: CGPoint(x: 337, y: 85))
        try await render(view.frame(width: 670, height: 536), size: .init(width: 670, height: 536), title: "Built-in Card")
        #endif
    }

    @MainActor func testOutputChangeAndConfirmationLayout() async throws {
        let backend = BetaFiveDisplays()
        backend.attachPanel()
        let store = betaFiveStore(backend, clock: { 1 })
        let screen = backend.screen
        let options = try XCTUnwrap(OutputOptions(display: screen))
        store.stageOutput(options.changingZoom(try XCTUnwrap(options.zooms.first { $0.factor == 1.5 })), on: screen.id)
        store.stageAppearance(rotation: .left, on: screen.id)
        store.stageAppearance(profile: backend.p3, on: screen.id)
        store.stageDolby(true, on: screen.id)
        XCTAssertTrue(store.hasOutputEdits)
        try await render(ContentView(store: store), size: .init(width: 945, height: 965), title: "Staged Output")
        try await render(ContentView(store: store), size: .init(width: 710, height: 480), title: "Compact Output")
        await store.applyEdits(on: screen.id)
        XCTAssertTrue(store.confirmed)
        XCTAssertEqual(store.seconds, 15)
        let sheet = DisplayConfirmation(store: store)
        let size = NSHostingView(rootView: sheet).fittingSize
        XCTAssertLessThanOrEqual(size.height, 425)
        XCTAssertGreaterThan(size.height, 200)
        try await render(sheet, size: size, title: "Confirm Changes")
        store.keep()
    }

    @MainActor func testCustomCheckboxesWithThreeMonitorsAndAnOfflineProfile() async throws {
        let backend = FakeDisplays()
        func monitor(_ n: UInt32, _ label: String, builtIn: Bool = false) -> Display {
            let item = testMonitor(884_100+n, serial: n)
            return Display(id: item.id, name: label, builtIn: builtIn, current: item.current, modes: item.modes)
        }
        let panel = monitor(1, "Built-in Retina Display", builtIn: true)
        let a = monitor(2, "Studio monitor")
        let b = monitor(3, "Portrait display")
        let c = monitor(4, "Conference room")
        backend.screens = [panel,a,b,c]
        let store = DisplayStore(live: backend, observe: false)
        backend.screens = [panel,a,b]
        store.refresh()
        store.showSettings()
        store.preferences.route = .custom
        store.preferences.custom = .init(builtIn: true, external: [try XCTUnwrap(store.preferences.record(a)?.id)])
        try await render(ContentView(store: store), size: .init(width: 945, height: 742), title: "Custom Combination")
        try await render(ContentView(store: store), size: .init(width: 710, height: 480), title: "Compact Combination")
        XCTAssertFalse(store.keys.enabled)
        XCTAssertTrue(backend.writes.isEmpty)
    }
}

extension BetaFourEditorTests {
    @MainActor func testRevertRecoversOriginalSignalAfterTheMacRenegotiatesTheOldDesktop() async throws {
        let service = FixtureDisplays("Mac18,1")
        service.onDesktopSwitch = { [weak service] mode in
            if mode.hz == 60 { service?.output.selection = 2 }
        }
        let store = DisplayStore(live: service, observe: false, signalService: service.output, signalDelay: .zero)
        let screen = try XCTUnwrap(store.displays.first)
        store.select(screen.id)
        let original = try XCTUnwrap(store.formats?.active)
        store.stageDesktop(try XCTUnwrap(screen.choices.first { $0.hz == 120 }))
        store.stageFormat(try XCTUnwrap(store.formats?.options.first { $0.encoding != "RGB" }))
        await store.applyEdits(on: screen.id)
        XCTAssertTrue(store.confirmed)
        store.revert()
        try await settled(store)
        XCTAssertEqual(service.scan().first?.current, screen.current)
        XCTAssertEqual(store.formats?.active, original)
        XCTAssertEqual(service.output.writes.last, original)
        XCTAssertEqual(service.output.writes.count, 3)
    }

    @MainActor func testUnrelatedSignalChangeDuringConfirmationCannotBeOverwritten() async throws {
        for changeOnSwitch in [true, false] {
            let service = FixtureDisplays("Mac18,1")
            service.onDesktopSwitch = { [weak service] mode in
                if changeOnSwitch && mode.hz == 120 { service?.output.selection = 1 }
            }
            let store = DisplayStore(live: service, observe: false, signalService: service.output, signalDelay: .zero)
            let screen = try XCTUnwrap(store.displays.first)
            store.select(screen.id)
            store.stageDesktop(try XCTUnwrap(screen.choices.first { $0.hz == 120 }))
            store.stageFormat(try XCTUnwrap(store.formats?.options.first { $0.encoding != "RGB" }))
            await store.applyEdits(on: screen.id)
            XCTAssertTrue(store.confirmed)
            let writes = service.output.writes
            service.output.selection = 2
            if changeOnSwitch { store.revert() } else { store.keep() }
            try await settled(store)
            XCTAssertNil(store.preview)
            XCTAssertEqual(service.output.writes, writes)
            XCTAssertEqual(service.output.selection, 2)
            XCTAssertEqual(store.selected?.current?.hz, 120)
            XCTAssertTrue(store.message?.contains("Check") == true, store.message ?? "")
        }
    }

    @MainActor func testSeveralSecondsOfBlankingDoNotAbandonCountdown() async throws {
        let screen = testMonitor(885_020)
        let backend = FakeDisplays()
        backend.screens = [screen]
        var now = 0.0
        let store = DisplayStore(live: backend, observe: false, clock: { now })
        store.select(screen.id)
        store.stageDesktop(try XCTUnwrap(screen.choices.first { $0.hz == 120 }))
        backend.temporaryDrop = true
        await store.applyEdits(on: screen.id)
        XCTAssertNotNil(store.preview)
        XCTAssertFalse(store.confirmed)
        backend.temporaryDrop = true
        now = 4
        store.tick()
        XCTAssertNotNil(store.preview)
        XCTAssertFalse(store.confirmed)
        XCTAssertEqual(store.seconds, 11)
        now = 6
        store.tick()
        XCTAssertTrue(store.confirmed)
        now = 15
        store.tick()
        XCTAssertEqual(backend.screens.first?.current, screen.current)
        XCTAssertNil(store.preview)
    }
}

extension BetaFourEditorTests {
    /// Exercise the real monotonic timer without relying on the UI, a manual
    /// tick or a hardware change. A suspended test host can skip an update.
    @MainActor func testUnattendedConfirmationRevertsAfterFifteenRealSeconds() async throws {
        let backend = FakeDisplays()
        let screen = testMonitor(885_041)
        backend.screens = [screen]
        let store = DisplayStore(live: backend, observe: false)
        store.select(screen.id)
        store.stageDesktop(try XCTUnwrap(screen.choices.first { $0.hz == 120 }))
        let start = ContinuousClock.now
        await store.applyEdits(on: screen.id)
        XCTAssertEqual(store.seconds, 15)
        XCTAssertTrue(store.confirmed)
        var seconds = [Int]()
        while store.preview != nil && start.duration(to: .now) < .seconds(19) {
            if seconds.last != store.seconds { seconds.append(store.seconds) }
            try await Task.sleep(for: .milliseconds(100))
        }
        let elapsed = start.duration(to: .now)
        print("Unattended countdown \(seconds), restored after \(elapsed)")
        XCTAssertGreaterThanOrEqual(elapsed, .seconds(15))
        XCTAssertLessThan(elapsed, .seconds(19))
        XCTAssertGreaterThanOrEqual(seconds.count, 12)
        XCTAssertEqual(seconds, seconds.sorted(by: >))
        XCTAssertNil(store.preview)
        XCTAssertEqual(backend.writes, [screen.id, screen.id])
        XCTAssertEqual(backend.screens[0].current, screen.current)
        XCTAssertNil(store.preferences.saved(screen))
    }
}
