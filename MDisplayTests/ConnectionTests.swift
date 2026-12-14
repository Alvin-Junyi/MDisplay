import XCTest
import SwiftUI

final class ConnectionTests: XCTestCase {
    private let fhd = Mode(id: 10, width: 1920, height: 1080, pixelsWide: 1920, pixelsHigh: 1080, hz: 60)
    private let fourK = SignalTiming(width: 3840, height: 2160, hz: 60)

    private var profiles: [(MacProfile.Body, Int, [String])] {
        [
            (.air, 2, ["MacBookAir10,1", "Mac14,2", "Mac14,15", "Mac15,12", "Mac15,13", "Mac16,12", "Mac16,13", "Mac17,3", "Mac17,4"]),
            (.touchBar, 2, ["MacBookPro17,1", "Mac14,7"]),
            (.neo, 1, ["Mac17,5"]),
            (.notebook, 3, ["Mac15,3"]),
            (.notebook, 4, ["MacBookPro18,1", "MacBookPro18,2", "MacBookPro18,3", "MacBookPro18,4",
                            "Mac14,5", "Mac14,6", "Mac14,9", "Mac14,10", "Mac15,6", "Mac15,7", "Mac15,8",
                            "Mac15,9", "Mac15,10", "Mac15,11", "Mac16,1", "Mac16,5", "Mac16,6", "Mac16,7",
                            "Mac16,8", "Mac17,2", "Mac17,6", "Mac17,7", "Mac17,8", "Mac17,9", "Mac17,10",
                            "Mac17,11", "Mac17,12", "Mac17,13", "Mac18,1"]),
            (.iMac, 2, ["iMac21,1", "iMac21,2", "Mac15,4", "Mac15,5", "Mac16,2", "Mac18,2", "Mac18,3"]),
            (.iMac, 4, ["Mac16,3", "Mac18,4"]),
            (.miniWide, 3, ["Macmini9,1", "Mac14,3"]),
            (.miniWide, 5, ["Mac14,12"]),
            (.mini, 4, ["Mac16,10", "Mac16,11", "Mac17,16", "Mac18,5"]),
            (.studio, 5, ["Mac13,1", "Mac14,13", "Mac16,9", "Mac17,14"]),
            (.studio, 7, ["Mac13,2", "Mac14,14", "Mac15,14", "Mac17,15"]),
            (.tower, 10, ["Mac14,8"])
        ]
    }

    func testProfileFamiliesAndPhysicalSockets() throws {
        for (kind, count, ids) in profiles {
            for id in ids {
                let mac = MacProfile.identify(id)
                XCTAssertEqual(mac.body, kind, id)
                XCTAssertEqual(mac.sockets.count, count, id)
                XCTAssertEqual(Set(mac.sockets.map(\.id)).count, count)
                let graph = ConnectionMap(size: CGSize(width: 476, height: 260), profile: mac, screens: [])
                for port in mac.sockets {
                    let center = try XCTUnwrap(graph.sockets[port.id], id)
                    XCTAssertTrue(graph.computer.contains(center), id)
                    XCTAssertEqual(graph.part(at: center), .port(port.id), id)
                    XCTAssertFalse(port.limit.isEmpty)
                }
            }
        }
        let rack = MacProfile.identify("Mac14,8", product: "Mac Pro (Rack)")
        XCTAssertEqual(rack.body, .rack)
        XCTAssertEqual(rack.sockets.filter { $0.side == .front }.count, 2)
        XCTAssertEqual(MacProfile.identify("Mac14,8").sockets.filter { $0.side == .top }.count, 2)
        XCTAssertEqual(MacProfile.identify("Mac13,2").sockets.filter { $0.side == .front }.count, 2)
        XCTAssertEqual(MacProfile.identify("Mac13,1").sockets.filter { $0.side == .front }.count, 0)
    }

