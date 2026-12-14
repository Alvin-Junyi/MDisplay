import ServiceManagement
import SwiftUI
import XCTest

@MainActor private final class TestLoginItem: LoginItemService {
    var status: SMAppService.Status = .notRegistered
    var registrations = 0
    var removals = 0
    var settingsOpened = 0
    var needsApproval = false
    var fail = false
    func enable() throws {
        registrations += 1
        if fail { throw CocoaError(.userCancelled) }
        status = needsApproval ? .requiresApproval : .enabled
    }
    func disable() throws {
        removals += 1
        if fail { throw CocoaError(.userCancelled) }
        status = .notRegistered
    }
    func openSettings() { settingsOpened += 1 }
}

final class BetaThreeLoginTests: XCTestCase {
    @MainActor func testOnlyUserActionRegistersAndApprovalComesFromMacOS() async {
        let service = TestLoginItem()
        service.needsApproval = true
        let model = LaunchAtLogin(service: service)
        model.refresh()
        model.setEnabled(false)
        XCTAssertEqual(service.registrations, 0)
        XCTAssertEqual(service.removals, 0)
        XCTAssertFalse(model.registered)
        model.setEnabled(true)
        XCTAssertTrue(model.registered)
        XCTAssertTrue(model.needsApproval)
        XCTAssertEqual(service.settingsOpened, 0)
        model.openSettings()
        XCTAssertEqual(service.settingsOpened, 1)
        service.status = .enabled
        model.refresh()
        XCTAssertFalse(model.needsApproval)
        model.setEnabled(true)
        XCTAssertEqual(service.registrations, 1)
        model.setEnabled(false)
        XCTAssertEqual(service.removals, 1)
        XCTAssertFalse(model.registered)
    }

    @MainActor func testRefusedChangesAndIndependentSystemSettings() async {
        let service = TestLoginItem()
        let item = LaunchAtLogin(service: service)
        service.fail = true
        item.setEnabled(true)
        XCTAssertNotNil(item.error)
        XCTAssertFalse(item.registered)
        service.status = .enabled
        item.refresh()
        XCTAssertNil(item.error)
        item.setEnabled(false)
        XCTAssertTrue(item.registered)
        XCTAssertNotNil(item.error)
        service.status = .notRegistered
        item.refresh()
        XCTAssertFalse(item.registered)
        XCTAssertNil(item.error)
    }
}

/// A controllable, serial backlight. This driver never resolves a real display.
@MainActor
final class StreamProbe: BacklightDriver {
    var levels = [Display.Identity: Backlight]()
    var starts = [Display.Identity]()
    var writes = [(Display.Identity, UInt16)]()
    var times = [ContinuousClock.Instant]()
    var confirmations = 0
    var cancellations = 0
    var held = false
    var holdReadback = false
    var errorOnReadback = false
    var errorOnWrite = false
    var method = BrightnessReading.Method.ddc
    var spacing: Duration = .zero
    var active = 0
    var peak = 0

    init(_ screens: [Display], current: UInt16 = 60, maximum: UInt16 = 100) {
        for screen in screens { levels[screen.id] = .init(current: current, maximum: maximum) }
    }
    func read(_ screen: Display) async throws -> BrightnessReading {
        guard let value = levels[screen.id] else { throw BrightnessError.noReply }
        return .init(display: screen.id, port: UInt64(screen.id.number), level: value, method: method)
    }
    func set(_ percent: Double, on screen: Display, expecting previous: BrightnessReading,
             limits: BrightnessRange) async throws -> BrightnessReading {
        XCTFail("A drag should use the streaming path")
        throw BrightnessError.changed
    }
    func startStream(on screen: Display, expecting previous: BrightnessReading,
                     limits: BrightnessRange) async throws -> BacklightStream {
        guard try await read(screen) == previous else { throw BrightnessError.changed }
        starts.append(screen.id)
        return Transaction(owner: self, screen: screen, limits: limits)
    }

