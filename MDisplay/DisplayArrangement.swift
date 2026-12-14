import CoreGraphics
import SwiftUI

/// A role belongs to the current desktop, never to a saved monitor preset.
/// In particular a saved connection must never start showing a private desktop.
enum DisplayRole: Equatable, Hashable {
    case main, extended
    case mirror(Display.Identity)
}

/// A single value both opens the sheet and supplies its first frame.
/// A new ID starts a fresh draft even if the desktop hasn't changed.
struct ArrangementSession: Identifiable {
    let id = UUID()
    let layout: DisplayLayout
}

struct DisplayPlacement: Equatable {
    var frame: CGRect
    var main: Bool
    var source: UInt32?
    var fixedMirror = false

    static func read(_ number: CGDirectDisplayID) -> Self {
        let source = CGDisplayMirrorsDisplay(number)
        return Self(frame: CGDisplayBounds(number), main: number == CGMainDisplayID(),
                    source: source == kCGNullDirectDisplay ? nil : source,
                    fixedMirror: CGDisplayIsAlwaysInMirrorSet(number) != 0)
    }
}

/// Capture every participant, including non-drawable hardware mirror followers.
/// A changed screen, main display, origin or mirror relationship invalidates a draft.
struct DisplayLayout: Equatable {
    typealias ID = Display.Identity
    private(set) var positions: [ID: DisplayPlacement]
    private(set) var main: ID
    var roots: [ID] { positions.compactMap { $0.value.source == nil ? $0.key : nil } }

    init?(_ displays: [Display]) {
        var nodes = [ID: DisplayPlacement]()
        var numbers = Set<UInt32>()
        for screen in displays where !screen.inactive || screen.mirrored {
            let id = screen.id
            guard let node = screen.placement, id.number != 0, numbers.insert(id.number).inserted,
                  node.source == nil || screen.mirrored, !node.fixedMirror,
                  node.source != nil || (!screen.inactive && !node.frame.isEmpty && !node.frame.isInfinite)
            else { return nil }
            nodes[id] = node
        }
        let primaries = nodes.filter { $0.value.main }
        guard primaries.count == 1, let primary = primaries.first,
              primary.value.frame.origin == .zero, primary.value.source == nil else { return nil }
        let sources = Set(nodes.values.compactMap(\.source))
        let independent = Set(nodes.filter { $0.value.source == nil }.keys.map(\.number))
        guard sources.isSubset(of: independent),
              displays.allSatisfy({ !$0.mirrored || nodes[$0.id]?.source != nil || sources.contains($0.id.number) })
        else { return nil }
        positions = nodes
        main = primary.key
    }

    func role(of id: ID) -> DisplayRole? {
        guard let node = positions[id] else { return nil }
        if let source = node.source {
            return positions.keys.first { $0.number == source }.map(DisplayRole.mirror)
        }
        return id == main ? .main : .extended
    }

    func matchesRoles(_ other: Self) -> Bool {
        main == other.main && positions.keys == other.positions.keys &&
            positions.allSatisfy { other.positions[$0.key]?.source == $0.value.source }
    }

    func matchesFrames(_ other: Self) -> Bool {
        matchesRoles(other) && roots.allSatisfy { positions[$0]?.frame == other.positions[$0]?.frame }
    }

