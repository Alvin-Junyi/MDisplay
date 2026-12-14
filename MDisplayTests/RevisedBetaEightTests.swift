import XCTest
import CoreGraphics
import SwiftUI

@MainActor
final class RevisedBetaEightTests: XCTestCase {
    private let rgb10 = MDLinkDescription(bitDepth: 10, range: 1, eotf: 0, pixelEncoding: 0)
    private let rgb8 = MDLinkDescription(bitDepth: 8, range: 1, eotf: 0, pixelEncoding: 0)
    private let hdr10 = MDLinkDescription(bitDepth: 10, range: 1, eotf: 2, pixelEncoding: 0)
    private let y444 = MDLinkDescription(bitDepth: 8, range: 0, eotf: 0, pixelEncoding: 1)
    private let y422 = MDLinkDescription(bitDepth: 8, range: 0, eotf: 0, pixelEncoding: 2)
    private var rows: [MDLinkDescription] { [hdr10, rgb10, rgb8, y444, y422] }

    func testLiveColorAndThumbnailInventoryReadOnly() throws {
        for display in try MacDisplays().scan() where display.restriction == nil {
            let physical = OutputOptions(display: display)
            let desktops = try XCTUnwrap(DesktopOptions(display: display))
            let menu = try XCTUnwrap(OutputMenu(physical: physical, desktop: desktops))
            let window = WindowServerFormats.read(display.id)?.active.catalog
            let formats = physical?.formats.map { $0.format.colorLabel } ?? display.link?.signal?.options.map(\.colorLabel) ?? []
            print("B8R live", display.link?.route ?? "unknown", menu.size.label, menu.selection.rate.label,
                  "active", display.currentColor?.label ?? "unknown", "selectable", formats)
            print("B8R link", window?.active.label ?? "unavailable", "secondary", window?.options.map(\.label) ?? [],
                  "desktops with lists", display.link?.colorsByMode.count ?? 0)
            print("B8R previews", menu.previews.map(\.description))
            if let physical {
                for rate in physical.rates where rate.variable != physical.active.rate.variable &&
                    abs(rate.hertz - physical.active.rate.hertz) < 0.01 {
                    let alternate = try XCTUnwrap(physical.changingRate(rate))
                    let list = physical.selecting(alternate)
                    print("B8R alternate", rate.label, list.formats.map { $0.format.colorLabel },
                          "previews", list.previews.map(\.menuLabel))
                    for zoom in list.previews {
                        let target = try XCTUnwrap(list.previewTarget(zoom))
                        XCTAssertEqual(target.signal, alternate.signal)
                        XCTAssertEqual(target.rate, rate)
                    }
                }
                for signal in physical.formats {
                    let target = try XCTUnwrap(physical.changingFormat(signal))
                    XCTAssertEqual(target.mode, physical.active.mode)
                    XCTAssertEqual(target.rate, physical.active.rate)
                    XCTAssertEqual(target.signal.format.dynamicRange, physical.active.signal.format.dynamicRange)
                    if target != physical.active {
                        let change = try XCTUnwrap(OutputChange(display: display, to: target))
                        XCTAssertTrue(change.valid(on: display))
                    }
                }
            }
            if let fallback = display.link?.windowServerSignal, let link = display.link {
                // Recreate an empty QuartzCore response with this exact live
                // desktop inventory, without changing the connected device.
                var reduced = display
                reduced.link?.physical = nil
                reduced.link?.signal = nil
                reduced.link?.windowServerSignal = nil
                reduced.link?.colorsByMode = [:]
                if link.now.map({ $0.rateMatches(desktops.active.mode) }) != false {
                    NativeOutput.integrate(fallback, colors: link.colorsByMode, into: &reduced)
                    XCTAssertEqual(reduced.currentColor, fallback.active)
                    XCTAssertEqual(reduced.link?.signal?.options, fallback.options)
                    XCTAssertNil(OutputOptions(display: reduced))
                    let restored = try XCTUnwrap(OutputMenu(physical: nil, desktop: DesktopOptions(display: reduced)))
                    XCTAssertEqual(restored.selection.rate, desktops.active.rate)
                    print("B8R missing physical list", restored.selection.rate.label,
                          fallback.options.count, "formats", restored.previews.map(\.menuLabel))
                }
            }
            for zoom in menu.previews {
                let target = try XCTUnwrap(menu.previewTarget(zoom))
                XCTAssertEqual(target.zoom, zoom)
                XCTAssertEqual(target.rate, menu.selection.rate)
                switch target {
                case .signal(let pair):
                    XCTAssertEqual(pair.signal, physical?.active.signal)
                    XCTAssertTrue(display.choices.contains(pair.mode))
                case .desktop(let choice):
                    XCTAssertEqual(choice.size, menu.size)
                    XCTAssertTrue(display.choices.contains(choice.mode))
                }
            }
        }
    }
}

