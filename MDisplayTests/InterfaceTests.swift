import SwiftUI
import XCTest

final class InterfaceTests: XCTestCase {
    @MainActor func testReselectingCurrentDisplayDoesNotDiscardEdits() throws {
        let hardware = BetaFiveDisplays()
        hardware.attachPanel()
        let store = betaFiveStore(hardware)
        let id = hardware.screen.id
        store.stageAppearance(rotation: .right, on: id)
        XCTAssertTrue(store.hasOutputEdits)
        store.navigate(to: .display(id))
        store.navigate(to: nil)
        store.navigate(to: .display(.init(number: 999_999, simulated: true)))
        XCTAssertEqual(store.destination, .display(id))
        XCTAssertEqual(store.pendingOutput?.after.rotation, .right)
        for destination in [DisplayDestination.settings, .overview] {
            store.navigate(to: destination)
            XCTAssertEqual(store.destination, destination)
            store.navigate(to: .display(id))
            XCTAssertEqual(store.pendingOutput?.after.rotation, .right)
        }
        store.discardEdits()
        store.navigate(to: .settings)
        XCTAssertEqual(store.destination, .settings)
        store.navigate(to: .overview)
        XCTAssertEqual(store.destination, .overview)
        let panel = try XCTUnwrap(hardware.peers.first)
        store.navigate(to: .display(panel.id))
        XCTAssertEqual(store.selected?.id, panel.id)
        XCTAssertEqual(store.destination, .display(panel.id))
        XCTAssertTrue(hardware.writes.isEmpty)
    }

    @MainActor func testMenuNavigationRespectsPreviewLock() throws {
        let store = fixtureStore(includePanel: true, clock: { 1 })
        let first = try XCTUnwrap(store.displays.first)
        let panel = try XCTUnwrap(store.displays.last)
        store.navigate(to: .display(first.id))
        store.tryMode()
        XCTAssertNotNil(store.preview)
        XCTAssertFalse(store.canGoBack)
        store.travel(forward: false)
        XCTAssertEqual(store.destination, .display(first.id))
        for target in [DisplayDestination.overview, .settings, .display(panel.id)] {
            store.navigate(to: target)
            XCTAssertEqual(store.destination, .display(first.id))
        }
        store.revert()
        XCTAssertNil(store.preview)
    }

    @MainActor func testNavigationCannotDiscardAnOpenArrangement() throws {
        let hardware = BetaFiveDisplays()
        hardware.attachPanel()
        let store = betaFiveStore(hardware)
        store.navigate(to: .overview)
        store.openArrangement()
        let session = try XCTUnwrap(store.arrangementSession)
        XCTAssertFalse(store.canNavigate)
        XCTAssertFalse(store.canGoBack)
        store.travel(forward: false)
        store.navigate(to: .settings)
        store.navigate(to: .display(hardware.screen.id))
        XCTAssertEqual(store.destination, .overview)
        XCTAssertEqual(store.arrangementSession?.id, session.id)
        store.arrangementSession = nil
        store.arrangementDismissed()
        XCTAssertTrue(store.canNavigate)
        XCTAssertTrue(hardware.writes.isEmpty)
    }

    func testMatchingNamesUseStableOrdinalsAndReportConnectionState() {
        let a = Display(id: .init(number: 901_003, simulated: true), name: "Studio", modes: [])
        var b = Display(id: .init(number: 901_008, simulated: true), name: "Studio", modes: [])
        XCTAssertEqual(a.navigationName(in: [b, a]), "Studio (1)")
        XCTAssertEqual(b.navigationName(in: [a, b]), "Studio (2)")
        XCTAssertEqual(a.navigationName(in: [a]), "Studio")
        let mac = MacProfile.identify("Mac14,2")
        b.inactive = true
        XCTAssertEqual(b.navigationSummary(on: mac), "Inactive")
        b.mirrored = true
        XCTAssertEqual(b.navigationSummary(on: mac), "Mirrored")
    }

