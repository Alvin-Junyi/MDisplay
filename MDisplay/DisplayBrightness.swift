import Combine
import Foundation

/// One entry per connection, shared by Output, the menu bar, saved profiles and
/// keyboard feedback. Discovery is read-only and never blocks display navigation.
@MainActor
final class DisplayBrightness: ObservableObject {
    typealias ID = Display.Identity
    struct Entry: Equatable {
        var reading: BrightnessReading?
        var checking = false
        var requested: Double?
        var error: String?
        var blocked: String?
        var label: String {
            if let blocked { return blocked }
            if let error { return error }
            if checking && reading == nil { return "Looking for brightness control…" }
            switch reading?.method {
            case .system: return "Controlled by macOS"
            case .ddc: return "DDC/CI · Monitor backlight"
            case .simulated: return "Simulated backlight"
            case nil: return "Brightness unavailable"
            }
        }
    }

    @Published private(set) var entries: [ID: Entry] = [:]
    private var connected: [ID: Display] = [:]
    private var checks: [ID: Task<Void, Never>] = [:]
    private var versions: [ID: UUID] = [:]
    private var verifiedAt: [ID: TimeInterval] = [:]
    private let driver: BacklightDriver
    private let preferences: DisplayPreferences
    private let live: Bool
    private var drags = [ID: BrightnessMotion]()
    var isSliding: Bool { !drags.isEmpty }
    func isSliding(_ id: ID) -> Bool { drags[id] != nil }

    init(driver: BacklightDriver, preferences: DisplayPreferences, live: Bool) {
        self.driver = driver
        self.preferences = preferences
        self.live = live
    }

    subscript(id: ID) -> Entry { entries[id] ?? Entry() }

    private func invalidate(_ id: ID) {
        drags.removeValue(forKey: id)?.cancel()
        checks.removeValue(forKey: id)?.cancel()
        versions.removeValue(forKey: id)
        verifiedAt.removeValue(forKey: id)
    }

    static func restriction(_ screen: Display, in screens: [Display]) -> String? {
        if screen.panel?.preset?.blocksBrightness == true { return "Brightness is fixed by the current preset." }
        if screen.mirrored { return "Extend this display to adjust it independently." }
        if screen.inactive { return "Wake this display to adjust brightness." }
        if screen.hdrActive && !screen.builtIn { return "Backlight control is paused in HDR." }
        let id = screen.id
        if !screen.builtIn && !id.simulated && screens.contains(where: {
            !$0.builtIn && $0.id != id && $0.id.model == id.model &&
                $0.id.vendor == id.vendor && $0.id.serial == id.serial
        }) {
            return "These displays have the same hardware identity. Independent control is unavailable."
        }
        return nil
    }

