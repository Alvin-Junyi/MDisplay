import SwiftUI

/// Published width, depth, native panel pixels and pixel density, in HARDWARE.md.
/// The deck stays to scale in plan. Project the single lid outline from its physical
/// rectangle through a camera above the hinge, looking straight down.
struct NotebookGeometry {
    let widthMM: CGFloat
    let depthMM: CGFloat
    let pixels: CGSize
    let ppi: CGFloat

    init?(mac: MacProfile) {
        let specification: (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)
        switch mac.body {
        case .notebook where mac.size == 16: specification = (355.7, 248.1, 3456, 2234, 254)
        case .notebook: specification = (312.6, 221.2, 3024, 1964, 254)
        case .touchBar: specification = (304.1, 212.4, 2560, 1600, 227)
        case .air where mac.identifier == "MacBookAir10,1": specification = (304.1, 212.4, 2560, 1600, 227)
        case .air where mac.size == 15: specification = (340.4, 237.6, 2880, 1864, 224)
        case .air: specification = (304.1, 215.0, 2560, 1664, 224)
        case .neo: specification = (297.5, 206.4, 2408, 1506, 219)
        default: return nil
        }
        widthMM = specification.0
        depthMM = specification.1
        pixels = CGSize(width: specification.2, height: specification.3)
        ppi = specification.4
    }

    static let openingDegrees: CGFloat = 120
    private let cameraHeightMM: CGFloat = 1_340
    private var tilt: CGFloat { (Self.openingDegrees - 90) * .pi / 180 }
    private var farScale: CGFloat { cameraHeightMM / (cameraHeightMM - depthMM * cos(tilt)) }
    var unitsPerMM: CGFloat { 306 / (widthMM * farScale) }
    var hingeY: CGFloat { 7 + depthMM * sin(tilt) * farScale * unitsPerMM }
    /// Unprojected screen space. Map every visible detail through project(_:).
    var lid: CGRect {
        let width = widthMM * unitsPerMM, height = depthMM * unitsPerMM
        return CGRect(x: 160 - width/2, y: hingeY - height, width: width, height: height)
    }
    var deck: CGRect { CGRect(origin: CGPoint(x: lid.minX, y: hingeY + 4), size: lid.size) }
    var size: CGSize { CGSize(width: 320, height: deck.maxY + 4) }
    func project(_ p: CGPoint) -> CGPoint {
        let distance = (hingeY - p.y) / unitsPerMM
        let scale = cameraHeightMM / (cameraHeightMM - distance * cos(tilt))
        return CGPoint(x: 160 + (p.x - 160) * scale, y: hingeY - distance * sin(tilt) * unitsPerMM * scale)
    }

    /// Project the control points too, preserving rounded corners and the camera cutout.
    func projected(_ source: Path) -> Path {
        var path = Path()
        source.forEach { element in
            switch element {
            case .move(let p): path.move(to: project(p))
            case .line(let p): path.addLine(to: project(p))
            case .quadCurve(let p, let c): path.addQuadCurve(to: project(p), control: project(c))
            case .curve(let p, let c1, let c2): path.addCurve(to: project(p), control1: project(c1), control2: project(c2))
            case .closeSubpath: path.closeSubpath()
            }
        }
        return path
    }
    var panel: CGRect {
        let scale = unitsPerMM * 25.4 / ppi
        let size = CGSize(width: pixels.width * scale, height: pixels.height * scale)
        let inset = (lid.width - size.width) / 2
        return CGRect(origin: CGPoint(x: lid.minX + inset, y: lid.minY + inset), size: size)
    }
    var lidOutline: Path {
        projected(Path(roundedRect: lid, cornerRadius: 12, style: .continuous))
    }
    func socket(_ port: MacProfile.Socket, ordinal: Int, hasMagSafe: Bool) -> CGPoint {
        let left = port.side == .left
        let distanceMM: CGFloat = left ? (hasMagSafe ? 43 : 22) + 38 * CGFloat(ordinal) :
            (port.type.isHDMI ? 24 : 65)
        return CGPoint(x: left ? deck.minX : deck.maxX, y: deck.minY + distanceMM * unitsPerMM)
    }
}