    @MainActor final class Transaction: BacklightStream {
        let owner: StreamProbe
        let screen: Display
        let limits: BrightnessRange
        var spacing: Duration { owner.spacing }
        init(owner: StreamProbe, screen: Display, limits: BrightnessRange) {
            self.owner = owner
            self.screen = screen
            self.limits = limits
        }
        func send(_ percent: Double) async throws {
            owner.active += 1
            owner.peak = max(owner.peak, owner.active)
            defer { owner.active -= 1 }
            let id = screen.id
            guard let value = owner.levels[id], let step = value.value(at: percent, within: limits)
                else { throw BrightnessError.range }
            owner.writes.append((id,step))
            owner.times.append(.now)
            while owner.held { try await Task.sleep(for: .milliseconds(2)) }
            try Task.checkCancellation()
            guard !owner.errorOnWrite else { throw BrightnessError.noReply }
            owner.levels[id] = Backlight(current: step, maximum: value.maximum)
        }
        func confirm() async throws -> BrightnessReading {
            owner.confirmations += 1
            while owner.holdReadback { try await Task.sleep(for: .milliseconds(2)) }
            if owner.errorOnReadback { throw BrightnessError.unconfirmed }
            return try await owner.read(screen)
        }
        func cancel() async { owner.cancellations += 1 }
    }
}

