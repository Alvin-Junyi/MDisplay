import AppKit
import SwiftUI

/// All geometry is in screen points. External screens can have negative origins.
enum BrightnessHUDLayout {
    static let size = CGSize(width: 256, height: 55)
    static let segments = 16
    static let leading: CGFloat = 19
    static let symbol: CGFloat = 23
    static let spacing: CGFloat = 10
    static let trailing: CGFloat = 24
    static var railStart: CGFloat { leading + symbol + spacing }
    static func railWidth(_ width: CGFloat) -> CGFloat { max(1, width - railStart - trailing) }

    static func frame(in visible: CGRect, safeTop: CGFloat) -> CGRect {
        let top = max(visible.minY, min(safeTop, visible.maxY))
        let width = min(size.width, visible.width)
        let height = min(size.height, top - visible.minY)
        return CGRect(x: max(visible.minX, visible.maxX - 24 - width),
                      y: max(visible.minY, top - 6 - height), width: width, height: height)
    }

    static func filledSegments(_ percent: Double) -> Double {
        guard percent.isFinite else { return 0 }
        return min(100, max(0, percent)) * Double(segments) / 100
    }
}

/// The system draws its own HUD for ordinary built-in brightness presses.
/// For independently driven displays, render the confirmed backlight level
/// with native Liquid Glass, including fractional segments between key steps.
struct BrightnessIndicator: View {
    var name: String?
    let level: Double?
    var interactive = false
    var dragging = false
    var limits = BrightnessRange()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: BrightnessHUDLayout.spacing) {
            Image(systemName: level == nil ? "sun.max.trianglebadge.exclamationmark" : "sun.max.fill")
                .resizable().scaledToFit().frame(width: BrightnessHUDLayout.symbol, height: BrightnessHUDLayout.symbol)
            VStack(alignment: .leading, spacing: 5) {
                if let name {
                    Text(name)
                        .font((level == nil ? Font.callout : Font.subheadline).weight(.semibold))
                        .lineLimit(level == nil ? 2 : 1).truncationMode(.middle)
                }
                if let level {
                    ZStack {
                        if interactive {
                            IndicatorRail(fraction: limits.fraction(level), dragging: dragging)
                        } else {
                            BrightnessTicks(amount: BrightnessHUDLayout.filledSegments(level))
                                .animation(reduceMotion ? nil : .linear(duration: 0.075), value: level)
                        }
                    }
                    .frame(height: 4)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: interactive)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(.white)
        .padding(.leading, BrightnessHUDLayout.leading).padding(.trailing, BrightnessHUDLayout.trailing)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if reduceTransparency || contrast == .increased {
                Capsule().fill(Color(white: 0.14))
            } else {
                // Keep the sun and rail legible over a white page as well as a dark desktop.
                ZStack {
                    Color.clear.glassEffect(.clear, in: .capsule)
                    Capsule().fill(Color(white: 0.055).opacity(0.65))
                }
            }
        }
        .overlay {
            Capsule().strokeBorder(.linearGradient(colors: [.white.opacity(0.62), .white.opacity(0.11),
                                                           .white.opacity(0.62)], startPoint: .top, endPoint: .bottom),
                                   lineWidth: contrast == .increased ? 1.25 : 0.65)
        }
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name ?? "Brightness")
        .accessibilityValue(level.map { ($0 / 100).formatted(.percent.precision(.fractionLength(0))) } ?? "")
    }
}

private struct IndicatorRail: View {
    let fraction: Double
    let dragging: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { rail in
            let x = rail.size.width * fraction
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.23))
                Capsule().fill(.white).frame(width: x)
                Capsule()
                    .fill(.white.opacity(dragging ? 0.36 : 1))
                    .background(.ultraThinMaterial, in: .capsule)
                    .overlay(Capsule().strokeBorder(.white.opacity(dragging ? 0.75 : 0.45), lineWidth: 0.65))
                    .shadow(color: .black.opacity(0.24), radius: 1.5, y: 1)
                    .frame(width: dragging ? 18 : 14, height: dragging ? 14 : 11)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: dragging)
                    .position(x: x, y: rail.size.height / 2)
            }
        }
    }
}

