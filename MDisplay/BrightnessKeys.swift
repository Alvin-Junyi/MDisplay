import AppKit
import ApplicationServices
import SwiftUI

/// Use the optional system brightness service for built-in panels and supported
/// Apple displays. Never assume an external display implements this protocol.
@MainActor
enum SystemBacklight {
    private typealias CanChange = @convention(c) (UInt32) -> Bool
    private typealias Get = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetValue = @convention(c) (UInt32, Float) -> Int32
    private static let library = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LOCAL | RTLD_LAZY)
    private static let canChange = library.flatMap { dlsym($0, "DisplayServicesCanChangeBrightness") }.map { unsafeBitCast($0, to: CanChange.self) }
    private static let read = library.flatMap { dlsym($0, "DisplayServicesGetBrightness") }.map { unsafeBitCast($0, to: Get.self) }
    private static let write = library.flatMap { dlsym($0, "DisplayServicesSetBrightness") }.map { unsafeBitCast($0, to: SetValue.self) }

    static func available(_ display: Display) -> Bool {
        let id = display.id
        return !id.simulated && !display.inactive && !display.mirrored && display.panel?.preset?.blocksBrightness != true &&
            read != nil && write != nil &&
            (display.builtIn || !display.hdrActive) && CGDisplayIsOnline(id.number) != 0 &&
            (CGDisplayIsBuiltin(id.number) != 0) == display.builtIn && CGDisplayIsActive(id.number) != 0 &&
            CGDisplayIsAsleep(id.number) == 0 && CGDisplayIsInMirrorSet(id.number) == 0 &&
            Display.Identity.live(id.number) == id && canChange?(id.number) == true
    }

    static func level(_ display: Display) -> Double? {
        guard available(display), let read else { return nil }
        var value: Float = 0
        guard read(display.id.number, &value) == 0, (0...1).contains(value) else { return nil }
        return Double(value) * 100
    }

    static func reading(_ screen: Display, level: Double) -> BrightnessReading {
        BrightnessReading(display: screen.id, port: 0, level: Backlight(current: UInt16((level*100).rounded()), maximum: 10000),
                          method: .system)
    }

    static func apply(_ percent: Double, on screen: Display, expected: Double) -> Double? {
        guard percent.isFinite, (0...100).contains(percent), let actual = level(screen), abs(actual - expected) < 1,
              screen.builtIn || HDRControl.read(screen.id) != true, let write,
              write(screen.id.number, Float(min(100, max(0, percent))/100)) == 0 else { return nil }
        guard let verified = level(screen), abs(verified - percent) < 1 else { return nil }
        return verified
    }
}

@MainActor
protocol BacklightDriver: AnyObject {
    func read(_ screen: Display) async throws -> BrightnessReading
    func startStream(on screen: Display, expecting previous: BrightnessReading,
                     limits: BrightnessRange) async throws -> BacklightStream
    func set(_ percent: Double, on screen: Display, expecting previous: BrightnessReading,
             limits: BrightnessRange) async throws -> BrightnessReading
}

/// The picture page and media keys share device matching, calibration and read-back.
@MainActor
final class LiveBacklight: BacklightDriver {
    let monitor: MonitorHardware
    init(monitor: MonitorHardware) { self.monitor = monitor }

    func read(_ screen: Display) async throws -> BrightnessReading {
        guard !screen.id.simulated, !screen.inactive, !screen.mirrored else { throw BrightnessError.changed }
        guard screen.builtIn || !screen.hdrActive else { throw BrightnessError.locked }
        if let value = SystemBacklight.level(screen) {
            return SystemBacklight.reading(screen, level: value)
        }
        guard screen.canConfigure, MonitorHardware.available else { throw BrightnessError.noPort }
        return try await monitor.check(screen.id)
    }

    func set(_ percent: Double, on screen: Display, expecting previous: BrightnessReading,
             limits: BrightnessRange) async throws -> BrightnessReading {
        guard screen.id == previous.display, !screen.id.simulated, !screen.inactive, !screen.mirrored,
              percent.isFinite else { throw BrightnessError.changed }
        guard screen.builtIn || !screen.hdrActive else { throw BrightnessError.locked }
        switch previous.method {
        case .system:
            let requested = limits.clamped(percent)
            guard let value = SystemBacklight.apply(requested, on: screen, expected: previous.level.percent)
                else { throw BrightnessError.unconfirmed }
            return SystemBacklight.reading(screen, level: value)
        case .ddc:
            guard screen.canConfigure else { throw BrightnessError.noPort }
            return try await monitor.apply(percent, expecting: previous, limits: limits)
        case .simulated: throw BrightnessError.changed
        }
    }
}