final class BetaThreeStreamingTests: XCTestCase {
    @MainActor private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<350 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(3))
        }
        XCTFail("Timed out waiting for the software backlight", file: file, line: line)
    }

    @MainActor func testCoalescesWhileBusySendsLastValueAndSavesOnlyAfterVerification() async throws {
        let a = testMonitor(780_101)
        let h = StreamProbe([a])
        let p = DisplayPreferences(nil)
        p.register([a])
        let center = DisplayBrightness(driver: h, preferences: p, live: true)
        center.synchronize([a])
        await center.probe(a.id)?.value
        let initial = try XCTUnwrap(center[a.id].reading)
        h.held = true
        h.spacing = .milliseconds(20)
        XCTAssertTrue(center.slide(42, expecting: initial, release: false))
        try await waitUntil { h.writes.count == 1 }
        XCTAssertEqual(h.writes.map(\.1), [42])
        XCTAssertNil(p.saved(a))
        for level in 43...100 { XCTAssertTrue(center.slide(Double(level), expecting: initial, release: false)) }
        for level in (18...99).reversed() { XCTAssertTrue(center.slide(Double(level), expecting: initial, release: false)) }
        h.held = false
        try await waitUntil { h.writes.count >= 2 }
        XCTAssertEqual(h.writes.map(\.1), [42,18])
        XCTAssertNil(p.saved(a))
        XCTAssertTrue(center.isSliding)
        XCTAssertFalse(center[a.id].checking)
        XCTAssertNil(center.probe(a.id, force: true))
        h.holdReadback = true
        XCTAssertTrue(center.slide(77.6, expecting: initial, release: true))
        try await waitUntil { h.confirmations == 1 }
        XCTAssertEqual(h.writes.map(\.1), [42,18,78])
        XCTAssertNil(p.saved(a))
        XCTAssertEqual(h.peak, 1)
        XCTAssertEqual(h.starts, [a.id])
        h.holdReadback = false
        try await waitUntil { !center.isSliding }
        XCTAssertEqual(p.saved(a)?.brightness, 78)
        XCTAssertEqual(center[a.id].reading?.level.current, 78)
        for (before, after) in zip(h.times, h.times.dropFirst()) {
            XCTAssertGreaterThanOrEqual(after - before, .milliseconds(19))
        }
        XCTAssertFalse(center.slide(22, expecting: initial, release: true))
    }

    @MainActor func testRapidSecondReleaseDuringReadbackStartsFromVerifiedLevel() async throws {
        let a = testMonitor(780_102)
        let h = StreamProbe([a])
        let center = DisplayBrightness(driver: h, preferences: DisplayPreferences(nil), live: true)
        center.synchronize([a])
        await center.probe(a.id)?.value
        let first = try XCTUnwrap(center[a.id].reading)
        h.holdReadback = true
        XCTAssertTrue(center.slide(83, expecting: first, release: true))
        try await waitUntil { h.confirmations == 1 }
        XCTAssertTrue(center.slide(11, expecting: first, release: true))
        h.holdReadback = false
        try await waitUntil { !center.isSliding }
        XCTAssertEqual(h.writes.map(\.1), [83,11])
        XCTAssertEqual(h.confirmations, 2)
        XCTAssertEqual(center[a.id].reading?.level.current, 11)
        XCTAssertNil(center[a.id].error)
    }

    @MainActor func testChangesAndDisconnectCancelWorkBeforeWritingAnotherDevice() async throws {
        let a = testMonitor(780_103), b = testMonitor(780_103, serial: 23)
        let h = StreamProbe([a,b])
        let center = DisplayBrightness(driver: h, preferences: DisplayPreferences(nil), live: true)
        center.synchronize([a])
        await center.probe(a.id)?.value
        let original = try XCTUnwrap(center[a.id].reading)
        h.held = true
        XCTAssertTrue(center.slide(90, expecting: original, release: false))
        try await waitUntil { h.active == 1 }
        XCTAssertTrue(center.slide(20, expecting: original, release: true))
        center.synchronize([b])
        await center.probe(b.id)?.value
        try await waitUntil { h.cancellations == 1 }
        XCTAssertEqual(h.writes.map(\.0), [a.id])
        XCTAssertEqual(h.levels[b.id]?.current, 60)
        XCTAssertNil(center[a.id].reading)
        XCTAssertFalse(center.slide(44, expecting: original, release: true))
        XCTAssertEqual(center[b.id].reading?.level.current, 60)
        XCTAssertFalse(center.isSliding)
    }

    @MainActor func testCoarseLevelsAndCapsDoNotSendDuplicateSteps() async throws {
        let a = testMonitor(780_104)
        let h = StreamProbe([a], current: 4, maximum: 10)
        let p = DisplayPreferences(nil)
        p.register([a])
        p.setLimits(.init(lower: 22, upper: 76), external: try XCTUnwrap(p.record(a)?.id))
        let center = DisplayBrightness(driver: h, preferences: p, live: true)
        center.synchronize([a])
        await center.probe(a.id)?.value
        let initial = try XCTUnwrap(center[a.id].reading)
        XCTAssertTrue(center.slide(42, expecting: initial, release: false))
        XCTAssertFalse(center.isSliding)
        XCTAssertTrue(center.slide(97, expecting: initial, release: false))
        try await waitUntil { h.writes.count == 1 }
        for value in 72...99 { _ = center.slide(Double(value), expecting: initial, release: false) }
        XCTAssertTrue(center.slide(100, expecting: initial, release: true))
        try await waitUntil { !center.isSliding }
        XCTAssertEqual(h.writes.map(\.1), [7])
        XCTAssertEqual(p.saved(a)?.brightness, 70)
        let next = try XCTUnwrap(center[a.id].reading)
        XCTAssertTrue(center.slide(-10, expecting: next, release: true))
        try await waitUntil { !center.isSliding }
        XCTAssertEqual(h.writes.map(\.1), [7,3])
    }

    @MainActor func testFailureLeavesPreviousProfileUntouchedAndReadsActualLevel() async throws {
        let a = testMonitor(780_105)
        let h = StreamProbe([a])
        let p = DisplayPreferences(nil)
        p.register([a])
        p.save(a) { $0.brightness = 60 }
        let center = DisplayBrightness(driver: h, preferences: p, live: true)
        center.synchronize([a])
        await center.probe(a.id)?.value
        let initial = try XCTUnwrap(center[a.id].reading)
        h.errorOnReadback = true
        XCTAssertTrue(center.slide(89, expecting: initial, release: true))
        try await waitUntil { !center.isSliding }
        XCTAssertEqual(p.saved(a)?.brightness, 60)
        XCTAssertEqual(center[a.id].reading?.level.current, 89)
        XCTAssertNotNil(center[a.id].error)
        XCTAssertEqual(h.writes.count, 1)
        h.errorOnReadback = false
        h.errorOnWrite = true
        let latest = try XCTUnwrap(center[a.id].reading)
        XCTAssertTrue(center.slide(52, expecting: latest, release: true))
        try await waitUntil { !center.isSliding }
        XCTAssertEqual(center[a.id].reading?.level.current, 89)
        XCTAssertEqual(h.writes.count, 2)
        XCTAssertEqual(h.confirmations, 1)
        XCTAssertEqual(p.saved(a)?.brightness, 60)
    }

    func testDDCSpacingIsBoundedAndRecoversAfterSlowMonitor() {
        var timing = DDCWritePacing()
        XCTAssertEqual(timing.spacing, .milliseconds(50))
        timing.noteSlowMonitor()
        XCTAssertGreaterThan(timing.spacing, .milliseconds(50))
        for _ in 0..<20 { timing.noteSlowMonitor() }
        XCTAssertEqual(timing.spacing, .milliseconds(250))
        for _ in 0..<100 { timing.noteSuccess() }
        XCTAssertEqual(timing.spacing, .milliseconds(50))
    }
}

