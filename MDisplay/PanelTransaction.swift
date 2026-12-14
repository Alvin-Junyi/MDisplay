import Foundation

enum PanelEdit: Equatable {
    case desktop(Mode)
    case preset(ReferencePreset)
    case profile(DisplayColorProfile)
    case automatic(Bool)
    case trueTone(Bool)
}

struct PanelState: Equatable {
    let id: Display.Identity
    var mode: Mode
    var preset: ReferencePreset?
    var profile: DisplayColorProfile?
    var automatic: Bool?
    var trueTone: Bool?

    init?(_ screen: Display) {
        guard screen.panelAvailable, let current = screen.current else { return nil }
        id = screen.id
        mode = current
        preset = screen.panel?.preset
        profile = preset == nil ? screen.profiles?.active : nil
        automatic = screen.panel?.automatic
        trueTone = screen.panel?.trueTone
    }

    func accepts(_ edit: PanelEdit, on display: Display) -> Bool {
        guard display.id == id, display.panelAvailable else { return false }
        switch edit {
        case .desktop(let value): return display.choices.contains(value)
        case .profile(let value): return preset == nil && profile != nil && display.profiles?.options.contains(value) == true
        case .preset(let value): return preset != nil && display.panel?.presets.contains(value) == true
        case .automatic: return automatic != nil && preset?.blocksAutomatic != true
        case .trueTone: return trueTone != nil && preset?.blocksTone != true
        }
    }

    func editing(_ edit: PanelEdit, original: Self) -> Self {
        var result = self
        switch edit {
        case .desktop(let value): result.mode = value
        case .profile(let value): result.profile = value
        case .preset(let value):
            result.preset = value
            result.automatic = value.blocksAutomatic ? nil : automatic ?? original.automatic
            result.trueTone = value.blocksTone ? nil : trueTone ?? original.trueTone
        case .automatic(let value): result.automatic = value
        case .trueTone(let value): result.trueTone = value
        }
        return result
    }

    /// A newly selected reference mode may expose controls that were
    /// unavailable before. Don't invent a value for an unreadable switch.
    func satisfies(_ target: Self) -> Bool {
        id == target.id && mode == target.mode && profile == target.profile && preset == target.preset &&
            (target.automatic == nil || automatic == target.automatic) &&
            (target.trueTone == nil || trueTone == target.trueTone)
    }

    func next(to target: Self) -> PanelEdit? {
        if mode != target.mode { return .desktop(target.mode) }
        if preset != target.preset, let next = target.preset { return .preset(next) }
        if profile != target.profile, let next = target.profile { return .profile(next) }
        if let next = target.automatic, automatic != next { return .automatic(next) }
        if let next = target.trueTone, trueTone != next { return .trueTone(next) }
        return nil
    }

    func canReturn(to previous: Self, on screen: Display) -> Bool {
        guard id == previous.id, screen.id == id, screen.panelAvailable,
              screen.choices.contains(previous.mode) else { return false }
        if let preset = previous.preset, screen.panel?.presets.contains(preset) != true { return false }
        if let profile = previous.profile, screen.profiles?.options.contains(profile) != true { return false }
        return true
    }
}

struct PanelChange {
    let before: PanelState
    let target: PanelState

    func valid(on screen: Display) -> Bool {
        guard PanelState(screen) == before, target != before,
              before.canReturn(to: target, on: screen), target.canReturn(to: before, on: screen) else { return false }
        if target.automatic != nil && (before.automatic == nil || target.preset?.blocksAutomatic == true) { return false }
        if target.trueTone != nil && (before.trueTone == nil || target.preset?.blocksTone == true) { return false }
        return true
    }

