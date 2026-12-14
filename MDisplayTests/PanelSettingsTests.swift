import SwiftUI
import XCTest

@MainActor
final class PanelSettingsTests: XCTestCase {
    func testBuiltInInventoryIsReadOnly() throws {
        let service = MacDisplays()
        for screen in try service.scan() where screen.builtIn && screen.panelAvailable {
            let choices = try XCTUnwrap(PanelSizes(screen))
            XCTAssertTrue(choices.rates.contains(choices.selected))
            XCTAssertTrue(choices.sizes.contains { $0.sameSize(as: choices.selected) })
            XCTAssertTrue(choices.previews.count <= 5)
            if let preset = screen.panel?.preset { XCTAssertTrue(screen.panel?.presets.contains(preset) == true) }
            print("Read-only built-in panel", screen.panelPixels?.label ?? "unknown",
                  choices.previews.map(choices.label), choices.rates.map { screen.panelRate($0, mac: service.computer) },
                  "auto", screen.panel?.automatic as Any, "tone", screen.panel?.trueTone as Any,
                  "preset", screen.panel?.preset?.name ?? "none", screen.panel?.presets.count ?? 0)
        }
    }
}

extension PanelSettingsTests {
    private func laptop(clock: @escaping () -> TimeInterval = { 1 }) throws -> (BetaFiveDisplays, DisplayStore, Display) {
        let backend = BetaFiveDisplays()
        backend.attachPanel()
        let store = betaFiveStore(backend, clock: clock)
        let screen = try XCTUnwrap(backend.peers.first)
        store.select(screen.id)
        return (backend, store, screen)
    }

    private func settle(_ store: DisplayStore) async {
        for _ in 0..<60 where store.busy != nil { await Task.yield() }
        XCTAssertNil(store.busy)
    }

    func testNotebookAndIMacActivateJustTheirScreenPreservingPhysicalSockets() throws {
        let (backend, store, panel) = try laptop()
        for model in ["MacBookAir10,1", "Mac14,2", "Mac17,4", "MacBookPro17,1", "Mac18,1", "MacBookPro18,2",
                      "Mac17,5", "iMac21,1", "Mac18,4"] {
            let profile = MacProfile.identify(model)
            for size in [CGSize(width: 460, height: 235), CGSize(width: 696, height: 510)] {
                let map = ConnectionMap(size: size, profile: profile, screens: backend.scan())
                let frame = try XCTUnwrap(map.panelPath?.boundingRect)
                let center = CGPoint(x: frame.midX, y: frame.midY)
                XCTAssertEqual(map.part(at: center), .panel(panel.id), model)
                XCTAssertNotEqual(map.part(at: CGPoint(x: frame.midX, y: frame.maxY + 20)), .panel(panel.id))
                for item in map.sockets { XCTAssertEqual(map.part(at: item.value), .port(item.key), model) }
                if profile.body.isNotebook {
                    XCTAssertNil(map.part(at: CGPoint(x: frame.minX + 1, y: frame.maxY - 2)))
                    XCTAssertNil(map.part(at: CGPoint(x: frame.midX, y: map.computer.maxY - 35)))
                }
                let cardSize = CGSize(width: 245, height: 149)
                let start = ConnectionMap.bubbleCenter(pointer: center, box: cardSize, in: size)
                let moved = ConnectionMap.bubbleCenter(pointer: CGPoint(x: frame.maxX - 35, y: frame.midY), box: cardSize, in: size)
                XCTAssertNotEqual(start, moved)
                for point in [start, moved] {
                    let card = CGRect(x: point.x - cardSize.width / 2, y: point.y - cardSize.height / 2,
                                      width: cardSize.width, height: cardSize.height)
                    XCTAssertTrue(CGRect(origin: .zero, size: size).contains(card))
                }
            }
        }
        let map = ConnectionMap(size: .init(width: 650, height: 400), profile: backend.computer, screens: store.displays)
        let card = Overview(store: store).info(.panel(panel.id), map: map)
        XCTAssertTrue(card.contains("Native · 3024 × 1964"))
        XCTAssertTrue(card.contains("Looks like 1512 × 982 · HiDPI"))
        XCTAssertTrue(card.contains("ProMotion · up to 120 Hz"))
        XCTAssertTrue(card.contains("Apple XDR Display (P3-1600 nits)"))
        let mini = ConnectionMap(size: map.size, profile: MacProfile.identify("Macmini9,1"), screens: store.displays)
        XCTAssertNil(mini.panelPath)
        let closed = ConnectionMap(size: map.size, profile: backend.computer, screens: [backend.screen])
        XCTAssertNil(closed.panelPath)
        XCTAssertTrue(Overview(store: store).info(.panel(panel.id), map: closed).isEmpty)
    }