final class BetaThreeDiagramTests: XCTestCase {
    func testLidsProjectAboveTheHingeWithoutDistortingTheDeck() throws {
        for id in ["MacBookAir10,1", "Mac14,2", "Mac17,4", "MacBookPro17,1",
                   "Mac18,1", "MacBookPro18,2", "Mac17,5"] {
            let mac = MacProfile.identify(id)
            let design = try XCTUnwrap(NotebookGeometry(mac: mac))
            let lid = design.lid
            let left = design.project(CGPoint(x: lid.minX, y: lid.minY))
            let hinge = design.project(CGPoint(x: lid.minX, y: lid.maxY))
            let farRight = design.project(CGPoint(x: lid.maxX, y: lid.minY))
            let box = design.projected(Path(lid)).boundingRect
            var contours = 0
            design.lidOutline.forEach { if case .closeSubpath = $0 { contours += 1 } }
            XCTAssertEqual(contours, 1, id)
            XCTAssertTrue(box.contains(design.lidOutline.boundingRect.insetBy(dx: 0.01, dy: 0.01)), id)
            XCTAssertEqual(hinge.x, design.deck.minX, accuracy: 0.01, id)
            XCTAssertEqual(hinge.y, design.hingeY, accuracy: 0.01, id)
            XCTAssertLessThan(left.x, hinge.x, id)
            XCTAssertGreaterThan(farRight.x, design.deck.maxX, id)
            XCTAssertTrue((0.5...0.65).contains(box.height / design.deck.height), id)
            XCTAssertEqual(left.y, farRight.y, accuracy: 0.01)
            XCTAssertGreaterThan(box.minY, 2)
            XCTAssertTrue(CGRect(origin: .zero, size: design.size).contains(box))
            XCTAssertTrue(box.contains(design.projected(Path(design.panel)).boundingRect))
        }
    }

    func testDesktopProfilesMapEverySocketToTheIntendedFace() throws {
        let iMacs = ["iMac21,1", "iMac21,2", "Mac15,4", "Mac15,5", "Mac16,2",
                     "Mac16,3", "Mac18,2", "Mac18,3", "Mac18,4"]
        let minis = ["Macmini9,1", "Mac14,3", "Mac14,12", "Mac16,10", "Mac16,11", "Mac17,16", "Mac18,5"]
        let maxes = ["Mac13,1", "Mac14,13", "Mac16,9", "Mac17,14"]
        let ultras = ["Mac13,2", "Mac14,14", "Mac15,14", "Mac17,15"]
        for id in iMacs + minis + maxes + ultras {
            let mac = MacProfile.identify(id)
            XCTAssertFalse(mac.sockets.isEmpty, id)
            if iMacs.contains(id) {
                XCTAssertEqual(mac.body, .iMac, id)
                XCTAssertEqual(DeviceDrawing.diagramSize(mac), IMacTopView.size)
                XCTAssertLessThan(IMacTopView.bezel.height, IMacTopView.bezel.width * 0.05)
                for socket in mac.sockets {
                    let anchor = DeviceDrawing.anchor(socket, mac: mac)
                    XCTAssertEqual(socket.side, .rear)
                    XCTAssertEqual(anchor.y, IMacTopView.bezel.minY, id)
                    XCTAssertTrue(IMacTopView.bezel.contains(anchor))
                }
            } else if minis.contains(id) {
                XCTAssertTrue([.mini, .miniWide].contains(mac.body))
                XCTAssertTrue(mac.sockets.allSatisfy { $0.side == .rear })
                XCTAssertEqual(mac.sockets.filter { $0.type.isHDMI }.count, 1)
            } else {
                XCTAssertEqual(mac.body, .studio)
                XCTAssertEqual(mac.sockets.filter { $0.side == .rear }.count, 5)
                XCTAssertEqual(mac.sockets.filter { $0.side == .front }.count, ultras.contains(id) ? 2 : 0)
            }
            for size in [CGSize(width: 420, height: 235), CGSize(width: 735, height: 492)] {
                let map = ConnectionMap(size: size, profile: mac, screens: [])
                for port in mac.sockets {
                    let point = try XCTUnwrap(map.sockets[port.id])
                    XCTAssertEqual(map.part(at: point), .port(port.id), id)
                }
            }
        }
    }
}

