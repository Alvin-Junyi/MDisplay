import SwiftUI
import XCTest

@MainActor
final class BetaEightTests: XCTestCase {
    /// Inventory only. All tests that write use synthetic backends.
    func testLiveDisplayMenusReadOnly() throws {
        for screen in try MacDisplays().scan() where screen.canConfigure {
            let link = screen.link
            let catalog = OutputOptions(display: screen)
            print("B8 connection", link?.route ?? "unknown", "current", link?.now?.label ?? "unknown",
                  "desktop", screen.current?.summary ?? "unknown", "manual signal", catalog != nil)
            let adaptive = screen.choices.filter { $0.adaptive != nil }
            print("B8 adaptive", adaptive.count, "desktop modes", Set(adaptive.map(\.rate)).sorted())
            guard screen.restriction == nil else { continue }
            let desktops = try XCTUnwrap(DesktopOptions(display: screen))
            let menu = try XCTUnwrap(OutputMenu(physical: catalog, desktop: desktops))
            XCTAssertTrue(menu.rates.contains(menu.selection.rate))
            XCTAssertTrue(menu.zooms.contains(menu.selection.zoom))
            XCTAssertTrue(menu.resolutions.contains(menu.size))
            print("B8 menu", menu.size.label, menu.selection.zoom.menuLabel, menu.rates.map(\.label))
            print("B8 choices", menu.resolutions.map(\.label), menu.densityMenu.map(\.menuLabel))
            for zoom in menu.zooms {
                let target = try XCTUnwrap(menu.changingZoom(zoom))
                if case .desktop(let choice) = target {
                    let rates = desktops.selecting(choice).rates
                    print("B8 scale", zoom.description, rates.map(\.label))
                    XCTAssertEqual(choice.zoom, zoom)
                    XCTAssertTrue(screen.choices.contains(choice.mode))
                }
            }
            for rate in menu.rates {
                let target = try XCTUnwrap(menu.changingRate(rate))
                XCTAssertEqual(target.rate, rate)
                if case .desktop(let entry) = target {
                    XCTAssertEqual(entry.mode.adaptive != nil, rate.variable)
                    XCTAssertTrue(screen.modes.contains(entry.mode))
                    if entry != desktops.active {
                        let change = try XCTUnwrap(OutputChange(display: screen, to: nil, desktop: entry))
                        XCTAssertTrue(change.valid(on: screen))
                    }
                }
            }
            for item in adaptive {
                XCTAssertTrue(screen.modes.contains(item))
                if let floor = item.adaptive?.minimum {
                    XCTAssertGreaterThan(floor, 0)
                    XCTAssertLessThan(floor, item.hz)
                }
            }
        }
    }
}

/// Simulate a connection that publishes physical timings and desktop modes
/// but has no writable color formats. No IDs refer to live monitors.
@MainActor
extension BetaFiveDisplays {
    func addAdaptiveModes(at hz: Double, minimum: Double? = 48) {
        let source = screen.modes.filter { $0.hz == hz && $0.adaptive == nil }
        for mode in source where (mode.hiDPI && [1920, 2560].contains(max(mode.width, mode.height))) ||
                (!mode.hiDPI && max(mode.width, mode.height) == 3840) {
            screen.modes.append(Mode(id: mode.id + 2000, width: mode.width, height: mode.height,
                                     pixelsWide: mode.pixelsWide, pixelsHigh: mode.pixelsHigh, hz: hz,
                                     isNative: mode.isNative, adaptive: AdaptiveRefresh(minimum: minimum, maximum: hz)))
        }
    }

    static func managed(rotation: DisplayRotation = .standard, variable: Bool = true,
                        identifiable: Bool = false) -> BetaFiveDisplays {
        let service = BetaFiveDisplays(rotation: rotation, identifiable: identifiable, name: "4K Adaptive Display")
        service.screen.modes.removeAll { $0.hz == 165 && max($0.width, $0.height) == 3200 }
        if variable { service.addAdaptiveModes(at: 165) }
        service.screen.current = service.screen.modes.first {
            $0.hz == 165 && $0.hiDPI && $0.isNative && $0.adaptive == nil
        }
        let high = SignalTiming(width: 3840, height: 2160, hz: 164.991)
        var timings = [high]
        for hz in [30.0, 60, 120] {
            timings.append(SignalTiming(width: 3840, height: 2160, hz: hz))
        }
        timings.append(SignalTiming(width: 2560, height: 1440, hz: 60))
        timings.append(SignalTiming(width: 1920, height: 1080, hz: 60))
        service.screen.link = DisplayLink(now: high, maximum: high,
                                         advertised: MonitorCapabilities(y444: true, y422: true, pq: true),
                                         route: "USB-C → DisplayPort", currentRange: "SDR", timings: timings)
        return service
    }
}

