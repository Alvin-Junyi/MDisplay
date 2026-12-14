import Foundation

/// An expected state contains a desktop description. Only a freshly scanned
/// desktop can supply a write ID after macOS has re-enumerated a rotated screen.
struct OutputState {
    let mode: Mode
    let signal: SystemSignal?
    let hdr: Bool?
    let rotation: DisplayRotation?
    let profile: DisplayColorProfile?

    var selection: OutputSelection? { signal.map { OutputSelection(mode: mode, signal: $0) } }
}

struct OutputChange {
    let id: Display.Identity
    let connection: DisplayLink.Connection?
    let before: OutputState
    let after: OutputState
    /// The staged selection uses the still-current desktop orientation.
    let requested: OutputSelection?
    let desktop: DesktopSelection?
    private let originalDesktop: DesktopSelection?
    let controlsSignal: Bool

    var turns: Bool { before.rotation != after.rotation }
    var changesProfile: Bool { before.profile != after.profile }
    var summary: String {
        let oriented = desktop.map { DesktopSelection(mode: after.mode, size: $0.size, timing: $0.timing) }
        var lines = [oriented?.summary ?? after.selection?.summary ?? after.mode.summary]
        if turns, let rotation = after.rotation { lines.append("Rotation · " + rotation.label) }
        if changesProfile, let profile = after.profile { lines.append("Color profile · " + profile.name) }
        return lines.joined(separator: "\n")
    }

    init?(display: Display, to target: OutputSelection?, rotation: DisplayRotation? = nil,
          profile: DisplayColorProfile? = nil, desktop: DesktopSelection? = nil) {
        guard display.restriction == nil, let active = display.current else { return nil }
        let options = desktop == nil ? OutputOptions(display: display) : nil
        if let desktop {
            guard target == nil, let list = DesktopOptions(display: display),
                  list.entries.contains(desktop) else { return nil }
            originalDesktop = list.active
        } else { originalDesktop = nil }
        self.desktop = desktop
        if let target, options?.entries.contains(target) != true { return nil }
        let angle = rotation ?? display.rotation
        if angle != display.rotation && (!display.rotatable || display.rotation == nil) { return nil }
        let currentProfile = display.profiles?.active
        if let profile, display.profiles?.options.contains(profile) != true { return nil }
        let desiredProfile = profile ?? currentProfile
        let choice = target ?? options?.active
        let oldSignal = options?.active.signal
        guard choice != options?.active || desktop != originalDesktop || angle != display.rotation ||
              desiredProfile != currentProfile else { return nil }
        id = display.id
        connection = display.link?.connection
        controlsSignal = options != nil
        requested = choice
        before = OutputState(mode: active, signal: oldSignal, hdr: display.hdr,
                             rotation: display.rotation, profile: currentProfile)
        let nextHDR = display.hdr.map { state in
            choice?.signal == oldSignal ? state : choice?.signal.hdr ?? state
        }
        after = OutputState(mode: (desktop?.mode ?? choice?.mode ?? active).oriented(from: display.rotation, to: angle),
                            signal: choice?.signal ?? oldSignal, hdr: nextHDR, rotation: angle, profile: desiredProfile)
    }

    func sameConnection(_ display: Display) -> Bool {
        display.id == id && display.canConfigure && display.link?.connection == connection
    }

    func desktopMatches(_ screen: Display, state: OutputState) -> Bool {
        guard screen.rotation == state.rotation, let mode = screen.current,
              mode.sameSettings(as: state.mode) else { return false }
        return turns || mode.id == state.mode.id
    }

    /// Bind both directions of an HDR/Dolby switch to this scan's actual
    /// rows. A gamut change cannot authorize a different format, an invented
    /// row, a different fixed/variable timing or an ambiguous alternative.
    func resolve(_ signal: SystemSignal, on screen: Display) -> SystemSignal? {
        guard sameConnection(screen), let link = screen.link, let list = link.physical,
              link.reports(signal), !signal.dolby || link.advertised?.dolbyConfiguration == true else { return nil }
        if list.options.contains(signal) { return signal }
        guard list.writable, let original = before.signal, let requested = after.signal,
              original.format.dynamicRange != requested.format.dynamicRange else { return nil }
        let matches = list.options.filter { $0.sameOutput(as: signal) }
        return matches.count == 1 ? matches.first : nil
    }

    func signalMatches(_ signal: SystemSignal, on screen: Display) -> Bool {
        guard let actual = resolve(signal, on: screen) else { return false }
        return screen.verifiedSignal == actual
    }

