import AppKit
import Combine
import SwiftUI

/// One instance belongs to one physical HUD. The settings sample uses the
/// same pointer handling with no store or hardware attached.
@MainActor
final class IndicatorInteraction: ObservableObject {
    @Published var name: String?
    @Published private(set) var level: Double?
    @Published private(set) var hovered = false
    @Published private(set) var dragging = false
    @Published var fading = false
    private(set) var limits = BrightnessRange()
    private(set) var reading: BrightnessReading?
    private weak var store: DisplayStore?
    private var observation: AnyCancellable?
    private var pointerOffset: CGFloat = 0
    private var gesture = BrightnessGesture()
    private var pending: (level: Double, release: Bool)?
    private var waiting: Task<Void, Never>?
    private let sample: Bool
    var reschedule: () -> Void = {}
    var invalidated: () -> Void = {}

    init(sample: Bool = false) {
        self.sample = sample
        if sample { level = 81.25 }
    }

    var canAdjust: Bool { sample || reading != nil }
    var held: Bool { hovered || dragging || pending != nil }
    var showsRail: Bool { canAdjust && (hovered || dragging) }

    func configure(name: String?, level: Double?, store: DisplayStore?, target: Display?) {
        self.name = name
        let entry = target.flatMap { store?.levels[$0.id] }
        guard let level, let store, let target, !target.builtIn,
              let current = entry?.reading, current.display == target.id,
              entry?.blocked == nil, entry?.error == nil,
              DisplayBrightness.restriction(target, in: store.displays) == nil else {
            detach()
            self.level = level
            return
        }
        if let reading, sameConnection(reading, current) {
            self.reading = current
            if !dragging && pending == nil { self.level = entry?.requested ?? level }
            return
        }
        detach()
        self.level = level
        self.store = store
        reading = current
        limits = store.preferences.limits(target)
        observation = store.levels.$entries
            .map { $0[target.id] }
            .removeDuplicates()
            .sink { [weak self] entry in
                guard let self else { return }
                guard let entry, let next = entry.reading, entry.blocked == nil, entry.error == nil,
                      self.sameConnection(next, current) else {
                    // Losing a screen or its DDC route also ends a hover hold.
                    self.detach()
                    self.invalidated()
                    return
                }
                self.reading = next
                if !self.dragging && self.pending == nil {
                    self.level = entry.requested ?? next.level.percent
                }
            }
    }

    private func sameConnection(_ a: BrightnessReading, _ b: BrightnessReading) -> Bool {
        a.display == b.display && a.port == b.port && a.method == b.method &&
            a.level.maximum == b.level.maximum
    }

    func detach() {
        observation = nil
        waiting?.cancel()
        waiting = nil
        pending = nil
        if let reading, dragging, gesture.draft != nil { store?.levels.finishSlide(reading.display) }
        reading = nil
        store = nil
        gesture = BrightnessGesture()
        dragging = false
        hovered = false
    }

    func hover(_ over: Bool) {
        let next = canAdjust && over
        guard hovered != next else { return }
        hovered = next
        reschedule()
    }

    func begin(at x: CGFloat, width: CGFloat) {
        guard canAdjust, !dragging, x.isFinite, let level else { return }
        let center = BrightnessHUDLayout.railStart + limits.fraction(level) * BrightnessHUDLayout.railWidth(width)
        let grabbedThumb = abs(x - center) <= 8
        pointerOffset = grabbedThumb ? x - center : 0
        gesture.begin()
        dragging = true
        reschedule()
        if !grabbedThumb { move(to: x, width: width) }
    }

    func move(to x: CGFloat, width: CGFloat) {
        guard dragging, x.isFinite else { return }
        let fraction = (x - BrightnessHUDLayout.railStart - pointerOffset) / BrightnessHUDLayout.railWidth(width)
        let percent = limits.percent(fraction)
        if let level, abs(percent - level) < 0.00001 { return }
        if let value = gesture.move(percent) { submit(value, release: false) }
    }

    func end() {
        guard dragging else { return }
        let last = gesture.end()
        dragging = false
        if let last { submit(last, release: true) }
        reschedule()
    }