extension RevisedBetaEightTests {
    private func window(_ display: Display, _ data: [MDLinkDescription], index: Int = 1,
                        writable: Bool = true) throws -> WindowServerFormats {
        try XCTUnwrap(WindowServerFormats(id: display.id, mode: XCTUnwrap(display.current), rows: data, index: index,
                                         hdr: display.hdr, writable: writable))
    }

    func testPerModeSelectionPreservesEveryLowerChoiceAndReadsFreshRows() throws {
        let service = BetaFiveDisplays.managed()
        for variable in [false, true] {
            service.screen.current = service.screen.modes.first {
                $0.width == 1920 && $0.hiDPI && $0.hz == 165 && ($0.adaptive != nil) == variable
            }
            let screen = service.screen
            let first = try window(screen, rows)
            let list = first.catalog
            XCTAssertEqual(list.source, .windowServer)
            XCTAssertEqual(list.active.colorLabel, "RGB · 10-bit · Full")
            XCTAssertEqual(list.options.map(\.colorLabel),
                           ["RGB · 10-bit · Full", "RGB · 8-bit · Full",
                            "YCbCr · 4:4:4 · 8-bit · Limited", "YCbCr · 4:2:2 · 8-bit · Limited"])
            XCTAssertTrue(list.options.allSatisfy { $0.dynamicRange == "SDR" && $0.timing == list.active.timing })
            XCTAssertEqual(list.active.timing.contains("VRR"), variable)
            XCTAssertThrowsError(try first.request(list.active, from: list))
            let changed = try window(screen, [y422, rgb8, hdr10, y444, rgb10], index: 4)
            for target in list.options.dropFirst() {
                let row = try changed.request(target, from: list)
                XCTAssertTrue(try XCTUnwrap(LinkColor(row)).matches(target))
                let after = try window(screen, [row, rgb10], index: 0)
                XCTAssertEqual(after.catalog.active, target)
                let reverse = try after.request(list.active, from: after.catalog)
                XCTAssertEqual(reverse.bitDepth, 10)
                XCTAssertEqual(reverse.pixelEncoding, 0)
                XCTAssertEqual(reverse.range, 1)
                XCTAssertThrowsError(try after.request(target, from: list))
            }
        }
        XCTAssertTrue(service.writes.isEmpty)
    }

    func testInvalidAndIrreversibleLinkRowsCannotBeRequested() throws {
        let screen = BetaFiveDisplays.managed().screen
        let mode = try XCTUnwrap(screen.current)
        let original = try window(screen, rows).catalog
        let other = try XCTUnwrap(original.options.last)
        func parse(_ input: [MDLinkDescription], index: Int, hdr: Bool? = false) -> WindowServerFormats? {
            WindowServerFormats(id: screen.id, mode: mode, rows: input, index: index, hdr: hdr, writable: true)
        }
        XCTAssertNil(parse([], index: 0))
        XCTAssertNil(parse(rows, index: -1))
        XCTAssertNil(parse(rows, index: rows.count))
        XCTAssertNil(parse(Array(repeating: rgb10, count: 257), index: 1))
        XCTAssertNil(parse(rows, index: 0))
        XCTAssertNil(parse(rows, index: 1, hdr: true))
        let high = try XCTUnwrap(parse(rows, index: 0, hdr: true))
        XCTAssertEqual(high.catalog.options, [high.catalog.active])
        XCTAssertEqual(high.catalog.active.dynamicRange, "HDR10")
        let invalid = [MDLinkDescription(bitDepth: 9, range: 1, eotf: 0, pixelEncoding: 0),
                       MDLinkDescription(bitDepth: 10, range: 2, eotf: 0, pixelEncoding: 0),
                       MDLinkDescription(bitDepth: 12, range: 0, eotf: 2, pixelEncoding: 6),
                       MDLinkDescription(bitDepth: 10, range: 1, eotf: 3, pixelEncoding: 0),
                       MDLinkDescription(bitDepth: 8, range: 1, eotf: 2, pixelEncoding: 0)]
        for row in invalid {
            XCTAssertNil(parse([row, rgb10, rgb8], index: 0, hdr: nil))
            XCTAssertEqual(parse([row] + rows, index: 2)?.catalog, original)
        }
        let duplicate = try window(screen, rows + [rgb10])
        XCTAssertEqual(duplicate.catalog.options, [original.active])
        XCTAssertThrowsError(try duplicate.request(other, from: original))
        let removed = try window(screen, rows + [y422])
        XCTAssertFalse(removed.catalog.options.contains(other))
        XCTAssertThrowsError(try removed.request(other, from: original))
        XCTAssertThrowsError(try window(screen, [hdr10, rgb10]).request(other, from: original))
        let readOnly = try window(screen, rows, writable: false)
        XCTAssertEqual(readOnly.catalog.options, [original.active])
        XCTAssertThrowsError(try readOnly.request(other, from: original))
        let limited = MDLinkDescription(bitDepth: 8, range: 0, eotf: 0, pixelEncoding: 0)
        let y420 = MDLinkDescription(bitDepth: 10, range: 0, eotf: 0, pixelEncoding: 3)
        let alternate = try window(screen, [limited, rgb10, y420])
        XCTAssertEqual(alternate.catalog.options.map(\.colorLabel),
                       ["RGB · 10-bit · Full", "RGB · 8-bit · Limited", "YCbCr · 4:2:0 · 10-bit · Limited"])
    }

