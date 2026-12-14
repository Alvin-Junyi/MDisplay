import XCTest
import SwiftUI

final class BetaFiveTests: XCTestCase {
    @MainActor func testReadOnlySignalInventory() throws {
        for screen in try MacDisplays().scan() where screen.canConfigure {
            let modes = OutputOptions(display: screen)
            let details = modes.map {
                "\($0.resolutions.map(\.label)) at \($0.size.label) \($0.rates.map(\.label)) zooms \($0.zooms.map(\.label)) HDR \($0.canSwitchHDR) Dolby \($0.canSwitchDolby)"
            } ?? "desktop fallback"
            print("Beta 5 read-only", screen.link?.now?.label ?? "unknown",
                  "physical", screen.link?.physical?.options.count ?? 0, "rotation", screen.rotation?.label ?? "unknown",
                  "profiles", screen.profiles?.options.count ?? 0, "active", modes?.selection.zoom.equivalent ?? "unknown", details)
            guard let modes else { continue }
            if screen.link?.reportedRanges.contains("Dolby Vision") == true {
                let timings = modes.entries.filter { $0.signal.dolby }.map(\.signal)
                print("Read-only Dolby Vision inventory", "configuration", modes.hasDolbyConfig,
                      "timings", Set(timings.map(\.timing)).count,
                      "formats", Set(timings.map(\.format.colorLabel)).sorted(),
                      "candidate", modes.changingDolby(true)?.summary.replacingOccurrences(of: "\n", with: " · ") ?? "unavailable")
                XCTAssertTrue(modes.hasDolbyConfig || timings.allSatisfy { $0 == modes.active.signal })
            }
            XCTAssertTrue(modes.entries.contains(modes.active))
            XCTAssertFalse(modes.resolutions.isEmpty)
            // The physical signal carries the ceiling. The desktop contributes
            // the variable refresh floor, which is also part of the picker identity.
            XCTAssertTrue(modes.rates.contains(modes.selection.rate))
            XCTAssertEqual(modes.selection.rate.minimum, screen.current?.adaptive?.minimum)
            XCTAssertEqual(modes.selection.rate.hertz, modes.selection.signal.rate.hertz)
            XCTAssertTrue(modes.zooms.contains(modes.selection.zoom))
            XCTAssertTrue(modes.formats.contains(modes.active.signal))
            XCTAssertEqual(modes.active.mode, screen.current)
            XCTAssertTrue(modes.entries.allSatisfy { screen.link?.physical?.options.contains($0.signal) == true })
        }
    }

    @MainActor func testSignalZoomAndRotationAreIndependent() throws {
        for angle in DisplayRotation.allCases {
            let service = BetaFiveDisplays(rotation: angle)
            let options = try XCTUnwrap(OutputOptions(display: service.screen))
            XCTAssertEqual(options.size.label, "3840 × 2160")
            XCTAssertEqual(options.resolutions.map(\.label), ["3840 × 2160","2560 × 1440","1920 × 1080","1600 × 900"])
            XCTAssertEqual(options.selection.zoom.label, "2×")
            XCTAssertEqual(options.selection.zoom.equivalent, angle.swapsAxes ? "1080 × 1920" : "1920 × 1080")
            let scale = try XCTUnwrap(options.zooms.first { $0.factor == 1.5 })
            let zoom = try XCTUnwrap(options.changingZoom(scale))
            XCTAssertEqual(zoom.signal, options.active.signal)
            XCTAssertEqual(zoom.zoom.equivalent, angle.swapsAxes ? "1440 × 2560" : "2560 × 1440")
            XCTAssertEqual(max(zoom.mode.pixelsWide, zoom.mode.pixelsHigh), 5120)
            XCTAssertEqual(options.previews.count, 5)
            XCTAssertTrue(options.previews.contains(scale))
            XCTAssertEqual(options.previews.last?.hiDPI, false)
            XCTAssertEqual(options.changingDensity(false)?.zoom.factor, 1)
            XCTAssertEqual(options.changingDensity(false)?.signal, options.active.signal)
            XCTAssertEqual(options.rates.map(\.label), ["165 Hz","120 Hz","60 Hz","59.94 Hz","30 Hz"])
            XCTAssertEqual(options.changingRate(.init(hertz: 59.94, variable: false))?.signal.refresh, 59.94)
            for candidate in options.zooms {
                let target = try XCTUnwrap(options.changingZoom(candidate))
                let available = try XCTUnwrap(OutputOptions(display: service.screen, pending: target))
                XCTAssertEqual(available.previews, options.previews)
                XCTAssertEqual(available.selection.zoom, candidate)
                XCTAssertEqual(available.previews.count, 5)
                XCTAssertEqual(available.previews.map(\.factor), available.previews.map(\.factor).sorted(by: >))
            }
        }
    }