extension BetaEightTests {
    private func menu(_ store: DisplayStore) throws -> OutputMenu {
        let screen = try XCTUnwrap(store.selected)
        return try XCTUnwrap(store.outputMenu(for: screen))
    }

    private func settle(_ store: DisplayStore) async throws {
        for _ in 0..<200 where store.busy != nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNil(store.busy)
    }

    func testManagedConnectionUsesPhysicalSizeAndStableZoomSuggestions() throws {
        let backend = BetaFiveDisplays.managed()
        let store = betaFiveStore(backend)
        let initial = try menu(store)
        XCTAssertNil(initial.physical)
        XCTAssertFalse(initial.showsDesktopSizes)
        XCTAssertEqual(initial.resolutions.map(\.label), ["3840 × 2160", "2560 × 1440", "1920 × 1080"])
        XCTAssertEqual(initial.size.label, "3840 × 2160")
        XCTAssertEqual(initial.selection.zoom.equivalent, "1920 × 1080")
        XCTAssertEqual(initial.selection.zoom.factor, 2)
        XCTAssertEqual(initial.densityMenu.first?.menuLabel, "Off")
        XCTAssertEqual(initial.previews.count, 5)
        let zoom = try XCTUnwrap(initial.zooms.first { $0.factor == 1.5 })
        store.stageMenu(initial.changingZoom(zoom), on: backend.screen.id)
        let scaled = try menu(store)
        XCTAssertEqual(scaled.size, initial.size)
        XCTAssertEqual(scaled.selection.zoom.equivalent, "2560 × 1440")
        XCTAssertEqual(store.pendingOutput?.after.mode.pixelsWide, 5120)
        XCTAssertEqual(scaled.rates, initial.rates)
        XCTAssertEqual(scaled.previews, initial.previews)
        let other = try XCTUnwrap(initial.zooms.first { !initial.previews.contains($0) })
        store.stageMenu(scaled.changingZoom(other), on: backend.screen.id)
        let custom = try menu(store)
        XCTAssertEqual(custom.selection.zoom, other)
        XCTAssertEqual(custom.previews, initial.previews)
        XCTAssertFalse(custom.previews.contains(custom.selection.zoom))
        XCTAssertTrue(backend.writes.isEmpty)
    }

    func testRefreshListHasTwoDistinctModesAtOneCeilingAndDependsOnZoomAndSize() throws {
        let backend = BetaFiveDisplays.managed()
        let store = betaFiveStore(backend)
        let id = backend.screen.id
        let original = try menu(store)
        XCTAssertEqual(original.rates.map(\.label), ["Variable (48–165 Hz)", "165 Hz", "120 Hz", "60 Hz", "30 Hz"])
        XCTAssertFalse(original.selection.rate.variable)
        let variable = try XCTUnwrap(original.rates.first(where: \.variable))
        let choice = try XCTUnwrap(original.changingRate(variable))
        store.stageMenu(choice, on: id)
        XCTAssertEqual(try menu(store).selection, choice)
        XCTAssertNotEqual(store.pendingOutput?.after.mode.id, backend.screen.current?.id)
        XCTAssertEqual(store.pendingOutput?.after.mode.hz, backend.screen.current?.hz)
        XCTAssertTrue(store.pendingOutput?.summary.contains(variable.label) == true)
        let supported = try XCTUnwrap(original.zooms.first { $0.factor == 1.5 })
        store.stageMenu(try menu(store).changingZoom(supported), on: id)
        XCTAssertEqual(try menu(store).selection.rate, variable)
        let limited = try XCTUnwrap(original.zooms.first { $0.width == 3200 })
        store.stageMenu(try menu(store).changingZoom(limited), on: id)
        let reduced = try menu(store)
        XCTAssertEqual(reduced.rates.map(\.hertz), [120, 60, 30])
        XCTAssertEqual(reduced.selection.rate.hertz, 120)
        XCTAssertNil(reduced.changingRate(variable))
        store.stageMenu(reduced.changingResolution(OutputSize(width: 2560, height: 1440)), on: id)
        let lower = try menu(store)
        XCTAssertEqual(lower.rates.map(\.label), ["60 Hz"])
        XCTAssertEqual(lower.zooms.map(\.hiDPI), [false])
        XCTAssertNil(lower.changingZoom(supported))
        XCTAssertNil(lower.changingRate(variable))
        store.discardEdits()
        XCTAssertEqual(try menu(store).selection, original.selection)
        XCTAssertFalse(store.hasOutputEdits)
        XCTAssertTrue(backend.writes.isEmpty)
    }