    func testAnOutputRequestCannotCrossModesScreensOrSources() throws {
        let service = BetaFiveDisplays.managed()
        let original = service.screen
        let initial = try window(original, rows).catalog
        let target = try XCTUnwrap(initial.options.last)
        for mode in original.modes where mode.id != original.current?.id {
            service.screen.current = mode
            let fresh = try window(service.screen, rows)
            XCTAssertThrowsError(try fresh.request(target, from: initial))
        }
        var changed = try XCTUnwrap(original.current)
        changed.adaptive = AdaptiveRefresh(minimum: 48, maximum: changed.hz)
        service.screen.current = changed
        XCTAssertThrowsError(try window(service.screen, rows).request(target, from: initial))
        let wrong = OutputCatalog(display: .init(number: 988_000, simulated: true), active: initial.active,
                                  options: initial.options, source: .windowServer)
        let other = OutputCatalog(display: initial.display, active: initial.active, options: initial.options)
        let active = try window(original, rows)
        XCTAssertThrowsError(try active.request(target, from: wrong))
        XCTAssertThrowsError(try active.request(target, from: other))
    }
}

/// In-memory driver with no QuartzCore objects. Verification and restoration
/// exercise the same provider and the same 15-second countdown as the app.
@MainActor
private final class TestWindowServer: OutputService {
    let hardware: BetaFiveDisplays
    var rows: [MDLinkDescription]
    var selected: Int
    var writes: [OutputFormat] = []
    var failAfterWrite = false
    var reject = false
    var primary: OutputCatalog?

    init(_ hardware: BetaFiveDisplays, rows: [MDLinkDescription], index: Int = 1) throws {
        self.hardware = hardware
        self.rows = rows
        self.selected = index
        try publish()
    }

    func snapshot() throws -> WindowServerFormats {
        let display = hardware.screen
        guard let mode = display.current,
              let list = WindowServerFormats(id: display.id, mode: mode, rows: rows, index: selected,
                                             hdr: display.hdr, writable: true) else { throw FormatError.missing }
        return list
    }

    func publish() throws {
        let list = try snapshot()
        let colors = WindowServerFormats.colors(rows)
        let masks = Dictionary(uniqueKeysWithValues: hardware.screen.modes.map { ($0.id, colors) })
        NativeOutput.integrate(list.catalog, colors: masks, into: &hardware.screen)
    }

    func read(_ id: Display.Identity) async throws -> OutputCatalog {
        guard id == hardware.screen.id else { throw FormatError.changed }
        if let primary { return primary }
        return try snapshot().catalog
    }

    func read(_ id: Display.Identity, using source: OutputCatalog.Source) async throws -> OutputCatalog {
        guard id == hardware.screen.id, source == .windowServer else { throw FormatError.changed }
        return try snapshot().catalog
    }

    func switchTo(_ target: OutputFormat, from catalog: OutputCatalog) async throws {
        let actual = try snapshot()
        let requested = try actual.request(target, from: catalog)
        guard !reject, let index = rows.firstIndex(where: { LinkColor($0) == LinkColor(requested) })
        else { throw FormatError.rejected }
        selected = index
        writes.append(target)
        try publish()
        if failAfterWrite {
            failAfterWrite = false
            throw FormatError.timeout
        }
    }

    func store(clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) -> DisplayStore {
        let store = DisplayStore(live: hardware, observe: false, signalService: self,
                                 backlight: FixtureLamp(), signalDelay: .zero, controls: FixtureControls(), clock: clock)
        store.select(hardware.screen.id)
        return store
    }
}

extension RevisedBetaEightTests {
    private func waitForRevert(_ store: DisplayStore) async throws {
        for _ in 0..<100 where store.busy != nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNil(store.busy)
        XCTAssertNil(store.preview)
    }

