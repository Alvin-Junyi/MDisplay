import SwiftUI

/// The illustrated desktop is local vector artwork. It never samples a user's
/// screen or wallpaper. Keep artwork colors separate from controls and labels.
enum DisplayArtwork {
    static let bezel = Color(red: 0.075, green: 0.081, blue: 0.105)
    private static let midnight = Color(red: 0.017, green: 0.033, blue: 0.185)
    private static let cobalt = Color(red: 0.09, green: 0.26, blue: 0.88)
    private static let lagoon = Color(red: 0.06, green: 0.89, blue: 0.98)
    private static let violet = Color(red: 0.39, green: 0.16, blue: 0.92)
    private static let orchid = Color(red: 0.93, green: 0.61, blue: 1)

    static func metal(_ path: Path, in context: inout GraphicsContext, dark: Bool = false) {
        let bounds = path.boundingRect
        let grays: [Double] = dark ? [0.54, 0.40, 0.32, 0.44] : [0.99, 0.90, 0.80, 0.92]
        let colors = grays.map { Color(red: $0 * 0.98, green: $0 * 0.99, blue: min(1, $0 + 0.017)) }
        context.fill(path, with: .linearGradient(Gradient(colors: colors),
                     startPoint: CGPoint(x: bounds.minX, y: bounds.minY),
                     endPoint: CGPoint(x: bounds.maxX, y: bounds.maxY)))
    }

    /// Two intersecting folds echo the cyan and violet curves of the app icon.
    /// All coordinates are relative to the real, possibly rotated screen.
    static func paint(_ screen: Path, in context: GraphicsContext, builtIn: Bool) {
        let box = screen.boundingRect
        guard box.width > 0, box.height > 0 else { return }
        var canvas = context
        canvas.clip(to: screen)
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: box.minX + x * box.width, y: box.minY + y * box.height)
        }
        func gradient(_ colors: [Color], from start: CGPoint, to end: CGPoint) -> GraphicsContext.Shading {
            .linearGradient(Gradient(colors: colors), startPoint: start, endPoint: end)
        }
        let base = builtIn ? [lagoon, cobalt, midnight, violet] : [orchid, violet, midnight, cobalt]
        canvas.fill(screen, with: gradient(base, from: p(0, -0.05), to: p(1, 0.82)))

        var crest = Path()
        crest.move(to: p(-0.1, 1.05))
        crest.addCurve(to: p(0.39, 0.2), control1: p(0.14, 0.97), control2: p(0.17, 0.16))
        crest.addCurve(to: p(1.08, 0.31), control1: p(0.62, 0.24), control2: p(0.71, 1.20))
        crest.addLine(to: p(1.1, 1.2))
        crest.addLine(to: p(-0.1, 1.2))
        crest.closeSubpath()
        canvas.fill(crest, with: gradient([lagoon, cobalt, midnight], from: p(0.26, 0.27), to: p(0.58, 0.84)))
        canvas.stroke(crest, with: .color(.white.opacity(0.34)), lineWidth: box.height * 0.006)

        var fold = Path()
        fold.move(to: p(-0.1, 0.35))
        fold.addCurve(to: p(0.48, 0.70), control1: p(0.14, 1.09), control2: p(0.27, 0.96))
        fold.addCurve(to: p(1.1, 0.63), control1: p(0.70, 0.43), control2: p(0.73, -0.20))
        fold.addLine(to: p(1.1, 1.1))
        fold.addLine(to: p(-0.1, 1.1))
        fold.closeSubpath()
        let colors = builtIn ? [midnight, cobalt, violet, orchid] : [midnight, violet, cobalt, lagoon]
        canvas.fill(fold, with: gradient(colors, from: p(0.41, 0.97), to: p(0.81, 0.2)))
        canvas.stroke(fold, with: .color(.white.opacity(0.42)), lineWidth: box.height * 0.006)

        var horizon = Path()
        horizon.move(to: p(-0.1, 0.74))
        horizon.addCurve(to: p(0.55, 0.92), control1: p(0.21, 0.34), control2: p(0.34, 0.91))
        horizon.addCurve(to: p(1.1, 0.53), control1: p(0.82, 0.94), control2: p(0.85, 0.50))
        horizon.addLine(to: p(1.1, 1.1))
        horizon.addLine(to: p(-0.1, 1.1))
        horizon.closeSubpath()
        canvas.fill(horizon, with: gradient([lagoon, cobalt, midnight, violet], from: p(0.03, 0.67), to: p(1, 1)))
    }
}