    func testCalibrationEndpointsNeverCrossEvenAtTheExtremes() {
        let lower = RangeEditor.Handle.low
        let upper = RangeEditor.Handle.high
        for range in [BrightnessRange(lower: 0, upper: 1), BrightnessRange(lower: 49, upper: 50),
                      BrightnessRange(lower: 99, upper: 100)] {
            XCTAssertEqual(lower.moving(to: 101, in: range), range)
            XCTAssertEqual(upper.moving(to: -5, in: range), range)
            XCTAssertEqual(lower.moving(to: .nan, in: range), range)
            XCTAssertEqual(lower.moving(to: -2, in: range).lower, 0)
            XCTAssertEqual(upper.moving(to: 121, in: range).upper, 100)
        }
        XCTAssertEqual(upper.moving(to: 73.8, in: .init()).upper, 74)
        XCTAssertEqual(lower.moving(to: 16.1, in: .init()).lower, 16)
    }

    @MainActor func testBrightnessIndicatorNameIsLegibleOnWhiteAndBlack() throws {
        let size = BrightnessHUDLayout.size
        for background in [Color.white, .black] {
            let view = BrightnessIndicator(name: "4K monitor", level: 65)
                .frame(width: size.width, height: size.height)
                .background(background)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            func luminance(_ x: Int, _ y: Int) throws -> CGFloat {
                let color = try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                func linear(_ v: CGFloat) -> CGFloat {
                    v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
                }
                return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent)
                       + 0.0722 * linear(color.blueComponent)
            }
            // Compare the name's solid strokes with the empty space alongside
            // it. Exclude the sun, the indicator rail and the capsule outline.
            var ink: CGFloat = 0
            for y in 30..<56 {
                for x in 104..<240 { ink = max(ink, try luminance(x, y)) }
            }
            let surface = try luminance(390, 41)
            XCTAssertGreaterThanOrEqual((ink + 0.05) / (surface + 0.05), 4.5)
        }
    }

    func testSocketTargetsRemainUsableInSmallWindows() {
        for model in ["MacBookAir10,1", "Mac14,2", "Mac18,1", "Mac14,8", "Mac13,2", "Mac16,10"] {
            let mac = MacProfile.identify(model)
            for width in [440, 515, 760, 1240] {
                let map = ConnectionMap(size: CGSize(width: width, height: 264), profile: mac, screens: [])
                if let g = NotebookGeometry(mac: mac) {
                    let rear = map.computer.minY + map.computer.height * g.deck.minY / g.size.height
                    for port in mac.sockets {
                        XCTAssertGreaterThanOrEqual(map.portBounds(port).minY, rear - 0.01)
                    }
                }
                for (id, center) in map.sockets {
                    XCTAssertTrue((20...28).contains(map.portTarget(id)))
                    XCTAssertEqual(map.part(at: center), .port(id))
                }
            }
        }
    }
}

extension BetaFourLayoutTests {
    @MainActor func testInterfaceWithLongNamesAndNarrowRanges() async throws {
        let hardware = BetaFiveDisplays(name: "External UltraWide Studio Monitor · USB-C DisplayPort")
        hardware.attachPanel()
        let store = betaFiveStore(hardware)
        let small = CGSize(width: 710, height: 480)
        try await render(ContentView(store: store).dynamicTypeSize(.accessibility5)
            .environment(\.legibilityWeight, .bold), size: small, title: "Long Name Output", scheme: .dark)
        store.showOverview()
        try await render(ContentView(store: store), size: small, title: "Compact Map")
        let limits = RangeEditor(title: hardware.screen.name, bounds: .constant(.init(lower: 49, upper: 50)))
            .displayGroup().padding(16).frame(width: 410)
        let size = NSHostingView(rootView: limits).fittingSize
        XCTAssertLessThanOrEqual(size.width, 410)
        try await render(limits, size: size, title: "Close Brightness Limits")
        XCTAssertTrue(hardware.writes.isEmpty)
    }

