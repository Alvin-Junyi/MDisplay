import XCTest
import SwiftUI

/// The fixed and VRR desktops have the same nominal ceiling. Only the
/// 120/60 Hz rows offer 4:2:2 HDR. Every screen and write here is simulated.
@MainActor
private enum HDRFixture {
    static let rgb = MDLinkDescription(bitDepth: 10, range: 1, eotf: 0, pixelEncoding: 0)
    static let rgb8 = MDLinkDescription(bitDepth: 8, range: 1, eotf: 0, pixelEncoding: 0)
    static let pq = MDLinkDescription(bitDepth: 10, range: 1, eotf: 2, pixelEncoding: 0)
    static let lower = MDLinkDescription(bitDepth: 10, range: 0, eotf: 2, pixelEncoding: 2)
    static let ceiling = 164.9899963121861
    static let timing = SignalTiming(width: 3840, height: 2160, hz: 164.99143981933594)

    static func make(variable: Bool = true, hdr: Bool = false) -> BetaFiveDisplays {
        let service = BetaFiveDisplays.managed()
        service.screen.current = service.screen.modes.first {
            $0.hz == 165 && $0.hiDPI && $0.width == 1920 && ($0.adaptive != nil) == variable
        }
        let ordinary = BetaFiveDisplays.row(hz: ceiling)
        let high = BetaFiveDisplays.row(hz: ceiling, range: "HDR10", tag: "HDR10_RGBFullRange")
        var data = [ordinary, high, BetaFiveDisplays.row(hz: ceiling, bits: 8)]
        for var row in data {
            row["isVRR"] = true
            data.append(row)
        }
        for hz in [120.0, 60, 30] {
            data.append(BetaFiveDisplays.row(hz: hz))
            data.append(BetaFiveDisplays.row(hz: hz, range: "HDR10", tag: "HDR10_RGBFullRange"))
            data.append(BetaFiveDisplays.row(hz: hz, range: "HDR10", tag: "HDR10_422LimitedRange"))
            data.append(BetaFiveDisplays.row(hz: hz, range: "HDR10", tag: "HDR10_422LimitedRange",
                                              bits: 12, virtual: true))
        }
        var dolby = BetaFiveDisplays.row(range: "Dolby", tag: "DolbyVisionLowLatency", bits: 12)
        dolby["colorModeIsYCbCr"] = false
        data.append(dolby)
        service.rows = data
        service.install(data[(variable ? 3 : 0) + (hdr ? 1 : 0)])
        service.screen.link?.now = timing
        service.screen.link?.advertised?.dolbyConfiguration = true
        service.screen.link?.advertised?.dolbyVideoBlock = true
        for mode in service.screen.modes {
            var rows = [rgb, rgb8]
            if !mode.hiDPI || mode.width <= 1920 || mode.hz <= 60 {
                rows.append(pq)
                if mode.hz <= 120 { rows.append(lower) }
            }
            service.screen.link?.colorsByMode[mode.id] = WindowServerFormats.colors(rows)
        }
        return service
    }

    static func integrate(_ service: BetaFiveDisplays, active: Int) throws {
        let screen = service.screen
        let mode = try XCTUnwrap(screen.current)
        let server = try XCTUnwrap(WindowServerFormats(id: screen.id, mode: mode,
            rows: [pq, rgb, rgb8], index: active, hdr: screen.hdr, writable: true))
        let colors = try XCTUnwrap(screen.link?.colorsByMode)
        NativeOutput.integrate(server.catalog, colors: colors, into: &service.screen)
    }
}

@MainActor
final class HDRTransitionTests: XCTestCase {
    private func waitForRestore(_ store: DisplayStore) async throws {
        for _ in 0..<100 where store.busy != nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNil(store.busy)
        XCTAssertNil(store.preview)
    }