    func testEveryTwoPortNotebookResolvesActualFrontAndRearRegardlessOfNumber() throws {
        var count = 0
        for id in profiles.flatMap({ $0.2 }) {
            let mac = MacProfile.identify(id)
            guard mac.body.isNotebook, mac.sockets.filter({ $0.side == .left }).count == 2 else { continue }
            count += 1
            for (lower, upper) in [(1, 2), (6, 1), (14, 21)] {
                let front = ObservedSocket(number: lower, hdmi: false)
                let rear = ObservedSocket(number: upper, hdmi: false)
                var locations = PortLocations()
                locations.record(number: lower, type: 2, location: "left-front")
                locations.record(number: upper, type: 2, location: "left-rear")
                locations.record(number: lower, type: 17, location: "right") // same index for MagSafe
                locations.record(number: upper, type: 6, location: "right")
                let ports = [rear, ObservedSocket(number: upper, hdmi: true), front]
                let low = try XCTUnwrap(mac.socket(for: front, all: ports, locations: locations), id)
                let high = try XCTUnwrap(mac.socket(for: rear, all: ports.reversed(), locations: locations), id)
                XCTAssertEqual(low.position, "Lower left", id)
                XCTAssertEqual(high.position, "Upper left", id)
                let a = Display(id: .init(number: 99, simulated: true), name: "A", current: fhd, modes: [fhd],
                                link: DisplayLink(port: low, connector: front, now: fourK))
                let b = Display(id: .init(number: 88, simulated: true), name: "B", current: fhd, modes: [fhd],
                                link: DisplayLink(port: high, connector: rear, now: fourK))
                let map = ConnectionMap(size: CGSize(width: 576, height: 370), profile: mac, screens: [a,b])
                let first = try XCTUnwrap(map.sockets[low.id])
                let second = try XCTUnwrap(map.sockets[high.id])
                XCTAssertGreaterThan(first.y, second.y, id)
                XCTAssertEqual(map.part(at: first), .port(low.id), id)
                XCTAssertEqual(map.part(at: second), .port(high.id), id)
                XCTAssertEqual(map.nodes.first?.id, b.id, id)
                XCTAssertEqual(map.nodes.last?.id, a.id, id)
                XCTAssertEqual(map.nodes.last?.port, low, id)
                XCTAssertTrue(map.nodes.allSatisfy { !$0.cable.isEmpty && !$0.manual }, id)
            }
        }
        print("Location checks on two-port notebooks", count, "models, three numbering schemes each")
    }

    func testNoModelAssignsAmbiguousUSBOrHDMIByRegistryOrder() throws {
        for id in profiles.flatMap({ $0.2 }) {
            let mac = MacProfile.identify(id)
            let hardware = mac.sockets.map { ObservedSocket(number: $0.id + 1, hdmi: $0.type.isHDMI) }
            for observed in hardware {
                let peers = hardware.filter { $0.hdmi == observed.hdmi }
                let match = mac.socket(for: observed, all: hardware.reversed(), locations: PortLocations())
                if peers.count > 1 { XCTAssertNil(match, id) }
                else { XCTAssertEqual(match?.type.isHDMI, observed.hdmi, id) }
            }
        }
        let a = ObservedSocket(number: 1, hdmi: false)
        let b = ObservedSocket(number: 2, hdmi: false)
        let profile = MacProfile.identify("Mac18,1")
        var conflicting = PortLocations()
        conflicting.record(number: 1, type: 2, location: "left-front")
        conflicting.record(number: 2, type: 2, location: "left-front")
        for port in [a,b] { XCTAssertNil(profile.socket(for: port, all: [a,b], locations: conflicting)) }
        conflicting.record(number: 1, type: 2, location: "left-rear")
        XCTAssertNil(profile.socket(for: a, all: [a,b], locations: conflicting))
        XCTAssertNil(profile.socket(for: b, all: [a,b], locations: conflicting))
        var partial = PortLocations()
        partial.record(number: 1, type: 2, location: "left")
        partial.record(number: Data([2,0]), type: 2, location: "left-front")
        partial.record(number: 2, type: 2, location: Data([0xff,0x00]))
        partial.record(number: 2, type: 2, location: "left-front\0right")
        XCTAssertNil(profile.socket(for: a, all: [a,b], locations: partial))
        XCTAssertNil(profile.socket(for: b, all: [a,b], locations: partial))
        XCTAssertNil(profile.socket(for: b, all: [a], locations: partial))
        XCTAssertNil(MacProfile.identify("MacUnknown", registry: [b]).socket(for: b, all: [b], locations: partial))
    }