    func testKeepRemembersALowerFormatAndResolvesItAgainAfterAnIDChange() async throws {
        let hardware = BetaFiveDisplays.managed(identifiable: true)
        let provider = try TestWindowServer(hardware, rows: rows)
        let store = provider.store()
        let id = hardware.screen.id
        let mode = try XCTUnwrap(hardware.screen.current)
        let lower = try XCTUnwrap(store.formats?.options.last)
        store.stageFormat(lower)
        await store.applyEdits(on: id)
        XCTAssertTrue(store.confirmed)
        store.keep()
        let saved = try XCTUnwrap(store.preferences.saved(hardware.screen))
        XCTAssertEqual(saved.mode, SavedMode(mode))
        XCTAssertEqual(saved.signal, SavedSignal(lower))

        let replacement = Mode(id: mode.id + 5000, width: mode.width, height: mode.height,
                               pixelsWide: mode.pixelsWide, pixelsHigh: mode.pixelsHigh,
                               hz: mode.hz, isNative: mode.isNative)
        hardware.screen.modes.removeAll { $0 == mode }
        hardware.screen.modes.append(replacement)
        hardware.screen.current = replacement
        provider.selected = 1
        try provider.publish()
        let direct = BetaFiveDisplays.row(hz: 164.99)
        provider.primary = SystemSignal.catalog(for: id, current: direct, modes: [direct], writable: true)
        store.refresh()
        store.resumeSettings(saved, on: id)
        for _ in 0..<100 where !store.confirmed { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(store.confirmed, store.message ?? "")
        let returned = try XCTUnwrap(hardware.screen.currentColor)
        XCTAssertTrue(returned.sameColor(as: lower))
        XCTAssertNotEqual(returned.id, lower.id)
        XCTAssertEqual(hardware.screen.current, replacement)
        XCTAssertTrue(hardware.writes.isEmpty)
        store.revert()
        try await waitForRevert(store)
    }

    func testNoPhysicalCatalogSupportsDowngradeKeepUpgradeRevertAndTimeout() async throws {
        for variable in [false, true] {
            for offset in 1...3 {
                let hardware = BetaFiveDisplays.managed()
                if variable {
                    hardware.screen.current = hardware.screen.modes.first {
                        $0.adaptive != nil && $0.hiDPI && $0.width == 1920
                    }
                }
                let original = hardware.screen
                let provider = try TestWindowServer(hardware, rows: rows)
                var time = 12.0
                let store = provider.store { time }
                XCTAssertNil(store.outputMenu(for: hardware.screen)?.physical)
                let catalog = try XCTUnwrap(store.formats)
                XCTAssertEqual(catalog.source, .windowServer)
                XCTAssertEqual(catalog.active.colorLabel, "RGB · 10-bit · Full")
                let lower = catalog.options[offset]
                store.stageFormat(lower)
                XCTAssertEqual(store.stagedFormat, lower)
                XCTAssertTrue(provider.writes.isEmpty)
                store.discardEdits()
                XCTAssertFalse(store.hasOutputEdits)
                store.stageFormat(lower)
                await store.applyEdits(on: original.id)
                XCTAssertTrue(store.confirmed, store.message ?? "Missing confirmation")
                XCTAssertEqual(store.seconds, 15)
                XCTAssertEqual(hardware.screen.currentColor, lower)
                XCTAssertEqual(store.preview?.summary, lower.label)
                if offset == 1 {
                    time += 15
                    store.tick()
                    try await waitForRevert(store)
                } else {
                    store.revert()
                    try await waitForRevert(store)
                }
                XCTAssertEqual(provider.writes, [lower, catalog.active])
                XCTAssertEqual(hardware.screen.currentColor, catalog.active)
                store.stageFormat(lower)
                await store.applyEdits(on: original.id)
                store.keep()
                XCTAssertNil(store.preview)
                XCTAssertEqual(hardware.screen.currentColor, lower)
                store.stageFormat(catalog.active)
                await store.applyEdits(on: original.id)
                XCTAssertTrue(store.confirmed)
                store.keep()
                XCTAssertEqual(hardware.screen.currentColor, catalog.active)
                XCTAssertEqual(original.current, hardware.screen.current)
                XCTAssertEqual(original.hdr, hardware.screen.hdr)
                XCTAssertEqual(original.link?.now, hardware.screen.link?.now)
                XCTAssertTrue(hardware.writes.isEmpty)
            }
        }
    }

    func testLinkOnlySwapBeforeApplyOrDuringPreviewNeverWritesToNewConnection() async throws {
        for duringPreview in [false, true] {
            let service = BetaFiveDisplays.managed()
            let provider = try TestWindowServer(service, rows: rows)
            let store = provider.store()
            let lower = try XCTUnwrap(store.formats?.options.last)
            store.stageFormat(lower)
            if duringPreview {
                await store.applyEdits(on: service.screen.id)
                XCTAssertTrue(store.confirmed)
            }
            service.screen.link?.route = "HDMI"
            if duringPreview {
                store.revert()
                try await waitForRevert(store)
                XCTAssertEqual(provider.writes, [lower])
            } else {
                await store.applyEdits(on: service.screen.id)
                XCTAssertTrue(provider.writes.isEmpty)
            }
            XCTAssertNil(store.preview)
            XCTAssertFalse(store.hasOutputEdits)
        }
    }

    func testRefusalAndTimeoutAfterLinkNegotiationRecoverTheOriginalOnly() async throws {
        for didSwitch in [true, false] {
            let service = BetaFiveDisplays.managed()
            let provider = try TestWindowServer(service, rows: rows)
            provider.failAfterWrite = didSwitch
            provider.reject = !didSwitch
            let store = provider.store()
            let active = try XCTUnwrap(store.formats?.active)
            let lower = try XCTUnwrap(store.formats?.options.last)
            store.stageFormat(lower)
            await store.applyEdits(on: service.screen.id)
            XCTAssertNil(store.preview)
            XCTAssertNotNil(store.message)
            XCTAssertEqual(service.screen.currentColor, active)
            XCTAssertEqual(provider.writes, didSwitch ? [lower, active] : [])
        }
    }

    func testMismatchedTimingsOrPreferredIndexCannotOverrideTheMeasuredSignal() throws {
        let service = BetaFiveDisplays()
        let direct = try XCTUnwrap(service.screen.currentColor)
        let wrong = try window(service.screen, rows, index: 3)
        let mode = try XCTUnwrap(service.screen.current)
        let colors = [mode.id: WindowServerFormats.colors(rows)]
        NativeOutput.integrate(wrong.catalog, colors: colors, into: &service.screen)
        XCTAssertEqual(service.screen.currentColor, direct)
        XCTAssertNil(service.screen.link?.windowServerSignal)
        XCTAssertEqual(service.screen.link?.signal?.source, .system)

        let fallback = BetaFiveDisplays.managed()
        let list = try window(fallback.screen, rows)
        let current = try XCTUnwrap(fallback.screen.current)
        let masks = [current.id: WindowServerFormats.colors(rows)]
        fallback.screen.link?.now = SignalTiming(width: 3840, height: 2160, hz: 60)
        NativeOutput.integrate(list.catalog, colors: masks, into: &fallback.screen)
        XCTAssertNil(fallback.screen.link?.signal)
        let maximum = try XCTUnwrap(fallback.screen.link?.maximum)
        fallback.screen.link?.now = maximum
        fallback.screen.link?.currentRange = "Dolby Vision"
        NativeOutput.integrate(list.catalog, colors: masks, into: &fallback.screen)
        XCTAssertNil(fallback.screen.link?.signal)
        fallback.screen.link?.currentRange = "SDR"
        fallback.screen.mirrored = true
        NativeOutput.integrate(list.catalog, colors: masks, into: &fallback.screen)
        XCTAssertNil(fallback.screen.link?.signal)
    }

    func testAdditionalListedColorsAppearOnceAndOnlyOnTheActiveDesktop() throws {
        let service = BetaFiveDisplays()
        let window = try window(service.screen, rows)
        let mode = try XCTUnwrap(service.screen.current)
        NativeOutput.integrate(window.catalog, colors: [mode.id: WindowServerFormats.colors(rows)], into: &service.screen)
        let physical = try XCTUnwrap(OutputOptions(display: service.screen))
        let catalog = try XCTUnwrap(service.screen.link?.signal)
        XCTAssertEqual(catalog.source, .windowServer)
        let choices = ColorChoices(physical, additional: catalog)
        XCTAssertEqual(choices.formats.count, 4)
        XCTAssertEqual(Set(choices.formats.map(\.colorLabel)).count, 4)
        XCTAssertTrue(choices.formats.contains { $0.chroma == "4:2:2" })
        let other = try XCTUnwrap(physical.entries.first { $0.mode.id != mode.id })
        let staged = physical.selecting(other)
        XCTAssertEqual(ColorChoices(staged, additional: catalog).formats, staged.formats.map(\.format))
    }
}

extension RevisedBetaEightTests {
    private func checkEachThumbnail(_ store: DisplayStore, count: Int,
                                    file: StaticString = #filePath, line: UInt = #line) throws {
        let screen = try XCTUnwrap(store.selected)
        let menu = try XCTUnwrap(store.outputMenu(for: screen))
        let previews = menu.previews
        XCTAssertEqual(previews.count, count, file: file, line: line)
        XCTAssertEqual(previews, DesktopZoom.ordered(previews), file: file, line: line)
        for zoom in previews {
            XCTAssertTrue(menu.densityMenu.contains(zoom), file: file, line: line)
            let target = try XCTUnwrap(menu.previewTarget(zoom), file: file, line: line)
            XCTAssertEqual(target.rate, menu.selection.rate, file: file, line: line)
            store.stageMenu(target, on: screen.id)
            let result = try XCTUnwrap(store.outputMenu(for: screen))
            XCTAssertEqual(result.selection, target, file: file, line: line)
            XCTAssertEqual(result.selection.zoom, zoom, file: file, line: line)
            XCTAssertEqual(result.size, menu.size, file: file, line: line)
            XCTAssertEqual(result.previews, previews, file: file, line: line)
            if let change = store.pendingOutput { XCTAssertTrue(change.valid(on: screen), file: file, line: line) }
            store.stageMenu(menu.selection, on: screen.id)
        }
    }