    @MainActor func testDarkMenuBarAndSettings() async throws {
        let hardware = BetaFiveDisplays()
        hardware.attachPanel()
        let store = betaFiveStore(hardware)
        store.preferences.internalLimits = .init(lower: 10, upper: 90)
        let panel = QuickPanel(store: store)
        let size = NSHostingView(rootView: panel).fittingSize
        XCTAssertEqual(size.width, 346, accuracy: 1)
        try await render(panel, size: size, title: "Menu Bar Dark", scheme: .dark)
        store.showSettings()
        try await render(ContentView(store: store), size: .init(width: 945, height: 920),
                         title: "Display Settings", scheme: .dark)
        XCTAssertTrue(hardware.writes.isEmpty)
    }

    @MainActor func testConnectionListShowsAssignedAndUnknownPortsWithoutWrites() async throws {
        let hardware = BetaFiveDisplays()
        hardware.attachPanel()
        hardware.screen.link?.port = nil
        let store = betaFiveStore(hardware)
        store.showOverview()
        let id = hardware.screen.id
        let port = try XCTUnwrap(hardware.computer.sockets.first)
        let compact = CGSize(width: 440, height: 450)
        try await render(Overview(store: store, showingList: .constant(true)), size: compact, title: "Unknown Connection", scheme: .dark)
        store.portAssignments[id] = port.id
        store.cableLabels[id] = "USB-C · 20 Gb/s"
        let size = CGSize(width: 690, height: 590)
        let map = ConnectionMap(size: size, profile: store.computer, screens: store.displays, overrides: store.portAssignments)
        let item = try XCTUnwrap(map.nodes.first { $0.id == id })
        XCTAssertTrue(item.manual)
        XCTAssertEqual(item.port, port)
        let list = Overview(store: store, showingList: .constant(true))
        XCTAssertTrue(list.info(.cable(id), map: map).contains("Your label · USB-C · 20 Gb/s"))
        try await render(list, size: size, title: "Connection List")
        XCTAssertTrue(hardware.writes.isEmpty)
    }
}

extension InterfaceTests {
    @MainActor func testNavigationHistoryBranchesAndSkipsDisconnectedDisplays() throws {
        let hardware = BetaFiveDisplays()
        hardware.attachPanel()
        let store = betaFiveStore(hardware)
        let panel = try XCTUnwrap(hardware.peers.first)
        let id = hardware.screen.id
        store.stageAppearance(rotation: .right, on: id)
        XCTAssertTrue(store.canGoBack)
        store.travel(forward: false)
        XCTAssertEqual(store.destination, .overview)
        XCTAssertFalse(store.canGoBack)
        store.travel(forward: true)
        XCTAssertEqual(store.destination, .display(id))
        XCTAssertEqual(store.pendingOutput?.after.rotation, .right)
        store.navigate(to: .settings)
        store.navigate(to: .settings)
        store.travel(forward: false)
        XCTAssertEqual(store.destination, .display(id))
        XCTAssertTrue(store.canGoForward)
        store.navigate(to: .display(panel.id))
        XCTAssertFalse(store.canGoForward)
        store.navigate(to: .settings)
        hardware.peers.removeAll()
        store.refresh()
        store.travel(forward: false)
        XCTAssertEqual(store.destination, .display(id))
        store.travel(forward: true)
        XCTAssertEqual(store.destination, .settings)
        XCTAssertTrue(hardware.writes.isEmpty)
    }