struct MonitorOutline: Shape {
    func path(in rect: CGRect) -> Path {
        Path(roundedRect: rect, cornerRadius: min(5, min(rect.width, rect.height) * 0.1), style: .continuous)
    }
}

/// A monitor includes a 12-point stand so its face stays aligned to the
/// cable hit target. The same drawing also fits the Output header.
struct ScreenIllustration: View {
    var laptop: NotebookGeometry? = nil
    var active = true
    var highlighted = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            guard w >= 4, h >= 4 else { return }
            if let laptop {
                let rect = laptop.visibleLid
                let scale = min(w * 0.86 / rect.width, (h - 5) / rect.height)
                let transform = CGAffineTransform(translationX: w / 2 - rect.midX * scale,
                                                  y: h - 5 - rect.maxY * scale)
                    .scaledBy(x: scale, y: scale)
                let outer = laptop.rim.applying(transform)
                context.fill(outer, with: .color(DisplayArtwork.bezel))
                context.stroke(outer, with: .color(.gray), lineWidth: 0.55)
                if active { DisplayArtwork.paint(laptop.aperture.applying(transform), in: context, builtIn: true) }
                let base = Path(roundedRect: CGRect(x: 0, y: h - 5, width: w, height: 4),
                                cornerRadii: .init(topLeading: 0.5, bottomLeading: 3, bottomTrailing: 3, topTrailing: 0.5))
                DisplayArtwork.metal(base, in: &context)
                context.stroke(base, with: .color(.black.opacity(0.32)), lineWidth: 0.5)
                context.fill(Path(roundedRect: CGRect(x: w * 0.42, y: h - 5, width: w * 0.16, height: 1.3),
                                  cornerRadius: 0.6), with: .color(.black.opacity(0.32)))
                return
            }
            let stand = min(12, h * 0.37)
            let bounds = CGRect(x: 0, y: 0, width: w, height: h - stand)
            let radius = min(5, min(bounds.width, bounds.height) * 0.1)
            let rim = MonitorOutline().path(in: bounds)
            let border = min(2.4, min(bounds.width, bounds.height) * 0.055)
            let glass = Path(roundedRect: bounds.insetBy(dx: border, dy: border),
                             cornerRadius: max(0, radius - border), style: .continuous)
            let stem = CGRect(x: w * 0.43, y: h - stand, width: w * 0.14, height: stand - 1)
            context.fill(Path(stem), with: .linearGradient(Gradient(colors: [.gray, Color(white: 0.86), .gray]),
                             startPoint: CGPoint(x: 0, y: stem.minY), endPoint: CGPoint(x: 0, y: stem.maxY)))
            context.fill(rim, with: .color(DisplayArtwork.bezel))
            if active { DisplayArtwork.paint(glass, in: context, builtIn: false) }
            let edge = highlighted ? Color.accentColor : Color.primary.opacity(contrast == .increased ? 0.9 : 0.38)
            context.stroke(rim, with: .color(edge), lineWidth: highlighted ? 2.5 : 0.7)
            let width = w * 0.46
            let foot = Path(roundedRect: CGRect(x: (w - width) / 2, y: h - 2.8,
                                                 width: width, height: 2.8), cornerRadius: 1.5)
            DisplayArtwork.metal(foot, in: &context)
            context.stroke(foot, with: .color(.black.opacity(0.28)), lineWidth: 0.6)

        }
        .shadow(color: .black.opacity(scheme == .dark ? 0.30 : 0.14), radius: 2.5, y: 2)
        .accessibilityHidden(true)
    }
}