    /// Move an independent desktop, then rebase around the same main display.
    /// The origin of a mirror follower is always controlled by the window server.
    func moving(_ id: ID, near proposed: CGPoint, snap: CGFloat = 30) -> Self? {
        guard roots.contains(id), let rect = positions[id]?.frame,
              proposed.x.isFinite, proposed.y.isFinite else { return nil }
        let others = roots.filter { $0 != id }.sorted { $0.number < $1.number }.compactMap { positions[$0]?.frame }
        var best: (distance: CGFloat, layout: Self)?
        func candidates(_ value: CGFloat, _ edge: CGFloat, _ length: CGFloat, _ own: CGFloat) -> [CGFloat] {
            let overlap = min(20, min(length, own))
            let nearest = min(edge + length - overlap, max(edge - own + overlap, value)).rounded()
            let anchors = [edge, edge + length - own, (edge + (length - own) / 2).rounded()]
            let match = anchors.min { abs(nearest - $0) < abs(nearest - $1) }
            let first = match.flatMap { abs(nearest - $0) <= snap ? $0 : nil } ?? nearest
            return [first] + anchors.filter { $0 != first }
        }
        func consider(_ point: CGPoint) {
            let distance = hypot(proposed.x - point.x, proposed.y - point.y)
            if let best, distance >= best.distance { return }
            let moved = CGRect(origin: point, size: rect.size)
            guard !others.contains(where: { !$0.intersection(moved).isEmpty }) else { return }
            var draft = self
            draft.positions[id]?.frame = moved
            guard let origin = draft.positions[main]?.frame.origin else { return }
            for key in roots {
                draft.positions[key]?.frame.origin.x -= origin.x
                draft.positions[key]?.frame.origin.y -= origin.y
            }
            guard draft.isConnected else { return }
            best = (distance, draft)
        }
        for neighbor in others {
            for y in candidates(proposed.y, neighbor.minY, neighbor.height, rect.height) {
                consider(CGPoint(x: neighbor.minX - rect.width, y: y))
                consider(CGPoint(x: neighbor.maxX, y: y))
            }
            for x in candidates(proposed.x, neighbor.minX, neighbor.width, rect.width) {
                consider(CGPoint(x: x, y: neighbor.minY - rect.height))
                consider(CGPoint(x: x, y: neighbor.maxY))
            }
        }
        return best?.layout
    }

    /// Positive shared edges let the cursor cross. Corner-only contact, gaps
    /// and overlapping desktops cannot form a safe arrangement draft.
    var isConnected: Bool {
        guard positions[main]?.frame.origin == .zero else { return false }
        var reached: Set<ID> = [main]
        let ids = roots
        var adjacent = [ID: Set<ID>]()
        for id in ids {
            guard let a = positions[id]?.frame, Int32(exactly: a.minX) != nil,
                  Int32(exactly: a.minY) != nil, !a.isEmpty else { return false }
            for peer in ids where peer.number > id.number {
                guard let b = positions[peer]?.frame, a.intersection(b).isEmpty else { return false }
                let sharedX = min(a.maxX, b.maxX) - max(a.minX, b.minX)
                let sharedY = min(a.maxY, b.maxY) - max(a.minY, b.minY)
                if (sharedX == 0 && sharedY > 0) || (sharedY == 0 && sharedX > 0) {
                    adjacent[id, default: []].insert(peer)
                    adjacent[peer, default: []].insert(id)
                }
            }
        }
        var queue = [main]
        while let id = queue.popLast() {
            for peer in adjacent[id] ?? [] where reached.insert(peer).inserted { queue.append(peer) }
        }
        return reached.count == ids.count
    }

    func rearranging(to draft: Self) -> DisplayRoleChange? {
        guard matchesRoles(draft), !matchesFrames(draft), draft.isConnected,
              roots.allSatisfy({ positions[$0]?.frame.size == draft.positions[$0]?.frame.size }) else { return nil }
        return DisplayRoleChange(id: main, role: .main, title: "Display positions", before: self, target: draft,
                                 explanation: "The pointer will cross at the shared edges.")
    }

    /// Rebase the existing desktop around the new main display. Never issue
    /// an origin command for a mirror follower, which would detach it.
    func setting(_ role: DisplayRole, for id: ID, alternateMain: ID?) -> Self? {
        guard var node = positions[id], role != self.role(of: id) else { return nil }
        var result = self
        switch role {
        case .main, .extended:
            if node.source != nil {
                // While mirrored the monitor has no independent origin.
                // Place it beside the rightmost desktop until macOS negotiates its size.
                guard let edge = positions.values.filter({ $0.source == nil }).max(by: { $0.frame.maxX < $1.frame.maxX })
                else { return nil }
                node.source = nil
                node.frame.origin = CGPoint(x: edge.frame.maxX, y: edge.frame.minY)
                result.positions[id] = node
            }
            if role == .main { result.main = id }
            else if id == main {
                guard let alternateMain, alternateMain != id, roots.contains(alternateMain) else { return nil }
                result.main = alternateMain
            }
        case .mirror(let source):
            guard id != source, roots.contains(source),
                  !positions.values.contains(where: { $0.source == id.number }) else { return nil }
            result.positions[id]?.source = source.number
            if id == main { result.main = source }
        }
        guard let anchor = result.positions[result.main]?.frame.origin else { return nil }
        for key in positions.keys {
            guard var location = result.positions[key] else { return nil }
            location.main = key == result.main
            location.frame.origin.x -= anchor.x
            location.frame.origin.y -= anchor.y
            if location.source == nil && (Int32(exactly: location.frame.minX) == nil ||
                                           Int32(exactly: location.frame.minY) == nil) { return nil }
            result.positions[key] = location
        }
        return result
    }