    func testM6ReferenceDrawingAndClickTargets() throws {
        let mac = MacProfile.identify("Mac18,1")
        let g = try XCTUnwrap(NotebookGeometry(mac: mac))
        XCTAssertEqual(g.panel.width / g.unitsPerMM, 302.4, accuracy: 0.01)
        XCTAssertEqual(g.panel.height / g.unitsPerMM, 196.4, accuracy: 0.01)
        XCTAssertEqual((g.panel.minX - g.lid.minX) / g.unitsPerMM, 5.1, accuracy: 0.01)
        let camera = try XCTUnwrap(g.cameraHousing)
        XCTAssertEqual(camera.midX, g.panel.midX, accuracy: 0.01)
        XCTAssertFalse(g.aperture.contains(.init(x: camera.midX, y: camera.midY)))
        XCTAssertTrue(g.aperture.contains(.init(x: camera.midX, y: camera.maxY + 1)))
        XCTAssertTrue(g.aperture.contains(.init(x: g.panel.minX + 0.2, y: g.panel.maxY - 0.2)))
        XCTAssertNil(NotebookGeometry(mac: .identify("MacBookAir10,1"))?.cameraHousing)
        XCTAssertEqual(mac.sockets.count, 4)
        for size in [CGSize(width: 440, height: 264), CGSize(width: 960, height: 710)] {
            let map = ConnectionMap(size: size, profile: mac, screens: [])
            for port in mac.sockets {
                // Side views in the 14-inch M6 Quick Start Guide, pp. 2–3.
                let left = port.side == .left
                let x: CGFloat = left ? (port.index == 1 ? 118.2968 : 128.8995) : (port.type.isHDMI ? 223.1172 : 209.926)
                let fraction = (left ? x - 85.2713 : 242.9513 - x) / 157.68
                let position = try XCTUnwrap(map.sockets[port.id])
                let y = (position.y - map.computer.minY) * g.size.height / map.computer.height
                XCTAssertEqual((y - g.deck.minY) / g.unitsPerMM, fraction * 221.2, accuracy: 0.015)
                XCTAssertEqual(map.part(at: position), .port(port.id))
                let region = map.portBounds(port)
                XCTAssertTrue(region.contains(position))
                for other in mac.sockets where other.side == port.side && other.id != port.id {
                    XCTAssertFalse(region.insetBy(dx: 0.01, dy: 0.01).intersects(map.portBounds(other)))
                }
            }
        }
    }

    #if DEBUG
    @MainActor func testHiddenSidebarToolbar() async throws {
        let store = betaFiveStore()
        store.navigate(to: .overview)
        try await render(Overview(store: store), size: .init(width: 960, height: 720), title: "M6 Overview")
        let panel = try XCTUnwrap(store.displays.first(where: \.builtIn))
        store.navigate(to: .display(panel.id))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 710, height: 760),
                              styleMask: [.titled, .resizable, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: .aqua)
        window.contentViewController = NSHostingController(rootView: ContentView(hiddenSidebar: store))
        try await Task.sleep(for: .milliseconds(350))
        window.displayIfNeeded()
        let view = try XCTUnwrap(window.contentView?.superview)
        view.layoutSubtreeIfNeeded()
        XCTAssertFalse(window.isVisible)
        let items = try XCTUnwrap(window.toolbar?.visibleItems)
        for label in ["Back", "Forward", "Go To", "Refresh Displays"] {
            XCTAssertTrue(items.contains { $0.label == label }, "\(label) is missing from the collapsed layout")
        }
        try attachImage(of: view, title: "Hidden Sidebar")
    }
    #endif
}