    func testNonVideoPortsAndMultirowLayoutsCannotShiftOtherSockets() throws {
        let all = (1...6).map { ObservedSocket(number: $0, hdmi: false) }
        var labels = PortLocations()
        labels.record(number: 1, type: 2, location: "front-left")
        labels.record(number: 2, type: 2, location: "front-right")
        labels.record(number: 6, type: 2, location: "rear-center")
        let mini = MacProfile.identify("Mac16,10")
        XCTAssertNil(mini.socket(for: all[0], all: all, locations: labels))
        XCTAssertEqual(mini.socket(for: all[5], all: all, locations: labels)?.index, 2)
        let max = MacProfile.identify("Mac13,1")
        let ultra = MacProfile.identify("Mac13,2")
        XCTAssertNil(max.socket(for: all[0], all: all, locations: labels))
        XCTAssertEqual(ultra.socket(for: all[1], all: all, locations: labels)?.side, .front)
        XCTAssertNil(ultra.socket(for: all[5], all: all, locations: labels))
        XCTAssertNil(MacProfile.identify("Mac14,8").socket(for: all[5], all: all, locations: labels))
    }

    @MainActor func testCableMovementOnTwoUnresolvedPortsClearsManualAssignmentAndDraft() throws {
        let service = BetaFiveDisplays()
        service.screen.link?.port = nil
        service.screen.link?.connector = ObservedSocket(number: 11, hdmi: false)
        let store = betaFiveStore(service)
        let id = service.screen.id
        store.portAssignments[id] = 0
        store.cableLabels[id] = "Thunderbolt 4"
        store.stageDolby(true, on: id)
        let change = try XCTUnwrap(store.pendingOutput)
        service.screen.link?.connector = ObservedSocket(number: 12, hdmi: false)
        store.refresh()
        XCTAssertNil(store.portAssignments[id])
        XCTAssertNil(store.cableLabels[id])
        XCTAssertFalse(change.valid(on: service.screen))
        XCTAssertFalse(store.hasOutputEdits)
        XCTAssertTrue(service.writes.isEmpty)
    }

    func testM6LeftAndRightPortMapping() throws {
        let mac = MacProfile.identify("Mac18,1", soc: "Apple M6")
        XCTAssertEqual(mac.size, 14)
        XCTAssertEqual(mac.chip, "M6")
        XCTAssertEqual(mac.sockets.map(\.side), [.left, .left, .right, .right])
        XCTAssertEqual(mac.sockets.map(\.type), [.tb4, .tb4, .hdmi21, .tb4])
        let registry = [4, 3, 2, 1].map { ObservedSocket(number: $0, hdmi: $0 == 3) }
        var locations = PortLocations()
        locations.record(number: Data([1,0,0,0]), type: Data([2,0,0,0]), location: Data("left-front\0".utf8))
        locations.record(number: Data([2,0,0,0]), type: Data([2,0,0,0]), location: Data("left-rear\0".utf8))
        locations.record(number: 4, type: 2, location: "right")
        let positions = [1: "Lower left", 2: "Upper left", 3: "Right", 4: "Right"]
        let ids = [1: 1, 2: 0, 3: 2, 4: 3]
        for socket in registry {
            let match = try XCTUnwrap(mac.socket(for: socket, all: registry, locations: locations))
            XCTAssertEqual(match.id, ids[socket.number])
            XCTAssertEqual(match.position, positions[socket.number])
        }
        XCTAssertNil(mac.socket(for: registry[0], all: [registry[0]], locations: PortLocations()))
        let front = try XCTUnwrap(mac.socket(for: registry[3], all: registry, locations: locations))
        let rear = try XCTUnwrap(mac.socket(for: registry[2], all: registry, locations: locations))
        XCTAssertGreaterThan(DeviceDrawing.anchor(front, mac: mac).y, DeviceDrawing.anchor(rear, mac: mac).y)
        XCTAssertTrue(mac.sockets[2].limit.contains("240 Hz"))
        XCTAssertTrue(mac.multiLimit?.contains("165 Hz") == true)
        let legacy = MacProfile.identify("MacBookPro18,3")
        XCTAssertEqual(legacy.sockets[2].type, .hdmi20)
        XCTAssertTrue(legacy.sockets[2].limit.contains("4K"))
        XCTAssertEqual(MacProfile.identify("Mac16,6").sockets.first?.type, .tb5)
    }