    func testCachedSDRDoesNotCauseASecondSignalWriteOrLoseTheHDRPreview() async throws {
        for variable in [false, true] {
            let hardware = HDRFixture.make(variable: variable)
            let original = hardware.screen
            let options = try XCTUnwrap(OutputOptions(display: original))
            let next = try XCTUnwrap(options.changingHDR(true))
            XCTAssertEqual(next.mode, options.active.mode)
            XCTAssertEqual(next.rate, options.active.rate)
            XCTAssertEqual(next.signal.format.label, "RGB · 10-bit · Full · HDR10")
            let store = betaFiveStore(hardware)
            let id = original.id
            store.stageOutput(next, on: id)
            let change = try XCTUnwrap(store.pendingOutput)
            hardware.onWrite = { [weak hardware] step in
                guard step == "hdr", let hardware else { return }
                // Reproduce the captured transition. The independent switch
                // and selected row advance, the cached physical row does not.
                XCTAssertNil(hardware.screen.verifiedSignal)
                do { try HDRFixture.integrate(hardware, active: hardware.screen.hdr == true ? 0 : 1) }
                catch { XCTFail("Invalid link fixture \(error)") }
            }
            await store.applyEdits(on: id)
            XCTAssertTrue(store.confirmed, store.message ?? "No preview")
            XCTAssertEqual(store.seconds, 15)
            XCTAssertTrue(change.matches(hardware.screen, proposed: true))
            XCTAssertTrue(change.canRestore(from: hardware.screen))
            XCTAssertEqual(hardware.writes, ["hdr"])
            XCTAssertEqual(hardware.screen.currentColor, next.signal.format)
            XCTAssertEqual(hardware.screen.link?.currentRange, "HDR10")
            XCTAssertEqual(hardware.screen.link?.windowServerSignal?.options.count, 1)
            store.revert()
            try await waitForRestore(store)
            XCTAssertEqual(hardware.writes, ["hdr", "hdr"])
            XCTAssertTrue(change.matches(hardware.screen, proposed: false))
            XCTAssertEqual(store.message, "Previous settings restored.")
            XCTAssertEqual(hardware.screen.currentColor, original.currentColor)
            XCTAssertEqual(hardware.screen.link?.now, original.link?.now)
        }
    }

    func testStaleRangeRequiresIndependentTimingAndOneUniqueRealMode() throws {
        for missing in ["timing", "wrongTiming", "vrr", "gamut", "ambiguous", "readOnly", "wrongID", "noList", "range"] {
            let service = HDRFixture.make()
            let mode = try XCTUnwrap(service.screen.current)
            let initial = try XCTUnwrap(service.screen.link?.physical?.active)
            switch missing {
            case "timing": service.screen.link?.now = nil
            case "wrongTiming": service.screen.link?.now = .init(width: 3840, height: 2160, hz: 120)
            case "vrr":
                service.rows.remove(at: 4)
                service.install(service.rows[3])
            case "gamut", "ambiguous":
                var extra = service.rows[4]
                if missing == "gamut" { extra["colorGamut"] = "other" }
                service.rows.append(extra)
                service.install(service.rows[3])
            case "readOnly": service.install(service.rows[3], writable: false)
            case "wrongID": service.screen.link?.colorsByMode[mode.id] = nil
            case "noList": service.screen.link?.colorsByMode[mode.id] = []
            default: break
            }
            service.screen.hdr = true
            if missing == "range" {
                let raw = try XCTUnwrap(WindowServerFormats(id: service.screen.id, mode: mode,
                    rows: [HDRFixture.rgb], index: 0, hdr: false, writable: true))
                NativeOutput.integrate(raw.catalog, colors: [mode.id: WindowServerFormats.colors([HDRFixture.rgb])],
                                       into: &service.screen)
            } else { try HDRFixture.integrate(service, active: 0) }
            XCTAssertNil(service.screen.verifiedSignal, missing)
            XCTAssertNil(OutputOptions(display: service.screen), missing)
            XCTAssertNotEqual(service.screen.currentColor, initial.format, missing)
            XCTAssertTrue(service.writes.isEmpty)
        }
    }

