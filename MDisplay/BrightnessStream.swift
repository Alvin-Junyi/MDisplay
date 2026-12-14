import AppKit

/// A drag is one transaction. The backlight service decides how fast changes can
/// be sent. Only a confirmed final reading may be saved to the display profile.
@MainActor
protocol BacklightStream: AnyObject {
    var spacing: Duration { get }
    func send(_ percent: Double) async throws
    func confirm() async throws -> BrightnessReading
    func cancel() async
}

extension BacklightDriver {
    func startStream(on screen: Display, expecting previous: BrightnessReading,
                     limits: BrightnessRange) async throws -> BacklightStream {
        CheckedBacklightStream(driver: self, screen: screen, initial: previous, limits: limits)
    }
}

/// System brightness is inexpensive and the driver can verify each native step.
@MainActor
final class CheckedBacklightStream: BacklightStream {
    let spacing: Duration
    private let driver: BacklightDriver
    private let screen: Display
    private let limits: BrightnessRange
    private var reading: BrightnessReading

    init(driver: BacklightDriver, screen: Display, initial: BrightnessReading,
         limits: BrightnessRange, spacing: Duration = .zero) {
        self.driver = driver
        self.screen = screen
        self.limits = limits
        reading = initial
        self.spacing = spacing
    }
    func send(_ percent: Double) async throws {
        try Task.checkCancellation()
        let next = try await driver.set(percent, on: screen, expecting: reading, limits: limits)
        guard next.matches(reading, requested: percent, limits: limits) else { throw BrightnessError.unconfirmed }
        reading = next
    }
    func confirm() async throws -> BrightnessReading { reading }
    func cancel() async {}
}

extension BrightnessReading {
    func matches(_ previous: Self, requested: Double, limits: BrightnessRange) -> Bool {
        guard display == previous.display, port == previous.port, method == previous.method,
              level.maximum == previous.level.maximum, level.maximum > 0, level.current <= level.maximum,
              let step = previous.level.value(at: requested, within: limits) else { return false }
        if method == .system { return abs(level.percent - limits.clamped(requested)) < 1 }
        return level.current == step
    }
}

extension LiveBacklight {
    func startStream(on screen: Display, expecting previous: BrightnessReading,
                     limits: BrightnessRange) async throws -> BacklightStream {
        guard screen.id == previous.display, !screen.id.simulated, !screen.inactive, !screen.mirrored,
              screen.builtIn || !screen.hdrActive else { throw BrightnessError.changed }
        switch previous.method {
        case .system:
            let fps = NSScreen.screens.first {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == screen.id.number
            }?.maximumFramesPerSecond ?? 0
            return CheckedBacklightStream(driver: self, screen: screen, initial: previous, limits: limits,
                                          spacing: .seconds(1 / Double(fps > 0 ? fps : 60)))
        case .ddc:
            guard screen.canConfigure else { throw BrightnessError.noPort }
            let lease = try await monitor.beginDrag(previous, limits: limits)
            return MonitorBacklightStream(monitor: monitor, lease: lease)
        case .simulated:
            throw BrightnessError.changed
        }
    }
}

@MainActor
private final class MonitorBacklightStream: BacklightStream {
    let monitor: MonitorHardware
    let lease: MonitorHardware.DragLease
    var spacing: Duration { lease.spacing }
    init(monitor: MonitorHardware, lease: MonitorHardware.DragLease) {
        self.monitor = monitor
        self.lease = lease
    }
    func send(_ percent: Double) async throws { try await monitor.moveDrag(lease, to: percent) }
    func confirm() async throws -> BrightnessReading { try await monitor.confirmDrag(lease) }
    func cancel() async { await monitor.endDrag(lease) }
}

/// DDC/CI Set VCP needs a 50 ms quiet interval. Back off only on that
/// connection when a monitor is slower. Successful drags work back toward 50 ms.
struct DDCWritePacing {
    private(set) var milliseconds = 50
    var spacing: Duration { .milliseconds(milliseconds) }

    mutating func noteSlowMonitor() {
        milliseconds = min(250, milliseconds + max(25, milliseconds / 2))
    }
    mutating func noteSuccess() { milliseconds = max(50, milliseconds - 5) }
}

/// Only a single latest target is retained while the current write is in flight.
/// Waiting for an event uses no polling. The final target is never dropped.
@MainActor
final class BrightnessMotion {
    let initial: BrightnessReading
    let limits: BrightnessRange
    let updates = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private(set) var target: Double
    private(set) var released = false
    var worker: Task<Void, Never>?

    init(initial: BrightnessReading, limits: BrightnessRange, target: Double) {
        self.initial = initial
        self.limits = limits
        self.target = target
    }

    func submit(_ percent: Double, release: Bool) {
        target = limits.clamped(percent)
        released = release
        updates.continuation.yield(())
    }

    func finish() {
        guard !released else { return }
        submit(target, release: true)
    }

    func cancel() {
        updates.continuation.finish()
        worker?.cancel()
        worker = nil
    }

    func run(on screen: Display, driver: BacklightDriver,
             validate: () throws -> Void) async throws -> BrightnessReading {
        var writer: BacklightStream?
        var baseline = initial
        var sent = initial.level.current
        var nextSend = ContinuousClock.now
        defer { updates.continuation.finish() }
        do {
            for await _ in updates.stream {
                try validate()
                if writer == nil {
                    writer = try await driver.startStream(on: screen, expecting: baseline, limits: limits)
                }
                guard let output = writer else { throw BrightnessError.changed }
                // Sample after the device is ready, so old values cannot pile up.
                if ContinuousClock.now < nextSend {
                    try await Task.sleep(until: nextSend, clock: .continuous)
                }
                try Task.checkCancellation()
                try validate()
                let percent = target
                guard let step = initial.level.value(at: percent, within: limits) else { throw BrightnessError.range }
                if step != sent {
                    let started = ContinuousClock.now
                    try await output.send(percent)
                    sent = step
                    // Native calls can use the remaining frame budget. DDC's
                    // quiet interval starts only once the transfer completes.
                    let anchor = initial.method == .system ? started : ContinuousClock.now
                    nextSend = anchor.advanced(by: output.spacing)
                }
                try Task.checkCancellation()
                try validate()
                guard released, target == percent else { continue }
                let final = try await output.confirm()
                guard final.matches(baseline, requested: percent, limits: limits) else {
                    throw BrightnessError.unconfirmed
                }
                writer = nil
                try Task.checkCancellation()
                try validate()
                if released, target == percent { return final }
                // Another gesture arrived during read-back. Start the next
                // transaction from the verified value on the same display.
                baseline = final
                sent = final.level.current
                nextSend = .now
            }
            throw CancellationError()
        } catch {
            await writer?.cancel()
            throw error
        }
    }
}