    @MainActor func testLiveConnectorsMatchDeviceTreeAndDrawingReadOnly() throws {
        let physical = PhysicalLinks.computer
        let ports = PhysicalLinks.ports()
        let locations = PhysicalLinks.locations
        for socket in ports.sorted(by: { $0.number < $1.number }) {
            let match = physical.socket(for: socket, all: ports, locations: locations)
            print("Port placement", socket.hdmi ? "HDMI" : "USB-C", socket.number,
                  locations.label(for: socket) ?? "no location", match?.position ?? "unresolved")
        }
        let screens = try MacDisplays().scan()
        let map = ConnectionMap(size: .init(width: 680, height: 505), profile: physical, screens: screens)
        for node in map.nodes {
            guard let connector = node.display.link?.connector else { continue }
            let point = node.port.flatMap { map.sockets[$0.id] }
            print("Active port", connector.hdmi ? "HDMI" : "USB-C", connector.number,
                  node.port?.position ?? "unresolved", "anchor", point ?? .zero)
            XCTAssertEqual(node.port, physical.socket(for: connector, all: ports, locations: locations))
            if let point, let port = node.port {
                XCTAssertEqual(map.part(at: point), .port(port.id))
                XCTAssertFalse(node.cable.isEmpty)
            } else { XCTAssertTrue(node.cable.isEmpty) }
        }
    }

    func testUnknownMacDoesNotInventAnHDMIRevision() {
        let mac = MacProfile.identify("FutureMac99,1", registry: [
            ObservedSocket(number: 3, hdmi: true), ObservedSocket(number: 1, hdmi: false)])
        XCTAssertEqual(mac.body, .unknown)
        XCTAssertEqual(mac.sockets.map(\.type), [.usbUnknown, .hdmi])
        XCTAssertTrue(mac.sockets.allSatisfy { $0.limit.contains("unknown") })
        XCTAssertTrue(MacProfile.identify("MacVirtual").sockets.isEmpty)
    }

    func testPortMonitorAndCurvedCableHitRegions() throws {
        let mac = MacProfile.identify("Mac18,1")
        for port in mac.sockets {
            let screen = Display(id: .init(number: 4), name: "Screen", current: fhd, modes: [fhd],
                                 link: DisplayLink(port: port, now: fourK, maximum: fourK))
            let graph = ConnectionMap(size: CGSize(width: 625, height: 365), profile: mac, screens: [screen])
            let node = try XCTUnwrap(graph.nodes.first)
            let anchor = try XCTUnwrap(graph.sockets[port.id])
            XCTAssertEqual(graph.part(at: node.center), .display(screen.id))
            XCTAssertEqual(graph.part(at: anchor), .port(port.id))
            XCTAssertEqual(node.center.x < graph.computer.midX, port.side == .left)
            let tip = try XCTUnwrap(node.cable.currentPoint)
            let halfway = CGPoint(x: (tip.x+anchor.x)/2, y: (tip.y+anchor.y)/2)
            XCTAssertEqual(graph.part(at: halfway), .cable(screen.id))
            XCTAssertNil(graph.part(at: CGPoint(x: graph.computer.midX, y: graph.computer.midY)))
            XCTAssertTrue(node.hitBox.contains(node.center))
        }
    }

    func testDockUnmappedScreenAndPortraitOrientation() throws {
        let mac = MacProfile.identify("Mac18,1")
        let vertical = Mode(id: 2, width: 1080, height: 1920, pixelsWide: 2160, pixelsHigh: 3840, hz: 60)
        let a = Display(id: .init(number: 4), name: "Portrait", current: vertical, modes: [vertical])
        let b = Display(id: .init(number: 5), name: "Display", current: fhd, modes: [fhd])
        let c = Display(id: .init(number: 6), name: "Built-in", builtIn: true, current: fhd, modes: [fhd])
        let size = CGSize(width: 600, height: 320)
        let unmapped = ConnectionMap(size: size, profile: mac, screens: [a, b, c])
        XCTAssertEqual(unmapped.nodes.count, 2)
        XCTAssertTrue(unmapped.nodes.allSatisfy { $0.port == nil && $0.cable.isEmpty })
        let dock = ConnectionMap(size: size, profile: mac, screens: [a, b, c], overrides: [a.id: 0, b.id: 0])
        XCTAssertTrue(dock.nodes.allSatisfy { $0.port?.id == 0 && !$0.cable.isEmpty && $0.manual })
        let portrait = try XCTUnwrap(dock.nodes.first { $0.id == a.id })
        XCTAssertGreaterThan(portrait.face.height, portrait.face.width)
        XCTAssertFalse(dock.nodes[0].hitBox.intersects(dock.nodes[1].hitBox))
    }