    enum Command: Equatable {
        case mirror(UInt32, UInt32)
        case origin(UInt32, Int32, Int32)
    }

    func commands(from old: Self) throws -> [Command] {
        guard old.positions.keys == positions.keys else { throw DisplayFailure.changed }
        let ordered = positions.keys.sorted { $0.number < $1.number }
        var result = [Command]()
        for id in ordered where old.positions[id]?.source != nil && old.positions[id]?.source != positions[id]?.source {
            result.append(.mirror(id.number, kCGNullDirectDisplay))
        }
        // Specify the new main first and translate all independent displays by
        // the same amount. Leave unchanged coordinates to the window server.
        for id in [main] + ordered.filter({ $0 != main }) {
            guard let next = positions[id], let previous = old.positions[id], next.source == nil,
                  old.main != main || previous.source != nil || previous.frame.origin != next.frame.origin else { continue }
            guard let x = Int32(exactly: next.frame.minX), let y = Int32(exactly: next.frame.minY) else {
                throw DisplayFailure.changed
            }
            result.append(.origin(id.number, x, y))
        }
        for id in ordered {
            if let source = positions[id]?.source, source != old.positions[id]?.source {
                result.append(.mirror(id.number, source))
            }
        }
        return result
    }
}

struct DisplayRoleChange {
    let id: Display.Identity
    let role: DisplayRole
    let title: String
    let before: DisplayLayout
    let target: DisplayLayout
    let explanation: String
    var positionsOnly: Bool { before.matchesRoles(target) }
    func reached(_ expected: DisplayLayout, actual: DisplayLayout) -> Bool {
        positionsOnly ? expected.matchesFrames(actual) : expected.matchesRoles(actual)
    }
}

struct DisplayRoleMenu {
    let layout: DisplayLayout
    let id: Display.Identity
    let current: DisplayRole
    let choices: [DisplayRole]
    private let names: [Display.Identity: String]
    private let alternate: Display.Identity?

    init?(_ displays: [Display], for id: Display.Identity) {
        guard let layout = DisplayLayout(displays), layout.positions.count > 1,
              let current = layout.role(of: id) else { return nil }
        let participants = displays.filter { layout.positions[$0.id] != nil }.sorted {
            if $0.builtIn != $1.builtIn { return $0.builtIn }
            return $0.id.number < $1.id.number
        }
        var names = [Display.Identity: String]()
        for screen in participants {
            let duplicates = participants.filter { $0.name == screen.name && !$0.builtIn }
            var name = screen.builtIn ? "Built-in Display" : screen.name
            if !screen.builtIn, duplicates.count > 1, let index = duplicates.firstIndex(where: { $0.id == screen.id }) {
                name += " (\(index + 1))"
            }
            names[screen.id] = name
        }
        let sources = participants.map(\.id).filter { $0 != id && layout.roots.contains($0) }
        let alternate = sources.first
        self.layout = layout
        self.id = id
        self.current = current
        self.names = names
        self.alternate = alternate
        choices = ([DisplayRole.main, .extended] + sources.map(DisplayRole.mirror)).filter {
            $0 == current || layout.setting($0, for: id, alternateMain: alternate) != nil
        }
    }

    func title(_ role: DisplayRole) -> String {
        switch role {
        case .main: return "Main display"
        case .extended: return "Extended display"
        case .mirror(let source): return "Mirror for " + (names[source] ?? "Display")
        }
    }

    func change(to role: DisplayRole) -> DisplayRoleChange? {
        guard choices.contains(role), let target = layout.setting(role, for: id, alternateMain: alternate) else { return nil }
        let explanation: String
        switch role {
        case .mirror:
            explanation = "Both displays will show the same desktop, including open windows."
        case .main:
            explanation = "This display will become the main desktop."
        case .extended:
            explanation = current == .main ? (names[target.main] ?? "Another display") + " will become the main display." :
                "This display will have its own desktop."
        }
        return DisplayRoleChange(id: id, role: role, title: title(role), before: layout, target: target, explanation: explanation)
    }
}

