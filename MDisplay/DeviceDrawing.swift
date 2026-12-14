import SwiftUI

/// Published width, depth, native panel pixels and pixel density, in HARDWARE.md.
/// The deck stays to scale in plan. Project the single lid outline from its physical
/// rectangle through a camera above the hinge, looking straight down.
struct NotebookGeometry {
    let widthMM: CGFloat
    let depthMM: CGFloat
    let pixels: CGSize
    let ppi: CGFloat
    let hasNotch: Bool
    private let mac: MacProfile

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
        self.mac = mac
        hasNotch = mac.body == .notebook || (mac.body == .air && mac.identifier != "MacBookAir10,1")
        widthMM = specification.0
        depthMM = specification.1
        pixels = CGSize(width: specification.2, height: specification.3)
        ppi = specification.4
    }

    static let openingDegrees: CGFloat = 120
    private let cameraHeightMM: CGFloat = 3_300
    private var tilt: CGFloat { (Self.openingDegrees - 90) * .pi / 180 }
    private var farScale: CGFloat { cameraHeightMM / (cameraHeightMM - depthMM * cos(tilt)) }
    var unitsPerMM: CGFloat { 306 / (widthMM * farScale) }
    var hingeY: CGFloat { 7 + depthMM * sin(tilt) * farScale * unitsPerMM }
    /// Unprojected screen space. Map every visible detail through project(_:).
    var lid: CGRect {
        let width = widthMM * unitsPerMM, height = depthMM * unitsPerMM
        return CGRect(x: 160 - width/2, y: hingeY - height, width: width, height: height)
    }
    var deck: CGRect { CGRect(origin: CGPoint(x: lid.minX, y: hingeY + 0.2 * unitsPerMM), size: lid.size) }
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
    // Only the straight-on Output thumbnail hides the lower rim behind
    // the base. In plan view the black chin runs all the way to the deck.
    var visibleLid: CGRect {
        CGRect(x: lid.minX, y: lid.minY, width: lid.width,
               height: lid.height - (hasNotch ? 7.5 : 0) * unitsPerMM)
    }

    var lidOutline: Path { projected(outline(in: lid, lowerRadius: 5)) }
    var rim: Path { outline(in: visibleLid, lowerRadius: 2) }

    private func outline(in bounds: CGRect, lowerRadius: CGFloat) -> Path {
        Path(roundedRect: bounds, cornerRadii: .init(
            topLeading: 12 * unitsPerMM, bottomLeading: lowerRadius * unitsPerMM,
            bottomTrailing: lowerRadius * unitsPerMM, topTrailing: 12 * unitsPerMM), style: .continuous)
    }

    var cameraHousing: CGRect? {
        guard hasNotch else { return nil }
        let width = (mac.body == .air ? 32 : 29.3) * unitsPerMM
        return CGRect(x: panel.midX - width/2, y: panel.minY, width: width, height: 6.15 * unitsPerMM)
    }

    /// The map and Output thumbnail use the same unprojected display aperture.
    var aperture: Path {
        let r = hasNotch ? 7 * unitsPerMM : 1.2 * unitsPerMM
        var path = Path(roundedRect: panel, cornerRadii: .init(
            topLeading: r, bottomLeading: 0, bottomTrailing: 0, topTrailing: r), style: .continuous)
        if let notch = cameraHousing {
            let recess = Path(roundedRect: notch, cornerRadii: .init(
                topLeading: 0, bottomLeading: 2 * unitsPerMM,
                bottomTrailing: 2 * unitsPerMM, topTrailing: 0), style: .continuous)
            path = path.subtracting(recess)
        }
        return path
    }

    /// Port center distances along the full case, measured from the rear.
    /// See HARDWARE.md for reference drawings and precision.
    func socketDepthMM(_ port: MacProfile.Socket) -> CGFloat {
        switch mac.body {
        case .notebook:
            if mac.size == 16 {
                if port.type.isHDMI { return 35.88 }
                return port.side == .left && port.index == 2 ? 69.24 : 54.36
            }
            if port.type.isHDMI { return 27.82 }
            return port.side == .left && port.index == 2 ? 61.20 : 46.33
        case .air:
            if mac.identifier == "MacBookAir10,1" { return port.index == 1 ? 21.31 : 36.18 }
            if mac.size == 15 { return port.index == 1 ? 55.06 : 69.63 }
            return port.index == 1 ? 45.39 : 60.14
        case .touchBar: return port.index == 1 ? 33.60 : 48.48
        case .neo: return 23.07
        default: preconditionFailure("Notebook geometry requires a laptop")
        }
    }

    func socket(_ port: MacProfile.Socket) -> CGPoint {
        CGPoint(x: port.side == .left ? deck.minX : deck.maxX,
                y: deck.minY + socketDepthMM(port) * unitsPerMM)
    }
}

