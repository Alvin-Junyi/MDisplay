import SwiftUI

/// Everything in this graph uses the same local coordinates, including the curved cable hit targets.
struct ConnectionMap {
    struct Node: Identifiable {
        let display: Display
        var id: Display.Identity { display.id }
        let port: MacProfile.Socket?
        let center: CGPoint
        let face: CGSize
        let cable: Path
        let hitBox: CGRect
        let manual: Bool
    }
    enum Part: Hashable { case port(Int), cable(Display.Identity), display(Display.Identity), panel(Display.Identity) }
    let size: CGSize
    let computer: CGRect
    let panel: Display?
    let panelPath: Path?
    let sockets: [Int: CGPoint]
    let nodes: [Node]
    let profile: MacProfile
    var requiredHeight: CGFloat {
        let left = nodes.filter { $0.center.x < computer.midX }.count
        return max(235, 108 * CGFloat(max(left, nodes.count - left)))
    }

    init(size: CGSize, profile: MacProfile, screens: [Display], overrides: [Display.Identity: Int] = [:]) {
        self.size = size
        self.profile = profile
        let design = DeviceDrawing.diagramSize(profile)
        let proportion = design.height / design.width
        let overhead = profile.body.isNotebook || profile.body == .iMac
        let heightLimit = overhead ? size.height * 0.935 / proportion : size.height * 0.97
        let width = max(1, min(size.width * (overhead ? 0.535 : 0.465), heightLimit, overhead ? 480 : 415))
        let height = width * proportion
        let frame = CGRect(x: (size.width-width)/2, y: (size.height-height)/2, width: width, height: height)
        computer = frame
        let builtIns = screens.filter(\.builtIn)
        let panel = builtIns.count == 1 ? builtIns.first : nil
        self.panel = panel
        let toGraph = CGAffineTransform(a: width / design.width, b: 0, c: 0, d: height / design.height,
                                       tx: frame.minX, ty: frame.minY)
        if panel != nil, let notebook = NotebookGeometry(mac: profile) {
            panelPath = notebook.lidOutline.applying(toGraph)
        } else if panel != nil, profile.body == .iMac {
            panelPath = Path(roundedRect: IMacTopView.bezel, cornerRadius: 4, style: .continuous).applying(toGraph)
        } else {
            panelPath = nil
        }
        let points = Dictionary(uniqueKeysWithValues: profile.sockets.map { port in
            let p = DeviceDrawing.anchor(port, mac: profile)
            return (port.id, CGPoint(x: frame.minX + width*p.x/design.width, y: frame.minY + height*p.y/design.height))
        })
        sockets = points
        var left: [(Display, MacProfile.Socket?)] = []
        var right: [(Display, MacProfile.Socket?)] = []
        for screen in screens where !screen.builtIn {
            let assigned = overrides[screen.id].flatMap { key in profile.sockets.first { $0.id == key } }
            let port = assigned ?? screen.link?.port
            let isLeft: Bool
            if let port, let point = points[port.id] {
                isLeft = port.side == .left || (port.side != .right && point.x < frame.midX)
            } else { isLeft = left.count < right.count }
            if isLeft { left.append((screen, port)) } else { right.append((screen, port)) }
        }
        var all: [Node] = []
        for (index, items) in [left, right].enumerated() {
            let onLeft = index == 0
            let padding = max(1, frame.minX)
            let row = size.height / CGFloat(max(items.count, 1))
            let ordered = items.sorted {
                let first = points[$0.1?.id ?? -1] ?? .zero
                let second = points[$1.1?.id ?? -1] ?? .zero
                if first.y != second.y { return first.y < second.y }
                return first.x < second.x
            }
            for (i, item) in ordered.enumerated() {
                let (display, socket) = item
                let ratio = min(2.45, max(0.52, display.current?.ratio ?? 1.6))
                let w = min(100, padding * 0.56, min(86, max(32, row - 62)) * ratio)
                let h = w / ratio
                let x = onLeft ? padding * 0.41 : size.width - padding * 0.41
                // Center the whole hit area, including the name and timing under the stand.
                let y = (CGFloat(i)+0.5)*row - 23
                let center = CGPoint(x:x, y:y)
                var cable = Path()
                if let port = socket, let p = points[port.id] {
                    let end = CGPoint(x: x + (onLeft ? w/2 : -w/2), y: y + h*0.20)
                    cable.move(to: p)
                    let dx = end.x - p.x
                    let edge = onLeft ? frame.minX - 14 : frame.maxX + 14
                    if profile.body.isNotebook {
                        cable.addCurve(to: end, control1: CGPoint(x: p.x + 0.65*dx, y: p.y),
                                       control2: CGPoint(x: end.x - 0.65*dx, y: end.y))
                    } else {
                        let above = profile.body == .iMac || (port.side != .front && port.side != .top && i % 2 == 0)
                        let bend = profile.body == .iMac ? 26 + (items.count - 1 - i) * 13 : 18 + (i % 4) * 4
                        let via = p.y + (above ? -1 : 1) * CGFloat(min(91, bend))
                        cable.addCurve(to: CGPoint(x: edge, y: via),
                                       control1: CGPoint(x: p.x, y: via),
                                       control2: CGPoint(x: edge - dx*0.13, y: via))
                        cable.addCurve(to: end, control1: CGPoint(x: edge + (onLeft ? -14 : 14), y: via),
                                       control2: CGPoint(x: (end.x + edge)/2, y: end.y))
                    }
                }
                let hitWidth = min(142, max(1, padding * 0.82 - 6))
                let box = CGRect(x:x-hitWidth/2,y:y-h/2-4,width:hitWidth,height:h+54)
                all.append(Node(display: display, port: socket, center: center, face: CGSize(width:w,height:h),
                                cable: cable, hitBox: box, manual: overrides[display.id] != nil))
            }
        }
        nodes = all
    }