final class BetaThreeIndicatorTests: XCTestCase {
    func testRightCornerRespectsGlobalCoordinatesMenuBarAndNotch() {
        let visible = CGRect(x: -2560, y: -40, width: 2560, height: 1416)
        let frame = BrightnessHUDLayout.frame(in: visible, safeTop: 1400)
        XCTAssertEqual(frame.maxX, -24)
        XCTAssertEqual(frame.maxY, visible.maxY - 6)
        XCTAssertEqual(frame.size, BrightnessHUDLayout.size)
        let full = CGRect(x: 0, y: 0, width: 1512, height: 982)
        XCTAssertEqual(BrightnessHUDLayout.frame(in: full, safeTop: 944).maxY, 938)
        let tiny = CGRect(x: -100, y: -30, width: 100, height: 30)
        XCTAssertTrue(tiny.contains(BrightnessHUDLayout.frame(in: tiny, safeTop: 0)))
        XCTAssertEqual(BrightnessHUDLayout.filledSegments(81.25), 13)
        XCTAssertEqual(BrightnessHUDLayout.filledSegments(103), 16)
        XCTAssertEqual(BrightnessHUDLayout.filledSegments(3.125), 0.5)
        XCTAssertEqual(BrightnessHUDLayout.filledSegments(-5), 0)
    }

    @MainActor func testOptionalExternalNamesPersistWithoutReconfiguringKeys() throws {
        let domain = "local.mdisplay.overlay." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let p = DisplayPreferences(defaults)
        p.route = .sync
        XCTAssertTrue(DisplayPreferences(defaults).showIndicatorNames)
        var changes = 0
        p.onKeyConfigurationChanged = { changes += 1 }
        p.showIndicatorNames = false
        XCTAssertEqual(changes, 0)
        XCTAssertFalse(DisplayPreferences(defaults).showIndicatorNames)
        XCTAssertEqual(DisplayPreferences(defaults).route, .sync)
    }