/// From the user's side of the desk, the iMac's rear ports face the far edge.
/// The bezel has just enough depth for the port marks at small window sizes.
enum IMacTopView {
    static let size = CGSize(width: 320, height: 48)
    static let bezel = CGRect(x: 5, y: 18, width: 310, height: 12)
    static func socket(index: Int, count: Int) -> CGPoint {
        CGPoint(x: 287 - CGFloat(count - 1 - index) * 30, y: bezel.minY)
    }
}

/// Drawing and hit targets always use the same model-specific coordinate space.
struct DeviceDrawing: View {
    let mac: MacProfile
    @Environment(\.colorSchemeContrast) private var contrast

    static func diagramSize(_ mac: MacProfile) -> CGSize {
        if mac.body == .iMac { return IMacTopView.size }
        return NotebookGeometry(mac: mac)?.size ?? CGSize(width: 320, height: 288)
    }

    static func anchor(_ port: MacProfile.Socket, mac: MacProfile) -> CGPoint {
        let side = mac.sockets.filter { $0.side == port.side }
        let n = side.firstIndex(of: port) ?? 0
        func spread(_ first: CGFloat, _ last: CGFloat) -> CGFloat {
            first + (last - first) * CGFloat(n) / CGFloat(max(1, side.count - 1))
        }
        switch port.side {
        case .left, .right:
            return NotebookGeometry(mac: mac)?.socket(port, ordinal: n, hasMagSafe:
                mac.body == .notebook || (mac.body == .air && mac.identifier != "MacBookAir10,1")) ?? .zero
        case .front, .top:
            if mac.body == .studio { return CGPoint(x: 72 + 41 * CGFloat(n), y: 221) }
            if mac.body == .rack { return CGPoint(x: 218 + 36 * CGFloat(n), y: 213) }
            return CGPoint(x: 122 + 48 * CGFloat(n), y: 38)
        case .rear:
            switch mac.body {
            case .iMac: return IMacTopView.socket(index: n, count: side.count)
            case .miniWide: return CGPoint(x: spread(79, 223), y: 151)
            case .mini: return CGPoint(x: spread(85, 251), y: 151)
            case .studio: return CGPoint(x: n == 4 ? 269 : 50 + 32 * CGFloat(n), y: 122)
            case .tower: return CGPoint(x: n % 2 == 0 ? 177 : 218, y: 135 + CGFloat(n / 2) * 31)
            case .rack: return CGPoint(x: 145 + CGFloat(n / 2) * 41, y: n % 2 == 0 ? 78 : 115)
            default: return CGPoint(x: spread(50, 270), y: 148)
            }
        }
    }