    func part(at point: CGPoint) -> Part? {
        let radius = min(13, max(8, computer.width * 0.041))
        if let closest = sockets.min(by: { hypot($0.value.x - point.x, $0.value.y - point.y) <
                                              hypot($1.value.x - point.x, $1.value.y - point.y) }),
           hypot(closest.value.x-point.x, closest.value.y-point.y) < radius + 1 {
            return .port(closest.key)
        }
        if let panel, panelPath?.contains(point) == true { return .panel(panel.id) }
        for node in nodes {
            let monitor = CGRect(origin: CGPoint(x: node.center.x - node.face.width/2, y: node.center.y - node.face.height/2),
                                 size: node.face)
            if monitor.insetBy(dx:-2, dy:-3).contains(point) ||
                (node.hitBox.contains(point) && point.y >= monitor.maxY) { return .display(node.id) }
        }
        for node in nodes where node.port != nil {
            if node.cable.strokedPath(.init(lineWidth: 17, lineCap: .round, lineJoin: .round)).contains(point) {
                return .cable(node.id)
            }
        }
        return nil
    }

    static func bubbleCenter(pointer: CGPoint, box: CGSize, in bounds: CGSize) -> CGPoint {
        func coord(_ point: CGFloat, _ length: CGFloat, _ limit: CGFloat) -> CGFloat {
            let proposed = point + 16 + length <= limit ? point+16 : point-length-16
            return min(max(6, proposed), max(6, limit-length-6)) + length/2
        }
        return CGPoint(x: coord(pointer.x, box.width, bounds.width), y: coord(pointer.y, box.height, bounds.height))
    }
}

/// The layout editor is local. The pane is a fallback for system-owned controls.
enum ArrangementSettings {
    static let pane = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension")!

    static func available(_ displays: [Display]) -> Bool {
        displays.filter { !$0.inactive || $0.mirrored }.count > 1
    }
}

struct Overview: View {
    @ObservedObject var store: DisplayStore
    @State private var hovered: ConnectionMap.Part?
    @State private var cursor = CGPoint.zero
    @State private var bubbleSize = CGSize(width: 245, height: 130)
    @State private var selectedPort: Int?
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme
    private var machine: MacProfile { store.computer }
    private var external: [Display] { store.displays.filter { !$0.builtIn } }

    init(store: DisplayStore) {
        self.store = store
    }

