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

    /// Give isolated ports generous targets without covering the next
    /// socket on a small or densely populated Mac. The list remains available.
    func portTarget(_ id: Int) -> CGFloat {
        guard let point = sockets[id] else { return 0 }
        let nearest = sockets.compactMap { other, center -> CGFloat? in
            guard other != id else { return nil }
            return max(abs(point.x - center.x), abs(point.y - center.y))
        }.min() ?? 28
        return min(28, max(20, nearest))
    }

    /// Keep the actual port centered on its physical opening. Closely
    /// spaced buttons share a boundary halfway between their centers.
    func portBounds(_ port: MacProfile.Socket) -> CGRect {
        guard let center = sockets[port.id] else { return .zero }
        let width = portTarget(port.id)
        guard let laptop = NotebookGeometry(mac: profile) else {
            // Retain the physical centers even when several connectors
            // are closer than a normal button width. Bisect each pair
            // along its dominant axis, leaving the other axis generous.
            var bounds = CGRect(x: center.x - width/2, y: center.y - width/2, width: width, height: width)
            for (id, other) in sockets where id != port.id {
                let dx = other.x - center.x, dy = other.y - center.y
                let horizontal = abs(dx) >= abs(dy)
                let axis: CGRectEdge = horizontal ? (dx < 0 ? .minXEdge : .maxXEdge) : (dy < 0 ? .minYEdge : .maxYEdge)
                let margin = horizontal ? (dx < 0 ? center.x - bounds.minX : bounds.maxX - center.x)
                                        : (dy < 0 ? center.y - bounds.minY : bounds.maxY - center.y)
                let excess = margin - max(abs(dx), abs(dy)) / 2
                if excess > 0 { bounds = bounds.divided(atDistance: excess, from: axis).remainder }
            }
            return bounds
        }
        let neighbors = profile.sockets.filter { $0.side == port.side && $0.id != port.id }
        var y = center.y
        if let other = neighbors.first.flatMap({ sockets[$0.id] }), abs(other.y - center.y) < 28 {
            y = (center.y + other.y) / 2 + (center.y < other.y ? -14 : 14)
        }
        // On short windows the rear socket on an M1 Air is close to
        // the hinge. Keep the larger target off the display and its bezel.
        let rear = computer.minY + laptop.deck.minY * computer.height / laptop.size.height
        let top = max(y - 14, rear)
        return CGRect(x: center.x - (port.side == .left ? 20 : 8), y: top, width: 28, height: y + 14 - top)
    }

    func part(at point: CGPoint) -> Part? {
        if let closest = profile.sockets.filter({ portBounds($0).contains(point) }).min(by: {
            guard let a = sockets[$0.id], let b = sockets[$1.id] else { return false }
            return hypot(a.x - point.x, a.y - point.y) < hypot(b.x - point.x, b.y - point.y)
        }) { return .port(closest.id) }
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

    static func bubbleCenter(pointer: CGPoint, box: CGSize, in bounds: CGSize, avoiding port: CGPoint? = nil) -> CGPoint {
        // A pointer over the symbol can be a full button width from the
        // socket. Leave room for the outline on either side of the card.
        let anchor = port ?? pointer
        func coord(_ point: CGFloat, _ socket: CGFloat, _ length: CGFloat, _ limit: CGFloat) -> CGFloat {
            let after = max(point, socket) + 16
            let before = min(point, socket) - 16 - length
            let proposed = after + length <= limit ? after : before
            return min(max(6, proposed), max(6, limit-length-6)) + length/2
        }
        return CGPoint(x: coord(pointer.x, anchor.x, box.width, bounds.width),
                       y: coord(pointer.y, anchor.y, box.height, bounds.height))
    }
}

/// The layout editor is local. The pane is a fallback for system-owned controls.
enum ArrangementSettings {
    static let pane = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension")!

    static func available(_ displays: [Display]) -> Bool {
        displays.filter { !$0.inactive || $0.mirrored }.count > 1
    }
}