extension InterfaceTests {
    func testDesktopCaseDimensionsAndPortSeparation() throws {
        let faces: [(String, String, CGFloat, CGFloat)] = [
            ("Macmini9,1", "", 197, 35.8), ("Mac14,12", "", 197, 35.8),
            ("Mac18,5", "", 127, 50), ("Mac17,15", "", 197, 95 + 16 + 95),
            ("Mac14,8", "", 218 + 32 + 218, 529), ("Mac14,8", "Rack", 482, 220.2 + 32 + 220.2),
            ("Mac18,4", "", 547 + 10, 130 + 14), ("Mac15,5", "", 547 + 10, 130 + 14)
        ]
        for (model, product, width, height) in faces {
            let mac = MacProfile.identify(model, product: product)
            let design = DeviceDrawing.diagramSize(mac)
            XCTAssertEqual(design.width, width, accuracy: 0.001, model)
            XCTAssertEqual(design.height, height, accuracy: 0.001, model)
            let map = ConnectionMap(size: .init(width: 440, height: 235), profile: mac, screens: [])
            for port in mac.sockets {
                let center = try XCTUnwrap(map.sockets[port.id])
                let button = map.portBounds(port)
                XCTAssertTrue(button.contains(center), model)
                XCTAssertEqual(map.part(at: center), .port(port.id), model)
                for other in mac.sockets where other.id != port.id {
                    XCTAssertFalse(button.insetBy(dx: 0.01, dy: 0.01).intersects(map.portBounds(other)), model)
                }
            }
        }
        for product in ["Tower", "Rack"] {
            let mac = MacProfile.identify("Mac14,8", product: product)
            let row = mac.sockets.filter { $0.side == .rear && !$0.type.isHDMI }
                .map { DeviceDrawing.anchor($0, mac: mac) }
            XCTAssertEqual(row.count, 6)
            for (a, b) in zip(row, row.dropFirst()) {
                XCTAssertEqual(b.x - a.x, product == "Rack" ? 0 : 16.1, accuracy: 0.01)
                XCTAssertEqual(b.y - a.y, product == "Rack" ? 16.1 : 0, accuracy: 0.01)
            }
        }
    }

    @MainActor func testMacAndConnectorSymbolsResolveOnTheHost() {
        let machines = ["Mac18,1", "Mac18,4", "Macmini9,1", "Mac17,15", "Mac14,8", "Mac17,5"]
            .map { MacProfile.identify($0) } + [MacProfile.identify("Mac14,8", product: "Rack")]
        let names = machines.map(\.overviewSymbol) + machines.flatMap { $0.sockets.map(\.type.symbol) }
            + ["chevron.backward", "chevron.forward", "list.bullet", "arrow.clockwise"]
        for name in Set(names) {
            XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), name)
        }
    }
}

extension InterfaceTests {
    @MainActor func testLowerBezelReachesBothEndsOfTheDeck() throws {
        for model in ["Mac18,1", "MacBookPro18,2", "MacBookPro17,1", "MacBookAir10,1", "Mac14,2", "Mac17,4", "Mac17,5"] {
            let mac = MacProfile.identify(model)
            let g = try XCTUnwrap(NotebookGeometry(mac: mac))
            let view = DeviceDrawing(mac: mac).frame(width: g.size.width, height: g.size.height).background(Color.white)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 3
            let image = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            // Sample outside the hinge caps, just above the deck.
            for fraction: CGFloat in [0.05, 0.95] {
                let x = g.deck.minX + fraction * g.deck.width
                XCTAssertTrue(g.lidOutline.contains(CGPoint(x: x, y: g.deck.minY - 0.5)), model)
                let pixel = image.colorAt(x: Int(x * 3), y: Int((g.deck.minY - 1.5) * 3))
                let rgb = try XCTUnwrap(pixel?.usingColorSpace(.sRGB))
                XCTAssertLessThan(max(rgb.redComponent, rgb.greenComponent, rgb.blueComponent), 0.22, model)
            }
        }
    }

