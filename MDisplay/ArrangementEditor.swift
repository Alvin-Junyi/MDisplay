import SwiftUI

/// Relative positions use Core Graphics desktop points and a top-left origin.
/// Drawing never reorders screens or sends an origin command while dragging.
struct ArrangementEditor: View {
    typealias ID = Display.Identity
    let initial: DisplayLayout
    let displays: [Display]
    let apply: (DisplayRoleChange) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var draft: DisplayLayout
    @State private var selected: ID
    @State private var dragging: ID?
    @State private var delta = CGSize.zero
    @State private var hint: String?

    init(layout: DisplayLayout, displays: [Display], apply: @escaping (DisplayRoleChange) -> Void) {
        self.initial = layout
        self.displays = displays
        self.apply = apply
        _draft = State(initialValue: layout)
        _selected = State(initialValue: layout.roots.sorted { $0.number < $1.number }.first { $0 != layout.main } ?? layout.main)
    }

    private var roots: [ID] { draft.roots.sorted { $0.number < $1.number } }
    private var stale: Bool { initial != DisplayLayout(displays) }
    private var change: DisplayRoleChange? { initial.rearranging(to: draft) }
    private func title(_ id: ID) -> String {
        guard let item = displays.first(where: { $0.id == id }) else { return "Display" }
        if item.builtIn { return "Built-in Display" }
        return item.navigationName(in: displays)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Label("Arrange Displays", systemImage: "rectangle.on.rectangle").font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            Text("Drag the displays to match your desk. The white bar marks the main display.")
                .font(.callout).foregroundStyle(.supporting)
            GeometryReader { area in canvas(area.size) }
                .frame(height: 224).background(.quaternary.opacity(0.42), in: RoundedRectangle(cornerRadius: 16))
                .clipShape(RoundedRectangle(cornerRadius: 16)).disabled(stale)
            HStack {
                Picker("Display", selection: $selected) {
                    ForEach(roots, id: \.self) { id in Text(title(id)).tag(id) }
                }.frame(maxWidth: 290)
                Spacer()
                Menu("Move") {
                    ForEach(roots.filter { $0 != selected }, id: \.self) { anchor in
                        Section(title(anchor)) {
                            ForEach(Edge.allCases, id: \.self) { side in
                                Button(side.rawValue) { move(beside: anchor, side: side) }
                            }
                        }
                    }
                }.fixedSize().disabled(roots.count < 2).accessibilityIdentifier("arrange-move")
            }.disabled(stale)
            Text(note).font(.callout).foregroundStyle(.supporting).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Revert") { draft = initial; hint = nil }.disabled(change == nil || stale)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    guard let change, !stale else { return }
                    apply(change)
                    dismiss()
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(change == nil || stale || dragging != nil).accessibilityIdentifier("arrange-apply")
            }
        }
        .padding(22).frame(width: 580).fixedSize(horizontal: false, vertical: true)
    }

    private var note: String {
        if stale { return "The desktop changed. Close this sheet and reopen Arrange." }
        if roots.count < 2 { return "Mirrored displays share one position. Choose Extended display in Output to separate them." }
        if let hint { return hint }
        if roots.count < draft.positions.count { return "Mirrored displays move together. Change mirroring in Output." }
        return "Displays snap to a shared edge. Apply to try the layout for 15 seconds."
    }

    private func canvas(_ size: CGSize) -> some View {
        let bounds = roots.compactMap { draft.positions[$0]?.frame }.reduce(CGRect.null) { $0.union($1) }
        let scale = max(0.0001, min((size.width - 56) / max(bounds.width, 1), (size.height - 50) / max(bounds.height, 1)))
        return ZStack(alignment: .topLeading) {
            ForEach(roots, id: \.self) { id in
                if let rect = draft.positions[id]?.frame {
                    let w = rect.width * scale
                    let h = rect.height * scale
                    let x = size.width / 2 + (rect.midX - bounds.midX) * scale
                    let y = size.height / 2 + (rect.midY - bounds.midY) * scale
                    tile(id, width: w, height: h)
                        .position(x: x, y: y)
                        .offset(id == dragging ? delta : .zero)
                        .zIndex(id == dragging ? 2 : (id == selected ? 1 : 0))
                        .onTapGesture { selected = id }
                        .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("arrangement-canvas"))
                            .onChanged { value in
                                selected = id
                                dragging = id
                                delta = value.translation
                            }.onEnded { value in
                                let point = CGPoint(x: rect.minX + value.translation.width / scale,
                                                    y: rect.minY + value.translation.height / scale)
                                dragging = nil
                                delta = .zero
                                land(id, near: point, snap: 7 / scale)
                            })
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(title(id) + (id == draft.main ? ", main display" : ""))
                        .accessibilityAddTraits(id == selected ? [.isSelected, .isButton] : [.isButton])
                        .accessibilityAction { selected = id }
                        .accessibilityIdentifier("arrange-tile-\(id.number)")
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .coordinateSpace(name: "arrangement-canvas")
    }

    private func tile(_ id: ID, width: CGFloat, height: CGFloat) -> some View {
        let chosen = selected == id
        let shape = RoundedRectangle(cornerRadius: min(9, min(width, height) / 7), style: .continuous)
        let builtIn = displays.first(where: { $0.id == id })?.builtIn ?? false
        return ZStack {
            Canvas { context, size in
                let face = Path(CGRect(origin: .zero, size: size))
                DisplayArtwork.paint(face, in: context, builtIn: builtIn)
            }
            if height >= 40 && width >= 45 {
                Text(title(id)).font((height < 65 ? Font.subheadline : Font.body).weight(.semibold))
                    .foregroundStyle(.white).lineLimit(height < 65 ? 1 : 2)
                    .truncationMode(.middle).multilineTextAlignment(.center)
                    .padding(.horizontal, 7).padding(.vertical, 4)
                    .background(Color.black.opacity(opaque || contrast == .increased ? 1 : 0.66),
                                in: RoundedRectangle(cornerRadius: 7))
                    .padding(.horizontal, 5)
            }
        }
        .frame(width: max(1, width - 4), height: max(1, height - 4))
        .overlay(alignment: .top) {
            if id == draft.main { Rectangle().fill(.white).frame(height: min(7, height / 9)) }
        }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(.white.opacity(chosen ? 1 : 0.28), lineWidth: chosen ? 2 : 1)
            if chosen { shape.stroke(Color.accentColor, lineWidth: contrast == .increased ? 3 : 2) }
        }
        .overlay(alignment: .bottomTrailing) {
            if chosen && width >= 48 && height >= 76 {
                Image(systemName: "checkmark.circle.fill")
                    .font(.body.weight(.bold)).foregroundStyle(.white)
                    .background(.black.opacity(0.7), in: Circle()).padding(7)
            }
        }
        .shadow(color: .black.opacity(dragging == id ? 0.24 : 0.1), radius: dragging == id ? 9 : 3, y: 2)
        .contentShape(Rectangle())
        .help(title(id))
    }

    private enum Edge: String, CaseIterable { case left = "Left", right = "Right", above = "Above", below = "Below" }
    private func move(beside anchor: ID, side: Edge) {
        guard let neighbor = draft.positions[anchor]?.frame, let own = draft.positions[selected]?.frame else { return }
        var origin = neighbor.origin
        switch side {
        case .left: origin.x -= own.width
        case .right: origin.x += neighbor.width
        case .above: origin.y -= own.height
        case .below: origin.y += neighbor.height
        }
        land(selected, near: origin, snap: 0)
    }

    private func land(_ id: ID, near point: CGPoint, snap: CGFloat) {
        guard let next = draft.moving(id, near: point, snap: snap), next != draft else {
            hint = "Keep a shared edge between displays. If needed, move an outside display first."
            return
        }
        hint = nil
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { draft = next }
    }
}