    func testStandalonePanelStaysSelectedAcrossHotPlugDuringEditsAndPreview() async throws {
        for duringPreview in [false, true] {
            let service = BetaFiveDisplays()
            service.attachPanel()
            service.disconnected = true
            let store = betaFiveStore(service)
            let panel = try XCTUnwrap(service.peers.first)
            XCTAssertEqual(store.displays.count, 1)
            XCTAssertFalse(ArrangementSettings.available(store.displays))
            store.select(panel.id)
            store.stagePanel(.automatic(false), on: panel.id)
            XCTAssertTrue(store.hasOutputEdits)
            if duringPreview { await store.applyEdits(on: panel.id) }
            service.disconnected = false
            store.refresh()
            XCTAssertTrue(ArrangementSettings.available(store.displays))
            XCTAssertEqual(store.selected?.id, panel.id)
            if duringPreview {
                XCTAssertTrue(store.confirmed)
                store.revert()
                await settle(store)
                XCTAssertEqual(service.peers.first?.panel?.automatic, true)
            } else {
                XCTAssertTrue(store.hasOutputEdits)
                XCTAssertTrue(service.writes.isEmpty)
                store.discardEdits()
            }
            XCTAssertFalse(store.hasOutputEdits)
        }
    }

    func testNativeScalingMenuFiltersLetterboxingPreservesRateAndIncludesExistingDesktop() throws {
        let (backend, _, panel) = try laptop()
        let menu = try XCTUnwrap(PanelSizes(panel))
        XCTAssertEqual(menu.sizes.map(menu.label), ["1024 × 665","1147 × 745","1352 × 878","1512 × 982 (Default)","1800 × 1169"])
        XCTAssertEqual(menu.rates.map { panel.panelRate($0, mac: backend.computer) },
                       ["ProMotion","60 Hz","59.94 Hz","50 Hz","48 Hz","47.95 Hz"])
        XCTAssertEqual(menu.sizes.count, menu.previews.count)
        XCTAssertEqual(menu.nativeWidth, 3024)
        for rate in menu.rates {
            let rerated = try XCTUnwrap(PanelSizes(panel, selection: rate))
            for size in rerated.sizes {
                XCTAssertEqual(size.hz, rate.hz)
                XCTAssertTrue(panel.choices.contains(size))
            }
        }
        var atypical = panel
        atypical.current = panel.modes.last
        let more = try XCTUnwrap(PanelSizes(atypical))
        XCTAssertEqual(more.previews.count, 5)
        XCTAssertFalse(more.previews.contains(more.selected))
        XCTAssertEqual(more.previews.map(more.label), menu.previews.map(menu.label))
        XCTAssertTrue(more.previews.contains { more.standard?.sameSize(as: $0) == true })
        XCTAssertNil(PanelSizes(backend.screen))
        XCTAssertFalse(DisplaysSection.allCases.contains { $0.url.absoluteString.contains("arrangementSection") })
    }