    func testThumbnailsRefillFromOnlySelectableScalesAndRespectTheVRRFloor() throws {
        for angle in DisplayRotation.allCases {
            let hardware = BetaFiveDisplays.managed(rotation: angle)
            let store = betaFiveStore(hardware)
            let initial = try XCTUnwrap(store.outputMenu(for: hardware.screen))
            let unavailable = try XCTUnwrap(initial.zooms.first { max($0.width, $0.height) == 3200 })
            XCTAssertNotNil(initial.changingZoom(unavailable))
            XCTAssertNil(initial.previewTarget(unavailable))
            XCTAssertFalse(initial.previews.contains(unavailable))
            try checkEachThumbnail(store, count: 5)
            let variable = try XCTUnwrap(initial.rates.first(where: \.variable))
            store.stageMenu(initial.changingRate(variable), on: hardware.screen.id)
            try checkEachThumbnail(store, count: 3)
            let index = try XCTUnwrap(hardware.screen.modes.firstIndex {
                $0.adaptive != nil && $0.hiDPI && max($0.width, $0.height) == 2560
            })
            hardware.screen.modes[index].adaptive = AdaptiveRefresh(minimum: 60, maximum: 165)
            store.refresh()
            try checkEachThumbnail(store, count: 2)
            XCTAssertTrue(hardware.writes.isEmpty)
        }
    }