extension MacDisplays {
    func arrange(_ target: DisplayLayout, expecting previous: DisplayLayout) throws {
        let commands = try target.commands(from: previous)
        guard !commands.isEmpty, !previous.positions.keys.contains(where: \.simulated),
              try DisplayLayout(scan()) == previous else { throw DisplayFailure.changed }
        var request: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&request) == .success, let config = request else {
            throw DisplayFailure.rejected
        }
        var completed = false
        defer { if !completed { CGCancelDisplayConfiguration(config) } }
        for id in previous.positions.keys {
            guard CGDisplayIsOnline(id.number) != 0, Display.Identity.live(id.number) == id,
                  DisplayPlacement.read(id.number) == previous.positions[id] else { throw DisplayFailure.changed }
        }
        for command in commands {
            let result: CGError
            switch command {
            case .mirror(let number, let source):
                result = CGConfigureDisplayMirrorOfDisplay(config, number, source)
            case .origin(let number, let x, let y):
                result = CGConfigureDisplayOrigin(config, number, x, y)
            }
            guard result == .success else { throw DisplayFailure.rejected }
        }
        // kCGConfigureForAppOnly is a zero-valued option. A rejected Complete
        // consumes the configuration as well, so don't cancel it twice.
        completed = true
        guard CGCompleteDisplayConfiguration(config, CGConfigureOption(rawValue: 0)) == .success else {
            throw DisplayFailure.rejected
        }
    }
}

/// macOS can resize a desktop when it joins a mirror. Hold on to the actual
/// resulting frame for the countdown so we never undo a later rearrangement.
struct DisplayRolePreview {
    let change: DisplayRoleChange
    let observed: DisplayLayout
}

@MainActor
struct DisplayRoleTransaction {
    let service: DisplayService
    let change: DisplayRoleChange
    let delay: Duration

    private func settled(_ expected: DisplayLayout) async -> DisplayLayout? {
        for attempt in 0..<4 {
            if !change.id.simulated && delay != .zero && (attempt > 0 || change.before.main != change.target.main ||
                                                           change.before.roots.count != change.target.roots.count) {
                try? await Task.sleep(for: delay)
            }
            if let screens = try? service.scan(), let actual = DisplayLayout(screens), change.reached(expected, actual: actual) {
                return actual
            }
        }
        return nil
    }

    func apply() async throws -> DisplayRolePreview {
        guard try DisplayLayout(service.scan()) == change.before else { throw DisplayFailure.changed }
        do {
            try service.arrange(change.target, expecting: change.before)
        } catch {
            // A driver can report failure after committing an arrangement.
            // Only restore if the new roles are exactly the ones we requested.
            if let screens = try? service.scan(), let current = DisplayLayout(screens), change.reached(change.target, actual: current) {
                guard await restore(from: current) else { throw ArrangementFailure.unconfirmed }
            }
            throw error
        }
        guard let observed = await settled(change.target) else { throw ArrangementFailure.unconfirmed }
        return DisplayRolePreview(change: change, observed: observed)
    }

    func restore(from observed: DisplayLayout) async -> Bool {
        do {
            guard let actual = try DisplayLayout(service.scan()) else { return false }
            if actual == change.before { return true }
            guard actual == observed, change.reached(change.target, actual: observed) else { return false }
            try service.arrange(change.before, expecting: actual)
            guard let back = await settled(change.before) else { return false }
            return change.before.roots.allSatisfy { back.positions[$0]?.frame == change.before.positions[$0]?.frame }
        } catch { return false }
    }
}

enum ArrangementFailure: LocalizedError {
    case unconfirmed
    var errorDescription: String? {
        "Couldn’t confirm the display arrangement. Check Displays in System Settings."
    }
}

struct DisplayRolePicker: View {
    @ObservedObject var store: DisplayStore
    let menu: DisplayRoleMenu

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Use as")
                Spacer(minLength: 10)
                Picker("Use as", selection: Binding(
                    get: { store.pendingRole?.role ?? menu.current },
                    set: { store.stageRole($0, on: menu.id) }
                )) {
                    ForEach(menu.choices, id: \.self) { role in
                        Text(menu.title(role)).tag(role)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 285, alignment: .trailing)
                .disabled(menu.choices.count < 2 || store.hasModeEdits)
                .help("Choose whether this is the main display, an extension, or a mirror.")
                .accessibilityIdentifier("display-role")
            }
            if let change = store.pendingRole {
                Text(change.explanation)
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if store.hasModeEdits {
                Text("Apply or revert the output settings before changing Use as.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