    func testHDRPickerOffersOnlyRealAlternativesAtTheSelectedZoomAndResolution() throws {
        for variable in [true, false] {
            let service = HDRFixture.make(variable: variable)
            let sdr = try XCTUnwrap(OutputOptions(display: service.screen))
            XCTAssertTrue(ColorChoices(sdr, additional: nil).otherHDRRates.isEmpty)
            let list = sdr.selecting(try XCTUnwrap(sdr.changingHDR(true)))
            let colors = ColorChoices(list, additional: nil)
            XCTAssertEqual(colors.formats.map(\.label), ["RGB · 10-bit · Full · HDR10"])
            XCTAssertEqual(colors.otherHDRRates.count, 1)
            let lower = try XCTUnwrap(colors.otherHDRRates.first)
            XCTAssertEqual(lower.signal.format.label, "YCbCr · 4:2:2 · 10-bit · Limited · HDR10")
            XCTAssertEqual(lower.rate, OutputRate(hertz: 120, variable: false))
            XCTAssertEqual(lower.zoom, list.selection.zoom)
            XCTAssertEqual(lower.signal.resolution, list.size)
            XCTAssertNil(list.changingFormat(lower.signal))
            let adjusted = list.selecting(lower)
            XCTAssertEqual(adjusted.formats.count, 2)
            XCTAssertTrue(ColorChoices(adjusted, additional: nil).otherHDRRates.isEmpty)
            XCTAssertTrue(adjusted.formats.allSatisfy { $0.hdr && !$0.dolby && $0.format.bits == 10 })
            let at60 = try XCTUnwrap(adjusted.changingRate(.init(hertz: 60, variable: false)))
            XCTAssertTrue(at60.signal.format.sameColor(as: lower.signal.format))
            XCTAssertTrue(list.previews.allSatisfy { list.previewTarget($0)?.signal == list.selection.signal })
            XCTAssertFalse(list.previews.contains { $0.factor == 1.5 })
            let dolby = try XCTUnwrap(list.changingDolby(true))
            XCTAssertTrue(ColorChoices(list.selecting(dolby), additional: nil).otherHDRRates.isEmpty)
            let fallback = try XCTUnwrap(list.changingZoom(try XCTUnwrap(list.zooms.first { $0.factor == 1.5 })))
            XCTAssertEqual(fallback.rate.hertz, 60)
            XCTAssertTrue(fallback.signal.hdr)
            XCTAssertTrue(service.writes.isEmpty)
        }
    }

    func testLowerHDRFormatCanBeStagedPreviewedAndRevertedTogether() async throws {
        for hdr in [true, false] {
            let hardware = HDRFixture.make(hdr: hdr)
            var time: TimeInterval = 10
            let store = betaFiveStore(hardware, clock: { time })
            let initial = try XCTUnwrap(OutputOptions(display: hardware.screen))
            let output = initial.selecting(try XCTUnwrap(initial.changingHDR(true)))
            let target = try XCTUnwrap(ColorChoices(output, additional: nil).otherHDRRates.first)
            store.stageOutput(target, on: hardware.screen.id)
            XCTAssertEqual(store.pendingOutput?.requested, target)
            XCTAssertTrue(hardware.writes.isEmpty)
            store.discardEdits()
            XCTAssertFalse(store.hasOutputEdits)
            store.stageOutput(target, on: hardware.screen.id)
            let change = try XCTUnwrap(store.pendingOutput)
            await store.applyEdits(on: hardware.screen.id)
            XCTAssertTrue(store.confirmed, store.message ?? "Missing HDR preview")
            XCTAssertEqual(store.seconds, 15)
            XCTAssertTrue(change.matches(hardware.screen, proposed: true))
            XCTAssertEqual(hardware.screen.currentColor?.chroma, "4:2:2")
            XCTAssertEqual(hardware.screen.hdr, true)
            if hdr { store.revert() } else { time += 16; store.tick() }
            try await waitForRestore(store)
            XCTAssertTrue(change.matches(hardware.screen, proposed: false))
            XCTAssertEqual(store.message, "Previous settings restored.")
        }
    }

    func testRemovalOfColorOrRateBeforeApplyStopsTheEntireDraft() async throws {
        for lost in ["rate", "color"] {
            let hardware = HDRFixture.make(hdr: true)
            let store = betaFiveStore(hardware)
            let list = try XCTUnwrap(OutputOptions(display: hardware.screen))
            let target = try XCTUnwrap(ColorChoices(list, additional: nil).otherHDRRates.first)
            store.stageOutput(target, on: hardware.screen.id)
            if lost == "rate" { hardware.screen.modes.removeAll { $0.id == target.mode.id } }
            else { hardware.screen.link?.colorsByMode[target.mode.id] = WindowServerFormats.colors([HDRFixture.pq]) }
            await store.applyEdits(on: hardware.screen.id)
            XCTAssertTrue(hardware.writes.isEmpty)
            XCTAssertNil(store.preview)
        }
    }
}