    func testVariablePreviewRevertTimeoutAndReturnToFixedAtSameHz() async throws {
        for timeout in [false, true] {
            let backend = BetaFiveDisplays.managed()
            var time = 100.0
            let store = betaFiveStore(backend, clock: { time })
            let initial = try menu(store)
            let id = backend.screen.id
            let fixed = backend.screen.current
            let variable = try XCTUnwrap(initial.rates.first(where: \.variable))
            store.stageMenu(initial.changingRate(variable), on: id)
            store.stageMenu(try menu(store).changingRate(initial.selection.rate), on: id)
            XCTAssertFalse(store.hasOutputEdits)
            store.stageMenu(initial.changingRate(variable), on: id)
            XCTAssertTrue(backend.writes.isEmpty)
            await store.applyEdits(on: id)
            XCTAssertTrue(store.confirmed, store.message ?? "Missing preview")
            XCTAssertEqual(store.seconds, 15)
            XCTAssertTrue(store.preview?.summary.contains(variable.label) == true)
            XCTAssertEqual(backend.writes, ["desktop"])
            XCTAssertEqual(backend.screen.current?.adaptive?.minimum, 48)
            XCTAssertEqual(try menu(store).selection.rate, variable)
            if timeout {
                time += 14
                store.tick()
                XCTAssertEqual(store.seconds, 1)
                time += 1
                store.tick()
            } else { store.revert() }
            try await settle(store)
            XCTAssertEqual(backend.writes, ["desktop", "desktop"])
            XCTAssertEqual(backend.screen.current, fixed)
            XCTAssertEqual(try menu(store).selection.rate, initial.selection.rate)
            XCTAssertNil(store.preview)
            XCTAssertFalse(store.hasOutputEdits)
        }
    }

    func testAdaptiveIdentitySurvivesSavingIDChangesAndOldFixedProfiles() async throws {
        let service = BetaFiveDisplays.managed()
        let store = betaFiveStore(service)
        let fixed = try XCTUnwrap(service.screen.current)
        let initial = try menu(store)
        let rate = try XCTUnwrap(initial.rates.first(where: \.variable))
        store.stageMenu(initial.changingRate(rate), on: service.screen.id)
        await store.applyEdits(on: service.screen.id)
        XCTAssertTrue(store.confirmed)
        store.keep()
        XCTAssertNil(store.preview)
        let current = try XCTUnwrap(service.screen.current)
        XCTAssertFalse(current.sameSettings(as: fixed))
        XCTAssertEqual(current.adaptive?.minimum, 48)
        let encoded = try JSONEncoder().encode(SavedMode(current))
        let saved = try JSONDecoder().decode(SavedMode.self, from: encoded)
        let previous = Data(#"{"w":1920,"h":1080,"pw":3840,"ph":2160,"hz":165}"#.utf8)
        let legacy = try JSONDecoder().decode(SavedMode.self, from: previous)
        XCTAssertEqual(legacy.match(service.screen), fixed)
        XCTAssertEqual(saved.match(service.screen), current)
        service.screen.current = fixed
        service.screen.modes.removeAll { $0.adaptive != nil }
        XCTAssertNil(saved.match(service.screen))
        service.screen.modes.append(Mode(id: 9500, width: current.width, height: current.height,
                                        pixelsWide: current.pixelsWide, pixelsHigh: current.pixelsHigh,
                                        hz: current.hz, adaptive: current.adaptive))
        XCTAssertEqual(saved.match(service.screen)?.id, 9500)
        XCTAssertEqual(legacy.match(service.screen), fixed)
    }
}

extension BetaEightTests {
    func testDriverWithFixedOnlyOrIncompleteSignalListsUsesSameControls() throws {
        let service = BetaFiveDisplays.managed(variable: false)
        let store = betaFiveStore(service)
        let expected = try menu(store)
        XCTAssertFalse(expected.rates.contains(where: \.variable))
        let fake = OutputRate(hertz: 165, variable: true, minimum: 48)
        XCTAssertNil(expected.changingRate(fake))
        service.install(service.rows[6], writable: false)
        store.refresh()
        XCTAssertEqual(try menu(store).rates, expected.rates)
        XCTAssertEqual(try menu(store).densityMenu, expected.densityMenu)
        XCTAssertTrue(service.screen.hasIndependentHDR)
        store.stageHDR(true)
        XCTAssertEqual(store.stagedHDR, true)
        store.discardEdits()
        service.rows.append(service.rows[6])
        service.install(service.rows[6])
        store.refresh()
        XCTAssertNil(try menu(store).physical)
        XCTAssertEqual(try menu(store).previews, expected.previews)
        service.screen.link = nil
        store.refresh()
        let noLink = try menu(store)
        XCTAssertTrue(noLink.showsDesktopSizes)
        XCTAssertEqual(noLink.selection.zoom, expected.selection.zoom)
        XCTAssertFalse(noLink.resolutions.contains(where: { $0.width == 5120 }))
        XCTAssertFalse(noLink.rates.contains(where: \.variable))
        XCTAssertNil(store.formats)
        XCTAssertNil(store.capabilities)
        XCTAssertTrue(service.writes.isEmpty)
    }