    @MainActor func testResolutionRecomputesRatesZoomColorAndRangeTogether() throws {
        let service = BetaFiveDisplays()
        let options = try XCTUnwrap(OutputOptions(display: service.screen))
        let small = try XCTUnwrap(options.changingResolution(OutputSize(width: 1600, height: 900)))
        let limited = try XCTUnwrap(OutputOptions(display: service.screen, pending: small))
        XCTAssertEqual(limited.rates.map(\.label), ["60 Hz"])
        XCTAssertFalse(limited.canSwitchDensity)
        XCTAssertFalse(limited.selection.mode.hiDPI)
        XCTAssertFalse(limited.canSwitchHDR)
        XCTAssertFalse(limited.canSwitchDolby)
        XCTAssertNil(limited.changingHDR(true))
        XCTAssertNil(limited.changingDensity(true))
        XCTAssertNil(limited.changingRate(.init(hertz: 120, variable: false)))
        XCTAssertNil(limited.changingFormat(options.active.signal))
        XCTAssertEqual(limited.formats.count, 1)
        XCTAssertNil(limited.changingResolution(.init(width: 7680, height: 4320)))
        XCTAssertEqual(options.formats.count, 3)
        XCTAssertTrue(options.canSwitchHDR)
        XCTAssertEqual(options.recommended?.signal.refresh, 165)
    }

    @MainActor func testDolbyUsesOnlyPhysicalModesForThisResolution() throws {
        let source = BetaFiveDisplays()
        let normal = try XCTUnwrap(OutputOptions(display: source.screen))
        let fast = try XCTUnwrap(OutputOptions(display: source.screen, pending: normal.recommended))
        let dv = try XCTUnwrap(fast.changingDolby(true))
        XCTAssertEqual(dv.signal.resolution.label, "3840 × 2160")
        XCTAssertEqual(dv.signal.format.chroma, "4:2:2")
        XCTAssertEqual(dv.signal.format.bits, 12)
        XCTAssertEqual(dv.signal.refresh, 60)
        XCTAssertTrue(dv.signal.hdr)
        let dolby = try XCTUnwrap(OutputOptions(display: source.screen, pending: dv))
        XCTAssertFalse(dolby.canSwitchHDR)
        XCTAssertEqual(dolby.rates.map(\.hertz), [60])
        XCTAssertEqual(dolby.changingDolby(false, returningTo: fast.selection), fast.selection)
        let qhd = try XCTUnwrap(dolby.changingResolution(.init(width: 2560, height: 1440)))
        XCTAssertTrue(qhd.signal.dolby)
        XCTAssertEqual(qhd.signal.refresh, 165)
        let fallback = try XCTUnwrap(dolby.changingResolution(.init(width: 1600, height: 900)))
        XCTAssertFalse(fallback.signal.hdr || fallback.mode.hiDPI)
        source.screen.link?.advertised?.dolbyConfiguration = false
        let guarded = try XCTUnwrap(OutputOptions(display: source.screen))
        XCTAssertFalse(guarded.canSwitchDolby)
        XCTAssertNil(guarded.changingDolby(true))
        XCTAssertFalse(guarded.entries.contains(where: { $0.signal.dolby }))
    }