    func step(_ direction: Int) {
        guard canAdjust, !dragging, let level else { return }
        submit(limits.clamped(level + Double(direction) * max(1, (limits.upper - limits.lower) / 16)), release: true)
        reschedule()
    }

    private func submit(_ value: Double, release: Bool) {
        if sample { level = value; return }
        guard let store, let reading, let screen = store.displays.first(where: { $0.id == reading.display }),
              !screen.builtIn, store.preferences.limits(screen) == limits, !store.locked else {
            detach()
            invalidated()
            return
        }
        // A key press can still be finishing on another monitor as the user
        // grabs this one. Keep only the latest desired position until it ends.
        if store.keys.adjusting {
            pending = (value, release)
            level = value
            if waiting == nil {
                waiting = Task { [weak self, weak store] in
                    await store?.keys.finishCurrentSteps()
                    guard !Task.isCancelled, let self, let latest = self.pending else { return }
                    self.waiting = nil
                    self.pending = nil
                    self.submit(latest.level, release: latest.release)
                    self.reschedule()
                }
            }
            return
        }
        pending = nil
        waiting?.cancel()
        waiting = nil
        if store.slideBrightness(value, expecting: reading, release: release) {
            let entry = store.levels[reading.display]
            level = release ? (entry.requested ?? entry.reading?.level.percent) : value
        } else {
            detach()
            invalidated()
        }
    }
}

struct IndicatorHost: View {
    @ObservedObject var state: IndicatorInteraction
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let indicator = BrightnessIndicator(name: state.name, level: state.level, interactive: state.showsRail,
                                            dragging: state.dragging, limits: state.limits)
            .opacity(state.fading ? 0 : 1)
            .animation(reduceMotion || !state.fading ? nil : .easeOut(duration: 0.17), value: state.fading)
        if state.canAdjust {
            indicator.accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: state.step(1)
                case .decrement: state.step(-1)
                @unknown default: break
                }
            }
        } else {
            indicator
        }
    }
}

/// Nonactivating panels need activeAlways tracking and first-click handling
/// even when another app has focus. Mouse drags keep arriving outside the rail.
final class IndicatorHostingView: NSHostingView<IndicatorHost> {
    var interaction: IndicatorInteraction { rootView.state }
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect,
                                                        .enabledDuringMouseDrag], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { interaction.canAdjust }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard interaction.canAdjust, contains(local) else { return nil }
        return self
    }

    private func contains(_ point: CGPoint) -> Bool {
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).contains(point)
    }

    func updatePointer() {
        guard let window, window.isVisible else { return }
        interaction.hover(contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)))
    }

    override func mouseEntered(with event: NSEvent) { interaction.hover(true) }
    override func mouseExited(with event: NSEvent) { interaction.hover(false) }

    override func mouseDown(with event: NSEvent) {
        press(at: convert(event.locationInWindow, from: nil))
    }

    func press(at point: CGPoint) {
        guard contains(point) else { return }
        interaction.hover(true)
        let railY = bounds.midY + (interaction.name == nil ? 0 : (isFlipped ? 9 : -9))
        guard abs(point.y - railY) <= 15, point.x >= BrightnessHUDLayout.railStart - 10,
              point.x <= bounds.width - BrightnessHUDLayout.trailing + 10 else { return }
        interaction.begin(at: point.x, width: bounds.width)
    }

    override func mouseDragged(with event: NSEvent) {
        drag(to: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        drag(to: convert(event.locationInWindow, from: nil), release: true)
    }

    func drag(to point: CGPoint, release: Bool = false) {
        interaction.hover(contains(point))
        interaction.move(to: point.x, width: bounds.width)
        if release { interaction.end() }
    }
}

/// Independent of the panel lifecycle. This sample can never change a monitor.
struct IndicatorSample: NSViewRepresentable {
    let name: String?
    func makeNSView(context: Context) -> IndicatorHostingView {
        let host = IndicatorHostingView(rootView: IndicatorHost(state: IndicatorInteraction(sample: true)))
        host.sizingOptions = []
        return host
    }
    func updateNSView(_ host: IndicatorHostingView, context: Context) {
        if host.interaction.name != name { host.interaction.name = name }
    }
}