    func testNoInventedAdaptiveRangesWhenMetadataMissingOrInvalid() throws {
        for value: Double? in [nil, -1, 0, .nan, .infinity, 165, 180] {
            let service = BetaFiveDisplays.managed(variable: false)
            service.addAdaptiveModes(at: 165, minimum: value)
            let options = try menu(betaFiveStore(service))
            let adaptive = try XCTUnwrap(options.rates.first(where: \.variable))
            XCTAssertNil(adaptive.minimum)
            XCTAssertEqual(adaptive.label, "Variable (up to 165 Hz)")
            XCTAssertNotNil(options.changingRate(adaptive))
            XCTAssertTrue(options.rates.contains { !$0.variable && $0.hertz == 165 })
        }
        let managed = Mode(id: 104, width: 1920, height: 1080, pixelsWide: 1920, pixelsHigh: 1080, hz: 0)
        XCTAssertFalse(managed.outputRate.variable)
        XCTAssertEqual(managed.rate, "System managed")
    }

    func testUnrestorableOrRestrictedScreensNeverStageAnOutput() throws {
        let service = BetaFiveDisplays.managed()
        let baseline = service.screen
        let store = betaFiveStore(service)
        let initial = try menu(store)
        let target = initial.changingRate(try XCTUnwrap(initial.rates.first(where: \.variable)))
        for issue in 0...4 {
            service.screen = baseline
            switch issue {
            case 0: service.screen.inactive = true
            case 1: service.screen.mirrored = true
            case 2: service.screen.current = nil
            case 3: service.screen.modes = []
            default: service.screen.current?.allowed = false
            }
            store.refresh()
            let screen = try XCTUnwrap(store.selected)
            XCTAssertNil(store.outputMenu(for: screen))
            store.stageMenu(target, on: screen.id)
            XCTAssertFalse(store.hasOutputEdits)
        }
        XCTAssertTrue(service.writes.isEmpty)
    }

    func testHotSwapSameIdentityDropsStaleColorAndAdaptiveDraft() async throws {
        let service = BetaFiveDisplays.managed()
        let store = betaFiveStore(service)
        let before = try menu(store)
        let target = try XCTUnwrap(before.changingRate(try XCTUnwrap(before.rates.first(where: \.variable))))
        store.stageMenu(target, on: service.screen.id)
        XCTAssertTrue(store.hasOutputEdits)
        service.screen.modes.removeAll { $0.adaptive != nil }
        service.screen.link?.route = "HDMI"
        service.install(service.rows[6])
        store.refresh()
        let hdmi = try menu(store)
        XCTAssertNotNil(hdmi.physical)
        XCTAssertNotNil(store.formats)
        XCTAssertFalse(hdmi.rates.contains(where: \.variable))
        XCTAssertNil(store.pendingOutput)
        store.stageMenu(target, on: service.screen.id)
        XCTAssertFalse(store.hasOutputEdits)
        store.stageMenu(hdmi.changingRate(try XCTUnwrap(hdmi.rates.first { $0.hertz == 60 })), on: service.screen.id)
        XCTAssertTrue(store.hasOutputEdits)
        service.screen = BetaFiveDisplays.managed().screen
        store.refresh()
        XCTAssertNil(store.formats)
        XCTAssertNil(store.pendingOutput)
        XCTAssertEqual(try menu(store).rates, before.rates)
        XCTAssertEqual(try menu(store).selection, before.selection)
        await store.applyEdits(on: service.screen.id)
        XCTAssertTrue(service.writes.isEmpty)
    }