    func testThumbnailsNeverSwapColorOrHDRToKeepFiveSlots() throws {
        let hardware = BetaFiveDisplays()
        var masks: [Int32: Set<LinkColor>] = [:]
        for mode in hardware.screen.modes {
            let allowed: [MDLinkDescription]
            if mode.hz != 60 { allowed = [rgb8, rgb10, y444] }
            else if mode.width == 1920 || mode.width == 3840 { allowed = rows }
            else if mode.width == 2560 { allowed = [rgb8, y444] }
            else { allowed = [rgb8, rgb10, y444] }
            masks[mode.id] = WindowServerFormats.colors(allowed)
        }
        hardware.screen.link?.colorsByMode = masks
        let store = betaFiveStore(hardware)
        let initial = try XCTUnwrap(store.outputMenu(for: hardware.screen))
        let oneAndAHalf = try XCTUnwrap(initial.zooms.first { $0.factor == 1.5 })
        XCTAssertNil(initial.previewTarget(oneAndAHalf))
        XCTAssertFalse(initial.previews.contains(oneAndAHalf))
        try checkEachThumbnail(store, count: 5)
        let physical = try XCTUnwrap(initial.physical)
        let eight = try XCTUnwrap(physical.formats.first { $0.format.encoding == "RGB" && $0.format.bits == 8 })
        store.stageOutput(physical.changingFormat(eight), on: hardware.screen.id)
        let lower = try XCTUnwrap(store.outputMenu(for: hardware.screen))
        XCTAssertTrue(lower.previews.contains(oneAndAHalf))
        try checkEachThumbnail(store, count: 5)
        store.discardEdits()
        let hdr = try XCTUnwrap(physical.changingHDR(true))
        store.stageOutput(hdr, on: hardware.screen.id)
        try checkEachThumbnail(store, count: 2)
        let hdrMenu = try XCTUnwrap(store.outputMenu(for: hardware.screen))
        XCTAssertTrue(hdrMenu.previews.allSatisfy { $0.width == 1920 || $0.width == 3840 })
        XCTAssertTrue(hardware.writes.isEmpty)
    }

    func testIndependentColorAndSupplementalAdaptiveThumbnailsRoundTrip() throws {
        let hardware = BetaFiveDisplays.managed()
        let provider = try TestWindowServer(hardware, rows: rows)
        let desktop = try XCTUnwrap(hardware.screen.modes.first { $0.hiDPI && $0.width == 2560 &&
            $0.hz == 165 && $0.adaptive == nil })
        hardware.screen.link?.colorsByMode[desktop.id] = WindowServerFormats.colors([rgb8, y444])
        let store = provider.store()
        try checkEachThumbnail(store, count: 5)
        let menu = try XCTUnwrap(store.outputMenu(for: hardware.screen))
        XCTAssertFalse(menu.previews.contains { $0.width == 2560 })
        let supplemental = BetaFiveDisplays()
        supplemental.addAdaptiveModes(at: 60, minimum: 40)
        let other = betaFiveStore(supplemental)
        let list = try XCTUnwrap(other.outputMenu(for: supplemental.screen))
        let adaptive = try XCTUnwrap(list.rates.first(where: \.variable))
        other.stageMenu(list.changingRate(adaptive), on: supplemental.screen.id)
        try checkEachThumbnail(other, count: 3)
        XCTAssertTrue(supplemental.writes.isEmpty)
        XCTAssertTrue(provider.writes.isEmpty)
    }