    @MainActor func testDriverGuardsRejectInterlacedAmbiguousVirtualOrConflictingMetadata() throws {
        let base = BetaFiveDisplays.row()
        var interlaced = base
        interlaced["isInterlaced"] = true
        XCTAssertNil(SystemSignal(interlaced, allowDolby: true))
        XCTAssertNil(SystemSignal(BetaFiveDisplays.row(range: "Dolby-LLDV", tag: "Unknown", bits: 12), allowDolby: true))
        XCTAssertNil(SystemSignal(BetaFiveDisplays.row(range: "SDR", tag: "DolbyVision_RGBFullRange"), allowDolby: true))
        let service = BetaFiveDisplays()
        service.install(base, writable: false)
        XCTAssertNil(OutputOptions(display: service.screen))
        service.rows.append(base)
        service.install(base)
        XCTAssertNil(OutputOptions(display: service.screen))
        service.rows.removeLast()
        service.install(base)
        service.screen.link?.now = .init(width: 1920, height: 1080, hz: 60)
        XCTAssertNil(OutputOptions(display: service.screen))
        service.install(base)
        service.screen.link?.timings = [.init(width: 3840, height: 2160, hz: 60)]
        let guarded = try XCTUnwrap(OutputOptions(display: service.screen))
        XCTAssertEqual(guarded.rates.map(\.hertz), [60])
        XCTAssertEqual(guarded.resolutions.map(\.label), ["3840 × 2160"])
    }
}

extension BetaFiveTests {
    @MainActor private func stageFive(_ store: DisplayStore, _ service: BetaFiveDisplays) throws {
        let id = service.screen.id
        let options = try XCTUnwrap(OutputOptions(display: service.screen))
        let zoom = try XCTUnwrap(options.zooms.first { $0.factor == 1.5 })
        store.stageOutput(options.changingZoom(zoom), on: id)
        store.stageAppearance(rotation: .left, on: id)
        store.stageAppearance(profile: service.p3, on: id)
        store.stageDolby(true, on: id)
    }