    func testLostAdaptiveModeBeforeApplyAndUnverifiedTimingAfterApply() async throws {
        for beforeWrite in [true, false] {
            let service = BetaFiveDisplays.managed()
            let store = betaFiveStore(service)
            let initial = try menu(store)
            let current = service.screen.current
            let now = service.screen.link?.now
            store.stageMenu(initial.changingRate(try XCTUnwrap(initial.rates.first(where: \.variable))), on: service.screen.id)
            if beforeWrite {
                service.screen.modes.removeAll { $0.adaptive != nil }
            } else {
                service.onWrite = { [weak service] kind in
                    guard let service, kind == "desktop" else { return }
                    let bad = SignalTiming(width: 1920, height: 1080, hz: 60)
                    let observed = service.screen.current?.adaptive == nil ? now : bad
                    service.screen.link?.now = observed
                }
            }
            await store.applyEdits(on: service.screen.id)
            XCTAssertNil(store.preview)
            XCTAssertEqual(service.writes, beforeWrite ? [] : ["desktop", "desktop"])
            XCTAssertEqual(service.screen.current, current)
            XCTAssertEqual(service.screen.link?.now, now)
        }
    }

    func testManagedResolutionReadbackAndUndo() async throws {
        let service = BetaFiveDisplays.managed()
        let initialTiming = service.screen.link?.now
        let store = betaFiveStore(service)
        let desktop = try menu(store)
        let id = service.screen.id
        let lower = try XCTUnwrap(desktop.changingResolution(OutputSize(width: 2560, height: 1440)))
        store.stageMenu(lower, on: id)
        let expected = try XCTUnwrap(store.pendingOutput?.desktop?.timing)
        service.onWrite = { [weak service] kind in
            guard let service, kind == "desktop" else { return }
            let observed = service.screen.current?.hiDPI == true ? initialTiming : expected
            service.screen.link?.now = observed
        }
        await store.applyEdits(on: id)
        XCTAssertTrue(store.confirmed, store.message ?? "")
        XCTAssertEqual(service.screen.link?.now, expected)
        XCTAssertEqual(try menu(store).selection, lower)
        store.revert()
        try await settle(store)
        XCTAssertEqual(service.screen.link?.now, initialTiming)
        XCTAssertEqual(try menu(store).selection, desktop.selection)
        XCTAssertEqual(service.writes, ["desktop", "desktop"])
    }

    func testManagedVariableWithRotationAndProfileIsOneTransaction() async throws {
        let service = BetaFiveDisplays.managed(rotation: .right)
        let store = betaFiveStore(service)
        let id = service.screen.id
        let desktop = try menu(store)
        XCTAssertEqual(desktop.size.label, "3840 × 2160")
        XCTAssertEqual(desktop.selection.zoom.equivalent, "1080 × 1920")
        let rate = try XCTUnwrap(desktop.rates.first(where: \.variable))
        store.stageMenu(desktop.changingRate(rate), on: id)
        store.stageAppearance(rotation: .standard, on: id)
        store.stageAppearance(profile: service.p3, on: id)
        XCTAssertEqual(try menu(store).selection.rate, rate)
        XCTAssertEqual(store.pendingOutput?.after.mode.size, "1920 × 1080")
        XCTAssertTrue(store.pendingOutput?.summary.contains("Looks like 1920 × 1080") == true)
        await store.applyEdits(on: id)
        XCTAssertTrue(store.confirmed, store.message ?? "")
        XCTAssertEqual(service.writes, ["rotation", "desktop", "profile"])
        XCTAssertEqual(service.screen.current?.adaptive?.minimum, 48)
        store.revert()
        try await settle(store)
        XCTAssertEqual(service.screen.rotation, .right)
        XCTAssertNil(service.screen.current?.adaptive)
        XCTAssertEqual(service.screen.profiles?.active, service.factory)
        XCTAssertEqual(service.screen.link?.now?.hz, 164.991)
    }