    func testDraftIsLocalAndChangingMonitorsCannotWriteThePanel() async throws {
        let (backend, store, panel) = try laptop()
        store.stagePanel(.trueTone(false), on: backend.screen.id)
        XCTAssertNil(store.pendingPanel)
        store.stagePanel(.trueTone(false), on: panel.id)
        store.stageRole(.extended, on: panel.id)
        XCTAssertNil(store.pendingRole)
        XCTAssertTrue(store.hasModeEdits)
        store.discardEdits()
        XCTAssertFalse(store.hasOutputEdits)
        store.stagePanel(.automatic(false), on: panel.id)
        store.stagePanel(.automatic(true), on: panel.id)
        XCTAssertFalse(store.hasOutputEdits)
        store.stagePanel(.trueTone(false), on: panel.id)
        store.select(backend.screen.id)
        await store.applyEdits(on: panel.id)
        XCTAssertNil(store.pendingPanel)
        XCTAssertTrue(backend.writes.isEmpty)
        XCTAssertFalse(panel.canConfigure)
        XCTAssertNotNil(panel.restriction)
        XCTAssertFalse(store.canReadMonitor && store.selection == panel.id)
    }
}

extension PanelSettingsTests {
    private func combined(_ store: DisplayStore, _ panel: Display) throws {
        let target = try XCTUnwrap(panel.choices.first { $0.width == 1800 && $0.hz == 60 })
        let preset = try XCTUnwrap(panel.panel?.presets.first { $0.index == 1 })
        store.stagePanel(.desktop(target), on: panel.id)
        store.stagePanel(.preset(preset), on: panel.id)
        store.stagePanel(.automatic(false), on: panel.id)
        store.stagePanel(.trueTone(false), on: panel.id)
    }

    func testChangesShareOneCountdownAndRestoreAllFourFields() async throws {
        for path in ["keep", "revert", "quit", "timeout"] {
            var now = 15.0
            let (backend, store, panel) = try laptop(clock: { now })
            let original = try XCTUnwrap(PanelState(panel))
            let oldExternal = backend.screen.current
            try combined(store, panel)
            let target = try XCTUnwrap(store.pendingPanel?.target)
            XCTAssertTrue(backend.writes.isEmpty)
            await store.applyEdits(on: panel.id)
            XCTAssertTrue(store.confirmed, path)
            XCTAssertTrue(store.preview?.summary.contains("1800 × 1169 · 60 Hz") == true)
            XCTAssertTrue(store.preview?.summary.contains("True Tone off") == true)
            XCTAssertEqual(store.seconds, 15)
            XCTAssertNil(store.pendingPanel)
            XCTAssertEqual(PanelState(backend.peers[0]), target)
            XCTAssertEqual(backend.writes, ["panel mode", "panel preset", "automatic", "tone"])
            var ended = false
            switch path {
            case "keep": store.keep()
            case "quit": XCTAssertTrue(store.prepareToQuit { ended = true })
            case "timeout": now += 15; store.tick()
            default: store.revert()
            }
            await settle(store)
            XCTAssertEqual(ended, path == "quit")
            XCTAssertNil(store.preview)
            XCTAssertEqual(PanelState(backend.peers[0]), path == "keep" ? target : original)
            XCTAssertEqual(backend.screen.current, oldExternal)
            XCTAssertTrue(backend.rearrangements.isEmpty)
        }
    }

    func testPartialChangesAreReversedIncludingThrowAfterSuccessfulWrite() async throws {
        for fault in ["panel mode","panel preset","automatic","tone","close"] {
            let (backend, store, panel) = try laptop()
            let original = try XCTUnwrap(PanelState(panel))
            try combined(store, panel)
            if fault == "close" {
                backend.onWrite = { [weak backend, weak store] _ in
                    backend?.onWrite = nil
                    store?.cancelChanges()
                }
            } else { backend.failAfter = fault }
            await store.applyEdits(on: panel.id)
            XCTAssertNil(store.preview)
            XCTAssertFalse(store.locked)
            XCTAssertFalse(backend.writes.isEmpty)
            XCTAssertEqual(PanelState(backend.peers[0]), original, fault)
        }
    }