    #if DEBUG
    // Deterministic previews for offscreen layout tests, without moving the pointer.
    init(store: DisplayStore, inspecting part: ConnectionMap.Part, pointer: CGPoint) {
        self.store = store
        _hovered = State(initialValue: part)
        _cursor = State(initialValue: pointer)
    }
    #endif

    var body: some View {
        VStack(spacing: 8) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(machine.name).font(.title2.bold())
                    Text([machine.detail, machine.viewDescription].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if machine.identifier == "Mac14,8" {
                    Menu(machine.body == .rack ? "Rack" : "Tower") {
                        Button("Tower") { store.chooseRack(false) }
                        Button("Rack") { store.chooseRack(true) }
                    }.fixedSize()
                }
                VStack(alignment: .trailing, spacing: 5) {
                    Button(action: store.openArrangement) {
                        Label("Arrange", systemImage: "rectangle.on.rectangle")
                            .foregroundStyle(scheme == .dark ? Color.white : Color.black)
                    }
                    .buttonStyle(.glass)
                    .disabled(store.locked || store.hasOutputEdits || !ArrangementSettings.available(store.displays))
                    .help(ArrangementSettings.available(store.displays)
                          ? (store.hasOutputEdits ? "Finish output edits first." : "Drag displays to arrange your desktop.")
                          : "Connect a second display to arrange screens.")
                    .accessibilityIdentifier("arrange-displays")
                    Text(external.isEmpty ? "No external displays" : "\(external.count) external display\(external.count == 1 ? "" : "s")")
                        .font(.caption).foregroundStyle(.secondary)
                }.fixedSize()
            }.padding(.horizontal, 26).padding(.top, 18).fixedSize(horizontal: false, vertical: true)
            GeometryReader { geo in
                let map = ConnectionMap(size: geo.size, profile: machine, screens: store.displays, overrides: store.portAssignments)
                if map.requiredHeight > geo.size.height {
                    ScrollView {
                        let enlarged = ConnectionMap(size: CGSize(width: geo.size.width, height: map.requiredHeight),
                                                     profile: machine, screens: store.displays, overrides: store.portAssignments)
                        graph(enlarged)
                    }
                } else {
                    graph(map)
                }
            }
            .frame(minHeight: 235)
            legend
                .padding(.horizontal, 15)
            Divider().padding(.horizontal, 24)
            if let message = store.message, store.preview == nil {
                HStack {
                    Label(message, systemImage: "info.circle").font(.callout)
                    Spacer()
                    Button("Dismiss", systemImage: "xmark.circle") { store.message = nil }.labelStyle(.iconOnly).buttonStyle(.plain)
                }.padding(.horizontal, 24)
            }
            Text(instructions)
                .foregroundStyle(.secondary).font(.callout).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24).padding(.top, 6).padding(.bottom, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .sheet(item: $store.arrangementSession, onDismiss: store.arrangementDismissed) { session in
            ArrangementEditor(layout: session.layout, displays: store.displays) { change in
                store.proposeArrangement(change, from: session)
            }
        }
        .onChange(of: store.displays.map(\.id)) { _, _ in
            hovered = nil
            selectedPort = nil
        }
        .onChange(of: store.displays.map { $0.link?.connection }) { _, _ in
            hovered = nil
            selectedPort = nil
        }
        .onChange(of: machine.identifier) { _, _ in
            selectedPort = nil
            hovered = nil
        }
    }

    private var instructions: String {
        if external.isEmpty {
            return store.displays.contains(where: \.builtIn)
                ? "Hover over the built-in screen for details. Click it to open display settings."
                : "Connect a display to see its cable and output settings."
        }
        if external.contains(where: { $0.link?.port == nil && store.portAssignments[$0.id] == nil }) {
            return "Right-click a display to identify its port. Click the display to open its settings."
        }
        return "Hover over a screen, port or cable for details. Click a screen or connected port to edit settings."
    }

