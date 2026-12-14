import AppKit
import SwiftUI

/// The native knob remains continuous even on monitors with coarse hardware steps.
struct BrightnessGesture {
    private(set) var tracking = false
    private(set) var draft: Double?

    mutating func begin() {
        tracking = true
        draft = nil
    }
    mutating func move(_ value: Double) -> Double? {
        guard value.isFinite else { return nil }
        let percent = max(0, min(100, value))
        if tracking {
            guard draft != percent else { return nil }
            draft = percent
        }
        return percent
    }
    mutating func end() -> Double? {
        guard tracking else { return nil }
        defer { draft = nil; tracking = false }
        return draft
    }
}

/// Return from mouseDown immediately. A synchronous NSCell tracking loop can
/// starve main-actor device work until mouse-up. AppKit still draws the native
/// slider, supplies keyboard navigation and sends accessibility actions.
final class BacklightSlider: NSSlider {
    var onDraft: (Double?) -> Void = { _ in }
    var onUpdate: (Double, Bool) -> Bool = { _, _ in false }
    private var gesture = BrightnessGesture()
    private var pointerOffset: CGFloat = 0
    private var start: CGFloat = 0
    private var span: CGFloat = 1
    private var lastAccepted: Double = 0
    var trackingBrightness: Bool { gesture.tracking }

    func beginSlide(at x: CGFloat) {
        guard isEnabled, !trackingBrightness, maxValue > minValue, let cell = cell as? NSSliderCell else { return }
        let knob = cell.knobRect(flipped: isFlipped)
        let inset = min(bounds.width / 4, max(0, knob.width / 2))
        start = bounds.minX + inset
        span = max(1, bounds.width - 2 * inset)
        let fraction = (doubleValue - minValue) / (maxValue - minValue)
        let visual = userInterfaceLayoutDirection == .rightToLeft ? 1 - fraction : fraction
        let grabbedKnob = knob.insetBy(dx: -2, dy: 0).minX...knob.insetBy(dx: -2, dy: 0).maxX
        pointerOffset = grabbedKnob.contains(x) ? x - (start + visual * span) : 0
        lastAccepted = doubleValue
        gesture.begin()
        if !grabbedKnob.contains(x) { moveSlide(to: x) }
    }

    func moveSlide(to x: CGFloat) {
        guard trackingBrightness, isEnabled, x.isFinite else { return }
        let position = min(1, max(0, (x - start - pointerOffset) / span))
        let fraction = userInterfaceLayoutDirection == .rightToLeft ? 1 - position : position
        let next = minValue + fraction * (maxValue - minValue)
        guard abs(next - doubleValue) > 0.00001 else { return }
        doubleValue = next
        changed()
    }

    func endSlide() {
        guard trackingBrightness else { return }
        let final = gesture.end()
        if let final, !onUpdate(final, true) { doubleValue = lastAccepted }
        onDraft(nil)
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        if acceptsFirstResponder { window?.makeFirstResponder(self) }
        beginSlide(at: convert(event.locationInWindow, from: nil).x)
    }
    override func mouseDragged(with event: NSEvent) {
        moveSlide(to: convert(event.locationInWindow, from: nil).x)
    }
    override func mouseUp(with event: NSEvent) {
        moveSlide(to: convert(event.locationInWindow, from: nil).x)
        endSlide()
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { endSlide() }
        super.viewWillMove(toWindow: newWindow)
    }
    @objc func changed() {
        guard isEnabled, let value = gesture.move(doubleValue) else { return }
        if onUpdate(value, !trackingBrightness) {
            lastAccepted = value
            if trackingBrightness { onDraft(value) }
        } else if trackingBrightness {
            _ = gesture.end()
            doubleValue = lastAccepted
            onDraft(nil)
        }
    }
}

struct BrightnessSlider: NSViewRepresentable {
    let name: String
    let value: Double
    let limits: BrightnessRange
    var feature: MonitorFeature?
    var onDraft: (Double?) -> Void
    var onUpdate: (Double, Bool) -> Bool
    @Environment(\.isEnabled) private var enabled