/// A plan view from the user's seat reverses the rear view in Apple's diagram.
/// The two Thunderbolt ports on a four-connector M1/M3 are nearest the stand.
enum IMacTopView {
    static let size = CGSize(width: 557, height: 144)
    static let bezel = CGRect(x: 5, y: 56, width: 547, height: 11.5)
    static let stand = CGRect(x: bezel.midX - 73.5, y: 7, width: 147, height: 130)
    static func mixedPorts(_ mac: MacProfile) -> Bool { ["iMac21,1", "Mac15,5"].contains(mac.identifier) }
    static func socket(index: Int, mac: MacProfile) -> CGPoint {
        let first: CGFloat = mac.sockets.count == 4 ? 82 : (mixedPorts(mac) ? 112 : 97)
        return CGPoint(x: bezel.maxX - first - CGFloat(index) * 15, y: bezel.minY)
    }
}

/// Face coordinates in millimetres. HARDWARE.md links the orthographic
/// references. Only the blank spacing between separate views is arbitrary.
struct DesktopGeometry {
    let mac: MacProfile
    var size: CGSize {
        switch mac.body {
        case .iMac: return IMacTopView.size
        case .mini: return CGSize(width: 127, height: 50)
        case .miniWide: return CGSize(width: 197, height: 35.8)
        case .studio: return CGSize(width: 197, height: 206)
        case .rack: return CGSize(width: 482, height: 220.2 * 2 + 32)
        case .tower: return CGSize(width: 218 * 2 + 32, height: 529)
        default: return CGSize(width: 320, height: 88)
        }
    }

    func socket(_ port: MacProfile.Socket) -> CGPoint {
        let side = mac.sockets.filter { $0.side == port.side }
        let index = side.firstIndex(of: port) ?? 0
        let i = CGFloat(index)
        switch mac.body {
        case .iMac: return IMacTopView.socket(index: index, mac: mac)
        case .mini:
            return CGPoint(x: port.type.isHDMI ? 72.4 : 87.1 + 8.65 * (i - 1), y: 27.8)
        case .miniWide:
            let pro = side.count == 5
            let x: CGFloat = port.type.isHDMI ? (pro ? 127.8 : 113.2) : (pro ? 66.3 : 81) + 14.7 * i
            return CGPoint(x: x, y: 11.3)
        case .studio:
            if port.side == .front { return CGPoint(x: 32.4 + 14.8 * i, y: 111 + 71.5) }
            return CGPoint(x: port.type.isHDMI ? 149.4 : 30.6 + 9.65 * i, y: 70.8)
        case .tower:
            // The top view is to the right of the rear elevation.
            if port.side == .top { return CGPoint(x: 250 + 142.5 + 15 * i, y: 39.5 + 350) }
            if port.type.isHDMI { return CGPoint(x: 85 + 21.5 * (i - 6), y: 223.5) }
            return CGPoint(x: 68.7 + 16.1 * i, y: 203.1)
        case .rack:
            if port.side == .front { return CGPoint(x: 91 + 23 * i, y: 252.2 + 208) }
            if port.type.isHDMI { return CGPoint(x: 290, y: 86.5 + 21.5 * (i - 6)) }
            return CGPoint(x: 310.5, y: 70.5 + 16.1 * i)
        default:
            // Unknown hardware has a neutral connector strip, never a guessed case.
            return CGPoint(x: (i + 1) * size.width / CGFloat(side.count + 1), y: size.height / 2)
        }
    }