/// The hit region can be asymmetric. Draw the port and its highlight
/// around the same physical center, independently of the button bounds.
struct PortMarker: View {
    let port: MacProfile.Socket
    let map: ConnectionMap
    let connected: Bool
    let highlighted: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    var opening: CGSize {
        if let laptop = NotebookGeometry(mac: map.profile) {
            let mm = map.computer.width / laptop.size.width * laptop.unitsPerMM
            return CGSize(width: max(2.4, (port.type.isHDMI ? 4.8 : 2.65) * mm),
                          height: (port.type.isHDMI ? 14.4 : 8.4) * mm)
        }
        let desktop = DesktopGeometry(mac: map.profile)
        let mm = map.computer.width / desktop.size.width
        let size = desktop.opening(port)
        return CGSize(width: max(1.8, size.width * mm), height: max(1.8, size.height * mm))
    }

    var body: some View {
        let region = map.portBounds(port)
        let anchor = map.sockets[port.id] ?? .zero
        let x = anchor.x - region.minX
        let y = anchor.y - region.minY
        let size = opening
        let shape = RoundedRectangle(cornerRadius: min(size.width, size.height) * (port.type.isHDMI ? 0.22 : 0.5))
        ZStack {
            shape.fill(connected ? Color.accentColor : Color(white: 0.12))
                .overlay {
                    // Preserve a fine separation from the accent-colored cable.
                    shape.stroke(Color(white: 0.80), lineWidth: 0.7)
                    if highlighted {
                        shape.inset(by: connected ? -0.95 : -0.45)
                            .stroke(Color.accentColor, lineWidth: contrast == .increased ? 1.8 : 1.1)
                    }
                }
                .frame(width: size.width, height: size.height)
                .position(x: x, y: y)
            if map.profile.body.isNotebook {
                let center = min(max(6, y), region.height - 6)
                Image(systemName: port.type.symbol)
                    .font(.caption2)
                    .foregroundStyle(connected ? Color.accentColor : Color.secondary)
                    .position(x: port.side == .left ? 7 : 21,
                              y: connected ? (y < region.height / 2 ? region.height - 6 : 6) : center)
            }
        }
        .frame(width: region.width, height: region.height)
        .contentShape(Rectangle())
    }
}

struct Overview: View {
    @ObservedObject var store: DisplayStore
    @State private var hovered: ConnectionMap.Part?
    @State private var cursor = CGPoint.zero
    @State private var bubbleSize = CGSize(width: 245, height: 130)
    @State private var selectedPort: Int?
    @FocusState private var focusedPort: Int?
    @Binding private var showingList: Bool
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme
    private var machine: MacProfile { store.computer }
    private var external: [Display] { store.displays.filter { !$0.builtIn } }

    init(store: DisplayStore, showingList: Binding<Bool> = .constant(false)) {
        self.store = store
        _showingList = showingList
    }

    #if DEBUG
    // Deterministic previews for offscreen layout tests, without moving the pointer.
    init(store: DisplayStore, inspecting part: ConnectionMap.Part, pointer: CGPoint) {
        self.init(store: store)
        _hovered = State(initialValue: part)
        _cursor = State(initialValue: pointer)
    }
    #endif