    @MainActor func testPortHighlightTracksOnlyThePhysicalOpening() throws {
        for model in ["Mac18,1", "MacBookAir10,1", "Mac17,5", "Mac18,5", "Mac18,4", "Mac14,8", "Mac17,15"] {
            let mac = MacProfile.identify(model)
            XCTAssertFalse(mac.sockets.isEmpty)
            for size in [CGSize(width: 440, height: 235), CGSize(width: 960, height: 710)] {
                let map = ConnectionMap(size: size, profile: mac, screens: [])
                for port in mac.sockets {
                    let region = map.portBounds(port)
                    let center = try XCTUnwrap(map.sockets[port.id])
                    if mac.body.isNotebook {
                        let box = CGSize(width: 245, height: 175)
                        let card = ConnectionMap.bubbleCenter(pointer: CGPoint(x: region.midX, y: region.maxY),
                                                              box: box, in: size, avoiding: center)
                        XCTAssertGreaterThanOrEqual(abs(card.x - center.x), box.width/2 + 12, model)
                    }
                    for connected in [false, true] {
                        let marker = PortMarker(port: port, map: map, connected: connected, highlighted: true)
                        let normal = PortMarker(port: port, map: map, connected: connected, highlighted: false)
                        func pixels(_ view: PortMarker) throws -> NSBitmapImageRep {
                            let renderer = ImageRenderer(content: view.padding(8).background(Color.white))
                            renderer.scale = 2
                            return NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
                        }
                        let before = try pixels(normal)
                        let after = try pixels(marker)
                        var change = CGRect.null
                        for y in 0..<after.pixelsHigh {
                            for x in 0..<after.pixelsWide where before.colorAt(x: x, y: y) != after.colorAt(x: x, y: y) {
                                change = change.union(CGRect(x: x, y: y, width: 1, height: 1))
                            }
                        }
                        let label = "\(model) \(port.position) at \(size.width), connected \(connected)"
                        XCTAssertFalse(change.isNull, label)
                        XCTAssertEqual(change.midX / 2 - 8, center.x - region.minX, accuracy: 0.6, label)
                        XCTAssertEqual(change.midY / 2 - 8, center.y - region.minY, accuracy: 0.6, label)
                        XCTAssertLessThanOrEqual(change.width / 2, marker.opening.width + 4, label)
                        XCTAssertLessThanOrEqual(change.height / 2, marker.opening.height + 4, label)
                    }
                }
            }
        }
    }

    @MainActor func testNotebookPortDetails() async throws {
        let mac = MacProfile.identify("Mac18,1")
        let size = CGSize(width: 960, height: 720)
        let map = ConnectionMap(size: size, profile: mac, screens: [])
        let frame = map.computer
        func drawing(selected: Int?) -> some View {
            ZStack {
                DeviceDrawing(mac: mac).frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
                ForEach(mac.sockets) { port in
                    let region = map.portBounds(port)
                    PortMarker(port: port, map: map, connected: false, highlighted: port.id == selected)
                        .position(x: region.midX, y: region.midY)
                }
            }.frame(width: size.width, height: size.height)
        }
        try await render(drawing(selected: nil).frame(width: 544, height: 520).clipped(),
                         size: .init(width: 544, height: 520), title: "Notebook Seam")
        let ports = HStack(spacing: 16) {
            ForEach(mac.sockets) { port in
                let x = map.sockets[port.id]?.x ?? frame.midX
                drawing(selected: port.id)
                    .offset(x: frame.midX - x, y: 30)
                    .frame(width: 120, height: 200)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(.quaternary))
            }
        }
        try await render(ports.frame(width: 544, height: 214),
                         size: .init(width: 544, height: 214), title: "Port Highlights")
    }
}

extension InterfaceTests {
    @MainActor func testAppAppearancePersistsIndependentlyOfDisplaySettings() throws {
        let suite = "MDisplayTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DisplayPreferences(defaults)
        XCTAssertEqual(preferences.appearance, .system)
        preferences.route = .sync
        let original = defaults.data(forKey: "MDisplay.preferences.v1")
        preferences.onKeyConfigurationChanged = { XCTFail("Appearance changed the brightness key configuration") }
        for choice in [AppAppearance.dark, .light, .system] {
            preferences.appearance = choice
            let reopened = DisplayPreferences(defaults)
            XCTAssertEqual(reopened.appearance, choice)
            XCTAssertEqual(reopened.route, .sync)
            XCTAssertEqual(defaults.data(forKey: "MDisplay.preferences.v1"), original)
        }
        defaults.set("unknown", forKey: "MDisplay.appearance")
        XCTAssertEqual(DisplayPreferences(defaults).appearance, .system)
    }