    func matches(_ screen: Display?, proposed: Bool) -> Bool {
        let expected = proposed ? after : before
        guard let screen, sameConnection(screen), desktopMatches(screen, state: expected), screen.hdr == expected.hdr,
              !changesProfile || screen.profiles?.active == expected.profile else { return false }
        if let choice = proposed ? desktop : originalDesktop,
           !choice.matchesTiming(screen.link?.now) { return false }
        if let signal = expected.signal, !signalMatches(signal, on: screen) { return false }
        return true
    }

    func valid(on screen: Display) -> Bool {
        guard matches(screen, proposed: false), screen.restriction == nil, !turns || screen.rotatable else { return false }
        if changesProfile, let profile = after.profile, screen.profiles?.options.contains(profile) != true { return false }
        if let requested {
            return screen.verifiedSignal == before.signal && OutputOptions(display: screen)?.entries.contains(requested) == true
        }
        if let desktop {
            guard let list = DesktopOptions(display: screen), list.active == originalDesktop,
                  list.entries.contains(desktop) else { return false }
            // A previously hidden physical list may appear on a hot plug.
            // Do not replay a desktop-only choice through a new driver.
            if let physical = OutputOptions(display: screen) {
                return OutputMenu(physical: physical, desktop: list.selecting(desktop))?.selection == .desktop(desktop)
            }
        }
        return true
    }

    func canRestore(from screen: Display) -> Bool {
        let rotated = before.mode.oriented(from: before.rotation, to: after.rotation)
        guard screen.modes.contains(where: { $0.valid && $0.sameSettings(as: rotated) && (turns || $0.id == rotated.id) }),
              !turns || screen.rotatable else { return false }
        if changesProfile, let profile = before.profile, screen.profiles?.options.contains(profile) != true { return false }
        if controlsSignal, let signal = before.signal {
            return resolve(signal, on: screen) != nil
        }
        return true
    }
}

/// macOS negotiates rotation, CG desktop sizing, HDR, the physical connection
/// and the ColorSync assignment separately. A success from a setter is never
/// proof of output. Check between writes and give the user one confirmation.
@MainActor
final class OutputTransaction {
    enum Result {
        case verified
        case failed(String, restored: Bool)
    }
    private enum Step { case none, rotation, desktop, range, signal, profile }
    private let service: DisplayService
    private let change: OutputChange
    private let delay: Duration
    private var step = Step.none
    private var previousStep: SystemSignal?

    init(service: DisplayService, change: OutputChange, delay: Duration) {
        self.service = service
        self.change = change
        self.delay = change.id.simulated ? .zero : delay
    }

    func apply(continuing: () -> Bool) async -> Result {
        do {
            guard continuing(), let fresh = try scan(), change.valid(on: fresh) else { throw FormatError.changed }
            let final = try await transition(from: fresh, reverting: false, continuing: continuing)
            guard continuing(), change.matches(final, proposed: true) else { throw FormatError.verify }
            if !change.canRestore(from: final) {
                // The active row may arrive before the list of return modes.
                // A read-only retry is safe. Never issue a second Apply here.
                _ = try await read(wait: true) {
                    self.change.matches($0, proposed: true) && self.change.canRestore(from: $0)
                }
                guard continuing() else { throw FormatError.changed }
            }
            return .verified
        } catch {
            let recovered = step == .none ? true : await recoverFailedWrite()
            return .failed(error.localizedDescription, restored: recovered)
        }
    }

    /// After Keep is offered, never fight another app or overwrite an external change.
    func restore() async -> Bool {
        do {
            let screen = try await read(wait: false) {
                self.change.matches($0, proposed: true) || self.change.matches($0, proposed: false)
            }
            if change.matches(screen, proposed: false) { return true }
            let final = try await transition(from: screen, reverting: true, continuing: { true })
            return change.matches(final, proposed: false)
        } catch { return false }
    }

    private func scan() throws -> Display? {
        let candidates = try service.scan().filter { $0.id == change.id }
        guard candidates.count == 1, let screen = candidates.first, change.sameConnection(screen) else { return nil }
        return screen
    }

    /// Retry reads only. No blind retry of a mode request after a disappearing link.
    private func read(wait: Bool, until accepted: (Display) -> Bool) async throws -> Display {
        for attempt in 0..<3 {
            if (wait || attempt > 0) && delay != .zero { try? await Task.sleep(for: delay) }
            if let screen = try? scan(), accepted(screen) { return screen }
        }
        throw FormatError.verify
    }