@MainActor
protocol BrightnessFeedback: AnyObject {
    func show(name: String, value: Double?, display: UInt32)
    func notice(_ text: String)
}

struct MediaBrightness {
    let direction: Int
    let down: Bool
    init?(data: Int, subtype: Int, modifiers: NSEvent.ModifierFlags = []) {
        guard modifiers.intersection([.command, .control, .option, .shift]).isEmpty, subtype == 8 else { return nil }
        let code = (data >> 16) & 0xffff
        let state = (data >> 8) & 0xff
        guard (code == 2 || code == 3), state == 0x0a || state == 0x0b else { return nil }
        direction = code == 2 ? 1 : -1
        down = state == 0x0a
    }

    static func next(level: Double, limits: BrightnessRange, steps: Int, maximum: UInt16 = 100) -> Double {
        let change = max(1, 100 / Double(max(1, maximum)), (limits.upper-limits.lower)/16) * Double(steps)
        return limits.clamped((level + change).rounded())
    }
}

@MainActor
protocol BrightnessKeySource: AnyObject {
    var trusted: Bool { get }
    var running: Bool { get }
    func requestAccess()
    func start(receive: @escaping (MediaBrightness) -> Bool, interrupted: @escaping () -> Void) -> Bool
    func stop()
}

private func brightnessCallback(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent,
                                _ context: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    let pass = Unmanaged.passUnretained(event)
    guard let context, Thread.isMainThread else { return pass }
    return MainActor.assumeIsolated {
        let source = Unmanaged<SessionBrightnessSource>.fromOpaque(context).takeUnretainedValue()
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // Recheck permission and registration outside the callback.
            Task { @MainActor [weak source] in source?.interrupted?() }
            return pass
        }
        // Only NSSystemDefined is subscribed. No typing or mouse events.
        guard type.rawValue == NSEvent.EventType.systemDefined.rawValue,
              let e = NSEvent(cgEvent: event), e.type == .systemDefined,
              let key = MediaBrightness(data: e.data1, subtype: Int(e.subtype.rawValue), modifiers: e.modifierFlags)
              else { return pass }
        return source.receive?(key) == true ? nil : pass
    }
}

@MainActor
private final class SessionBrightnessSource: BrightnessKeySource {
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    var receive: ((MediaBrightness) -> Bool)?
    var interrupted: (() -> Void)?
    var trusted: Bool { AXIsProcessTrusted() }
    var running: Bool {
        guard let port, CFMachPortIsValid(port) else { return false }
        return CGEvent.tapIsEnabled(tap: port)
    }

    func requestAccess() {
        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(prompt)
    }

    func start(receive: @escaping (MediaBrightness) -> Bool, interrupted: @escaping () -> Void) -> Bool {
        guard trusted else { stop(); return false }
        if running { return true }
        stop()
        let mask = CGEventMask(1) << NSEvent.EventType.systemDefined.rawValue
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                         options: .defaultTap, eventsOfInterest: mask,
                                         callback: brightnessCallback, userInfo: Unmanaged.passUnretained(self).toOpaque())
            else { return false }
        guard let runSource = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            CFMachPortInvalidate(tap)
            return false
        }
        self.receive = receive
        self.interrupted = interrupted
        source = runSource
        port = tap
        CFRunLoopAddSource(CFRunLoopGetMain(), runSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        guard running else { stop(); return false }
        return true
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port { CFMachPortInvalidate(port) }
        port = nil
        source = nil
        receive = nil
        interrupted = nil
    }

    deinit {
        if let port { CFMachPortInvalidate(port) }
    }
}