    @MainActor private func settle(_ store: DisplayStore) async throws {
        for _ in 0..<200 {
            if store.busy == nil { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertNil(store.busy)
    }

    @MainActor func testNativeLowLatencyTransportRequiresMatchingMetadataAndCanRevert() async throws {
        // Explicit driver labels, with no inference of RGB, chroma, or full/limited range.
        var lldv = BetaFiveDisplays.row(hz: 59.99999865889549, range: "Dolby",
                                       tag: "DolbyVisionLowLatency", bits: 12)
        lldv["colorModeIsYCbCr"] = false
        lldv["colorGamut"] = "gamut_SRGB"
        XCTAssertNil(SystemSignal(lldv))
        let signal = try XCTUnwrap(SystemSignal(lldv, allowDolby: true))
        XCTAssertEqual(signal.format.colorLabel, "LLDV · 12-bit")
        XCTAssertEqual(signal.rate.label, "60 Hz")
        XCTAssertTrue(signal.hdr && signal.dolby)
        XCTAssertTrue(signal.format.chroma.isEmpty && signal.format.range.isEmpty)
        let conflicts: [String: Any] = ["colorMode": "RGBFullRange", "colorModeIsYCbCr": true, "hdrMode": "SDR",
                                        "isVirtual": true, "isInterlaced": true, "bitDepth": 8]
        for (key, value) in conflicts {
            var invalid = lldv
            invalid[key] = value
            XCTAssertNil(SystemSignal(invalid, allowDolby: true), key)
        }
        let service = BetaFiveDisplays()
        service.rows = [service.rows[0], service.rows[7], lldv]
        service.install(service.rows[0])
        let store = betaFiveStore(service)
        let id = service.screen.id
        store.stageDolby(true, on: id)
        let change = try XCTUnwrap(store.pendingOutput)
        XCTAssertEqual(change.after.signal, signal)
        XCTAssertEqual(change.after.hdr, true)
        XCTAssertTrue(service.writes.isEmpty)
        await store.applyEdits(on: id)
        XCTAssertTrue(store.confirmed)
        XCTAssertEqual(service.writes, ["hdr", "signal"])
        XCTAssertTrue(change.matches(service.screen, proposed: true))
        store.revert()
        try await settle(store)
        XCTAssertTrue(change.matches(service.screen, proposed: false))
        service.screen.link?.advertised?.dolbyConfiguration = false
        store.refresh()
        store.stageDolby(true, on: id)
        XCTAssertFalse(store.hasOutputEdits)
    }

    @MainActor func testOneSelectionOneConfirmationAndFullRollback() async throws {
        for timeout in [false, true] {
            let service = BetaFiveDisplays()
            var time = 200.0
            let store = betaFiveStore(service, clock: { time })
            try stageFive(store, service)
            let change = try XCTUnwrap(store.pendingOutput)
            XCTAssertTrue(store.hasOutputEdits)
            XCTAssertEqual(change.after.mode.size, "1440 × 2560")
            XCTAssertTrue(change.after.signal?.dolby == true)
            XCTAssertTrue(service.writes.isEmpty)
            store.discardEdits()
            XCTAssertFalse(store.hasOutputEdits)
            XCTAssertTrue(service.writes.isEmpty)
            try stageFive(store, service)
            await store.applyEdits(on: service.screen.id)
            XCTAssertEqual(service.writes, ["rotation","desktop","hdr","signal","profile"])
            XCTAssertTrue(change.matches(store.selected, proposed: true))
            XCTAssertTrue(store.confirmed)
            XCTAssertEqual(store.seconds, 15)
            XCTAssertTrue(store.preview?.summary.contains("1440 × 2560") == true)
            XCTAssertTrue(store.preview?.summary.contains("Display P3") == true)
            XCTAssertTrue(store.preview?.summary.contains("Dolby Vision") == true)
            if timeout {
                time += 14
                store.tick()
                XCTAssertEqual(store.seconds, 1)
                time += 1
                store.tick()
            } else { store.revert() }
            try await settle(store)
            XCTAssertTrue(change.matches(store.selected, proposed: false))
            XCTAssertTrue(service.screen.current?.id != change.before.mode.id)
            XCTAssertEqual(store.message, "Previous settings restored.")
            XCTAssertFalse(store.hasOutputEdits)
            XCTAssertNil(store.preview)
        }
    }

    @MainActor func testEveryFailedWriteRestoresTheWholePreviousState() async throws {
        for step in ["rotation","desktop","hdr","signal","profile"] {
            let backend = BetaFiveDisplays()
            let store = betaFiveStore(backend)
            try stageFive(store, backend)
            let change = try XCTUnwrap(store.pendingOutput)
            backend.failAfter = step
            await store.applyEdits(on: backend.screen.id)
            XCTAssertTrue(backend.writes.contains(step))
            XCTAssertNil(store.preview, step)
            XCTAssertTrue(change.matches(backend.screen, proposed: false), step)
            XCTAssertFalse(store.locked)
            XCTAssertFalse(store.message?.contains("Couldn’t verify") == true, step)
        }
    }

    @MainActor func testMissingCombinationAtApplyOrAfterFirstStepIsRejected() async throws {
        for late in [false, true] {
            let backend = BetaFiveDisplays()
            let store = betaFiveStore(backend)
            let model = try XCTUnwrap(OutputOptions(display: backend.screen))
            store.stageOutput(model.changingZoom(try XCTUnwrap(model.zooms.first { $0.factor == 1.5 })), on: backend.screen.id)
            store.stageDolby(true, on: backend.screen.id)
            backend.vanishTargetAfterDesktop = late
            if !late { backend.screen.link?.advertised?.dolbyConfiguration = false }
            await store.applyEdits(on: backend.screen.id)
            XCTAssertNil(store.preview)
            XCTAssertEqual(backend.writes, late ? ["desktop", "desktop"] : [])
            XCTAssertEqual(backend.screen.current, model.active.mode)
            XCTAssertEqual(backend.screen.link?.physical?.active, model.active.signal)
            XCTAssertFalse(store.hasOutputEdits)
        }
    }

    @MainActor func testNoCrossMonitorWritesWithReplacementOrExternalChanges() async throws {
        let backend = BetaFiveDisplays()
        let store = betaFiveStore(backend)
        try stageFive(store, backend)
        backend.screen.link?.route = "Replacement"
        await store.applyEdits(on: backend.screen.id)
        XCTAssertTrue(backend.writes.isEmpty)
        XCTAssertNil(store.preview)
        try stageFive(store, backend)
        await store.applyEdits(on: backend.screen.id)
        XCTAssertTrue(store.confirmed)
        let commands = backend.writes
        backend.screen.link?.route = "Another connection"
        store.revert()
        try await settle(store)
        XCTAssertEqual(backend.writes, commands)
        XCTAssertTrue(store.message?.contains("confirm") == true)
    }

    @MainActor func testSwitchingDolbyOffReturnsToPreviousRateAndFormat() async throws {
        let backend = BetaFiveDisplays()
        let store = betaFiveStore(backend)
        let options = try XCTUnwrap(OutputOptions(display: backend.screen))
        let rate = try XCTUnwrap(options.changingRate(.init(hertz: 165, variable: false)))
        let id = backend.screen.id
        store.stageOutput(rate, on: id)
        store.stageDolby(true, on: id)
        XCTAssertEqual(store.pendingOutput?.after.signal?.refresh, 60)
        store.stageDolby(false, on: id)
        XCTAssertEqual(store.pendingOutput?.requested, rate)
        store.stageDolby(true, on: id)
        await store.applyEdits(on: id)
        store.keep()
        XCTAssertTrue(backend.screen.hdrActive)
        store.stageDolby(false, on: id)
        XCTAssertEqual(store.pendingOutput?.requested, rate)
        await store.applyEdits(on: id)
        store.keep()
        XCTAssertFalse(backend.screen.hdrActive)
        XCTAssertEqual(backend.screen.link?.physical?.active, rate.signal)
        XCTAssertFalse(store.hasOutputEdits)
    }

    @MainActor func testColorProfileOnlyAndFactoryRestoreHaveNoSignalWrites() async throws {
        let backend = BetaFiveDisplays()
        let store = betaFiveStore(backend)
        let id = backend.screen.id
        store.stageAppearance(profile: backend.p3, on: id)
        await store.applyEdits(on: id)
        store.keep()
        XCTAssertEqual(backend.screen.profiles?.active, backend.p3)
        store.stageAppearance(profile: backend.factory, on: id)
        await store.applyEdits(on: id)
        XCTAssertEqual(backend.screen.profiles?.active, backend.factory)
        store.revert()
        try await settle(store)
        XCTAssertEqual(backend.screen.profiles?.active, backend.p3)
        XCTAssertEqual(backend.writes, ["profile","profile","profile"])
    }

    @MainActor func testRotationAndProfileStillPreviewWithoutAQuartzCoreList() async throws {
        let backend = BetaFiveDisplays()
        backend.screen.link?.physical = nil
        let store = betaFiveStore(backend)
        let id = backend.screen.id
        store.stageAppearance(rotation: .right, on: id)
        store.stageAppearance(profile: backend.p3, on: id)
        await store.applyEdits(on: id)
        XCTAssertTrue(store.confirmed)
        XCTAssertEqual(backend.screen.current?.size, "1080 × 1920")
        store.revert()
        try await settle(store)
        XCTAssertEqual(backend.screen.rotation, .standard)
        XCTAssertEqual(backend.screen.profiles?.active, backend.factory)
        XCTAssertEqual(backend.writes, ["rotation","profile","profile","rotation"])
    }
}

extension BetaFiveTests {
    @MainActor func testSavedSetupRestoresByValuesAfterIDChangesAndRechecksDolby() async throws {
        let backend = BetaFiveDisplays(identifiable: true)
        // The in-memory fake is used even for a persistent fixture identity.
        let store = DisplayStore(live: backend, observe: false, signalDelay: .zero)
        let id = backend.screen.id
        store.select(id)
        try stageFive(store, backend)
        await store.applyEdits(on: id)
        store.keep()
        let saved = try XCTUnwrap(store.preferences.saved(backend.screen))
        XCTAssertEqual(saved.rotation, .left)
        XCTAssertEqual(saved.profileID, backend.p3.id)
        XCTAssertEqual(saved.signal?.dynamicRange, "Dolby Vision")
        XCTAssertEqual(saved.mode?.w, 1440)
        XCTAssertEqual(saved.mode?.h, 2560)
        let data = try JSONEncoder().encode(saved)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("file://"))
        let original = BetaFiveDisplays(identifiable: true)
        backend.screen = original.screen
        backend.writes = []
        store.refresh()
        store.resumeSettings(saved, on: id)
        try await settle(store)
        XCTAssertTrue(store.confirmed)
        XCTAssertEqual(backend.screen.rotation, .left)
        XCTAssertTrue(backend.screen.link?.physical?.active.dolby == true)
        XCTAssertEqual(backend.screen.profiles?.active, backend.p3)
        store.revert()
        try await settle(store)
        backend.writes = []
        backend.screen.link?.advertised?.dolbyConfiguration = false
        store.refresh()
        store.resumeSettings(saved, on: id)
        try await settle(store)
        XCTAssertFalse(store.locked)
        XCTAssertTrue(backend.writes.isEmpty)
        XCTAssertTrue(store.message?.contains("saved output") == true)
        backend.screen.profiles = DisplayProfiles(active: backend.factory, options: [backend.factory])
        store.refresh()
        store.resumeSettings(saved, on: id)
        XCTAssertTrue(store.message?.contains("ColorSync") == true)
        XCTAssertTrue(backend.writes.isEmpty)
    }

    @MainActor func testAutomaticRecommendationSkipsDriverWarningAndExcludesDolby() async throws {
        for flagged in [true, false] {
            let service = BetaFiveDisplays()
            if flagged { service.screen.link?.warnings[.init(width: 3840, height: 2160, hz: 165)] = [10] }
            let store = betaFiveStore(service)
            store.useBest()
            try await settle(store)
            if flagged {
                XCTAssertTrue(service.writes.isEmpty)
                XCTAssertTrue(store.hasOutputEdits)
                XCTAssertTrue(store.message?.contains("flags") == true)
            } else {
                XCTAssertTrue(store.confirmed)
                XCTAssertEqual(service.screen.link?.physical?.active.refresh, 165)
                XCTAssertFalse(service.screen.hdrActive)
                store.keep()
                XCTAssertTrue(store.bestSetupActive)
            }
        }
    }

    @MainActor func testClosingDuringNegotiationRollsBackBeforeQuit() async throws {
        let service = BetaFiveDisplays()
        let store = betaFiveStore(service)
        try stageFive(store, service)
        let change = try XCTUnwrap(store.pendingOutput)
        var quit = false
        service.onWrite = { [weak store, weak service] event in
            guard event == "hdr" else { return }
            service?.onWrite = nil
            XCTAssertTrue(store?.prepareToQuit { quit = true } == true)
            XCTAssertFalse(quit)
        }
        await store.applyEdits(on: service.screen.id)
        try await settle(store)
        XCTAssertTrue(quit)
        XCTAssertNil(store.preview)
        XCTAssertTrue(change.matches(service.screen, proposed: false))
    }

    @MainActor func testDiscardAndExternalChangeRevalidateRotationProfileAndTiming() throws {
        let service = BetaFiveDisplays()
        let store = betaFiveStore(service)
        let id = service.screen.id
        store.stageAppearance(rotation: .left, on: id)
        store.stageAppearance(rotation: .standard, on: id)
        XCTAssertNil(store.pendingOutput)
        store.stageAppearance(profile: service.p3, on: id)
        store.stageAppearance(profile: service.factory, on: id)
        XCTAssertFalse(store.hasOutputEdits)
        store.stageDolby(true, on: id)
        store.stageDolby(false, on: id)
        XCTAssertFalse(store.hasOutputEdits)
        try stageFive(store, service)
        service.screen.rotatable = false
        store.refresh()
        XCTAssertFalse(store.hasOutputEdits)
        store.stageAppearance(rotation: .left, on: id)
        XCTAssertFalse(store.hasOutputEdits)
        store.stageAppearance(profile: service.p3, on: id)
        service.screen.profiles = DisplayProfiles(active: service.factory, options: [service.factory])
        store.refresh()
        XCTAssertFalse(store.hasOutputEdits)
        XCTAssertTrue(service.writes.isEmpty)
    }

    func testAdvancedPacketsAreScopedToTheExpectedFeatureAndValidRange() throws {
        XCTAssertEqual(BrightnessCodec.request(feature: .contrast), [0x82, 1, 0x12, 0xae])
        XCTAssertEqual(Set(MonitorFeature.allCases.map(\.rawValue)), [0x12,0x87,0x8a,0x16,0x18,0x1a,0x62])
        for feature in MonitorFeature.allCases {
            func reply(_ type: UInt8 = 0, current: UInt8 = 50, maximum: UInt8 = 100, status: UInt8 = 0) -> [UInt8] {
                var bytes: [UInt8] = [0x6e,0x88,2,status,feature.rawValue,type,0,maximum,0,current]
                bytes.append(bytes.reduce(UInt8(0x50), ^))
                return bytes
            }
            let data = reply()
            XCTAssertEqual(BrightnessCodec.parse(data, feature: feature), .init(current: 50, maximum: 100))
            let request = BrightnessCodec.request(40, feature: feature)
            XCTAssertEqual(request[2], feature.rawValue)
            XCTAssertEqual(request.reduce(UInt8(0x6e ^ 0x51), ^), 0)
            XCTAssertNil(BrightnessCodec.parse(data))
            XCTAssertNil(BrightnessCodec.parse(reply(1), feature: feature))
            XCTAssertNil(BrightnessCodec.parse(reply(status: 1), feature: feature))
            XCTAssertNil(BrightnessCodec.parse(reply(current: 101), feature: feature))
            XCTAssertNil(BrightnessCodec.parse(reply(current: 0, maximum: 0), feature: feature))
            var invalid = data
            invalid[10] ^= 4
            XCTAssertNil(BrightnessCodec.parse(invalid, feature: feature))
        }
    }

    @MainActor func testAdvancedControlsDetectOnDemandRejectStaleValuesAndUndo() async throws {
        let service = BetaFiveDisplays()
        let controls = FixtureControls()
        let store = betaFiveStore(service, controls: controls)
        let id = service.screen.id
        let initial = await controls.scans
        XCTAssertEqual(initial, 0)
        let found = try await store.detectControls(for: id)
        XCTAssertEqual(found.map(\.feature), [.contrast,.sharpness,.volume])
        let contrast = try XCTUnwrap(found.first)
        let new = try await store.setControl(52, expecting: contrast)
        XCTAssertEqual(new.level.current, 52)
        do { _ = try await store.setControl(55, expecting: contrast); XCTFail("Stale value accepted") } catch {}
        let undo = try await store.setControl(contrast.level.current, expecting: new)
        XCTAssertEqual(undo, contrast)
        XCTAssertFalse(store.hasOutputEdits)
        service.screen.hdr = true
        store.refresh()
        do { _ = try await store.setControl(56, expecting: undo); XCTFail("HDR write accepted") } catch {}
        let writes = await controls.writes
        XCTAssertEqual(writes, [.contrast,.contrast])
    }
}