    func synchronize(_ displays: [Display], rescan: Bool = false) {
        let previous = connected
        connected = Dictionary(displays.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for id in previous.keys where connected[id] == nil {
            invalidate(id)
            entries.removeValue(forKey: id)
        }
        for screen in displays {
            let id = screen.id
            let blocked = Self.restriction(screen, in: displays)
            let old = previous[id]
            let changed = old == nil || old?.link?.connection != screen.link?.connection || old?.panel != screen.panel ||
                old?.builtIn != screen.builtIn || old?.current != screen.current ||
                entries[id]?.blocked != blocked
            if changed {
                invalidate(id)
                entries[id] = Entry(blocked: blocked)
            }
            guard blocked == nil, changed || rescan else { continue }
            if live {
                probe(id, force: true)
            }
        }
    }

    /// A repeated open of a menu can join a check already in progress. A disconnected
    /// monitor can never publish a stale response even if the system reuses its ID.
    @discardableResult
    func probe(_ id: ID, force: Bool = false) -> Task<Void, Never>? {
        if let task = checks[id] { return task }
        guard live, let screen = connected[id], var entry = entries[id],
              entry.blocked == nil, entry.requested == nil else { return nil }
        if !force, let time = verifiedAt[id], ProcessInfo.processInfo.systemUptime - time < 1 { return nil }
        let version = UUID()
        versions[id] = version
        entry.checking = true
        entry.error = nil
        entries[id] = entry
        let task = Task { [weak self, driver] in
            do {
                let result = try await driver.read(screen)
                guard !Task.isCancelled, let self, self.versions[id] == version else { return }
                guard result.display == id, result.level.maximum > 0, result.level.current <= result.level.maximum,
                      id.simulated == (result.method == .simulated) else { throw BrightnessError.changed }
                self.entries[id] = Entry(reading: result)
                self.verifiedAt[id] = ProcessInfo.processInfo.systemUptime
            } catch {
                guard !Task.isCancelled, let self, self.versions[id] == version else { return }
                self.entries[id] = Entry(error: error.localizedDescription)
                self.verifiedAt[id] = nil
            }
            self?.checks.removeValue(forKey: id)
        }
        checks[id] = task
        return task
    }

    func refreshAll(force: Bool = false) {
        for id in connected.keys { probe(id, force: force) }
    }

    func receive(_ reading: BrightnessReading) {
        let id = reading.display
        guard connected[id] != nil, entries[id]?.blocked == nil,
              id.simulated == (reading.method == .simulated),
              reading.level.maximum > 0, reading.level.current <= reading.level.maximum else { return }
        invalidate(id)
        entries[id] = Entry(reading: reading)
        verifiedAt[id] = ProcessInfo.processInfo.systemUptime
    }

    /// Each slider submits directly on the main actor, including the final
    /// position. Only one asynchronous worker can write to any given monitor.
    @discardableResult
    func slide(_ percent: Double, expecting initial: BrightnessReading, release: Bool) -> Bool {
        let id = initial.display
        guard live, percent.isFinite, let screen = connected[id], let entry = entries[id],
              entry.reading == initial, entry.blocked == nil,
              id.simulated == (initial.method == .simulated) else { return false }
        let limits = preferences.limits(screen)
        let target = limits.clamped(percent)
        guard let step = initial.level.value(at: target, within: limits) else {
            entries[id]?.error = BrightnessError.range.localizedDescription
            return false
        }
        if let drag = drags[id] {
            guard drag.initial == initial, drag.limits == limits else { drag.finish(); return false }
            drag.submit(target, release: release)
            if entries[id]?.requested?.rounded() != target.rounded() || release { entries[id]?.requested = target }
            return true
        }
        guard entry.requested == nil else { return false }
        if step == initial.level.current { return true }
        invalidate(id)
        let drag = BrightnessMotion(initial: initial, limits: limits, target: target)
        drags[id] = drag
        entries[id] = Entry(reading: initial, requested: target)
        drag.submit(target, release: release)
        drag.worker = Task { [weak self, weak drag, driver] in
            guard let drag else { return }
            defer { drag.worker = nil }
            do {
                let result = try await drag.run(on: screen, driver: driver) { [weak self] in
                    guard let self, self.drags[id] === drag, self.connected[id] != nil,
                          self.preferences.limits(screen) == limits else { throw BrightnessError.changed }
                }
                guard let self, self.drags[id] === drag else { return }
                self.drags[id] = nil
                self.receive(result)
                if !id.simulated { self.preferences.save(screen) { $0.brightness = result.level.percent } }
            } catch {
                guard let self, self.drags[id] === drag else { return }
                let observed = await self.recover(screen, previous: initial)
                guard self.drags[id] === drag else { return }
                self.drags[id] = nil
                self.entries[id] = Entry(reading: observed, error: error.localizedDescription)
            }
        }
        return true
    }

    func finishSlide(_ id: ID) { drags[id]?.finish() }

    @discardableResult
    func finishSlides() -> [Task<Void, Never>] {
        for drag in drags.values { drag.finish() }
        return drags.values.compactMap(\.worker)
    }

    func cancelSlides() {
        for id in Array(drags.keys) {
            invalidate(id)
            entries[id] = Entry(blocked: entries[id]?.blocked)
        }
    }

    private func recover(_ screen: Display, previous: BrightnessReading) async -> BrightnessReading? {
        guard !Task.isCancelled, let value = try? await driver.read(screen), value.display == screen.id,
              value.method == previous.method, value.port == previous.port,
              value.level.maximum > 0, value.level.current <= value.level.maximum else { return nil }
        return value
    }

    /// A saved profile or other single adjustment still uses full verification.
    @discardableResult
    func set(_ percent: Double, expecting previous: BrightnessReading) async -> Bool {
        let id = previous.display
        guard percent.isFinite, let screen = connected[id], let entry = entries[id],
              entry.blocked == nil, entry.requested == nil, entry.reading == previous,
              id.simulated == (previous.method == .simulated), live else { return false }
        let limits = preferences.limits(screen)
        let desired = limits.clamped(percent)
        guard let step = previous.level.value(at: desired, within: limits) else {
            entries[id]?.error = BrightnessError.range.localizedDescription
            return false
        }
        if step == previous.level.current {
            if entry.error != nil { entries[id]?.error = nil }
            return true
        }
        invalidate(id)
        let version = UUID()
        versions[id] = version
        entries[id] = Entry(reading: previous, requested: desired)
        do {
            let result = try await driver.set(desired, on: screen, expecting: previous, limits: limits)
            guard versions[id] == version else { return false }
            guard result.matches(previous, requested: desired, limits: limits) else { throw BrightnessError.unconfirmed }
            receive(result)
            if !id.simulated { preferences.save(screen) { $0.brightness = result.level.percent } }
            return true
        } catch {
            guard versions[id] == version else { return false }
            // A monitor button or macOS might have changed the brightness since the
            // last reading. Read again to show the actual level without repeating a write.
            let actual = await recover(screen, previous: previous)
            guard versions[id] == version else { return false }
            entries[id] = Entry(reading: actual, error: error.localizedDescription)
            return false
        }
    }
}