extension HDRTransitionTests {
    // The display can publish a different gamut for the entire mode table
    // after an HDR switch. No link attribute or desktop property changes.
    private func followRange(_ service: BetaFiveDisplays) {
        service.onWrite = { [weak service] step in
            guard step == "hdr", let service, let mode = service.screen.current else { return }
            let hdr = service.screen.hdr == true
            let gamut = hdr ? "gamut_P3" : "gamut_SRGB"
            for index in service.rows.indices { service.rows[index]["colorGamut"] = gamut }
            if let row = service.rows.first(where: { row in
                guard let candidate = SystemSignal(row) else { return false }
                return candidate.hdr == hdr && candidate.rate.canRender(mode.hz) &&
                    candidate.variable == (mode.adaptive != nil) && candidate.format.encoding == "RGB"
            }) { service.install(row) }
        }
    }

    func testNewGamutAcrossEntireCatalogStillConfirmsHDRAndVerifiesRevert() async throws {
        for variable in [true, false] {
            let service = HDRFixture.make(variable: variable)
            followRange(service)
            let store = betaFiveStore(service)
            let list = try XCTUnwrap(OutputOptions(display: service.screen))
            let next = try XCTUnwrap(list.changingHDR(true))
            store.stageOutput(next, on: service.screen.id)
            let change = try XCTUnwrap(store.pendingOutput)
            await store.applyEdits(on: service.screen.id)
            XCTAssertTrue(store.confirmed, store.message ?? "No HDR preview")
            XCTAssertEqual(service.screen.verifiedSignal?.gamut, "gamut_P3")
            XCTAssertFalse(service.screen.link?.physical?.options.contains(list.active.signal) == true)
            XCTAssertTrue(change.matches(service.screen, proposed: true))
            XCTAssertTrue(change.canRestore(from: service.screen))
            XCTAssertEqual(service.writes, ["hdr"])
            store.revert()
            try await waitForRestore(store)
            XCTAssertEqual(service.writes, ["hdr", "hdr"])
            XCTAssertTrue(change.matches(service.screen, proposed: false))
            XCTAssertEqual(store.message, "Previous settings restored.")
        }
    }

    func testColorAndDolbyUseFreshRowsAfterARangeChange() async throws {
        for dolby in [false, true] {
            let service = HDRFixture.make()
            followRange(service)
            let store = betaFiveStore(service)
            let list = try XCTUnwrap(OutputOptions(display: service.screen))
            if dolby {
                store.stageDolby(true, on: service.screen.id)
            } else {
                let hdr = list.selecting(try XCTUnwrap(list.changingHDR(true)))
                let alternate = try XCTUnwrap(ColorChoices(hdr, additional: nil).otherHDRRates.first)
                store.stageOutput(alternate, on: service.screen.id)
            }
            let change = try XCTUnwrap(store.pendingOutput)
            await store.applyEdits(on: service.screen.id)
            XCTAssertTrue(store.confirmed, store.message ?? "No preview")
            XCTAssertTrue(change.matches(service.screen, proposed: true))
            XCTAssertEqual(service.screen.verifiedSignal?.gamut, "gamut_P3")
            XCTAssertEqual(service.screen.currentColor?.dynamicRange, dolby ? "Dolby Vision" : "HDR10")
            XCTAssertEqual(service.screen.currentColor?.encoding, dolby ? "LLDV" : "YCbCr")
            XCTAssertEqual(service.screen.current?.hz, dolby ? 60 : 120)
            XCTAssertEqual(service.writes, ["desktop", "hdr", "signal"])
            store.revert()
            try await waitForRestore(store)
            XCTAssertTrue(change.matches(service.screen, proposed: false))
            XCTAssertEqual(service.screen.current?.adaptive?.minimum, 48)
            XCTAssertEqual(service.screen.hdr, false)
            XCTAssertEqual(store.message, "Previous settings restored.")
        }
    }
}