    private var legend: some View {
        let types = machine.sockets.map(\.type).reduce(into: [MacProfile.Connector]()) {
            if !$0.contains($1) { $0.append($1) }
        }
        return HStack(spacing: 22) {
            ForEach(types, id: \.self) { type in
                let amount = machine.sockets.filter { $0.type == type }.count
                Label("\(amount) × \(type.rawValue)", systemImage: type.isHDMI ? "cable.connector" : "bolt.fill")
                    .font(.callout.weight(.medium)).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 8)
    }

    private func graph(_ map: ConnectionMap) -> some View {
        ZStack(alignment: .topLeading) {
            DeviceDrawing(mac: machine)
                .frame(width: map.computer.width, height: map.computer.height)
                .position(x: map.computer.midX, y: map.computer.midY)
            if let panel = map.panel, let path = map.panelPath {
                panelButton(panel, path: path, map: map)
            }
            ForEach(map.nodes) { node in
                if node.port != nil {
                    node.cable.stroke(Color.accentColor, style: StrokeStyle(
                        lineWidth: hovered == .cable(node.id) ? 4 : 2.5, lineCap: .round,
                        dash: node.manual ? [5, 4] : []))
                        .accessibilityHidden(true)
                    node.cable.stroke(Color.primary.opacity(0.001), style: StrokeStyle(lineWidth: 17))
                        .contentShape(node.cable.strokedPath(.init(lineWidth: 17)))
                        .contextMenu { cableLabels(node) }
                        .accessibilityLabel("Cable to " + node.display.name)
                        .accessibilityValue(info(.cable(node.id), map: map).joined(separator: ". "))
                }
                monitorButton(node)
            }
            ForEach(machine.sockets) { port in
                if let anchor = map.sockets[port.id] {
                    portButton(port, map: map).position(anchor)
                }
            }
            if let hovered {
                bubble(info(hovered, map: map))
                    .frame(width: min(245, max(150, map.size.width-16)), alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { bubbleSize = $0 }
                    .position(ConnectionMap.bubbleCenter(pointer: cursor, box: bubbleSize, in: map.size))
                    .allowsHitTesting(false).accessibilityHidden(true).zIndex(5)
            }
        }
        .frame(width: map.size.width, height: map.size.height)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let point):
                let part = map.part(at: point)
                if part != nil { cursor = point }
                if hovered != part { hovered = part }
            case .ended: hovered = nil
            }
        }
    }

    private func panelButton(_ panel: Display, path: Path, map: ConnectionMap) -> some View {
        let bounds = path.boundingRect
        let local = path.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
        let highlighted = hovered == .panel(panel.id)
        return Button {
            hovered = nil
            store.select(panel.id)
        } label: {
            local.fill(Color.accentColor.opacity(highlighted ? 0.08 : 0.001))
                .overlay { if highlighted { local.stroke(Color.accentColor, lineWidth: 2) } }
                .frame(width: bounds.width, height: bounds.height)
                .contentShape(local)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Configure " + panel.name)
        .accessibilityIdentifier("built-in-screen")
        .accessibilityValue(info(.panel(panel.id), map: map).dropFirst().joined(separator: ". "))
        .position(x: bounds.midX, y: bounds.midY)
    }

    private func portButton(_ port: MacProfile.Socket, map: ConnectionMap) -> some View {
        let nodes = map.nodes.filter { $0.port?.id == port.id }
        let isSide = port.side == .left || port.side == .right
        let selected = hovered == .port(port.id)
        let label = info(.port(port.id), map: map)
        return Button {
            hovered = nil
            if nodes.count == 1, let item = nodes.first { store.select(item.id) }
            else { selectedPort = port.id }
        } label: {
            ZStack {
                if selected { Circle().fill(Color.accentColor.opacity(0.15)).frame(width: 26,height: 26) }
                RoundedRectangle(cornerRadius: port.type.isHDMI ? 2 : 5)
                    .fill(nodes.isEmpty ? Color(nsColor:.windowBackgroundColor) : Color.accentColor)
                    .stroke(nodes.isEmpty ? Color.secondary : Color.accentColor, lineWidth: 1.75)
                    .frame(width: isSide ? 8 : 19, height: isSide ? (port.type.isHDMI ? 19 : 15) : 8)
                if isSide {
                    Image(systemName: port.type.isHDMI ? "cable.connector" : "bolt.fill")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(nodes.isEmpty ? Color.secondary : Color.accentColor)
                        .offset(x: port.side == .left ? -15 : 15, y: nodes.isEmpty ? 0 : 10)
                }
            }
            .frame(width: min(25, max(16, map.computer.width*0.082)), height: min(25, max(16, map.computer.width*0.082)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(port.position + " " + port.name)
        .accessibilityValue(label.dropFirst().joined(separator: ". "))
        .popover(isPresented: Binding(get: { selectedPort == port.id }, set: { if !$0 { selectedPort = nil } })) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(label.enumerated()), id: \.offset) { item in
                    Text(item.element).font(item.offset == 0 ? .headline : .body)
                }
                ForEach(nodes) { node in
                    Button(node.display.name) { selectedPort = nil; store.select(node.id) }
                }
            }.frame(width: 235, alignment: .leading).padding()
        }
    }

    private func monitorButton(_ node: ConnectionMap.Node) -> some View {
        let display = node.display
        let highlighted = hovered == .display(node.id)
        return Button { store.select(display.id) } label: {
            VStack(spacing: 0) {
                MonitorOutline().stroke(highlighted ? Color.accentColor : Color.primary.opacity(0.82),
                                        style: StrokeStyle(lineWidth: highlighted ? 2 : 1.55, lineCap: .round, lineJoin: .round))
                    .frame(width: node.face.width, height: node.face.height+12)
                Text(display.name).font(.callout.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75).padding(.top, 6)
                Text(node.port == nil ? "Port unknown" : (display.link?.now?.short ?? display.current?.rate ?? "Connected"))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(width: node.hitBox.width, height: node.hitBox.height, alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Configure " + display.name)
        .accessibilityValue(display.inputSummary + ". " + (display.link?.advertised?.colorSummary ?? ""))
        .position(x: node.hitBox.midX, y: node.hitBox.midY + 4)
        .contextMenu {
            Button("Open output settings") { store.select(display.id) }
            Menu("Identify port") {
                Button("Automatic") { store.portAssignments[display.id] = nil; store.cableLabels[display.id] = nil }
                ForEach(machine.sockets) { port in
                    Button(port.name + " · " + port.position) { store.portAssignments[display.id] = port.id; store.cableLabels[display.id] = nil }
                }
            }
            if node.port != nil { Menu("Cable label") { cableLabels(node) } }
        }
    }

    @ViewBuilder private func cableLabels(_ node: ConnectionMap.Node) -> some View {
        let choices = node.port?.type.isHDMI == true ?
            ["High Speed · 10.2 Gb/s (HDMI 1.4 class)", "Premium High Speed · 18 Gb/s (HDMI 2.0 class)", "Ultra High Speed · 48 Gb/s (HDMI 2.1 class)", "Ultra96 · 96 Gb/s (HDMI 2.2 class)"] :
            ["USB-C · 10 Gb/s", "USB-C · 20 Gb/s", "Thunderbolt 3 · 40 Gb/s", "Thunderbolt 4 · 40 Gb/s", "Thunderbolt 5 · 80 Gb/s"]
        Button("Use detected information") { store.cableLabels[node.id] = nil }
        Divider()
        ForEach(choices, id: \.self) { value in
            Button(value) { store.cableLabels[node.id] = value }
        }
    }

    func info(_ hit: ConnectionMap.Part, map: ConnectionMap) -> [String] {
        switch hit {
        case .panel(let id):
            guard let panel = map.panel, panel.id == id else { return [] }
            var rows = [panel.name]
            if let native = panel.panelPixels { rows.append("Native · " + native.label) }
            if panel.mirrored { rows.append("Mirroring") }
            else if panel.inactive { rows.append("Inactive") }
            if let mode = panel.current {
                rows.append("Looks like " + mode.size + (mode.hiDPI ? " · HiDPI" : ""))
                let rate = panel.panelRate(mode, mac: machine)
                rows.append(rate == "ProMotion" ? "ProMotion · up to 120 Hz" : "Refresh · " + rate)
            }
            if let preset = panel.panel?.preset?.name ?? panel.profiles?.active.name { rows.append(preset) }
            if let reading = store.levels[id].reading {
                rows.append("Brightness · \(Int(reading.level.percent.rounded()))%")
            }
            return rows
        case .port(let id):
            guard let port = machine.sockets.first(where: { $0.id == id }) else { return [] }
            let nodes = map.nodes.filter { $0.port?.id == id }
            var rows = [port.name + " · " + port.position, port.type.transport, "Maximum · " + port.limit]
            if let shared = machine.multiLimit, map.nodes.count > 1 { rows.append(shared) }
            if nodes.isEmpty { rows.append("No display detected") }
            for node in nodes.prefix(2) {
                rows.append(node.display.name + (node.manual ? " · assigned" : ""))
                rows.append(node.display.outputSummary)
                if let mode = node.display.current, node.display.link?.now != nil { rows.append("Desktop · " + mode.size + (mode.hiDPI ? " HiDPI" : "")) }
                if let signal = node.display.currentColor { rows.append(signal.label) }
                else if node.display.canUseColorCatalog, let catalog = store.formats, catalog.display == node.id { rows.append(catalog.active.label) }
                else {
                    if let range = node.display.link?.currentRange { rows.append(range) }
                    else if let hdr = node.display.hdr { rows.append(hdr ? "HDR on" : "HDR off") }
                    rows.append("Active color format unknown")
                }
            }
            if nodes.count > 2 { rows.append("+ \(nodes.count - 2) more · Click to choose") }
            return rows
        case .cable(let id):
            guard let node = map.nodes.first(where: { $0.id == id }) else { return [] }
            let link = node.display.link
            let standard = node.port?.type.isHDMI == true ? "HDMI" : "USB-C"
            let connection = node.manual ? standard + " · assigned" : (link?.route ?? standard)
            var rows = [connection + " cable"]
            if let custom = store.cableLabels[id] { rows.append("Your label · " + custom) }
            else if !node.manual, let cable = link?.cableInfo { rows.append(cable) }
            else { rows.append("Cable rating not reported") }
            if !node.manual, let rate = link?.driverRate { rows.append(rate) }
            if !node.manual, let forum = link?.advertised?.hdmiForum { rows.append(forum.label) }
            if let now = link?.now { rows.append("Carrying " + now.label) }
            if link?.tunneled == true { rows.append("Tunneled connection") }
            if store.cableLabels[id] == nil && (node.manual || link?.cableInfo == nil) { rows.append("Right-click to add the rating printed on the cable.") }
            return rows
        case .display(let id):
            guard let display = map.nodes.first(where: { $0.id == id })?.display else { return [] }
            var rows = [display.name]
            if let limit = display.connectionLimit {
                rows.append("Advertised input · " + limit.advertised.label)
                rows.append("This connection · " + limit.offered.label)
            } else if let maximum = display.link?.reportedMaximum { rows.append("Maximum input on link · " + maximum.label) }
            else { rows.append("Maximum input unknown"); if Advisor.recommend(for: display) != nil { rows.append(display.inputSummary) } }
            if let bits = display.link?.depth { rows.append("Up to \(bits) bits per channel") }
            if let advertised = display.link?.advertised {
                rows += [advertised.colorSummary, advertised.videoSummary]
            }
            rows.append("Maximums can vary by mode.")
            return rows
        }
    }

    private func bubble(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(lines.enumerated()), id: \.offset) { row in
                Text(row.element).font(row.offset == 0 ? .headline : .callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(row.offset == 0 ? Color.primary : Color.primary.opacity(0.83))
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor).opacity(opaque ? 1 : 0.92), in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).stroke(.quaternary) }
        .shadow(color: .black.opacity(0.17), radius: 13, y: 5)
    }
}

struct MonitorOutline: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height-12
        var p = Path(roundedRect: CGRect(x: 0, y: 0, width: w, height: h), cornerRadius: min(5, w*0.08))
        p.move(to: CGPoint(x:w*0.44,y:h)); p.addLine(to:CGPoint(x:w*0.44,y:h+9))
        p.move(to: CGPoint(x:w*0.56,y:h)); p.addLine(to:CGPoint(x:w*0.56,y:h+9))
        p.move(to: CGPoint(x:w*0.30,y:h+9)); p.addLine(to:CGPoint(x:w*0.70,y:h+9))
        return p
    }
}