    var body: some View {
        VStack(spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) {
                    computerTitle.fixedSize()
                    Spacer(minLength: 0)
                    viewControls
                }
                VStack(alignment: .leading, spacing: 10) {
                    computerTitle
                    viewControls
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 24).padding(.top, 20)
            if store.busy != nil || (store.message != nil && store.preview == nil) {
                DisplayFeedback(store: store).padding(.horizontal, 24)
            }
            GeometryReader { geo in
                let map = ConnectionMap(size: geo.size, profile: machine, screens: store.displays,
                                        overrides: store.portAssignments)
                if showingList {
                    connections(map)
                } else if map.requiredHeight > geo.size.height {
                    ScrollView {
                        let enlarged = ConnectionMap(size: CGSize(width: geo.size.width, height: map.requiredHeight),
                                                     profile: machine, screens: store.displays, overrides: store.portAssignments)
                        graph(enlarged)
                    }
                } else {
                    graph(map)
                }
            }
            if !showingList {
                VStack(spacing: 9) {
                    legend
                    Text(instructions)
                        .font(.callout).foregroundStyle(.supporting).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 20).padding(.bottom, 19)
            }
        }
        // An unconstrained ViewThatFits prefers its first, single-row header.
        // Report the compact width to AppKit so the wrapped header stays usable.
        .frame(minWidth: DisplayPaneMetrics.minimumWidth, idealWidth: DisplayPaneMetrics.minimumWidth, maxWidth: .infinity,
               maxHeight: .infinity, alignment: .top)
        .onChange(of: showingList) { _, _ in
            selectedPort = nil
            hovered = nil
        }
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