extension HDRTransitionTests {
    func testSameRangeAndAmbiguousOrDifferentOutputsRemainStrict() throws {
        let hardware = HDRFixture.make()
        let original = hardware.screen
        let list = try XCTUnwrap(OutputOptions(display: original))
        let next = try XCTUnwrap(list.changingHDR(true))
        let hdr = try XCTUnwrap(OutputChange(display: original, to: next))
        let lower = try XCTUnwrap(list.formats.first { $0.format.bits == 8 })
        let normal = try XCTUnwrap(OutputChange(display: original, to: list.changingFormat(lower)))
        let raw = hardware.rows
        for field in ["isVRR", "range", "rate", "depth", "size", "chroma", "virtual", "ambiguous"] {
            var altered = raw[4]
            altered["colorGamut"] = "gamut_P3"
            switch field {
            case "isVRR": altered["isVRR"] = false
            case "rate": altered["refreshRate"] = 164.92
            case "size": altered["width"] = 2560
            case "range": altered["colorMode"] = "HDR10_RGBLimitedRange"
            case "depth": altered["bitDepth"] = 12
            case "chroma":
                altered["colorMode"] = "HDR10_422LimitedRange"
                altered["colorModeIsYCbCr"] = true
            case "virtual": altered["isVirtual"] = true
            default: break
            }
            hardware.rows = [raw[3], altered]
            if field == "ambiguous" {
                var alias = altered
                alias["colorGamut"] = "gamut_Wide"
                hardware.rows.append(alias)
            }
            hardware.install(raw[3])
            XCTAssertNil(hdr.resolve(next.signal, on: hardware.screen), field)
        }
        var relabeled = raw[5]
        relabeled["colorGamut"] = "gamut_P3"
        hardware.rows = [raw[3], relabeled]
        hardware.install(raw[3])
        XCTAssertNil(normal.resolve(lower, on: hardware.screen))
        XCTAssertFalse(normal.valid(on: hardware.screen))
    }

    func testKeptDolbyReturnsToOriginalVRRDespiteRelabeledTable() async throws {
        let hardware = HDRFixture.make()
        let original = hardware.screen
        followRange(hardware)
        let store = betaFiveStore(hardware)
        store.stageDolby(true, on: original.id)
        await store.applyEdits(on: original.id)
        XCTAssertTrue(store.confirmed)
        store.keep()
        XCTAssertTrue(hardware.screen.verifiedSignal?.dolby == true)
        store.stageDolby(false, on: original.id)
        let previous = try XCTUnwrap(store.pendingOutput?.requested)
        XCTAssertEqual(previous.mode, original.current)
        XCTAssertEqual(previous.rate.minimum, 48)
        XCTAssertFalse(previous.signal.hdr)
        XCTAssertTrue(previous.signal.sameOutput(as: try XCTUnwrap(original.verifiedSignal)))
        await store.applyEdits(on: original.id)
        XCTAssertTrue(store.confirmed, store.message ?? "")
        store.keep()
        XCTAssertEqual(hardware.screen.currentColor, original.currentColor)
        XCTAssertEqual(hardware.screen.current, original.current)
    }

    func testIndependentHDRRequiresAnOppositeRangeWhenMasksAreKnown() throws {
        let service = BetaFiveDisplays.managed()
        let mode = try XCTUnwrap(service.screen.current)
        XCTAssertTrue(service.screen.hasIndependentHDR)
        service.screen.link?.colorsByMode[mode.id] = WindowServerFormats.colors([HDRFixture.rgb, HDRFixture.rgb8])
        XCTAssertFalse(service.screen.hasIndependentHDR)
        service.screen.link?.colorsByMode[mode.id] = WindowServerFormats.colors([HDRFixture.pq, HDRFixture.rgb])
        XCTAssertTrue(service.screen.hasIndependentHDR)
        service.screen.hdr = true
        XCTAssertTrue(service.screen.hasIndependentHDR)
        service.screen.link?.colorsByMode[mode.id] = WindowServerFormats.colors([HDRFixture.pq])
        XCTAssertFalse(service.screen.hasIndependentHDR)
    }