    private func profile(_ target: OutputState, from screen: Display) async throws -> Display {
        guard change.changesProfile, let desired = target.profile, screen.profiles?.active != desired else { return screen }
        guard let previous = screen.profiles?.active,
              previous == change.before.profile || previous == change.after.profile,
              screen.profiles?.options.contains(desired) == true else { throw FormatError.changed }
        step = .profile
        try service.setProfile(desired, on: change.id, expecting: previous)
        return try await read(wait: true) { $0.profiles?.active == desired }
    }

    private func transition(from initial: Display, reverting: Bool,
                            continuing: () -> Bool) async throws -> Display {
        let target = reverting ? change.before : change.after
        var current = initial
        guard continuing() else { throw FormatError.changed }
        // Unwind a custom ICC assignment in the same device mode it was made in.
        if reverting, change.changesProfile, current.profiles?.active == change.after.profile {
            current = try await profile(target, from: current)
        }
        if let angle = target.rotation, current.rotation != angle {
            guard change.turns, current.rotatable, let previous = current.rotation else { throw FormatError.changed }
            step = .rotation
            try service.rotate(angle, on: change.id, expecting: previous)
            current = try await read(wait: true) {
                $0.rotation == angle && $0.current?.valid == true &&
                $0.modes.contains(where: { $0.valid && $0.sameSettings(as: target.mode) })
            }
        }
        guard continuing(), current.rotation == target.rotation, let mode = current.current else { throw FormatError.changed }
        if !change.desktopMatches(current, state: target) {
            guard let fresh = current.choices.first(where: { $0.sameSettings(as: target.mode) &&
                (change.turns || $0.id == target.mode.id) }) else { throw FormatError.changed }
            step = .desktop
            try service.set(fresh, on: change.id, expecting: mode)
            current = try await read(wait: true) { display in
                self.change.desktopMatches(display, state: target) &&
                    (target.signal.map { self.change.resolve($0, on: display) != nil } ?? true)
            }
        }
        guard continuing() else { throw FormatError.changed }
        if let hdr = target.hdr, current.hdr != hdr {
            guard let previous = current.hdr, let signal = target.signal,
                  change.resolve(signal, on: current) != nil else { throw FormatError.changed }
            step = .range
            try service.changeHDR(on: change.id, from: previous)
            current = try await read(wait: true) {
                self.change.desktopMatches($0, state: target) && $0.hdr == hdr &&
                    self.change.resolve(signal, on: $0) != nil
            }
        }
        guard continuing(), change.desktopMatches(current, state: target), current.hdr == target.hdr else {
            throw FormatError.changed
        }
        if let expected = target.signal, !change.signalMatches(expected, on: current) {
            guard change.controlsSignal, let physical = current.link?.physical, physical.writable,
                  let signal = change.resolve(expected, on: current), signal != physical.active else {
                throw FormatError.changed
            }
            previousStep = physical.active
            step = .signal
            try service.setSignal(signal, on: change.id, expecting: physical.active)
            current = try await read(wait: true) {
                self.change.desktopMatches($0, state: target) && $0.hdr == target.hdr &&
                    self.change.signalMatches(expected, on: $0)
            }
        }
        guard continuing() else { throw FormatError.changed }
        if !reverting { current = try await profile(target, from: current) }
        if change.matches(current, proposed: !reverting) { return current }
        return try await read(wait: true) { self.change.matches($0, proposed: !reverting) }
    }

    /// A setter can throw after negotiating a change. Only unwind values
    /// attributable to this operation, on the same still-connected display.
    private func recoverFailedWrite() async -> Bool {
        do {
            let screen = try await read(wait: true) { screen in
                if self.change.matches(screen, proposed: false) { return true }
                guard screen.rotation == self.change.before.rotation || screen.rotation == self.change.after.rotation,
                      let desktop = screen.current else { return false }
                if self.step == .rotation { return screen.rotation == self.change.after.rotation }
                let old = self.change.before.mode.oriented(from: self.change.before.rotation, to: screen.rotation)
                let new = self.change.after.mode.oriented(from: self.change.after.rotation, to: screen.rotation)
                guard desktop.sameSettings(as: old) || desktop.sameSettings(as: new) else { return false }
                if self.step == .signal {
                    guard let active = screen.link?.physical?.active else { return false }
                    return active == self.previousStep ||
                        self.change.after.signal.map { self.change.signalMatches($0, on: screen) } == true
                }
                if self.step == .profile {
                    return screen.profiles?.active == self.change.after.profile ||
                        screen.profiles?.active == self.change.before.profile
                }
                return true
            }
            if change.matches(screen, proposed: false) { return true }
            let final = try await transition(from: screen, reverting: true, continuing: { true })
            return change.matches(final, proposed: false)
        } catch { return false }
    }
}