    func testPhysicalCatalogAndAdaptiveDesktopMustAgreeBeforePairing() async throws {
        let service = BetaFiveDisplays()
        var row = BetaFiveDisplays.row()
        row["isVRR"] = true
        service.rows.append(row)
        service.install(service.rows[0])
        let store = betaFiveStore(service)
        XCTAssertFalse(try menu(store).rates.contains(where: \.variable))
        service.addAdaptiveModes(at: 60, minimum: 40)
        store.refresh()
        let physical = try menu(store)
        let rate = try XCTUnwrap(physical.rates.first(where: \.variable))
        XCTAssertEqual(rate.label, "Variable (40–60 Hz)")
        let target = try XCTUnwrap(physical.changingRate(rate))
        guard case .signal(let output) = target else { return XCTFail("Expected verified signal") }
        XCTAssertTrue(output.signal.variable)
        XCTAssertEqual(output.mode.adaptive?.minimum, 40)
        store.stageMenu(target, on: service.screen.id)
        XCTAssertEqual(try menu(store).selection.rate, rate)
        await store.applyEdits(on: service.screen.id)
        XCTAssertTrue(store.confirmed, store.message ?? "")
        XCTAssertEqual(service.writes, ["desktop", "signal"])
        XCTAssertTrue(service.screen.link?.physical?.active.variable == true)
        store.revert()
        try await settle(store)
        XCTAssertNil(service.screen.current?.adaptive)
        XCTAssertFalse(service.screen.link?.physical?.active.variable == true)
    }

    func testFixedSignalCatalogWithAdditionalDesktopVariableMode() async throws {
        let service = BetaFiveDisplays()
        service.addAdaptiveModes(at: 60, minimum: 40)
        let store = betaFiveStore(service)
        let initial = try menu(store)
        XCTAssertNotNil(initial.physical)
        let variable = try XCTUnwrap(initial.rates.first(where: \.variable))
        let target = try XCTUnwrap(initial.changingRate(variable))
        guard case .desktop = target else { return XCTFail("Missing variable desktop") }
        store.stageMenu(target, on: service.screen.id)
        let staged = try menu(store)
        XCTAssertEqual(staged.selection, target)
        XCTAssertEqual(staged.rates, initial.rates)
        for value in staged.rates { XCTAssertNotNil(staged.changingRate(value)) }
        store.stageMenu(staged.changingRate(initial.selection.rate), on: service.screen.id)
        XCTAssertFalse(store.hasOutputEdits)
        store.stageMenu(target, on: service.screen.id)
        await store.applyEdits(on: service.screen.id)
        XCTAssertTrue(store.confirmed, store.message ?? "")
        XCTAssertEqual(service.writes, ["desktop"])
        XCTAssertEqual(try menu(store).selection.rate, variable)
        store.revert()
        try await settle(store)
        XCTAssertEqual(service.writes, ["desktop", "desktop"])
        XCTAssertEqual(try menu(store).selection, initial.selection)
    }
}

extension BetaFourLayoutTests {
    @MainActor func testBetaEightOutputLayouts() async throws {
        let service = BetaFiveDisplays.managed()
        service.attachPanel()
        let store = betaFiveStore(service)
        let whole = CGSize(width: 945, height: 888)
        let compact = CGSize(width: 710, height: 480)
        try await render(ContentView(store: store), size: whole, title: "Automatic DisplayPort", scheme: .dark)
        let options = try XCTUnwrap(store.outputMenu(for: service.screen))
        store.stageMenu(options.changingRate(try XCTUnwrap(options.rates.first(where: \.variable))), on: service.screen.id)
        try await render(ContentView(store: store), size: whole, title: "Variable Refresh")
        try await render(ContentView(store: store), size: compact, title: "Compact Variable", scheme: .dark)
        store.discardEdits()
        service.screen.link = nil
        store.refresh()
        try await render(ContentView(store: store), size: whole, title: "Automatic Unknown")
        service.screen.modes = []
        store.refresh()
        try await render(ContentView(store: store), size: whole, title: "Read Only", scheme: .dark)
        XCTAssertTrue(service.writes.isEmpty)
    }
}

extension BetaEightTests {
    /// Use an in-memory backend with a stable fixture identity to exercise the
    /// same preference and restore path as a real unplug and reconnect.
    func testRememberedVariableModeDoesNotBecomeFixedOnAReplacementConnection() async throws {
        let backend = BetaFiveDisplays.managed(identifiable: true)
        let original = backend.screen
        let store = DisplayStore(live: backend, observe: false, signalService: SimulatedOutput(), signalDelay: .zero)
        let id = original.id
        store.select(id)
        let initial = try menu(store)
        let variable = try XCTUnwrap(initial.rates.first(where: \.variable))
        store.stageMenu(initial.changingRate(variable), on: id)
        await store.applyEdits(on: id)
        XCTAssertTrue(store.confirmed)
        store.keep()
        let saved = try XCTUnwrap(store.preferences.saved(backend.screen))
        XCTAssertEqual(saved.mode?.adaptive?.minimum, 48)
        XCTAssertTrue(saved.mode?.label.contains(variable.label) == true)
        XCTAssertNil(saved.signal)
        XCTAssertEqual(saved.verifiedOutput, false)
        XCTAssertTrue(backend.screen.outputSummary.contains(variable.label))
        XCTAssertTrue(store.report(for: backend.screen).contains(variable.label))
        backend.screen = original
        backend.writes = []
        store.refresh()
        store.resumeSettings(saved, on: id)
        try await settle(store)
        XCTAssertTrue(store.confirmed)
        XCTAssertEqual(backend.screen.current?.outputRate, variable)
        store.revert()
        try await settle(store)
        XCTAssertEqual(backend.screen.current, original.current)
        backend.screen.link?.route = "Other connector"
        backend.screen.modes.removeAll { $0.adaptive != nil }
        backend.writes = []
        store.refresh()
        store.resumeSettings(saved, on: id)
        try await settle(store)
        XCTAssertNil(store.preview)
        XCTAssertTrue(backend.writes.isEmpty)
        XCTAssertTrue(store.message?.contains("doesn’t offer") == true)
        XCTAssertEqual(backend.screen.current, original.current)
        XCTAssertFalse(try menu(store).rates.contains(where: \.variable))

        // A stale desktop ID alone cannot override a current 60 Hz limit.
        backend.screen = original
        let slow = SignalTiming(width: 3840, height: 2160, hz: 60)
        let fixed60 = try XCTUnwrap(original.modes.first { $0.hz == 60 && $0.hiDPI && $0.isNative })
        backend.screen.current = fixed60
        backend.screen.link = DisplayLink(now: slow, maximum: slow, route: "Other connector", timings: [slow])
        store.refresh()
        XCTAssertNotNil(saved.mode?.match(backend.screen))
        store.resumeSettings(saved, on: id)
        try await settle(store)
        XCTAssertNil(store.preview)
        XCTAssertTrue(backend.writes.isEmpty)
        XCTAssertEqual(backend.screen.current, fixed60)
    }