    func testPointerBubbleFollowsAndStaysInsideEveryEdge() {
        let size = CGSize(width: 500, height: 320)
        let box = CGSize(width: 245, height: 147)
        func center(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            ConnectionMap.bubbleCenter(pointer: CGPoint(x: x, y: y), box: box, in: size)
        }
        for x: CGFloat in [0, 150, 249, 499, 500] {
            for y: CGFloat in [0, 130, 260, 320] {
                let c = center(x, y)
                XCTAssertGreaterThanOrEqual(c.x-box.width/2, 0)
                XCTAssertGreaterThanOrEqual(c.y-box.height/2, 0)
                XCTAssertLessThanOrEqual(c.x+box.width/2, size.width)
                XCTAssertLessThanOrEqual(c.y+box.height/2, size.height)
            }
        }
        XCTAssertEqual(center(47, 51).x - center(45, 49).x, 2)
        XCTAssertEqual(center(47, 51).y - center(45, 49).y, 2)
    }

    func testReportedTimingIsFixedPointAndExcludesVirtualAndInterlaced() {
        var input: [String: Any] = ["HorizontalAttributes": ["Active": 3840],
                                    "VerticalAttributes": ["Active": 2160, "PreciseSyncRate": 60 * 65536]]
        XCTAssertEqual(SignalTiming.parse(input), fourK)
        input["IsVirtual"] = true
        XCTAssertNil(SignalTiming.parse(input))
        input["IsVirtual"] = false
        input["IsInterlaced"] = true
        XCTAssertNil(SignalTiming.parse(input))
        input["IsInterlaced"] = false
        input["VerticalAttributes"] = ["Active": 2160, "SyncRate": 0]
        XCTAssertNil(SignalTiming.parse(input))
    }
}

final class OutlineTests: XCTestCase {
    @MainActor func testUnknownCableIsNeverInferredFromHDMIPort() async throws {
        let backend = FakeDisplays()
        let mac = MacProfile.identify("Mac18,1")
        var screen = testMonitor(555_555)
        let port = mac.sockets[2]
        let timing = SignalTiming(width: 3840, height: 2160, hz: 60)
        screen.link = DisplayLink(port: port, now: timing, maximum: timing, depth: 12)
        backend.screens = [screen]
        let store = DisplayStore(live: backend, observe: false)
        let map = ConnectionMap(size: CGSize(width: 540, height: 360), profile: mac, screens: [screen])
        let overview = Overview(store: store)
        let cable = overview.info(.cable(screen.id), map: map)
        XCTAssertTrue(cable.contains("Cable rating not reported"))
        XCTAssertFalse(cable.joined().contains("2.1"))
        XCTAssertTrue(cable.joined().contains("3840 × 2160"))
        store.cableLabels[screen.id] = "Premium High Speed"
        XCTAssertTrue(overview.info(.cable(screen.id), map: map).joined().contains("Your label"))
        let input = overview.info(.display(screen.id), map: map).joined()
        XCTAssertTrue(input.contains("Maximum input") && input.contains("12 bits"))
    }

    func testEightScreensOnAMacProHaveSeparateClickTargets() {
        let profile = MacProfile.identify("Mac14,8")
        let displays = (0..<8).map { index -> Display in
            var display = testMonitor(UInt32(300_000+index))
            display.link = DisplayLink(port: profile.sockets[index])
            return display
        }
        let small = ConnectionMap(size: CGSize(width: 515, height: 255), profile: profile, screens: displays)
        let expanded = ConnectionMap(size: CGSize(width: 515, height: small.requiredHeight), profile: profile, screens: displays)
        for node in expanded.nodes {
            XCTAssertEqual(expanded.part(at: node.center), .display(node.id))
            XCTAssertTrue(CGRect(origin: .zero, size: expanded.size).contains(node.hitBox))
            for other in expanded.nodes where other.id != node.id {
                XCTAssertFalse(node.hitBox.intersects(other.hitBox))
            }
        }
    }