    func testBuiltInThumbnailsPreserveTheSelectedRefreshRate() throws {
        let hardware = BetaFiveDisplays()
        hardware.attachPanel()
        var panel = try XCTUnwrap(hardware.peers.first)
        panel.modes.removeAll { $0.width == 1800 && $0.hz == 120 }
        let sizes = try XCTUnwrap(PanelSizes(panel))
        XCTAssertTrue(sizes.sizes.contains { $0.width == 1800 })
        XCTAssertFalse(sizes.previews.contains { $0.width == 1800 })
        XCTAssertTrue(sizes.previews.allSatisfy { $0.outputRate == sizes.selected.outputRate })
    }
}

extension BetaFourLayoutTests {
    @MainActor func testRevisedOutputLayouts() async throws {
        let service = BetaFiveDisplays.managed()
        service.attachPanel()
        let formats = [
            MDLinkDescription(bitDepth: 10, range: 1, eotf: 2, pixelEncoding: 0),
            MDLinkDescription(bitDepth: 10, range: 1, eotf: 0, pixelEncoding: 0),
            MDLinkDescription(bitDepth: 8, range: 1, eotf: 0, pixelEncoding: 0),
            MDLinkDescription(bitDepth: 8, range: 0, eotf: 0, pixelEncoding: 1),
            MDLinkDescription(bitDepth: 8, range: 0, eotf: 0, pixelEncoding: 2)
        ]
        let provider = try TestWindowServer(service, rows: formats)
        let store = provider.store()
        let full = CGSize(width: 945, height: 892)
        let list = try XCTUnwrap(store.formats)
        XCTAssertEqual(list.options.count, 4)
        try await render(ContentView(store: store), size: full, title: "Manual Link Color", scheme: .dark)
        store.stageFormat(try XCTUnwrap(list.options.last))
        let filtered = try XCTUnwrap(store.outputMenu(for: service.screen))
        let scale = try XCTUnwrap(filtered.previews.first { $0.factor == 1.5 })
        store.stageMenu(filtered.previewTarget(scale), on: service.screen.id)
        XCTAssertEqual(store.pendingOutput?.desktop?.zoom, scale)
        XCTAssertEqual(store.stagedFormat, list.options.last)
        try await render(ContentView(store: store), size: full, title: "Lower Link Color")
        store.discardEdits()
        let options = try XCTUnwrap(store.outputMenu(for: service.screen))
        store.stageMenu(options.changingRate(try XCTUnwrap(options.rates.first(where: \.variable))), on: service.screen.id)
        try await render(ContentView(store: store), size: full, title: "Compatible Scales", scheme: .dark)
        store.discardEdits()
        service.screen.hdr = true
        provider.selected = 0
        try provider.publish()
        store.refresh()
        try await render(ContentView(store: store), size: full, title: "Single HDR Format")
        XCTAssertTrue(service.writes.isEmpty)
        XCTAssertTrue(provider.writes.isEmpty)
    }
}

extension RevisedBetaEightTests {
    func testIndependentColorPlusScaleInEitherOrderWithOneReversiblePreview() async throws {
        for colorFirst in [false, true] {
            let service = BetaFiveDisplays.managed()
            let provider = try TestWindowServer(service, rows: rows)
            service.onWrite = { [weak provider] kind in
                if kind == "desktop" { try? provider?.publish() }
            }
            let store = provider.store()
            let screen = service.screen
            let original = try XCTUnwrap(screen.currentColor)
            let lower = try XCTUnwrap(store.formats?.options.last)
            if colorFirst { store.stageFormat(lower) }
            let menu = try XCTUnwrap(store.outputMenu(for: screen))
            let zoom = try XCTUnwrap(menu.previews.first { $0.factor == 1.5 })
            store.stageMenu(menu.previewTarget(zoom), on: screen.id)
            XCTAssertTrue(store.colorsForDraft.contains(lower))
            if !colorFirst { store.stageFormat(lower) }
            XCTAssertEqual(store.stagedFormat, lower)
            XCTAssertEqual(store.pendingOutput?.desktop?.zoom, zoom)
            XCTAssertTrue(provider.writes.isEmpty)
            XCTAssertTrue(service.writes.isEmpty)
            await store.applyEdits(on: screen.id)
            XCTAssertTrue(store.confirmed, store.message ?? "")
            XCTAssertEqual(store.seconds, 15)
            XCTAssertEqual(service.screen.current?.width, 2560)
            XCTAssertTrue(service.screen.currentColor?.sameColor(as: lower) == true)
            XCTAssertTrue(store.preview?.summary.contains("2560 × 1440") == true)
            XCTAssertTrue(store.preview?.summary.contains(lower.colorLabel) == true)
            XCTAssertFalse(store.hasOutputEdits)
            XCTAssertEqual(service.writes, ["desktop"])
            XCTAssertEqual(provider.writes.count, 1)
            store.revert()
            try await waitForRevert(store)
            XCTAssertEqual(service.screen.currentColor, original)
            XCTAssertEqual(service.screen.current, screen.current)
            XCTAssertEqual(provider.writes.count, 2)
            XCTAssertEqual(service.writes, ["desktop", "desktop"])
        }
    }