private struct BrightnessTicks: View, Animatable {
    var amount: Double
    var animatableData: Double {
        get { amount }
        set { amount = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let count = BrightnessHUDLayout.segments
            let gap: CGFloat = 0.85
            let width = max(0, (size.width + gap) / CGFloat(count) - gap)
            for index in 0..<count {
                let frame = CGRect(x: CGFloat(index) * (width + gap), y: 0, width: width, height: size.height)
                let tick = Path(roundedRect: frame, cornerRadius: 0.55)
                let fraction = min(1, max(0, amount - Double(index)))
                if fraction < 1 { context.fill(tick, with: .color(.white.opacity(0.19))) }
                if fraction > 0 {
                    var segment = context
                    if fraction < 1 {
                        segment.clip(to: Path(CGRect(x: frame.minX, y: 0, width: width * fraction, height: frame.height)))
                    }
                    segment.fill(tick, with: .color(.white))
                }
            }
        }
    }
}

/// A verified external brightness reading enables interaction. Built-in
/// feedback and status notices stay click-through. Never activate the app.
@MainActor
final class LevelHUD: BrightnessFeedback {
    @MainActor private final class Presentation {
        let panel: NSPanel
        let state = IndicatorInteraction()
        let host: IndicatorHostingView
        var dismissal: Task<Void, Never>?

        init(frame: CGRect) {
            panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
            panel.isOpaque = false
            panel.hidesOnDeactivate = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.ignoresMouseEvents = true
            panel.becomesKeyOnlyIfNeeded = true
            panel.isReleasedWhenClosed = false
            panel.animationBehavior = .none
            host = IndicatorHostingView(rootView: IndicatorHost(state: state))
            host.sizingOptions = []
            panel.contentView = host
        }
    }

    private let preferences: DisplayPreferences
    private weak var store: DisplayStore?
    private let present: @MainActor (NSPanel) -> Void
    private var active: [UInt32: Presentation] = [:]
    init(preferences: DisplayPreferences, store: DisplayStore? = nil,
         present: @escaping @MainActor (NSPanel) -> Void = { $0.orderFrontRegardless() }) {
        self.preferences = preferences
        self.store = store
        self.present = present
    }

    func notice(_ text: String) {
        guard let screen = NSScreen.main,
              let id = (screen.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value else { return }
        show(name: text, value: nil, display: id)
    }

    func show(name: String, value: Double?, display: UInt32) {
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value == display
        }) else { return }
        let frame = BrightnessHUDLayout.frame(in: screen.visibleFrame, safeTop: screen.frame.maxY - screen.safeAreaInsets.top)
        show(name: name, value: value, display: display, frame: frame)
    }

    func show(name: String, value: Double?, display: UInt32, frame: CGRect) {
        guard !frame.isEmpty else { return }
        let target = store?.displays.first { $0.id.number == display }
        let external = target.map { !$0.builtIn } ?? (CGDisplayIsBuiltin(display) == 0)
        let showLabel = value == nil || (external && preferences.showIndicatorNames)
        let item = active[display] ?? Presentation(frame: frame)
        active[display] = item
        item.state.reschedule = { [weak self] in self?.schedule(display) }
        item.state.invalidated = { [weak self] in self?.dismiss(display) }
        item.state.configure(name: showLabel ? name : nil, level: value, store: store, target: target)
        item.panel.ignoresMouseEvents = !item.state.canAdjust
        if item.panel.frame != frame { item.panel.setFrame(frame, display: true) }
        if !item.panel.isVisible { present(item.panel) }
        item.host.updatePointer()
        schedule(display)
    }

    private func schedule(_ display: UInt32) {
        guard let item = active[display] else { return }
        item.dismissal?.cancel()
        item.state.fading = false
        guard !item.state.held else { return }
        item.dismissal = Task { [weak self, weak item] in
            do {
                try await Task.sleep(for: .milliseconds(1200))
                item?.state.fading = true
                try await Task.sleep(for: .milliseconds(180))
            } catch { return }
            self?.dismiss(display)
        }
    }

    private func dismiss(_ display: UInt32) {
        guard let item = active.removeValue(forKey: display) else { return }
        item.dismissal?.cancel()
        item.state.detach()
        item.panel.ignoresMouseEvents = true
        item.panel.orderOut(nil)
    }
}