    #if DEBUG
    @MainActor func testOverviewWithLowerLeftUSBAndRightHDMI() throws {
        let backend = BetaFiveDisplays()
        backend.attachPanel()
        let fourK = SignalTiming(width: 3840, height: 2160, hz: 60)
        let hardware = [1,2,3,4].map { ObservedSocket(number: $0, hdmi: $0 == 3) }
        var locations = PortLocations()
        locations.record(number: 1, type: 2, location: "left-front")
        locations.record(number: 2, type: 2, location: "left-rear")
        locations.record(number: 4, type: 2, location: "right")
        func display(_ index: Int, name: String, desktop: Mode) throws -> Display {
            let connector = hardware[index]
            let socket = try XCTUnwrap(backend.computer.socket(for: connector, all: hardware, locations: locations))
            return Display(id: .init(number: UInt32(1100 + index), simulated: true), name: name,
                           current: desktop, modes: [desktop],
                           link: DisplayLink(port: socket, connector: connector, now: fourK,
                                             route: connector.hdmi ? "HDMI" : "USB-C"))
        }
        let horizontal = Mode(id: 22, width: 1920, height: 1080, pixelsWide: 3840, pixelsHigh: 2160, hz: 60)
        let vertical = Mode(id: 23, width: 1080, height: 1920, pixelsWide: 2160, pixelsHigh: 3840, hz: 60)
        backend.screen = try display(0, name: "Landscape A", desktop: horizontal)
        backend.peers.append(try display(2, name: "Portrait B", desktop: vertical))
        let store = betaFiveStore(backend)
        store.showOverview()
        let view = Overview(store: store)
        let map = ConnectionMap(size: .init(width: 670, height: 410), profile: store.computer, screens: store.displays)
        XCTAssertTrue(view.info(.port(1), map: map).contains("Landscape A"))
        XCTAssertTrue(view.info(.port(0), map: map).contains("No display detected"))
        XCTAssertTrue(view.info(.port(2), map: map).contains("Portrait B"))
        let image = ImageRenderer(content: view.frame(width: 670, height: 536)
            .background(Color.white).environment(\.colorScheme, .light))
        image.scale = 2
        let attachment = XCTAttachment(image: try XCTUnwrap(image.nsImage))
        attachment.name = "Diagram LowerLeft"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor func testOverviewAndPointerCardLayouts() async throws {
        let id = try XCTUnwrap(fixtureStore().displays.first?.id)
        let previews: [(String, String, ConnectionMap.Part?)] = [
            ("Mac18,1", "Overview", nil), ("Mac18,1", "Cable", .cable(id)),
            ("Mac18,1", "Port", .port(2)), ("Mac18,1", "Monitor", .display(id)),
            ("Mac17,15", "Studio", nil), ("Mac18,4", "iMac", nil), ("Mac14,8", "Pro", nil),
            ("Mac18,5", "Mini", nil), ("MacBookAir10,1", "Air", nil), ("Mac14,8", "Rack", nil),
            ("MacBookPro17,1", "TouchBar", nil), ("MacBookPro18,2", "ProSixteen", nil),
            ("Mac17,4", "AirFifteen", nil), ("Mac17,5", "Neo", nil),
            ("Macmini9,1", "MiniWide", nil), ("Mac13,1", "StudioMax", nil), ("iMac21,1", "EarlyIMac", nil)
        ]
        for (model, label, part) in previews {
            let store = fixtureStore(model, includePanel: true)
            if label == "Rack" {
                store.chooseRack(true)
                XCTAssertEqual(store.computer.body, .rack)
            }
            let view = part.map { Overview(store: store, inspecting: $0, pointer: CGPoint(x: 520, y: 205)) } ??
                Overview(store: store)
            let renderer = ImageRenderer(content: view.frame(width: 670, height: 536)
                .background(Color.white).environment(\.colorScheme, .light))
            let image = try XCTUnwrap(renderer.nsImage)
            XCTAssertEqual(image.size.width, 670)
            let attachment = XCTAttachment(image: image)
            attachment.name = "Diagram " + label
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
    #endif
}