    func testDraftFiltersIncompatibleScalesAndRechecksBeforeAndAfterSwitch() async throws {
        for loseWhen in ["select", "apply", "readback", "timeout"] {
            let service = BetaFiveDisplays.managed()
            let provider = try TestWindowServer(service, rows: rows)
            let whereMissing = try XCTUnwrap(service.screen.modes.first { $0.width == 2560 &&
                $0.hiDPI && $0.hz == 165 && $0.adaptive == nil })
            let original = service.screen
            let prior = try XCTUnwrap(original.currentColor)
            let store = provider.store()
            let lower = try XCTUnwrap(store.formats?.options.last)
            let menu = try XCTUnwrap(store.outputMenu(for: original))
            let zoom = try XCTUnwrap(menu.previews.first { $0.factor == 1.5 })
            let target = try XCTUnwrap(menu.previewTarget(zoom))
            let restricted = WindowServerFormats.colors([rgb10, rgb8])
            if loseWhen == "select" {
                service.screen.link?.colorsByMode[whereMissing.id] = restricted
                store.refresh()
                store.stageFormat(lower)
                let filtered = try XCTUnwrap(store.outputMenu(for: service.screen))
                XCTAssertFalse(filtered.previews.contains(zoom))
                store.stageMenu(target, on: original.id)
                XCTAssertNil(store.pendingOutput)
                store.discardEdits()
                store.stageMenu(target, on: original.id)
                XCTAssertFalse(store.colorsForDraft.contains(lower))
                store.stageFormat(lower)
                XCTAssertNil(store.stagedFormat)
                continue
            }
            store.stageMenu(target, on: original.id)
            store.stageFormat(lower)
            XCTAssertTrue(store.hasOutputEdits)
            if loseWhen == "apply" { service.screen.link?.colorsByMode[whereMissing.id] = restricted }
            if loseWhen == "timeout" { provider.failAfterWrite = true }
            let available = rows
            service.onWrite = { [weak service, weak provider] kind in
                if kind == "desktop" {
                    provider?.rows = loseWhen == "readback" && service?.screen.current?.id == whereMissing.id
                        ? Array(available.dropLast()) : available
                    try? provider?.publish()
                }
            }
            await store.applyEdits(on: original.id)
            XCTAssertNil(store.preview)
            XCTAssertEqual(service.writes, loseWhen == "apply" ? [] : ["desktop", "desktop"])
            XCTAssertEqual(provider.writes.count, loseWhen == "timeout" ? 2 : 0)
            XCTAssertEqual(service.screen.current, original.current)
            XCTAssertEqual(service.screen.currentColor, prior)
        }
    }
}

extension RevisedBetaEightTests {
    func testPhysicalPathCanPreviewAndUndoEveryDowngradeAtFixedAndVariable165() async throws {
        for adaptive in [true, false] {
            let hardware = BetaFiveDisplays.managed()
            hardware.screen.current = hardware.screen.modes.first { $0.hiDPI && $0.width == 1920 &&
                $0.hz == 165 && ($0.adaptive != nil) == adaptive }
            let mode = hardware.screen.current
            hardware.rows = [("RGBFullRange", 10), ("RGBFullRange", 8), ("YCbCr444LimitedRange", 8),
                             ("YCbCr422LimitedRange", 8)].map { tag, bits in
                var row = BetaFiveDisplays.row(hz: 164.9899963121861, tag: tag, bits: bits)
                row["isVRR"] = adaptive
                return row
            }
            hardware.install(hardware.rows[0])
            let colors = WindowServerFormats.colors(rows)
            let masks = Dictionary(uniqueKeysWithValues: hardware.screen.modes.map { ($0.id, colors) })
            hardware.screen.link?.colorsByMode = masks
            let store = betaFiveStore(hardware)
            let options = try XCTUnwrap(store.outputMenu(for: hardware.screen)?.physical)
            XCTAssertEqual(options.formats.count, 4)
            for target in options.formats where target != options.active.signal {
                let choice = try XCTUnwrap(options.changingFormat(target))
                XCTAssertEqual(choice.mode, mode)
                store.stageOutput(choice, on: hardware.screen.id)
                await store.applyEdits(on: hardware.screen.id)
                XCTAssertTrue(store.confirmed, store.message ?? "")
                XCTAssertEqual(hardware.screen.currentColor, target.format)
                XCTAssertEqual(hardware.screen.current, mode)
                store.revert()
                try await waitForRevert(store)
                XCTAssertEqual(hardware.screen.currentColor, options.active.signal.format)
                XCTAssertEqual(hardware.screen.current, mode)
                XCTAssertEqual(hardware.screen.hdr, false)
            }
            XCTAssertEqual(hardware.writes, Array(repeating: "signal", count: 6))
        }
    }
}