    func summary(on screen: Display, mac: MacProfile) -> String {
        var lines: [String] = []
        if before.mode != target.mode {
            lines.append(target.mode.size + " · " + screen.panelRate(target.mode, mac: mac))
        }
        if before.preset != target.preset, let preset = target.preset { lines.append(preset.name) }
        if before.profile != target.profile, let profile = target.profile { lines.append(profile.name) }
        if let value = target.automatic, before.automatic != value { lines.append("Automatic brightness " + (value ? "on" : "off")) }
        if let value = target.trueTone, before.trueTone != value { lines.append("True Tone " + (value ? "on" : "off")) }
        return lines.joined(separator: "\n")
    }
}

struct PanelPreview {
    let change: PanelChange
    let confirmed: PanelState
    let summary: String
}

/// There are no signal, DDC or mirroring requests in a built-in panel
/// transaction. Read each requested field back on the same physical panel.
@MainActor
final class PanelTransaction {
    private let service: DisplayService
    private let change: PanelChange
    private let delay: Duration
    private var verified: PanelState
    private var attempted: PanelState?

    init(service: DisplayService, change: PanelChange, delay: Duration) {
        self.service = service
        self.change = change
        self.delay = change.before.id.simulated ? .zero : delay
        verified = change.before
    }

    enum Result {
        case verified(PanelState)
        case failed(restored: Bool)
    }

    private func panel() -> Display? {
        guard let all = try? service.scan() else { return nil }
        let matches = all.filter { $0.id == change.before.id && $0.panelAvailable }
        return matches.count == 1 ? matches.first : nil
    }

    private func readBack(_ edit: PanelEdit) async throws -> PanelState {
        guard let attempted else { throw DisplayFailure.changed }
        for attempt in 0..<4 {
            if delay != .zero { try? await Task.sleep(for: attempt == 0 ? min(delay, .milliseconds(300)) : delay) }
            guard let screen = panel(), let actual = PanelState(screen) else { continue }
            if actual.satisfies(attempted) { return actual }
            if case .preset = edit, actual.preset == attempted.preset, actual.mode == attempted.mode,
               actual.profile == attempted.profile {
                // macOS may restore a preset's own light preferences on switch.
                return actual
            }
        }
        throw DisplayFailure.rejected
    }

    private func transition(to target: PanelState, continuing: () -> Bool) async throws {
        var count = 0
        while let edit = verified.next(to: target) {
            guard count < 5, continuing(), let screen = panel(), PanelState(screen) == verified,
                  verified.accepts(edit, on: screen) else { throw DisplayFailure.changed }
            count += 1
            attempted = verified.editing(edit, original: verified)
            try service.changePanel(edit, on: verified.id, expecting: verified)
            verified = try await readBack(edit)
            attempted = nil
        }
        guard continuing(), verified.satisfies(target), let screen = panel(), PanelState(screen) == verified else {
            throw DisplayFailure.changed
        }
    }

    func apply(continuing: () -> Bool) async -> Result {
        guard let screen = panel(), change.valid(on: screen) else { return .failed(restored: true) }
        do {
            try await transition(to: change.target, continuing: continuing)
            guard let fresh = panel(), verified.canReturn(to: change.before, on: fresh) else { throw DisplayFailure.changed }
            return .verified(verified)
        } catch {
            // A setter may fail after changing the screen. Only undo the
            // verified prefix and its last requested edit, never another app's edits.
            guard let fresh = panel(), let observed = PanelState(fresh) else { return .failed(restored: false) }
            if observed == change.before { return .failed(restored: true) }
            guard observed == verified || attempted.map(observed.satisfies) == true else { return .failed(restored: false) }
            return .failed(restored: await restore(from: observed))
        }
    }

    func restore(from observed: PanelState) async -> Bool {
        guard let screen = panel(), let live = PanelState(screen) else { return false }
        if live == change.before { return true }
        guard live == observed, live.canReturn(to: change.before, on: screen) else { return false }
        verified = live
        attempted = nil
        do {
            try await transition(to: change.before, continuing: { true })
            return verified.satisfies(change.before)
        } catch { return false }
    }
}