    @MainActor func testGeneralAppearanceAppliesToOpenWindowsAndRestoresSystem() async throws {
        let app = NSApplication.shared
        let original = app.appearance
        defer { app.appearance = original }
        let hardware = BetaFiveDisplays()
        hardware.attachPanel()
        let store = betaFiveStore(hardware)
        store.showSettings()
        store.preferences.appearance = .dark
        let binding = store.preferences.bindAppearance(to: app)
        defer { binding.cancel() }
        XCTAssertEqual(app.appearance?.name, .darkAqua)
        let frame = NSRect(x: 0, y: 0, width: 850, height: 540)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: ContentView(store: store)
            .background(Color(nsColor: .windowBackgroundColor)).environment(\.controlActiveState, .key))
        host.frame = frame
        window.contentView = host
        for choice in [AppAppearance.dark, .light, .system] {
            store.preferences.appearance = choice
            try await Task.sleep(for: .milliseconds(250))
            window.displayIfNeeded()
            host.layoutSubtreeIfNeeded()
            XCTAssertFalse(window.isVisible)
            XCTAssertEqual(app.appearance?.name, choice.native?.name)
            XCTAssertEqual(host.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]),
                           app.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]))
            XCTAssertEqual(store.destination, .settings)
            try attachImage(of: host, title: "General " + choice.rawValue)
        }
        XCTAssertTrue(hardware.writes.isEmpty)
        try await render(ContentView(store: store), size: .init(width: 710, height: 480), title: "General Compact")
    }
}

#if DEBUG
extension InterfaceTests {
    @MainActor func testGuideShowsMonitorControlsAndBothDetailsPages() async throws {
        let hardware = BetaFiveDisplays()
        hardware.attachPanel()
        let controls = FixtureControls()
        let store = betaFiveStore(hardware, controls: controls)
        let ddc = AdvancedDDC(previewExpanded: store, display: hardware.screen)
            .padding(20).frame(width: 686, height: 220)
        try await render(ddc, size: .init(width: 686, height: 220), title: "Monitor Controls")
        let scans = await controls.scans
        let changes = await controls.writes
        XCTAssertGreaterThan(scans, 0)
        XCTAssertTrue(changes.isEmpty)
        store.showOverview()
        for scheme in [ColorScheme.light, .dark] {
            try await render(ContentView(store: store), size: .init(width: 945, height: 686),
                             title: scheme == .light ? "Guide Map" : "Guide Map Dark", scheme: scheme)
        }
        store.navigate(to: .display(hardware.screen.id))
        try await render(ContentView(store: store), size: .init(width: 945, height: 802),
                         title: "Guide Output")
        try await render(ContentView(previewDetails: store), size: .init(width: 945, height: 984),
                         title: "External Details")
        let panel = try XCTUnwrap(store.displays.first(where: \.builtIn))
        store.navigate(to: .display(panel.id))
        try await render(ContentView(store: store), size: .init(width: 945, height: 682),
                         title: "Guide Panel")
        try await render(ContentView(previewDetails: store), size: .init(width: 945, height: 634),
                         title: "Panel Details")
        XCTAssertTrue(hardware.writes.isEmpty)
    }

    @MainActor func testGuideShowsCalibrationAndDisplayHistory() async throws {
        let hardware = BetaFiveDisplays(identifiable: true)
        hardware.attachPanel()
        let store = betaFiveStore(hardware)
        store.showSettings()
        let display = try XCTUnwrap(store.preferences.record(hardware.screen))
        store.preferences.setLimits(.init(lower: 10, upper: 90), external: display.id)
        store.preferences.save(hardware.screen) { $0.brightness = 65 }
        try await render(ContentView(store: store), size: .init(width: 945, height: 1110),
                         title: "Full Settings")
        XCTAssertTrue(hardware.writes.isEmpty)
    }
}
#endif
