import XCTest
import SwiftUI

@MainActor
final class ArrangementTests: XCTestCase {
    func testReadOnlyCurrentArrangementAndFallbackPane() throws {
        let knownPane = "x-apple.systempreferences:com.apple.Displays-Settings.extension"
        XCTAssertEqual(ArrangementSettings.pane.absoluteString, knownPane)
        let live = try MacDisplays().scan()
        for screen in live where !screen.builtIn {
            if let menu = DisplayRoleMenu(live, for: screen.id) {
                print("Read-only Use as", menu.title(menu.current), menu.choices.map(menu.title))
                XCTAssertTrue(menu.choices.contains(menu.current))
            }
        }
    }
}

extension ArrangementTests {
    private func pair() -> BetaFiveDisplays {
        let backend = BetaFiveDisplays()
        backend.attachPanel()
        return backend
    }

    private func waitForOperation(_ store: DisplayStore) async {
        for _ in 0..<50 where store.busy != nil { await Task.yield() }
        XCTAssertNil(store.busy)
    }

    func testUseAsMatchesSystemMenuAndDisplaysAreOrderedByIdentity() throws {
        let backend = pair()
        let id = backend.screen.id
        let panel = backend.peers[0].id
        let list = backend.scan()
        let menu = try XCTUnwrap(DisplayRoleMenu(list, for: id))
        XCTAssertEqual(menu.choices.map(menu.title), ["Main display", "Extended display", "Mirror for Built-in Display"])
        XCTAssertEqual(menu.current, .extended)
        XCTAssertNil(menu.change(to: .extended))
        XCTAssertNil(menu.change(to: .mirror(id)))
        let opposite = try XCTUnwrap(DisplayRoleMenu(list, for: panel))
        XCTAssertEqual(opposite.current, .main)
        XCTAssertEqual(opposite.choices.map(opposite.title), ["Main display", "Extended display", "Mirror for 4K monitor"])
        XCTAssertEqual(opposite.change(to: .extended)?.target, menu.change(to: .main)?.target)
        XCTAssertEqual(DisplayLayout(list.reversed()), menu.layout)
        XCTAssertNil(DisplayRoleMenu([backend.screen], for: id))
        XCTAssertFalse(ArrangementSettings.available([backend.screen]))
        XCTAssertTrue(ArrangementSettings.available(list))
    }

    func testMainPreservesAllRelativeOriginsAndMirrorDoesNotSetFollowerOrigin() throws {
        let backend = pair()
        let id = backend.screen.id
        let panel = backend.peers[0].id
        let menu = try XCTUnwrap(DisplayRoleMenu(backend.scan(), for: id))
        let main = try XCTUnwrap(menu.change(to: .main))
        XCTAssertEqual(try main.target.commands(from: menu.layout), [
            .origin(id.number, 0, 0), .origin(panel.number, -1512, 120)
        ])
        XCTAssertEqual(try main.before.commands(from: main.target), [
            .origin(panel.number, 0, 0), .origin(id.number, 1512, -120)
        ])
        let mirror = try XCTUnwrap(menu.change(to: .mirror(panel)))
        XCTAssertEqual(try mirror.target.commands(from: menu.layout), [.mirror(id.number, panel.number)])
        XCTAssertEqual(try mirror.before.commands(from: mirror.target), [.mirror(id.number, 0), .origin(id.number, 1512, -120)])
    }

    func testUseAsAndOutputHaveSeparateDraftsAndDiscardDoesNotWrite() async throws {
        let backend = pair()
        let id = backend.screen.id
        let store = betaFiveStore(backend)
        store.stageRole(.main, on: id)
        XCTAssertTrue(store.hasOutputEdits)
        XCTAssertFalse(store.hasModeEdits)
        store.stageAppearance(rotation: .left, on: id)
        XCTAssertNil(store.pendingOutput)
        store.stageRole(.extended, on: id)
        XCTAssertFalse(store.hasOutputEdits)
        store.stageAppearance(rotation: .left, on: id)
        store.stageRole(.main, on: id)
        XCTAssertNil(store.pendingRole)
        XCTAssertTrue(store.hasModeEdits)
        store.discardEdits()
        store.stageRole(.mirror(backend.peers[0].id), on: id)
        store.discardEdits()
        await store.applyEdits(on: id)
        XCTAssertFalse(store.hasOutputEdits)
        XCTAssertTrue(backend.writes.isEmpty)
    }