    func testReferenceModeDisablesLightingAndRevertingRestoresManualChoices() async throws {
        let (backend, store, panel) = try laptop()
        backend.peers[0].panel?.automatic = false
        backend.peers[0].panel?.trueTone = false
        store.refresh()
        let original = try XCTUnwrap(PanelState(backend.peers[0]))
        let reference = try XCTUnwrap(panel.panel?.presets.last)
        store.stagePanel(.preset(reference), on: panel.id)
        store.stagePanel(.automatic(true), on: panel.id)
        store.stagePanel(.trueTone(true), on: panel.id)
        XCTAssertNil(store.pendingPanel?.target.automatic)
        XCTAssertNil(store.pendingPanel?.target.trueTone)
        await store.applyEdits(on: panel.id)
        XCTAssertTrue(store.confirmed)
        XCTAssertEqual(backend.writes, ["panel preset"])
        XCTAssertEqual(store.selected?.panel?.preset, reference)
        XCTAssertNil(store.selected?.panel?.automatic)
        store.revert()
        await settle(store)
        XCTAssertEqual(PanelState(backend.peers[0]), original)
        XCTAssertEqual(backend.writes, ["panel preset","panel preset","automatic","tone"])
    }

    func testReferenceModeCanReturnToAnAdjustablePresetAndICCPanelCanChangeProfile() async throws {
        let (backend, store, panel) = try laptop()
        let reference = try XCTUnwrap(panel.panel?.presets.last)
        let standard = try XCTUnwrap(panel.panel?.presets.first)
        backend.peers[0].panel = BuiltInPanel(preset: reference, presets: [standard,reference])
        store.refresh()
        store.stagePanel(.preset(standard), on: panel.id)
        await store.applyEdits(on: panel.id)
        XCTAssertTrue(store.confirmed)
        store.keep()
        XCTAssertEqual(store.selected?.panel?.trueTone, true)
        backend.peers[0].panel = BuiltInPanel()
        let factory = DisplayColorProfile(id: "factory", name: "Built-in Display", url: nil)
        backend.peers[0].profiles = DisplayProfiles(active: factory, options: [backend.p3, factory])
        store.refresh()
        store.stagePanel(.preset(standard), on: panel.id)
        XCTAssertFalse(store.hasOutputEdits)
        store.stagePanel(.profile(backend.p3), on: panel.id)
        await store.applyEdits(on: panel.id)
        XCTAssertTrue(store.confirmed)
        XCTAssertEqual(backend.peers[0].profiles?.active, backend.p3)
        store.revert()
        await settle(store)
        XCTAssertEqual(store.selected?.profiles?.active, factory)
        XCTAssertEqual(backend.writes, ["panel preset","panel ICC","panel ICC"])
    }

    func testMissingPresetReplacedMonitorAndOutsideLightingAreNeverOverwritten() async throws {
        for point in ["missing", "external", "unplug", "refresh", "mirrored"] {
            let (backend, store, panel) = try laptop()
            try combined(store, panel)
            if point == "missing" {
                backend.peers[0].panel?.presets.remove(at: 1)
                await store.applyEdits(on: panel.id)
                XCTAssertTrue(backend.writes.isEmpty)
            } else if point == "mirrored" {
                backend.peers[0].mirrored = true
                store.refresh()
                XCTAssertNil(store.pendingPanel)
                XCTAssertTrue(backend.writes.isEmpty)
            } else {
                await store.applyEdits(on: panel.id)
                XCTAssertTrue(store.confirmed)
                let count = backend.writes.count
                if point == "unplug" { backend.peers = [] }
                else { backend.peers[0].panel?.automatic = true }
                if point == "refresh" { store.keep() }
                else { store.revert() }
                await settle(store)
                XCTAssertEqual(backend.writes.count, count)
            }
            XCTAssertNil(store.preview)
            XCTAssertFalse(store.hasOutputEdits)
        }
    }
}