    private var computerTitle: some View {
        let count = external.count
        let connected = count == 1 ? "1 external display" : "\(count) external displays"
        let subtitle = [machine.detail, machine.viewDescription, count == 0 ? nil : connected]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 4) {
            Text(machine.name).font(.title.bold()).accessibilityAddTraits(.isHeader)
            if !subtitle.isEmpty {
                Text(subtitle).foregroundStyle(.supporting)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var viewControls: some View {
        HStack(spacing: 12) {
            if machine.identifier == "Mac14,8" {
                Menu(machine.body == .rack ? "Rack" : "Tower") {
                    Button("Tower") { store.chooseRack(false) }
                    Button("Rack") { store.chooseRack(true) }
                }
                .fixedSize()
            }
            Picker("Connection view", selection: $showingList) {
                Text("Map").tag(false)
                Text("List").tag(true)
            }
            .labelsHidden().pickerStyle(.segmented).fixedSize()
            .help("Switch between the connection map and a list of displays and ports")
            Button(action: store.openArrangement) {
                Label("Arrange", systemImage: "rectangle.on.rectangle")
            }
            .fixedSize()
            .disabled(store.locked || store.hasOutputEdits || !ArrangementSettings.available(store.displays))
            .help(ArrangementSettings.available(store.displays)
                  ? (store.hasOutputEdits ? "Finish output edits first." : "Drag displays to arrange your desktop.")
                  : "Connect a second display to arrange screens.")
            .accessibilityIdentifier("arrange-displays")
        }
    }

    private var instructions: String {
        if store.displays.isEmpty { return "Connect a display or press ⌘R to check again." }
        if external.isEmpty { return "Select the built-in screen to adjust its settings." }
        if external.contains(where: { $0.link?.port == nil && store.portAssignments[$0.id] == nil }) {
            return "Use List to identify a port, or right-click the display on the map."
        }
        return "Hover for details. Select a display or connected port to open its settings."
    }

    private var legend: some View {
        let types = machine.sockets.map(\.type).reduce(into: [MacProfile.Connector]()) {
            if !$0.contains($1) { $0.append($1) }
        }
        let items = ForEach(types, id: \.self) { type in
            let amount = machine.sockets.filter { $0.type == type }.count
            Label("\(amount) × \(type.rawValue)", systemImage: type.symbol)
                .font(.callout.weight(.medium))
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 20) { items }.fixedSize()
            VStack(spacing: 5) { items }
        }
    }

    /// A keyboard-friendly alternative to inspecting very small targets and
    /// right-clicking cables. Use the same resolved ports and readings as the map.
    private func connections(_ map: ConnectionMap) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if store.displays.isEmpty {
                    ContentUnavailableView("No displays found", systemImage: "display",
                                           description: Text("Connect a display or press ⌘R to check again."))
                }
                ForEach(store.displays) { screen in
                    let node = map.nodes.first { $0.id == screen.id }
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Image(systemName: screen.symbol(on: machine))
                                .font(.title2).foregroundStyle(.supporting).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(screen.navigationName(in: store.displays)).font(.headline)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(screen.outputSummary).monospacedDigit().foregroundStyle(.supporting)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 4)
                            Button("Open Output") { store.navigate(to: .display(screen.id)) }
                                .accessibilityLabel("Open Output for " + screen.navigationName(in: store.displays))
                        }
                        if let node {
                            Divider()
                            HStack {
                                if let port = node.port {
                                    Text(port.name + " · " + port.position + (node.manual ? " · Assigned" : ""))
                                        .fixedSize(horizontal: false, vertical: true)
                                } else {
                                    Text("Port unknown").foregroundStyle(.supporting)
                                }
                                Spacer(minLength: 4)
                                Menu("Identify Port") { portChoices(node) }.fixedSize()
                            }
                            if node.port != nil {
                                DisclosureGroup("Cable Details") {
                                    VStack(alignment: .leading, spacing: 6) {
                                        ForEach(Array(info(.cable(node.id), map: map).enumerated()), id: \.offset) { row in
                                            Text(row.element).fixedSize(horizontal: false, vertical: true)
                                        }
                                        Menu("Cable Label") { cableLabels(node) }.fixedSize()
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                                }
                            }
                        }
                    }.displayGroup()
                }
                if !machine.sockets.isEmpty {
                    Text("Display Ports").font(.headline).accessibilityAddTraits(.isHeader).padding(.top, 6)
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(machine.sockets) { port in
                            if port.id != machine.sockets.first?.id { Divider() }
                            let names = map.nodes.filter { $0.port?.id == port.id }
                                .map { $0.display.navigationName(in: store.displays) }
                            DisclosureGroup {
                                let lines = info(.port(port.id), map: map).dropFirst()
                                VStack(alignment: .leading, spacing: 5) {
                                    ForEach(Array(lines.enumerated()), id: \.offset) { row in
                                        Text(row.element).fixedSize(horizontal: false, vertical: true)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                            } label: {
                                HStack {
                                    Text(port.name + " · " + port.position)
                                    Spacer()
                                    Text(names.isEmpty ? "No display detected" : names.joined(separator: ", "))
                                        .foregroundStyle(.supporting).multilineTextAlignment(.trailing)
                                }.fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }.displayGroup()
                }
            }
            .frame(maxWidth: 660, alignment: .leading)
            .padding(.horizontal, 24).padding(.top, 6).padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }.scrollBounceBehavior(.basedOnSize)
    }

    private func graph(_ map: ConnectionMap) -> some View {
        ZStack(alignment: .topLeading) {
            DeviceDrawing(mac: machine, panelActive: map.panel.map { !$0.inactive || $0.mirrored } ?? false)
                .shadow(color: .black.opacity(scheme == .dark ? 0.28 : 0.13), radius: 7, y: 5)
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
                        .accessibilityLabel("Cable to " + node.display.navigationName(in: store.displays))
                        .accessibilityValue(info(.cable(node.id), map: map).joined(separator: ". "))
                }
                monitorButton(node)
            }
            ForEach(machine.sockets) { port in
                let region = map.portBounds(port)
                portButton(port, map: map).position(x: region.midX, y: region.midY)
            }
            if let hovered {
                let socket: CGPoint? = if case .port(let id) = hovered { map.sockets[id] } else { nil }
                bubble(info(hovered, map: map))
                    .frame(width: min(245, max(150, map.size.width-16)), alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { bubbleSize = $0 }
                    .position(ConnectionMap.bubbleCenter(pointer: cursor, box: bubbleSize, in: map.size, avoiding: socket))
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
            store.navigate(to: .display(panel.id))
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
        let highlighted = selectedPort == port.id || hovered == .port(port.id) || focusedPort == port.id
        let label = info(.port(port.id), map: map)
        return Button {
            hovered = nil
            if nodes.count == 1, let item = nodes.first { store.navigate(to: .display(item.id)) }
            else { selectedPort = port.id }
        } label: {
            PortMarker(port: port, map: map, connected: !nodes.isEmpty, highlighted: highlighted)
        }
        .buttonStyle(.plain)
        .focused($focusedPort, equals: port.id)
        .focusEffectDisabled()
        .accessibilityLabel(port.position + " " + port.name)
        .accessibilityValue(label.dropFirst().joined(separator: ". "))
        .popover(isPresented: Binding(get: { selectedPort == port.id }, set: { if !$0 { selectedPort = nil } })) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(label.enumerated()), id: \.offset) { item in
                    Text(item.element).font(item.offset == 0 ? .headline : .body)
                }
                ForEach(nodes) { node in
                    Button(node.display.navigationName(in: store.displays)) {
                        selectedPort = nil
                        store.navigate(to: .display(node.id))
                    }
                }
            }.frame(width: 235, alignment: .leading).padding()
        }
    }

    private func monitorButton(_ node: ConnectionMap.Node) -> some View {
        let display = node.display
        let highlighted = hovered == .display(node.id)
        return Button { store.navigate(to: .display(display.id)) } label: {
            VStack(spacing: 0) {
                ScreenIllustration(active: !display.inactive || display.mirrored, highlighted: highlighted)
                    .frame(width: node.face.width, height: node.face.height+12)
                Text(display.navigationName(in: store.displays)).font(.callout.weight(.semibold))
                    .lineLimit(1).truncationMode(.middle).padding(.top, 6)
                Text(node.port == nil ? "Port unknown" : (display.navigationSummary(on: machine) ?? "Connected"))
                    .font(.subheadline).foregroundStyle(.supporting).lineLimit(1)
            }
            .frame(width: node.hitBox.width, height: node.hitBox.height, alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Configure " + display.navigationName(in: store.displays))
        .accessibilityValue(display.inputSummary + ". " + (display.link?.advertised?.colorSummary ?? ""))
        .position(x: node.hitBox.midX, y: node.hitBox.midY + 4)
        .contextMenu {
            Button("Open Output") { store.navigate(to: .display(display.id)) }
            Menu("Identify Port") { portChoices(node) }
            if node.port != nil { Menu("Cable Label") { cableLabels(node) } }
        }
    }

    @ViewBuilder private func portChoices(_ node: ConnectionMap.Node) -> some View {
        Button("Automatic") {
            store.portAssignments[node.id] = nil
            store.cableLabels[node.id] = nil
        }
        Divider()
        ForEach(machine.sockets) { port in
            Button(port.name + " · " + port.position) {
                store.portAssignments[node.id] = port.id
                store.cableLabels[node.id] = nil
            }
        }
    }

    @ViewBuilder private func cableLabels(_ node: ConnectionMap.Node) -> some View {
        let choices = node.port?.type.isHDMI == true ?
            ["High Speed · 10.2 Gb/s (HDMI 1.4 class)", "Premium High Speed · 18 Gb/s (HDMI 2.0 class)", "Ultra High Speed · 48 Gb/s (HDMI 2.1 class)", "Ultra96 · 96 Gb/s (HDMI 2.2 class)"] :
            ["USB-C · 10 Gb/s", "USB-C · 20 Gb/s", "Thunderbolt 3 · 40 Gb/s", "Thunderbolt 4 · 40 Gb/s", "Thunderbolt 5 · 80 Gb/s"]
        Button("Use Detected Information") { store.cableLabels[node.id] = nil }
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
                rows.append(node.display.navigationName(in: store.displays) + (node.manual ? " · assigned" : ""))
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
            if store.cableLabels[id] == nil && (node.manual || link?.cableInfo == nil) { rows.append("Use Cable Label to add the rating printed on the cable.") }
            return rows
        case .display(let id):
            guard let display = map.nodes.first(where: { $0.id == id })?.display else { return [] }
            var rows = [display.navigationName(in: store.displays)]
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