@MainActor
final class BrightnessKeys: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var status: String?
    @Published private(set) var needsPermission = false
    @Published private(set) var lastPress: String?
    @Published private(set) var shortcutIssue: String?
    var suspended = false {
        didSet {
            if suspended { stop() }
            else { update(); assignShortcut(preferences.shortcut) }
        }
    }
    var screens: () -> [Display] = { [] }
    /// Uses only cached discovery information in the event tap. All device
    /// reads and writes take place later, outside the event callback.
    var nativePanel: ([Display]) -> Display.Identity? = { _ in nil }
    var onReading: (BrightnessReading) -> Void = { _ in }
    private let preferences: DisplayPreferences
    private let driver: BacklightDriver
    private let hud: BrightnessFeedback
    private let source: BrightnessKeySource
    private let shortcuts: BrightnessShortcuts
    private var pending = 0
    private var followPanel: Display.Identity?
    private var passedDirections = Set<Int>()
    private var worker: Task<Void, Never>?
    private var permissionCheck: Task<Void, Never>?
    private var generation = UUID()

    init(preferences: DisplayPreferences, driver: BacklightDriver, feedback: BrightnessFeedback? = nil,
         source: BrightnessKeySource? = nil, shortcuts: BrightnessShortcuts? = nil) {
        self.preferences = preferences
        self.driver = driver
        self.hud = feedback ?? LevelHUD(preferences: preferences)
        self.source = source ?? SessionBrightnessSource()
        self.shortcuts = shortcuts ?? BrightnessShortcuts()
    }

    var adjusting: Bool { worker != nil }
    func finishCurrentSteps() async { await worker?.value }

    /// Install only for a live app (or a test with a simulated source). Assignment
    /// changes take effect even when the window or Settings page has closed.
    func connect() {
        preferences.onKeyConfigurationChanged = { [weak self] in self?.update(reconfigured: true) }
        update()
        assignShortcut(preferences.shortcut)
    }

    func assignShortcut(_ pair: BrightnessShortcutPair) {
        guard !suspended else { return }
        guard shortcuts.select(pair, press: { [weak self] step in self?.step(step) }) else {
            shortcutIssue = "Couldn’t register \(pair.title). Try the other pair or check Keyboard Shortcuts in System Settings."
            return
        }
        shortcutIssue = nil
        if preferences.shortcut != pair { preferences.shortcut = pair }
    }

    func requestAccess() {
        guard !suspended, preferences.needsCustomKeys else { return }
        source.requestAccess()
        update()
        // The user may grant access in System Settings with our own window closed.
        // Refresh promptly without requiring MDisplay to take focus again.
        guard needsPermission else { return }
        permissionCheck?.cancel()
        permissionCheck = Task { [weak self] in
            for _ in 0..<90 {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self, self.needsPermission, !self.suspended else { return }
                self.recheckIfNeeded()
            }
        }
    }

    func update(reconfigured: Bool = false) {
        if reconfigured {
            cancelSteps()
            lastPress = nil
            status = nil
        }
        guard !suspended, preferences.needsCustomKeys else {
            stopPhysicalKeys()
            needsPermission = false
            status = nil
            return
        }
        guard source.trusted else {
            stopPhysicalKeys()
            needsPermission = true
            status = "Allow Accessibility to route the physical brightness keys. macOS handles them until access is granted."
            return
        }
        needsPermission = false
        let active = source.start(receive: { [weak self] in self?.consume($0) ?? false },
                                  interrupted: { [weak self] in self?.update() })
        enabled = active
        status = active ? nil : "macOS couldn’t activate the brightness keys. Check Accessibility for this copy of MDisplay and try again."
    }

    func recheckIfNeeded() {
        guard !suspended, preferences.needsCustomKeys else { return }
        if (source.trusted == needsPermission) || (enabled && !source.running) { update() }
    }

    private func cancelSteps() {
        generation = UUID()
        pending = 0
        followPanel = nil
        worker?.cancel()
        worker = nil
    }

    func stop() {
        permissionCheck?.cancel()
        permissionCheck = nil
        cancelSteps()
        shortcuts.stop()
        stopPhysicalKeys()
    }

    private func stopPhysicalKeys() {
        if enabled { cancelSteps() }
        passedDirections.removeAll()
        source.stop()
        enabled = false
    }

    func consume(_ key: MediaBrightness) -> Bool {
        guard enabled, !suspended, preferences.needsCustomKeys else { return false }
        guard key.down else { return passedDirections.remove(key.direction) == nil }
        // A single uncapped system panel can keep both the original key steps
        // and the macOS HUD. Mirror its actual value, never a predicted step.
        if preferences.route == .sync, preferences.internalLimits == BrightnessRange(),
           let panel = nativePanel(screens()) {
            passedDirections.insert(key.direction)
            followPanel = panel
            startWorker()
            return false
        }
        passedDirections.remove(key.direction)
        step(key.direction)
        return true
    }

    /// The menu and Settings use the same route as the media keys, with no event tap required.
    func step(_ direction: Int) {
        guard !suspended, direction == -1 || direction == 1 else { return }
        pending = min(16, max(-16, pending+direction))
        startWorker()
    }

    private func startWorker() {
        guard worker == nil else { return }
        let token = generation
        worker = Task { [weak self] in
            guard let self else { return }
            while self.generation == token && !Task.isCancelled {
                if let panel = self.followPanel {
                    self.followPanel = nil
                    // Allow macOS to handle the key. More presses queue only
                    // one additional sample, including the final press.
                    do { try await Task.sleep(for: .milliseconds(90)) } catch { break }
                    guard self.generation == token else { break }
                    await self.adjust(0, token: token, following: panel)
                } else if self.pending != 0 {
                    let count = self.pending
                    self.pending = 0
                    await self.adjust(count, token: token)
                } else { break }
            }
            if self.generation == token { self.worker = nil }
        }
    }

    private struct Target {
        let screen: Display
        let limits: BrightnessRange
        let reading: BrightnessReading
        var level: Double { reading.level.percent }
    }

    private func adjust(_ steps: Int, token: UUID, following panel: Display.Identity? = nil) async {
        let all = screens()
        if let panel {
            guard preferences.route == .sync, preferences.internalLimits == BrightnessRange(),
                  nativePanel(all) == panel else { return }
        }
        let targets = all.filter { preferences.isTarget($0) && !$0.id.simulated }
            .sorted { $0.builtIn && !$1.builtIn }
        guard !targets.isEmpty else {
            status = "No available display for this key setting."
            hud.notice("No available display")
            return
        }
        var readings: [Target] = []
        var skipped: [String] = []
        for item in targets {
            guard token == generation, !Task.isCancelled else { return }
            guard DisplayBrightness.restriction(item, in: all) == nil,
                  let reading = try? await driver.read(item), reading.display == item.id,
                  reading.method != .simulated, reading.level.maximum > 0,
                  reading.level.current <= reading.level.maximum else {
                skipped.append(item.name)
                continue
            }
            readings.append(Target(screen: item, limits: preferences.limits(item), reading: reading))
        }
        guard token == generation, !Task.isCancelled else { return }
        if let panel {
            guard let source = readings.first, source.screen.id == panel, source.screen.builtIn,
                  source.reading.method == .system, nativePanel(screens()) == panel else {
                status = "Couldn’t read the built-in display to sync brightness."
                return
            }
            onReading(source.reading)
        }
        guard let first = readings.first else {
            status = "No writable backlight. Check HDR and DDC/CI."
            hud.notice("Brightness unavailable")
            return
        }
        let desired = MediaBrightness.next(level: first.level, limits: first.limits, steps: steps,
                                           maximum: first.reading.level.maximum)
        let fraction = first.limits.fraction(panel == nil ? desired : first.level)
        var appliedNames: [String] = []
        for item in readings {
            let display = item.screen
            let current = screens()
            guard token == generation, !Task.isCancelled, panel == nil || nativePanel(current) == panel,
                  current.contains(where: { $0.id == display.id && preferences.isTarget($0) }) else { return }
            if display.id == panel {
                appliedNames.append(display.name + " " + String(Int(item.level.rounded())) + "%")
                continue
            }
            let percent = preferences.route == .sync ? item.limits.percent(fraction).rounded() :
                MediaBrightness.next(level: item.level, limits: item.limits, steps: steps,
                                     maximum: item.reading.level.maximum)
            let unchanged = item.reading.level.value(at: percent, within: item.limits) == item.reading.level.current
            guard let applied = unchanged && panel != nil ? item.reading :
                    try? await driver.set(percent, on: display, expecting: item.reading, limits: item.limits),
                  applied.display == display.id else {
                skipped.append(display.name)
                continue
            }
            guard token == generation, !Task.isCancelled,
                  screens().contains(where: { $0.id == display.id && preferences.isTarget($0) }) else { return }
            let result = applied.level.percent
            preferences.save(display) { $0.brightness = result }
            onReading(applied)
            let name = all.filter { $0.name == display.name }.count > 1 ? "\(display.name) · \(display.id.number)" : display.name
            hud.show(name: name, value: result, display: display.id.number)
            appliedNames.append(name + " " + String(Int(result.rounded())) + "%")
        }
        if !appliedNames.isEmpty { lastPress = appliedNames.joined(separator: " · ") }
        status = skipped.isEmpty ? (needsPermission ? "Allow Accessibility to use the physical brightness keys." : nil) :
            "Couldn’t confirm brightness on " + skipped.joined(separator: ", ") + "."
        if skipped.count == targets.count { hud.notice("Brightness unavailable") }
    }
}