    func testStaleFixedSignalDoesNotExposeManualColorsOrEnterASavedVariableProfile() async throws {
        let service = BetaFiveDisplays(identifiable: true)
        service.addAdaptiveModes(at: 60, minimum: 35)
        service.screen.current = try XCTUnwrap(service.screen.modes.first { $0.adaptive != nil })
        let screen = service.screen
        XCTAssertFalse(screen.canUseColorCatalog)
        XCTAssertNil(screen.currentColor)
        let store = DisplayStore(live: service, observe: false, signalService: SimulatedOutput(), signalDelay: .zero)
        store.select(screen.id)
        XCTAssertNil(try menu(store).physical)
        XCTAssertTrue(try menu(store).selection.rate.variable)
        let target = try XCTUnwrap(screen.link?.signal?.options.last)
        store.stageFormat(target)
        XCTAssertNil(store.stagedFormat)
        XCTAssertTrue(store.saveCurrent(screen.id))
        let saved = try XCTUnwrap(store.preferences.saved(screen))
        XCTAssertNil(saved.signal)
        XCTAssertEqual(saved.mode?.adaptive?.minimum, 35)
        XCTAssertFalse(store.report(for: screen).contains("Last reported signal"))
        XCTAssertTrue(service.writes.isEmpty)
    }