    @MainActor func testIndicatorPresentation() async throws {
        let size = BrightnessHUDLayout.size
        let canvas = VStack(spacing: 18) {
            BrightnessIndicator(level: 81.25)
                .frame(width: size.width, height: size.height)
            BrightnessIndicator(name: "4K monitor", level: 63.5)
                .frame(width: size.width, height: size.height)
            BrightnessIndicator(level: 50, interactive: true)
                .frame(width: size.width, height: size.height)
            BrightnessIndicator(name: "4K monitor", level: 33, interactive: true, dragging: true)
                .frame(width: size.width, height: size.height)
        }
        .padding(28)
        .background(LinearGradient(colors: [.init(red: 0.27, green: 0.40, blue: 0.67),
                                            .init(red: 0.80, green: 0.73, blue: 0.87),
                                            .init(red: 0.31, green: 0.54, blue: 0.83)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        let renderer = ImageRenderer(content: canvas.environment(\.colorScheme, .dark))
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.nsImage)
        XCTAssertEqual(image.size.width, size.width + 56, accuracy: 1)
        XCTAssertEqual(image.size.height, size.height * 4 + 110, accuracy: 1)
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
        let rgb = try XCTUnwrap(bitmap.converting(to: .sRGB, renderingIntent: .default))
        let png = try XCTUnwrap(rgb.representation(using: .png, properties: [:]))
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = "Brightness HUD"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

extension BetaThreeStreamingTests {
    @MainActor func testLiveDraggingInPictureAndMenuBeforeRelease() async throws {
        let screen = testMonitor(780_118)
        let backend = FakeDisplays()
        backend.screens = [screen]
        let probe = StreamProbe([screen])
        probe.spacing = .milliseconds(50)
        let store = DisplayStore(live: backend, observe: false, backlight: probe)
        store.select(screen.id)
        await store.levels.probe(screen.id)?.value
        let host = NSHostingView(rootView: VStack {
            BrightnessControl(store: store, display: screen).frame(width: 430)
            QuickPanel(store: store)
        })
        let frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        host.frame = frame
        window.contentView = host
        func update() {
            window.displayIfNeeded()
            host.layoutSubtreeIfNeeded()
        }
        func sliders(_ root: NSView) -> [BacklightSlider] {
            if let control = root as? BacklightSlider { return [control] }
            return root.subviews.flatMap(sliders)
        }
        try await Task.sleep(for: .milliseconds(160))
        update()
        let controls = sliders(host).sorted { $0.bounds.width > $1.bounds.width }
        XCTAssertEqual(controls.count, 2)
        let picture = try XCTUnwrap(controls.first), quick = try XCTUnwrap(controls.last)
        XCTAssertGreaterThan(picture.bounds.width, quick.bounds.width)
        XCTAssertTrue(probe.writes.isEmpty)
        for (index, control) in controls.enumerated() {
            let count = probe.writes.count
            let cell = try XCTUnwrap(control.cell as? NSSliderCell)
            control.beginSlide(at: cell.knobRect(flipped: control.isFlipped).midX)
            XCTAssertTrue(control.trackingBrightness)
            control.moveSlide(to: control.bounds.width * (index == 0 ? 0.75 : 0.40))
            try await waitUntil { probe.writes.count > count }
            try await Task.sleep(for: .milliseconds(70))
            update()
            XCTAssertTrue(control.trackingBrightness)
            XCTAssertTrue(control.isEnabled)
            XCTAssertTrue(store.levels.isSliding(screen.id))
            XCTAssertEqual(probe.confirmations, index)
            XCTAssertEqual(probe.writes.last?.0, screen.id)
            XCTAssertEqual(probe.writes.last?.1, UInt16(control.doubleValue.rounded()))
            let other = index == 0 ? quick : picture
            XCTAssertEqual(other.doubleValue, control.doubleValue, accuracy: 1)
            let target: UInt16 = index == 0 ? 100 : 0
            control.moveSlide(to: index == 0 ? control.bounds.maxX + 60 : control.bounds.minX - 60)
            try await waitUntil { probe.writes.last?.1 == target }
            XCTAssertEqual(probe.confirmations, index)
            control.endSlide()
            try await waitUntil { !store.levels.isSliding }
            try await Task.sleep(for: .milliseconds(45))
            update()
            XCTAssertEqual(probe.confirmations, index + 1)
            XCTAssertEqual(store.levels[screen.id].reading?.level.current, target)
            XCTAssertEqual(store.preferences.saved(screen)?.brightness, Double(target))
            XCTAssertFalse(control.trackingBrightness)
            XCTAssertEqual(picture.doubleValue, Double(target))
            XCTAssertEqual(quick.doubleValue, Double(target))
        }
        XCTAssertEqual(probe.peak, 1)
        XCTAssertTrue(backend.writes.isEmpty)
    }

    @MainActor func testQuittingWaitsForTheLastInFlightLevel() async throws {
        let screen = testMonitor(780_119)
        let backend = FakeDisplays()
        backend.screens = [screen]
        let probe = StreamProbe([screen])
        let store = DisplayStore(live: backend, observe: false, backlight: probe)
        await store.levels.probe(screen.id)?.value
        let reading = try XCTUnwrap(store.levels[screen.id].reading)
        probe.held = true
        XCTAssertTrue(store.slideBrightness(43, expecting: reading, release: false))
        try await waitUntil { probe.active == 1 }
        XCTAssertTrue(store.slideBrightness(83, expecting: reading, release: false))
        var completed = false
        XCTAssertTrue(store.prepareToQuit { completed = true })
        XCTAssertFalse(completed)
        XCTAssertFalse(store.slideBrightness(3, expecting: reading, release: false))
        probe.held = false
        try await waitUntil { completed }
        XCTAssertEqual(probe.writes.map(\.1), [43, 83])
        XCTAssertEqual(probe.confirmations, 1)
        XCTAssertEqual(store.preferences.saved(screen)?.brightness, 83)
    }
}

extension BetaThreeIndicatorTests {
    @MainActor func testPanelsUseEachAttachedScreenAndReuseTheirContentWithoutTakingFocus() async throws {
        let screens = NSScreen.screens
        if screens.isEmpty { throw XCTSkip("A WindowServer session is required") }
        var panels: [NSPanel] = []
        // Inspect actual panel geometry without presenting any windows.
        let hud = LevelHUD(preferences: DisplayPreferences(nil), present: { panels.append($0) })
        let keyWindow = NSApp?.keyWindow
        for screen in screens {
            let number = try XCTUnwrap(screen.deviceDescription[.init("NSScreenNumber")] as? NSNumber)
            let expected = BrightnessHUDLayout.frame(in: screen.visibleFrame,
                                                      safeTop: screen.frame.maxY - screen.safeAreaInsets.top)
            hud.show(name: "Test monitor", value: 18, display: number.uint32Value)
            let panel = try XCTUnwrap(panels.last)
            let host = try XCTUnwrap(panel.contentView)
            XCTAssertEqual(panel.frame, expected)
            XCTAssertEqual(host.bounds.size, expected.size)
            XCTAssertTrue(panel.ignoresMouseEvents)
            XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
            XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
            XCTAssertFalse(panel.isVisible)
            XCTAssertFalse(panel.isOpaque)
            hud.show(name: "Test monitor", value: 78, display: number.uint32Value)
            XCTAssertTrue(panel === panels.last)
            XCTAssertTrue(host === panels.last?.contentView)
        }
        XCTAssertEqual(Set(panels.map(ObjectIdentifier.init)).count, screens.count)
        XCTAssertTrue(NSApp?.keyWindow === keyWindow)
    }
}

extension BetaThreeStreamingTests {
    @MainActor func testNewConnectionWaitsForASeparateDisplaysLiveDrag() async throws {
        let a = testMonitor(780_120), b = testMonitor(780_121, serial: 712)
        let backend = FakeDisplays()
        backend.screens = [a]
        let probe = StreamProbe([a,b])
        let store = DisplayStore(live: backend, observe: false, backlight: probe, setupDelay: .milliseconds(12))
        await store.levels.probe(a.id)?.value
        let reading = try XCTUnwrap(store.levels[a.id].reading)
        XCTAssertTrue(store.slideBrightness(50, expecting: reading, release: false))
        try await waitUntil { probe.writes.count == 1 }
        backend.screens.append(b)
        store.refresh()
        try await Task.sleep(for: .milliseconds(75))
        XCTAssertNil(store.preview)
        XCTAssertTrue(backend.writes.isEmpty)
        XCTAssertTrue(store.slideBrightness(71, expecting: reading, release: true))
        try await waitUntil { store.preview != nil }
        XCTAssertEqual(store.preview?.id, b.id)
        XCTAssertEqual(probe.writes.map(\.0), [a.id, a.id])
        XCTAssertEqual(store.preferences.saved(a)?.brightness, 71)
        XCTAssertEqual(backend.writes, [b.id])
        store.revert()
    }
}

final class BetaThreeReadOnlyTests: XCTestCase {
    /// Exercise discovery and the connection checks before the first write.
    /// Unsupported backlights and screens in flux are valid environments.
    /// Never send a level, install a keyboard tap or register a login item.
    @MainActor func testReadOnlyBacklightDiscoveryAndStreamPreparation() async throws {
        let screens = try MacDisplays().scan()
        let driver = LiveBacklight(monitor: MonitorHardware())
        for screen in screens where DisplayBrightness.restriction(screen, in: screens) == nil {
            let kind = screen.builtIn ? "built-in" : "external"
            do {
                let value = try await driver.read(screen)
                XCTAssertEqual(value.display, screen.id)
                XCTAssertFalse(screen.id.simulated)
                XCTAssertGreaterThan(value.level.maximum, 0)
                XCTAssertLessThanOrEqual(value.level.current, value.level.maximum)
                let stream = try await driver.startStream(on: screen, expecting: value, limits: .init())
                let spacing = stream.spacing
                await stream.cancel()
                XCTAssertGreaterThan(spacing, .zero)
                if value.method == .ddc { XCTAssertGreaterThanOrEqual(spacing, .milliseconds(50)) }
                let after = try await driver.read(screen)
                XCTAssertEqual(after.port, value.port)
                XCTAssertEqual(after.method, value.method)
                XCTAssertEqual(after.level.maximum, value.level.maximum)
                print("Read-only backlight preparation \(kind), \(value.method), interval \(spacing), same reading \(after.level == value.level)")
            } catch {
                print("Read-only backlight unavailable for \(kind) — \(error.localizedDescription)")
            }
        }
    }
}

extension BetaThreeLoginTests {
    @MainActor func testSettingsWithStartupControlFitsMinimumAndRegularWindows() async throws {
        let backend = FakeDisplays()
        let screen = testMonitor(780_140)
        let builtIn = testMonitor(780_141, serial: 10)
        backend.screens = [
            Display(id: builtIn.id, name: "Built-in Retina Display", builtIn: true,
                    current: builtIn.current, modes: builtIn.modes),
            Display(id: screen.id, name: "4K monitor", current: screen.current, modes: screen.modes)
        ]
        let store = DisplayStore(live: backend, observe: false)
        store.showSettings()
        for size in [CGSize(width: 710, height: 480), CGSize(width: 945, height: 735)] {
            let host = NSHostingView(rootView: ContentView(store: store)
                .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .light))
            let frame = CGRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.appearance = NSAppearance(named: .aqua)
            host.frame = frame
            window.contentView = host
            try await Task.sleep(for: .milliseconds(175))
            window.displayIfNeeded()
            host.layoutSubtreeIfNeeded()
            XCTAssertTrue(store.showingSettings)
            XCTAssertFalse(store.keys.enabled)
            XCTAssertTrue(backend.writes.isEmpty)
            XCTAssertLessThanOrEqual(host.fittingSize.width, size.width + 1)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
            attachment.name = size.width == 710 ? "Settings Small" : "Settings Page"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}

extension BetaThreeStreamingTests {
    @MainActor func testSustainedDragCoalescesInputAtEachDriverCadence() async throws {
        for rate in [20, 120] {
            var screen = testMonitor(780_181)
            screen.builtIn = rate == 120
            let probe = StreamProbe([screen], current: 0, maximum: screen.builtIn ? 10_000 : 100)
            probe.method = screen.builtIn ? .system : .ddc
            probe.spacing = screen.builtIn ? .seconds(1.0 / 120.0) : DDCWritePacing().spacing
            let center = DisplayBrightness(driver: probe, preferences: DisplayPreferences(nil), live: true)
            center.synchronize([screen])
            await center.probe(screen.id)?.value
            let initial = try XCTUnwrap(center[screen.id].reading)
            // More than 300 pointer positions per second on a responsive machine.
            for step in 1...240 {
                XCTAssertTrue(center.slide(Double(step) * 0.4, expecting: initial, release: false))
                try await Task.sleep(for: .milliseconds(2))
            }
            XCTAssertEqual(probe.confirmations, 0)
            XCTAssertGreaterThan(probe.writes.count, 2)
            XCTAssertTrue(center.slide(97, expecting: initial, release: true))
            try await waitUntil { !center.isSliding }
            XCTAssertEqual(probe.confirmations, 1)
            XCTAssertEqual(probe.peak, 1)
            XCTAssertEqual(probe.writes.last?.1, initial.level.value(at: 97))
            XCTAssertEqual(center[screen.id].reading?.level.percent, 97)
            XCTAssertEqual(probe.writes.map(\.1), Array(Set(probe.writes.map(\.1))).sorted())
            let start = try XCTUnwrap(probe.times.first), end = try XCTUnwrap(probe.times.last)
            let duration = (end - start).components
            let seconds = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
            let observed = Double(probe.times.count - 1) / seconds
            // Use the target as a ceiling, not a requirement on a busy CI machine.
            XCTAssertLessThanOrEqual(observed, Double(rate) * 1.02)
            print("Simulated \(rate) Hz drag, \(probe.writes.count) distinct levels, \(String(format: "%.1f", observed)) transfers/s, confirmed at 97%")
        }
    }
}