    /// The only live calls enumerate capabilities. All mutations below use
    /// a new simulated ID, in-memory preferences and the test-only backend.
    func testReadOnlyConnectedHDRInventoryAndSimulatedRecovery() async throws {
        for source in try MacDisplays().scan() where source.restriction == nil && source.hdr == false {
            guard let menu = OutputOptions(display: source), let hdr = menu.changingHDR(true),
                  let snapshot = MDLinkSnapshot.read(source.id.number),
                  SystemSignal(snapshot.current) == menu.active.signal else { continue }
            let info = menu.selecting(hdr)
            let choices = ColorChoices(info, additional: nil)
            print("HDR inventory", hdr.summary.replacingOccurrences(of: "\n", with: " · "),
                  "current rate", choices.formats.map(\.label),
                  "alternate rates", choices.otherHDRRates.map { $0.summary.replacingOccurrences(of: "\n", with: " · ") })
            var targets = [hdr] + choices.otherHDRRates
            if let dolby = menu.changingDolby(true) { targets.append(dolby) }
            for target in targets {
                let service = BetaFiveDisplays()
                XCTAssertTrue(service.screen.id.simulated)
                service.screen.current = source.current
                service.screen.modes = source.modes
                service.screen.rotation = source.rotation
                service.screen.link = source.link
                service.screen.link?.windowServerSignal = nil
                service.rows = snapshot.modes
                service.install(snapshot.current)
                service.screen.link?.now = source.link?.now
                let testID = service.screen.id
                let original = service.screen
                let desired = try XCTUnwrap(OutputChange(display: original, to: target))
                let originalRows = service.rows
                // Simulate a mutable, display-wide gamut and an OS-provided
                // HDR default before applying an optional lower color or LLDV.
                service.onWrite = { [weak service] operation in
                    guard operation == "hdr", let service, let mode = service.screen.current else { return }
                    let hdrOn = service.screen.hdr == true
                    service.rows = originalRows.map { raw in
                        var row = raw
                        if hdrOn { row["colorGamut"] = "gamut_test_hdr" }
                        return row
                    }
                    let requested = hdrOn ? target.signal : menu.active.signal
                    let compatible = service.rows.filter { raw in
                        guard let signal = SystemSignal(raw, allowDolby: true) else { return false }
                        return signal.resolution == requested.resolution && signal.rate == requested.rate &&
                            signal.hdr == hdrOn && !signal.dolby && signal.rate.canRender(mode.hz)
                    }
                    let row = hdrOn ? compatible.first : compatible.first {
                        SystemSignal($0)?.sameOutput(as: menu.active.signal) == true
                    }
                    if let row { service.install(row) }
                }
                let store = betaFiveStore(service)
                store.stageOutput(target, on: testID)
                await store.applyEdits(on: testID)
                XCTAssertTrue(store.confirmed, store.message ?? "Missing simulated preview")
                XCTAssertTrue(desired.matches(service.screen, proposed: true))
                print("HDR simulated replay", target.rate.label, target.signal.format.label, service.writes)
                store.revert()
                try await waitForRestore(store)
                XCTAssertTrue(desired.matches(service.screen, proposed: false))
                XCTAssertEqual(service.screen.verifiedSignal, menu.active.signal)
            }
        }
    }
}

extension BetaFourLayoutTests {
    @MainActor func testHDRLayouts() async throws {
        let service = HDRFixture.make()
        service.attachPanel()
        let store = betaFiveStore(service)
        let choices = try XCTUnwrap(OutputOptions(display: service.screen))
        let hdr = try XCTUnwrap(choices.changingHDR(true))
        store.stageOutput(hdr, on: service.screen.id)
        let menu = try XCTUnwrap(store.outputMenu(for: service.screen)?.physical)
        let alternate = try XCTUnwrap(ColorChoices(menu, additional: nil).otherHDRRates.first)
        try await render(ContentView(store: store), size: .init(width: 945, height: 925),
                         title: "HDR Color Choices", scheme: .dark)
        store.stageOutput(alternate, on: service.screen.id)
        XCTAssertEqual(store.pendingOutput?.after.signal, alternate.signal)
        try await render(ContentView(store: store), size: .init(width: 945, height: 925),
                         title: "HDR Lower Color")
        XCTAssertTrue(service.writes.isEmpty)
    }
}

extension HDRTransitionTests {
    func testUnavailableReturnListCanSettleWithoutAnyRepeatWrite() async throws {
        for showTarget in [true, false] {
            let service = HDRFixture.make()
            followRange(service)
            let store = betaFiveStore(service)
            let model = try XCTUnwrap(OutputOptions(display: service.screen))
            store.stageOutput(model.changingHDR(true), on: service.screen.id)
            var incompleteReads = 0
            service.onRead = { [weak service] value in
                guard let service, value.hdr == true, incompleteReads < 2 else { return value }
                incompleteReads += 1
                var partial = value
                if showTarget, let raw = service.rows.first(where: { SystemSignal($0) == value.verifiedSignal }) {
                    // For two scans the return row is missing.
                    partial.link?.physical = PhysicalModes(current: raw, modes: [raw], writable: true)
                } else {
                    // Sometimes even the current physical row is temporarily absent.
                    partial.link?.physical = nil
                }
                return partial
            }
            await store.applyEdits(on: service.screen.id)
            XCTAssertEqual(incompleteReads, 2)
            XCTAssertTrue(store.confirmed, store.message ?? "No preview")
            XCTAssertEqual(service.writes, ["hdr"])
            store.revert()
            try await waitForRestore(store)
            XCTAssertEqual(service.writes, ["hdr", "hdr"])
            XCTAssertEqual(service.screen.verifiedSignal, model.active.signal)
        }
    }