    func makeNSView(context: Context) -> BacklightSlider {
        let slider = BacklightSlider(frame: .zero)
        slider.controlSize = .regular
        slider.sliderType = .linear
        slider.target = slider
        slider.action = #selector(BacklightSlider.changed)
        // Non-pointer changes arrive individually through the same target/action.
        slider.isContinuous = true
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        slider.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return slider
    }
    func updateNSView(_ slider: BacklightSlider, context: Context) {
        slider.isEnabled = enabled
        // Keep the identity and original reading captured at the start of this gesture.
        guard !slider.trackingBrightness else { return }
        slider.minValue = limits.lower
        slider.maxValue = limits.upper
        slider.doubleValue = limits.clamped(value)
        slider.altIncrementValue = 1
        slider.setAccessibilityLabel(name + " " + (feature?.title ?? "brightness"))
        slider.setAccessibilityIdentifier(feature.map { "ddc-\($0.rawValue)" } ?? "brightness-slider")
        slider.setAccessibilityValueDescription("\(Int(value.rounded())) percent")
        slider.onDraft = onDraft
        slider.onUpdate = onUpdate
    }
}

/// The same control is embedded on the Output page and in the menu bar panel.
struct BrightnessControl: View {
    @ObservedObject var store: DisplayStore
    let display: Display
    var compact = false
    @State private var draft: Double?

    var body: some View {
        let id = display.id
        let entry = store.levels[id]
        let limits = store.preferences.limits(display)
        VStack(alignment: .leading, spacing: compact ? 4 : 9) {
            if let reading = entry.reading {
                let level = draft ?? entry.requested ?? reading.level.percent
                HStack(spacing: 9) {
                    if !compact {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Brightness").font(.headline)
                            Text("Changes immediately").font(.callout).foregroundStyle(.supporting)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.trailing, 8)
                        .help(entry.label)
                    }
                    Image(systemName: "sun.min.fill").font(.callout).foregroundStyle(.supporting)
                        .accessibilityHidden(true)
                    BrightnessSlider(name: display.navigationName(in: store.displays), value: level, limits: limits, onDraft: { draft = $0 }) { desired, released in
                        store.slideBrightness(desired, expecting: reading, release: released)
                    }
                    .id(id).frame(minWidth: 75, maxWidth: .infinity, minHeight: 28)
                    .help(entry.label)
                    .disabled(store.locked || (entry.requested != nil && !store.levels.isSliding(id)))
                    Image(systemName: "sun.max.fill").font(.body).foregroundStyle(.supporting)
                        .accessibilityHidden(true)
                    Text("\(Int(level.rounded()))%")
                        .font(.body.weight(.medium).monospacedDigit())
                        .foregroundStyle(draft != nil || entry.requested != nil ? Color.accentColor : .primary)
                        .fixedSize().frame(minWidth: 41, alignment: .trailing)
                }
                if !compact && limits != BrightnessRange() {
                    Text("Calibrated range · " + limits.label)
                        .font(.callout).foregroundStyle(.supporting)
                }
            }
            if entry.reading == nil || entry.error != nil {
                if !compact && entry.reading == nil { Text("Brightness").font(.headline) }
                HStack(spacing: 9) {
                    if entry.checking { ProgressView().controlSize(.small) }
                    Text(entry.label)
                        .font(compact ? .caption : .callout).foregroundStyle(.supporting)
                        .fixedSize(horizontal: false, vertical: true).lineLimit(compact ? 3 : nil)
                    if entry.blocked == nil && !entry.checking {
                        Spacer(minLength: 1)
                        Button("Retry") { store.levels.probe(id, force: true) }
                            .controlSize(.small).disabled(store.locked)
                    }
                }
            }
        }
        // Reserve the slider height while polling so the panel stays put under the pointer.
        .frame(minHeight: compact ? 28 : nil)
        .onAppear { if !store.locked { store.levels.probe(id) } }
        .onDisappear { store.levels.finishSlide(id) }
        .task(id: entry.reading == nil && entry.blocked == nil ? id : nil) {
            // A monitor can enable DDC/CI while this view is open without sending
            // macOS a hot-plug event. Retry failed reads, backing off while visible.
            guard !id.simulated, entry.reading == nil, entry.blocked == nil else { return }
            var delay = 3
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard let current = store.levels.entries[id], current.blocked == nil else { return }
                if current.reading != nil { return }
                if !store.locked { store.levels.probe(id) }
                delay = min(30, delay * 2)
            }
        }
        .onChange(of: id) { _, next in
            draft = nil
            if !store.locked { store.levels.probe(next) }
        }
    }
}