    func testMakingMainAndMirroringCanBeRevertedByTimeoutEscapeOrQuit() async throws {
        for useMirror in [true, false] {
            for action in ["timeout", "escape", "quit"] {
                let backend = pair()
                let id = backend.screen.id
                let old = try XCTUnwrap(DisplayLayout(backend.scan()))
                var time = 100.0
                let store = betaFiveStore(backend, clock: { time })
                let desired: DisplayRole = useMirror ? .mirror(backend.peers[0].id) : .main
                store.stageRole(desired, on: id)
                await store.applyEdits(on: id)
                XCTAssertTrue(store.confirmed)
                XCTAssertEqual(store.seconds, 15)
                XCTAssertNil(store.pendingRole)
                XCTAssertEqual(DisplayLayout(backend.scan())?.role(of: id), desired)
                XCTAssertEqual(backend.screen.mirrored, useMirror)
                XCTAssertEqual(store.preview?.summary, useMirror ? "Use as · Mirror for Built-in Display" : "Use as · Main display")
                var quit = false
                switch action {
                case "quit": XCTAssertTrue(store.prepareToQuit { quit = true })
                case "timeout": time += 16; store.tick()
                default: store.revert()
                }
                await waitForOperation(store)
                XCTAssertEqual(quit, action == "quit")
                XCTAssertNil(store.preview)
                XCTAssertEqual(backend.writes, ["role", "role"])
                XCTAssertEqual(DisplayLayout(backend.scan()), old)
            }
        }
    }

    func testCanLeaveMirroringOnAnInactiveFollowerKeepAndReturnToMain() async throws {
        let backend = pair()
        let store = betaFiveStore(backend)
        let id = backend.screen.id
        let source = backend.peers[0].id
        store.stageRole(.mirror(source), on: id)
        await store.applyEdits(on: id)
        store.keep()
        XCTAssertNil(store.preview)
        XCTAssertFalse(backend.screen.canConfigure)
        XCTAssertTrue(backend.screen.inactive)
        let menu = try XCTUnwrap(DisplayRoleMenu(store.displays, for: id))
        XCTAssertEqual(menu.current, .mirror(source))
        XCTAssertEqual(menu.choices, [.main, .extended, .mirror(source)])
        store.stageRole(.extended, on: id)
        await store.applyEdits(on: id)
        XCTAssertTrue(store.confirmed)
        XCTAssertTrue(backend.screen.canConfigure)
        store.revert()
        await waitForOperation(store)
        XCTAssertFalse(backend.screen.canConfigure)
        store.stageRole(.main, on: id)
        await store.applyEdits(on: id)
        store.keep()
        XCTAssertEqual(DisplayLayout(store.displays)?.main, id)
        XCTAssertTrue(backend.screen.canConfigure)
        XCTAssertEqual(backend.writes, ["role", "role", "role", "role"])
    }
}

extension ArrangementTests {
    func testStaleDesktopDoesNotOverwriteAnotherChangeOrReusedDisplayID() async throws {
        for point in ["staged", "preflight", "preview", "revert", "unplug"] {
            let backend = pair()
            let store = betaFiveStore(backend)
            let id = backend.screen.id
            store.stageRole(.main, on: id)
            let started = !["staged", "preflight"].contains(point)
            if started { await store.applyEdits(on: id) }
            if point == "unplug" {
                backend.peers.removeAll()
            } else if point == "preflight" {
                var changed = backend.peers[0].id
                changed.serial += 1
                backend.peers[0] = Display(id: changed, name: "Replacement", builtIn: true, modes: [],
                                           placement: backend.peers[0].placement)
            } else if started {
                backend.peers[0].placement?.frame.origin.y += 80
            } else {
                backend.screen.placement?.frame.origin.y += 80
            }
            switch point {
            case "preflight": await store.applyEdits(on: id)
            case "revert", "unplug": store.revert()
            default: store.refresh()
            }
            await waitForOperation(store)
            XCTAssertNil(store.pendingRole, point)
            XCTAssertNil(store.preview, point)
            XCTAssertEqual(backend.writes.count, started ? 1 : 0, point)
            XCTAssertNotNil(store.message, point)
        }
    }

    func testRejectedCommitAndClosingWhileChangingRoleRestoreBothDisplays() async throws {
        for fails in [true, false] {
            let backend = pair()
            let store = betaFiveStore(backend)
            let initial = try XCTUnwrap(DisplayLayout(backend.scan()))
            if fails { backend.failAfter = "role" }
            else {
                backend.onWrite = { [weak backend, weak store] _ in
                    backend?.onWrite = nil
                    store?.cancelChanges()
                }
            }
            store.stageRole(.mirror(backend.peers[0].id), on: backend.screen.id)
            await store.applyEdits(on: backend.screen.id)
            XCTAssertNil(store.preview)
            XCTAssertNil(store.busy)
            XCTAssertEqual(backend.writes, ["role", "role"])
            XCTAssertEqual(DisplayLayout(backend.scan()), initial)
        }
    }