    var body: some View {
        Canvas(opaque: false, rendersAsynchronously: false) { ctx, size in
            let design = Self.diagramSize(mac)
            let factor = min(size.width / design.width, size.height / design.height)
            ctx.translateBy(x: (size.width - design.width * factor) / 2, y: (size.height - design.height * factor) / 2)
            ctx.scaleBy(x: factor, y: factor)
            let pen = contrast == .increased ? 1.35 : 1.0
            func stroke(_ path: Path, _ alpha: Double = 0.7, _ width: CGFloat = 1.4) {
                ctx.stroke(path, with: .color(.primary.opacity(min(1, alpha * pen))),
                           style: StrokeStyle(lineWidth: width * pen, lineCap: .round, lineJoin: .round))
            }
            func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat,
                     _ alpha: Double = 0.65, _ line: CGFloat = 1.35) {
                stroke(Path(roundedRect: CGRect(x: x, y: y, width: w, height: h),
                            cornerRadius: radius, style: .continuous), alpha, line)
            }
            func line(_ x: CGFloat, _ y: CGFloat, _ a: CGFloat, _ b: CGFloat, _ alpha: Double = 0.6, _ width: CGFloat = 1.25) {
                var p = Path()
                p.move(to: CGPoint(x: x, y: y))
                p.addLine(to: CGPoint(x: a, y: b))
                stroke(p, alpha, width)
            }
            func dot(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ opacity: Double) {
                ctx.fill(Path(ellipseIn: CGRect(x: x-radius, y: y-radius, width: radius*2, height: radius*2)),
                         with: .color(.primary.opacity(opacity)))
            }
            func perforations(x: CGFloat, y: CGFloat, cols: Int, rows: Int, dx: CGFloat, radius: CGFloat) {
                for i in 0..<cols {
                    for j in 0..<rows { dot(x + CGFloat(i)*dx, y + CGFloat(j)*dx, radius, 0.32) }
                }
            }
            switch mac.body {
            case .notebook, .touchBar, .air, .neo:
                guard let laptop = NotebookGeometry(mac: mac) else { return }
                let lid = laptop.lid, screen = laptop.panel, deck = laptop.deck
                let mm = laptop.unitsPerMM
                stroke(laptop.lidOutline, 0.84, 1.9)
                if mac.body != .touchBar && mac.body != .neo && mac.identifier != "MacBookAir10,1" {
                    var p = Path()
                    let y = lid.minY
                    p.move(to: CGPoint(x: 144, y: y))
                    p.addLine(to: CGPoint(x: 145, y: y+4))
                    p.addQuadCurve(to: CGPoint(x: 149, y: y+7), control: CGPoint(x: 145, y: y+7))
                    p.addLine(to: CGPoint(x: 171, y: y+7))
                    p.addQuadCurve(to: CGPoint(x: 175, y: y+4), control: CGPoint(x: 175, y: y+7))
                    p.addLine(to: CGPoint(x: 176, y: y))
                    stroke(laptop.projected(p), 0.5, 1)
                    dot(160, laptop.project(CGPoint(x: 160, y: y + 3.3)).y, 1.05, 0.65)
                } else {
                    dot(160, laptop.project(CGPoint(x: 160, y: (screen.minY+lid.minY)/2)).y, 1.0, 0.6)
                }
                box(deck.minX + deck.width * 0.075, laptop.hingeY, deck.width * 0.85, 4, 1.8, 0.6, 1.15)
                box(deck.minX, deck.minY, deck.width, deck.height, 12, 0.84, 1.9)
                line(137, deck.maxY-2.7, 183, deck.maxY-2.7, 0.4, 1.5)
                let inset: CGFloat = mac.body == .notebook || mac.body == .touchBar || mac.identifier == "MacBookAir10,1" ? 13 : 7.5
                let width = min(deck.width - 2 * inset, 278 * mm)
                let offset = (320 - width) / 2
                let keyTop = deck.minY + (mac.size == 16 ? 18 : 12) * mm
                let pitch = (width - 5.5) / 14.6
                let topHeight: CGFloat = (mac.body == .touchBar || mac.identifier == "MacBookAir10,1") ? pitch * 0.62 : pitch
                let keyboardH = topHeight + pitch * 5 + 5
                box(offset, keyTop, width, keyboardH, 5, 0.52, 1.15)
                // Key widths track the modifiers, staggered rows, return and spacebar.
                let rows: [[CGFloat]] = [
                    [1.2] + [CGFloat](repeating: 1, count: 12) + [1.2],
                    [CGFloat](repeating: 1, count: 13) + [1.6],
                    [1.5] + [CGFloat](repeating: 1, count: 12) + [1.1],
                    [1.8] + [CGFloat](repeating: 1, count: 11) + [1.8],
                    [2.3] + [CGFloat](repeating: 1, count: 10) + [2.3],
                    [1,1,1,1.3,4.8,1.3,1,1,1,1]
                ]
                for (row, keys) in rows.enumerated() {
                    let y = keyTop+3.5 + (row == 0 ? 0 : topHeight + CGFloat(row - 1) * pitch)
                    let h = (row == 0 ? topHeight : pitch) - 2
                    if row == 0 && mac.body == .touchBar {
                        box(offset+4, y, width-28, h, 2, 0.62, 1)
                        box(offset+width-20, y, 16, h, 2, 0.62, 1)
                        continue
                    }
                    let unit = (width - 5.5) / keys.reduce(0,+)
                    var x = offset + 3.6
                    for (i, weight) in keys.enumerated() {
                        let w = unit * weight - 1.95
                        if row == 5 && i == 8 {
                            box(x, y, w, h/2-1, 1.2, 0.52, 0.85)
                            box(x, y+h/2+1, w, h/2-1, 1.2, 0.52, 0.85)
                        } else if row == 5 && i >= 7 {
                            box(x, y+h/2+1, w, h/2-1, 1.2, 0.52, 0.85)
                        } else {
                            box(x, y, w, h, 2.6, 0.56, 0.93)
                        }
                        if row == 0 && i == keys.count-1 && mac.body != .neo {
                            let r = min(h * 0.33, w * 0.33)
                            box(x+w/2-r, y+h/2-r, 2*r, 2*r, r, 0.41, 0.95)
                        }
                        x += unit * weight
                    }
                }
                let pad: CGFloat = (mac.size == 16 ? 158 : (mac.size == 15 ? 149 : 128)) * mm
                let padY = keyTop + keyboardH + 5.5 * mm
                box((320-pad)/2, padY, pad, deck.maxY - padY - 8.5 * mm, 5, 0.55, 1.08)
            case .iMac:
                let rim = IMacTopView.bezel
                box(rim.minX, rim.minY, rim.width, rim.height, 4, 0.84, 1.8)
            case .mini, .miniWide, .unknown:
                let compact = mac.body == .mini
                box(6, 101, 308, 92, 13, 0.82, 2)
                box(33, 193, 254, 7, 3.5)
                if compact {
                    box(24, 141, 27, 19, 3, 0.46)
                    box(276, 143, 24, 15, 7.5, 0.48)
                    dot(283, 150, 1.3, 0.52); dot(293, 150, 1.3, 0.52)
                } else {
                    box(23, 141, 27, 18, 3, 0.42)
                    for x: CGFloat in [256, 280] { box(x, 145, 17, 11, 2, 0.48) }
                }
                line(42, 114, 278, 114, 0.35)
            case .studio:
                box(5, 54, 310, 108, 14, 0.82, 2)
                perforations(x: 24, y: 66, cols: 46, rows: 6, dx: 6, radius: 1)
                box(171, 114, 22, 16, 3, 0.42)
                box(210, 115, 16, 12, 2, 0.44)
                box(232, 115, 16, 12, 2, 0.44)
                dot(299, 122, 3.1, 0.44)
                box(5, 185, 310, 67, 13, 0.79, 1.7)
                box(30, 252, 260, 5, 2)
                line(231, 221, 276, 221, 0.65, 2)
                dot(212, 221, 1.5, 0.54)
                if !mac.sockets.contains(where: { $0.side == .front }) {
                    for x: CGFloat in [62, 103] { box(x, 217, 20, 8, 4, 0.18) }
                }
            case .rack:
                // The rack has a horizontal rear panel and two additional front ports.
                for y: CGFloat in [43, 171] {
                    box(15, y, 290, 84, 7, 0.82, 1.8)
                    box(5, y+7, 10, 70, 3)
                    box(305, y+7, 10, 70, 3)
                    dot(10, y+16, 1.5, 0.52); dot(310, y+16, 1.5, 0.52)
                    dot(10, y+59, 1.5, 0.52); dot(310, y+59, 1.5, 0.52)
                }
                for i in 0..<5 { box(28, 56 + CGFloat(i)*11, 85, 6, 2, 0.42, 1) }
                line(125, 51, 125, 119, 0.46)
                perforations(x: 32, y: 184, cols: 23, rows: 9, dx: 7, radius: 1.75)
                box(276, 206, 14, 14, 7)
            case .tower:
                box(67, 14, 186, 251, 12, 0.82, 1.8)
                box(75, 20, 170, 38, 7)
                box(75, 65, 170, 190, 5)
                perforations(x: 84, y: 76, cols: 9, rows: 25, dx: 7, radius: 1.9)
                line(150, 66, 150, 254, 0.5)
                for i in 0..<4 { box(159, 74+CGFloat(i)*10, 73, 6, 2, 0.37, 1) }
                box(81, 265, 19, 11, 4); box(220, 265, 19, 11, 4)
            }
        }.accessibilityHidden(true)
    }
}