    func testRealFailureReportsOnlyWhatIsVerifiedOnTheOriginalConnection() async throws {
        for swapped in [false, true] {
            let service = HDRFixture.make()
            followRange(service)
            let store = betaFiveStore(service)
            let model = try XCTUnwrap(OutputOptions(display: service.screen))
            store.stageOutput(model.changingHDR(true), on: service.screen.id)
            await store.applyEdits(on: service.screen.id)
            XCTAssertTrue(store.confirmed)
            service.onRead = { display in
                var copy = display
                if swapped { copy.link?.route = "different adapter" }
                else { copy.link?.physical = nil }
                return copy
            }
            store.revert()
            try await waitForRestore(store)
            XCTAssertEqual(service.writes, ["hdr"])
            let message = try XCTUnwrap(store.message)
            XCTAssertTrue(message.contains("confirm"))
            XCTAssertTrue(message.contains("Displays in System Settings"))
            XCTAssertEqual(message.contains("connection is unavailable"), swapped)
            XCTAssertEqual(message.contains("HDR on"), !swapped)
            XCTAssertFalse(message.contains("RGB"))
        }
    }

    func testManagedHDRListsAlternativeRateWithoutOfferingSDROnlyScaling() throws {
        let service = HDRFixture.make(hdr: true)
        service.screen.link?.physical = nil
        service.screen.link?.signal = nil
        try HDRFixture.integrate(service, active: 0)
        let active = service.screen
        let store = betaFiveStore(service)
        let menu = try XCTUnwrap(store.outputMenu(for: active))
        XCTAssertNil(menu.physical)
        XCTAssertEqual(menu.otherManagedHDRRate, OutputRate(hertz: 120, variable: false))
        let zoom = try XCTUnwrap(menu.zooms.first { $0.factor == 1.5 })
        let selection = try XCTUnwrap(menu.changingZoom(zoom))
        XCTAssertEqual(selection.rate.hertz, 60)
        store.stageMenu(selection, on: active.id)
        let adjusted = try XCTUnwrap(store.outputMenu(for: active))
        XCTAssertNil(adjusted.otherManagedHDRRate)
        XCTAssertFalse(adjusted.rates.contains { $0.hertz > 60 })
        XCTAssertTrue(service.writes.isEmpty)
    }

    func testKeptLowerHDRCanBeRestoredToRGBWithoutTurningOffHDR() async throws {
        let service = HDRFixture.make(hdr: true)
        let store = betaFiveStore(service)
        let model = try XCTUnwrap(OutputOptions(display: service.screen))
        let alternate = try XCTUnwrap(ColorChoices(model, additional: nil).otherHDRRates.first)
        store.stageOutput(alternate, on: service.screen.id)
        await store.applyEdits(on: service.screen.id)
        XCTAssertTrue(store.confirmed)
        store.keep()
        let reduced = try XCTUnwrap(OutputOptions(display: service.screen))
        let full = try XCTUnwrap(reduced.formats.first { $0.format.encoding == "RGB" })
        store.stageOutput(reduced.changingFormat(full), on: service.screen.id)
        await store.applyEdits(on: service.screen.id)
        XCTAssertTrue(store.confirmed)
        XCTAssertEqual(service.screen.currentColor?.encoding, "RGB")
        XCTAssertEqual(service.screen.current?.hz, 120)
        XCTAssertEqual(service.screen.hdr, true)
        store.revert()
        try await waitForRestore(store)
        XCTAssertEqual(service.screen.currentColor?.chroma, "4:2:2")
        XCTAssertEqual(service.screen.current?.hz, 120)
        XCTAssertEqual(service.screen.hdr, true)
        XCTAssertFalse(service.writes.contains("hdr"))
    }
}