    func testRepeatedNamesMirrorSourceAndMultiDisplayRoles() throws {
        let backend = pair()
        let id = backend.screen.id
        let panel = backend.peers[0].id
        let second = Display.Identity(number: 881_016, simulated: true)
        let other = Display(id: second, name: backend.screen.name, modes: [],
                            placement: .init(frame: CGRect(x: -1920, y: 0, width: 1920, height: 1080), main: false))
        backend.peers.append(other)
        let builtIn = try XCTUnwrap(DisplayRoleMenu(backend.scan(), for: panel))
        XCTAssertEqual(builtIn.choices.map(builtIn.title),
                       ["Main display", "Extended display", "Mirror for 4K monitor (1)", "Mirror for 4K monitor (2)"])
        let selected = try XCTUnwrap(DisplayRoleMenu(backend.scan(), for: id))
        let mirror = try XCTUnwrap(selected.change(to: .mirror(second)))
        try backend.arrange(mirror.target, expecting: mirror.before)
        let menus = try XCTUnwrap(DisplayRoleMenu(backend.scan(), for: second))
        XCTAssertFalse(menus.choices.contains(.mirror(id)))
        XCTAssertFalse(menus.choices.contains(.mirror(panel)))
        let main = try XCTUnwrap(menus.change(to: .main))
        XCTAssertEqual(main.target.role(of: id), .mirror(second))
        XCTAssertEqual(try main.target.commands(from: main.before),
                       [.origin(second.number, 0, 0), .origin(panel.number, 1920, 0)])
        let changeMonitor = try XCTUnwrap(DisplayRoleMenu(backend.scan(), for: id)?.change(to: .mirror(panel)))
        XCTAssertEqual(try changeMonitor.target.commands(from: changeMonitor.before),
                       [.mirror(id.number, 0), .mirror(id.number, panel.number)])
    }

    func testSingleInactiveInvalidAndFixedMirrorConfigurationsDoNotOfferChanges() {
        let backend = pair()
        let id = backend.screen.id
        backend.peers[0].inactive = true
        XCTAssertNil(DisplayRoleMenu(backend.scan(), for: id))
        XCTAssertFalse(ArrangementSettings.available(backend.scan()))
        backend.peers[0].inactive = false
        XCTAssertNil(DisplayRoleMenu(backend.scan() + [backend.screen], for: id))
        backend.screen.placement?.fixedMirror = true
        XCTAssertNil(DisplayRoleMenu(backend.scan(), for: id))
        backend.screen.placement?.fixedMirror = false
        backend.screen.mirrored = true
        backend.screen.placement?.source = 987654
        XCTAssertNil(DisplayRoleMenu(backend.scan(), for: id))
        backend.screen.placement?.source = id.number
        XCTAssertNil(DisplayRoleMenu(backend.scan(), for: id))
        backend.screen.placement = nil
        XCTAssertNil(DisplayRoleMenu(backend.scan(), for: id))
    }

    func testCombinedHiDPIMenuIncludesOnlyActualScalesInOrder() throws {
        for angle in DisplayRotation.allCases {
            let backend = BetaFiveDisplays(rotation: angle)
            let old = try XCTUnwrap(OutputOptions(display: backend.screen))
            XCTAssertEqual(old.densityMenu.first?.menuLabel, "Off")
            XCTAssertFalse(old.densityMenu.map(\.menuLabel).contains("On · 1×"))
            let one = Mode(id: 2001, width: 3840, height: 2160, pixelsWide: 7680, pixelsHigh: 4320,
                           hz: 60).oriented(from: .standard, to: angle)
            backend.screen.modes.append(one)
            let new = try XCTUnwrap(OutputOptions(display: backend.screen))
            let available = new.densityMenu
            XCTAssertEqual(available.prefix(2).map(\.menuLabel), ["Off", "On · 1×"])
            XCTAssertTrue(available.map(\.menuLabel).contains("On · 1.5×"))
            XCTAssertTrue(available.map(\.menuLabel).contains("On · 2×"))
            XCTAssertEqual(available.map(\.factor), available.map(\.factor).sorted())
            XCTAssertEqual(new.changingZoom(available[1])?.mode, one)
            for item in available {
                let target = try XCTUnwrap(new.changingZoom(item))
                XCTAssertEqual(target.zoom, item)
                XCTAssertEqual(target.signal.resolution, new.size)
                XCTAssertEqual(new.selecting(target).previews, new.previews)
            }
        }
    }

    func testMonitorAndLidUseASingleClosedOutline() {
        for ratio: CGFloat in [0.5625, 1, 1.6, 2.4] {
            let path = MonitorOutline().path(in: CGRect(x: 0, y: 0, width: 86 * ratio, height: 98))
            var count = 0
            path.forEach { if case .closeSubpath = $0 { count += 1 } }
            XCTAssertEqual(count, 1)
        }
    }
}