    func testHDRIsIndependentOnATimingOnlyConnection() async throws {
        let backend = BetaFiveDisplays.managed()
        let store = betaFiveStore(backend)
        let initial = try menu(store)
        let variable = try XCTUnwrap(initial.rates.first(where: \.variable))
        let id = backend.screen.id
        store.stageHDR(true)
        store.stageMenu(initial.changingRate(variable), on: id)
        XCTAssertNil(store.pendingOutput)
        XCTAssertEqual(store.stagedHDR, true)
        await store.applyEdits(on: id)
        XCTAssertEqual(backend.writes, ["hdr"])
        XCTAssertTrue(store.confirmed)
        XCTAssertEqual(store.seconds, 15)
        store.revert()
        try await settle(store)
        XCTAssertEqual(backend.writes, ["hdr", "hdr"])
        XCTAssertEqual(backend.screen.hdr, false)
        store.stageMenu(initial.changingRate(variable), on: id)
        store.stageHDR(true)
        XCTAssertNil(store.stagedHDR)
        XCTAssertNotNil(store.pendingOutput)
        XCTAssertEqual(try menu(store).selection.rate, variable)
    }
}

extension BetaFourLayoutTests {
    /// Copy only geometry, timings and rates. The window, service and display
    /// identity stay simulated. No name, profile, serial or EDID is copied.
    @MainActor func testDetectedAdaptiveLayoutReadOnly() async throws {
        let inventory = try MacDisplays().scan()
        for (index, screen) in inventory.enumerated() where screen.restriction == nil {
            guard let desktop = DesktopOptions(display: screen), OutputOptions(display: screen) == nil,
                  let rate = desktop.rates.first(where: \.variable) else { continue }
            let backend = BetaFiveDisplays(name: "Adaptive display")
            backend.screen.current = screen.current
            backend.screen.modes = screen.modes
            backend.screen.rotation = screen.rotation
            backend.screen.hdr = screen.hdr
            backend.screen.link = DisplayLink(now: screen.link?.now, maximum: screen.link?.maximum,
                                              timings: screen.link?.timings ?? [])
            let store = betaFiveStore(backend)
            let menu = try XCTUnwrap(store.outputMenu(for: backend.screen))
            XCTAssertEqual(menu.rates, desktop.rates)
            store.stageMenu(menu.changingRate(rate), on: backend.screen.id)
            XCTAssertEqual(store.outputMenu(for: backend.screen)?.selection.rate, rate)
            try await render(ContentView(store: store), size: .init(width: 945, height: 860),
                             title: "Observed Adaptive Menu \(index)", scheme: .dark)
            XCTAssertTrue(backend.writes.isEmpty)
        }
    }
}

extension BetaEightTests {
    func testIndependentVariableRateFollowsStagedScaleInEitherOrder() async throws {
        for rateFirst in [true, false] {
            let service = BetaFiveDisplays()
            service.addAdaptiveModes(at: 60, minimum: 40)
            let store = betaFiveStore(service)
            let id = service.screen.id
            let initial = try menu(store)
            let zoom = try XCTUnwrap(initial.zooms.first { $0.factor == 1.5 })
            let adaptive = try XCTUnwrap(initial.rates.first(where: \.variable))
            if rateFirst {
                store.stageMenu(initial.changingRate(adaptive), on: id)
                store.stageMenu(try menu(store).changingZoom(zoom), on: id)
            } else {
                store.stageMenu(initial.changingZoom(zoom), on: id)
                let scaled = try menu(store)
                XCTAssertTrue(scaled.rates.contains(adaptive))
                store.stageMenu(scaled.changingRate(adaptive), on: id)
            }
            let proposed = try menu(store)
            XCTAssertEqual(proposed.selection.rate, adaptive)
            XCTAssertEqual(proposed.selection.zoom, zoom)
            XCTAssertEqual(proposed.size, initial.size)
            let limited = try XCTUnwrap(proposed.zooms.first { $0.width == 3200 })
            store.stageMenu(proposed.changingZoom(limited), on: id)
            XCTAssertFalse(try menu(store).rates.contains(where: \.variable))
            store.stageMenu(try menu(store).changingZoom(zoom), on: id)
            store.stageMenu(try menu(store).changingRate(adaptive), on: id)
            XCTAssertEqual(try menu(store).selection, proposed.selection)
            await store.applyEdits(on: id)
            XCTAssertTrue(store.confirmed, store.message ?? "")
            XCTAssertEqual(service.screen.current?.width, 2560)
            XCTAssertEqual(service.screen.current?.adaptive?.minimum, 40)
            XCTAssertEqual(service.writes, ["desktop"])
            store.revert()
            try await settle(store)
            XCTAssertEqual(try menu(store).selection, initial.selection)
        }
    }

    func testIndependentAdaptiveRateCannotSilentlyDropColorOrHDRChanges() throws {
        let service = BetaFiveDisplays()
        service.addAdaptiveModes(at: 60)
        let store = betaFiveStore(service)
        let initial = try menu(store)
        let physical = try XCTUnwrap(initial.physical)
        let color = try XCTUnwrap(physical.formats.first { $0.format.bits == 8 })
        XCTAssertTrue(initial.rates.contains(where: \.variable))
        store.stageOutput(physical.changingFormat(color), on: service.screen.id)
        XCTAssertFalse(try menu(store).rates.contains(where: \.variable))
        store.discardEdits()
        store.stageOutput(physical.changingHDR(true), on: service.screen.id)
        XCTAssertFalse(try menu(store).rates.contains(where: \.variable))
        XCTAssertTrue(service.writes.isEmpty)
    }
}