    func opening(_ port: MacProfile.Socket) -> CGSize {
        let vertical = (mac.body == .rack && port.side == .rear) || (mac.body == .tower && port.side == .top)
            || (mac.body == .mini || mac.body == .studio) && !port.type.isHDMI
        let length: CGFloat = port.type.isHDMI ? 14.4 : 8.4
        let width: CGFloat = port.type.isHDMI ? 4.8 : 2.65
        return vertical ? CGSize(width: width, height: length) : CGSize(width: length, height: width)
    }
}

/// Drawing and hit targets always use the same model-specific coordinate space.
struct DeviceDrawing: View {
    let mac: MacProfile
    var panelActive = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    static func diagramSize(_ mac: MacProfile) -> CGSize {
        NotebookGeometry(mac: mac)?.size ?? DesktopGeometry(mac: mac).size
    }

    static func anchor(_ port: MacProfile.Socket, mac: MacProfile) -> CGPoint {
        NotebookGeometry(mac: mac)?.socket(port) ?? DesktopGeometry(mac: mac).socket(port)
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
            func chassis(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat) {
                let outline = Path(roundedRect: CGRect(x: x, y: y, width: w, height: h),
                                   cornerRadius: radius, style: .continuous)
                DisplayArtwork.metal(outline, in: &ctx, dark: scheme == .dark)
                stroke(outline, 0.36, 0.95)
            }
            func key(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat) {
                let shape = Path(roundedRect: CGRect(x: x, y: y, width: w, height: h),
                                 cornerRadius: radius, style: .continuous)
                ctx.fill(shape, with: .color(Color(white: 0.24)))
                ctx.stroke(shape, with: .color(.white.opacity(contrast == .increased ? 0.60 : 0.22)), lineWidth: 0.6)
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
                let deck = laptop.deck
                let mm = laptop.unitsPerMM
                let pro14 = mac.body == .notebook && mac.size == 14
                chassis(deck.minX, deck.minY, deck.width, deck.height, 10 * mm)
                let outline = laptop.lidOutline
                ctx.stroke(outline, with: .color(Color(white: 0.46)), lineWidth: 1.2 * mm)
                ctx.fill(outline, with: .color(DisplayArtwork.bezel))
                if panelActive {
                    DisplayArtwork.paint(laptop.projected(laptop.aperture), in: ctx, builtIn: true)
                }
                let cameraY = laptop.cameraHousing?.midY ?? (laptop.panel.minY + laptop.lid.minY) / 2
                let camera = laptop.project(CGPoint(x: 160, y: cameraY))
                let lens = CGRect(x: camera.x - mm * 1.35, y: camera.y - mm * 0.74, width: mm * 2.7, height: mm * 1.48)
                ctx.fill(Path(ellipseIn: lens), with: .color(.black))
                ctx.stroke(Path(ellipseIn: lens), with: .color(.white.opacity(0.2)), lineWidth: 0.35 * mm)
                // The barrel overlaps the rear of the deck. Its width must
                // never determine where the bottom of the screen ends.
                let hingeWidth = deck.width * (pro14 ? 0.76 : 0.85)
                let barrel = CGRect(x: deck.midX - hingeWidth / 2, y: laptop.hingeY - mm,
                                    width: hingeWidth, height: 5 * mm)
                ctx.fill(Path(roundedRect: barrel, cornerRadius: mm), with: .color(.black))
                let cap = hingeWidth * 0.065
                for x in [barrel.minX, barrel.maxX - cap] {
                    let end = CGRect(x: x, y: barrel.minY, width: cap, height: barrel.height)
                    ctx.fill(Path(roundedRect: end, cornerRadius: mm), with: .linearGradient(
                        Gradient(colors: [.black, Color(white: 0.33), .black]),
                        startPoint: CGPoint(x: x, y: end.minY), endPoint: CGPoint(x: x, y: end.maxY)))
                }
                let lip = CGRect(x: deck.midX - 27.5 * mm, y: deck.maxY - 2.5 * mm, width: 55 * mm, height: 2.5 * mm)
                ctx.fill(Path(roundedRect: lip, cornerRadii: .init(topLeading: 3 * mm, topTrailing: 3 * mm)),
                         with: .color(.primary.opacity(0.24)))
                if pro14 {
                    // Physical landmarks only. ConnectionMap handles the four video outputs.
                    func recess(left: Bool, depth: CGFloat, length: CGFloat, width: CGFloat) {
                        let x = left ? deck.minX : deck.maxX
                        let cut = CGRect(x: x - width * mm / 2, y: deck.minY + (depth - length/2) * mm,
                                         width: width * mm, height: length * mm)
                        ctx.fill(Path(roundedRect: cut, cornerRadius: width * mm / 2), with: .color(.gray))
                    }
                    recess(left: true, depth: 27.83, length: 17.4, width: 3.2) // MagSafe
                    recess(left: true, depth: 74.08, length: 3.5, width: 3.5) // headphones
                    recess(left: false, depth: 70.90, length: 26.5, width: 2.4) // SDXC
                }
                let inset: CGFloat = mac.body == .notebook || mac.body == .touchBar || mac.identifier == "MacBookAir10,1" ? 13 : 7.5
                let width = min(deck.width - 2 * inset, (pro14 ? 279.5 : 278) * mm)
                let offset = (320 - width) / 2
                let keyTop = deck.minY + (mac.size == 16 ? 18 : (mac.body == .notebook ? 16.5 : 12)) * mm
                let pitch = pro14 ? (115 * mm - 5) / 6 : (width - 5.5) / 14.6
                let topHeight: CGFloat = (mac.body == .touchBar || mac.identifier == "MacBookAir10,1") ? pitch * 0.62 : pitch
                let keyboardH = topHeight + pitch * 5 + 5
                if mac.body == .notebook {
                    let sideWidth = (offset - deck.minX) * (pro14 ? 0.82 : 0.53)
                    let vent = CGRect(x: deck.minX + (offset - deck.minX - sideWidth) / 2,
                                      y: keyTop + 4 * mm, width: sideWidth, height: keyboardH - 8 * mm)
                    let mesh = CanvasGrille.path(in: CGRect(origin: .zero, size: vent.size))
                    for x in [vent.minX, 320 - vent.maxX] {
                        ctx.fill(mesh.offsetBy(dx: x, dy: vent.minY), with: .color(.primary.opacity(0.42)))
                    }
                }
                let keyboard = CGRect(x: offset, y: keyTop, width: width, height: keyboardH)
                ctx.fill(Path(roundedRect: keyboard, cornerRadius: 5, style: .continuous),
                         with: .color(DisplayArtwork.bezel))
                // Key widths track the modifiers, staggered rows, return and spacebar.
                let rows: [[CGFloat]] = [
                    [1.5] + [CGFloat](repeating: 1, count: 12) + [1.1],
                    [CGFloat](repeating: 1, count: 13) + [1.6],
                    [1.5] + [CGFloat](repeating: 1, count: 12) + [1.1],
                    [1.8] + [CGFloat](repeating: 1, count: 11) + [1.8],
                    [2.3] + [CGFloat](repeating: 1, count: 10) + [2.3],
                    [1,1,1,1.3,5.0,1.3,1,1,1,1]
                ]
                for (row, keys) in rows.enumerated() {
                    let y = keyTop+3.5 + (row == 0 ? 0 : topHeight + CGFloat(row - 1) * pitch)
                    let h = (row == 0 ? topHeight : pitch) - 2
                    if row == 0 && mac.body == .touchBar {
                        key(offset+4, y, width-28, h, 2)
                        key(offset+width-20, y, 16, h, 2)
                        continue
                    }
                    let unit = (width - 5.5) / keys.reduce(0,+)
                    var x = offset + 3.6
                    for (i, weight) in keys.enumerated() {
                        let w = unit * weight - 1.95
                        if row == 5 && i == 8 {
                            key(x, y, w, h/2-1, 1.2)
                            key(x, y+h/2+1, w, h/2-1, 1.2)
                        } else if row == 5 && i >= 7 {
                            key(x, y+h/2+1, w, h/2-1, 1.2)
                        } else {
                            key(x, y, w, h, 2.6)
                        }
                        if row == 0 && i == keys.count-1 && mac.body != .neo {
                            let r = min(h * 0.33, w * 0.33)
                            let ring = CGRect(x: x+w/2-r, y: y+h/2-r, width: 2*r, height: 2*r)
                            ctx.stroke(Path(ellipseIn: ring), with: .color(.white.opacity(0.35)), lineWidth: 0.85)
                        }
                        x += unit * weight
                    }
                }
                let pad: CGFloat = (mac.size == 16 ? 158 : (mac.size == 15 ? 149 : (mac.body == .notebook ? 130 : 128))) * mm
                let padY = pro14 ? deck.minY + 134.5 * mm : keyTop + keyboardH + 5.5 * mm
                let trackpad = CGRect(x: (320-pad)/2, y: padY, width: pad, height: deck.maxY - padY - (pro14 ? 5.5 : 8.5) * mm)
                let padShape = Path(roundedRect: trackpad, cornerRadius: 5, style: .continuous)
                ctx.fill(padShape, with: .color(.white.opacity(0.12)))
                stroke(padShape, 0.24, 0.9)
            case .iMac:
                let rim = IMacTopView.bezel
                let stand = IMacTopView.stand
                chassis(stand.minX, stand.minY, stand.width, stand.height, 5)
                line(stand.minX, stand.minY + 13, stand.maxX, stand.minY + 13, 0.26, 1.5)
                chassis(rim.minX, rim.minY, rim.width, rim.height, 3)
                if IMacTopView.mixedPorts(mac) {
                    for distance: CGFloat in [82, 97] {
                        line(rim.maxX - distance - 3, rim.minY, rim.maxX - distance + 3, rim.minY, 0.32, 2.7)
                    }
                }
                line(rim.minX + 4, rim.maxY - 1, rim.maxX - 4, rim.maxY - 1, 0.55, 2)
            case .mini, .miniWide, .studio:
                let wide = mac.body == .miniWide
                let studio = mac.body == .studio
                let width = design.width
                let height: CGFloat = studio ? 95 : design.height
                func enclosure(_ y: CGFloat) {
                    let foot: CGFloat = wide ? 5.2 : (studio ? 8.5 : 6.6)
                    let bottom = y + height - foot
                    var base = Path()
                    base.move(to: CGPoint(x: width * 0.07, y: bottom - 1))
                    base.addLine(to: CGPoint(x: width * 0.13, y: bottom + foot))
                    base.addLine(to: CGPoint(x: width * 0.87, y: bottom + foot))
                    base.addLine(to: CGPoint(x: width * 0.93, y: bottom - 1))
                    base.closeSubpath()
                    ctx.fill(base, with: .color(Color(white: 0.18)))
                    chassis(0, y, width, height - foot, 1)
                }
                func slot(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) {
                    let rect = CGRect(x: x - w/2, y: y - h/2, width: w, height: h)
                    ctx.fill(Path(roundedRect: rect, cornerRadius: r), with: .color(Color(white: wide && w < 180 ? 0.07 : 0.24)))
                }
                enclosure(0)
                if wide {
                    slot(98.5, 15.3, 183.6, 27.2, 5)
                    slot(14, 11.3, 8, 8, 4)
                    slot(31, 11.3, 16.6, 8.4, 4)
                    slot(49.8, 11.3, 12.3, 10.3, 1)
                    slot(98.5, 21.2, 72, 8.6, 4)
                    for x: CGFloat in [147.4, 164.6] { slot(x, 11.3, 12.8, 5.3, 0.7) }
                    slot(156, 22, 3.6, 3.6, 1.8)
                } else if studio {
                    perforations(x: 13, y: 5, cols: 86, rows: 24, dx: 2, radius: 0.66)
                    slot(74, 70.8, 12.4, 10.3, 1)
                    slot(98.5, 70.8, 22, 16, 8)
                    for x: CGFloat in [119, 131.5] { slot(x, 70.8, 5.3, 12.8, 0.7) }
                    dot(166, 70.8, 2, 0.85)
                    box(175, 66, 9.6, 9.6, 5, 0.65, 0.6)
                    enclosure(111)
                    slot(74, 182.5, 26.5, 2.4, 1.2)
                    dot(164, 182.5, 1.5, 0.65)
                    if !mac.sockets.contains(where: { $0.side == .front }) {
                        for x: CGFloat in [32.4, 47.2] { slot(x, 182.5, 2.65, 8.4, 1.3) }
                    }
                } else {
                    slot(31.5, 27.8, 20.5, 12.2, 6)
                    slot(53.3, 27.8, 12.5, 10.3, 1)
                }
            case .rack:
                for y: CGFloat in [0, 252.2] {
                    chassis(0, y, 482, 220.2, 7)
                    box(25, y + 5, 432, 210, 9, 0.55, 2)
                }
                perforations(x: 35, y: 13, cols: 68, rows: 33, dx: 6, radius: 1.85)
                chassis(32, 54, 307, 112, 8)
                for i in 0..<7 { box(47 + CGFloat(i)*32, 63, 21, 94, 4) }
                perforations(x: 69, y: 279, cols: 25, rows: 12, dx: 14, radius: 6)
                for x: CGFloat in [32, 430] { box(x, 271, 20, 182, 10, 0.75, 5) }
            case .tower:
                box(29, 7, 160, 102, 25, 0.6, 13)
                for x: CGFloat in [29, 176] { chassis(x, 440, 13, 89, 5) }
                chassis(0, 55, 218, 419, 5)
                perforations(x: 20, y: 72, cols: 10, rows: 21, dx: 19.7, radius: 8.4)
                chassis(52, 172, 114, 277, 8)
                for i in 0..<7 { box(60, 242 + CGFloat(i)*24, 98, 18, 3, 0.6, 2) }
                chassis(250, 39.5, 218, 450, 26)
                for y: CGFloat in [62, 461] { box(271, y, 176, 12, 6, 0.65, 5) }
                box(309, 214.5, 100, 100, 50)
                line(309, 264.5, 409, 264.5)
                box(352, 382.5, 14, 14, 7)
            case .unknown:
                box(2, 23, 316, 42, 10, 0.32)
            }
        }.accessibilityHidden(true)
    }
}

private enum CanvasGrille {
    static func path(in bounds: CGRect) -> Path {
        var mesh = Path()
        for x in stride(from: CGFloat(0), to: bounds.width - 0.7, by: 1.45) {
            for y in stride(from: CGFloat(0), to: bounds.height - 0.7, by: 1.45) {
                mesh.addEllipse(in: CGRect(x: x, y: y, width: 0.72, height: 0.72))
            }
        }
        return mesh
    }
}
