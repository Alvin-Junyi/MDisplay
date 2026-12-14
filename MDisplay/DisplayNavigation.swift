import SwiftUI

/// All navigation surfaces share a single selection and history.
enum DisplayDestination: Hashable {
    case overview, display(Display.Identity), settings
}

/// Only explicit navigation goes into history. Never replay display settings,
/// hardware commands, drafts or a disconnected display's system identifier.
struct DisplayHistory {
    private(set) var past: [DisplayDestination] = []
    private(set) var future: [DisplayDestination] = []

    mutating func visit(from previous: DisplayDestination?) {
        if let previous { past.append(previous) }
        if past.count > 64 { past.removeFirst() }
        future.removeAll()
    }

    mutating func recordTravel(from current: DisplayDestination, forward: Bool) {
        if forward {
            while future.last == current { future.removeLast() }
            _ = future.popLast()
            past.append(current)
        } else {
            while past.last == current { past.removeLast() }
            _ = past.popLast()
            future.append(current)
        }
    }

    mutating func removeDisconnected(_ displays: [Display]) {
        func missing(_ item: DisplayDestination) -> Bool {
            guard case .display(let id) = item else { return false }
            return !displays.contains { $0.id == id }
        }
        past.removeAll(where: missing)
        future.removeAll(where: missing)
    }
}

extension DisplayStore {
    var destination: DisplayDestination? {
        if showingSettings { return .settings }
        if overview { return .overview }
        return selection.map(DisplayDestination.display)
    }

    var canNavigate: Bool { !locked && arrangementSession == nil }

    private func historyTarget(forward: Bool) -> DisplayDestination? {
        guard canNavigate, let destination else { return nil }
        let stack = forward ? navigationHistory.future : navigationHistory.past
        if let previous = stack.last(where: { $0 != destination }) { return previous }
        // A menu-bar deep link may be the very first page.
        return !forward && destination != .overview && navigationHistory.future.isEmpty ? .overview : nil
    }

    var canGoBack: Bool { historyTarget(forward: false) != nil }
    var canGoForward: Bool { historyTarget(forward: true) != nil }

    func travel(forward: Bool) {
        guard let current = destination, let target = historyTarget(forward: forward) else { return }
        navigationHistory.recordTravel(from: current, forward: forward)
        presentDestination(target)
    }

    func navigate(to target: DisplayDestination?) {
        guard canNavigate, let target, target != destination else { return }
        if case .display(let id) = target, !displays.contains(where: { $0.id == id }) { return }
        navigationHistory.visit(from: destination)
        presentDestination(target)
    }

    private func presentDestination(_ target: DisplayDestination) {
        switch target {
        case .overview: showOverview()
        case .settings: showSettings()
        case .display(let id): select(id, preservingEdits: true)
        }
    }
}

extension MacProfile {
    var overviewSymbol: String {
        switch body {
        case .mini, .miniWide: "macmini"
        case .studio: "macstudio"
        case .tower: "macpro.gen3"
        case .rack: "macpro.gen3.server"
        case .iMac: "desktopcomputer"
        case .notebook, .touchBar, .air, .neo, .unknown: "rectangle.connected.to.line.below"
        }
    }
}

/// Keep navigation available even if the whole sidebar is collapsed.
struct DisplayToolbarNavigation: View {
    @ObservedObject var store: DisplayStore

    var body: some View {
        Menu {
            destination(.overview, "Overview", store.computer.overviewSymbol)
            if !store.displays.isEmpty {
                Divider()
                ForEach(store.displays) { display in
                    destination(.display(display.id), display.navigationName(in: store.displays),
                                display.symbol(on: store.computer))
                }
            }
            Divider()
            destination(.settings, "Settings", "gearshape")
        } label: {
            Label("Go To", systemImage: "list.bullet").labelStyle(.titleAndIcon)
        }
        .fixedSize()
        .disabled(!store.canNavigate)
        .help("Go to Overview, a display or Settings")
        .accessibilityIdentifier("go-to-destination")
    }

    private func destination(_ item: DisplayDestination, _ name: String, _ symbol: String) -> some View {
        Button { store.navigate(to: item) } label: {
            Label(name, systemImage: store.destination == item ? "checkmark" : symbol)
        }
    }
}

extension Display {
    /// Use the same numbering as Arrange, without exposing a system display ID.
    func navigationName(in screens: [Display]) -> String {
        let matches = screens.filter { $0.name == name && $0.builtIn == builtIn }.sorted { $0.id.number < $1.id.number }
        guard matches.count > 1, let index = matches.firstIndex(where: { $0.id == id }) else { return name }
        return name + " (\(index + 1))"
    }

    func navigationSummary(on mac: MacProfile) -> String? {
        if mirrored { return "Mirrored" }
        if inactive { return "Inactive" }
        if builtIn, let current {
            return panelRate(current, mac: mac)
        }
        if let adaptiveRate { return adaptiveRate.label }
        return link?.now?.short ?? current?.rate
    }

    func symbol(on mac: MacProfile) -> String {
        guard builtIn else { return "display" }
        return mac.body == .iMac ? "desktopcomputer" : "laptopcomputer"
    }
}

/// Keep the system split view and its sidebar controls. A sidebar-style List
/// can lose its label colors inside a non-key macOS window. Resolve label
/// opacity explicitly to avoid vibrant black ink on an inactive dark sidebar.
struct DisplayNavigation: View {
    @ObservedObject var store: DisplayStore
    @FocusState private var focus: DisplayDestination?

    private var destinations: [DisplayDestination] {
        [.overview] + store.displays.map { .display($0.id) } + [.settings]
    }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    row(.overview, title: "Overview", symbol: store.computer.overviewSymbol)
                    Text("Displays")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.supporting)
                        .padding(.leading, 10).padding(.top, 15).padding(.bottom, 1)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(store.displays) { screen in
                        row(.display(screen.id), title: screen.navigationName(in: store.displays),
                            symbol: screen.symbol(on: store.computer),
                            detail: screen.navigationSummary(on: store.computer))
                    }
                    if store.displays.isEmpty {
                        Text("No displays detected").font(.callout).foregroundStyle(.supporting)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                    }
                    Rectangle().fill(Color.primary.opacity(0.14)).frame(height: 1)
                        .padding(.horizontal, 10).padding(.vertical, 10)
                    row(.settings, title: "Settings", symbol: "gearshape")
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: store.destination) { _, next in
                if let next { scroll.scrollTo(next) }
            }
        }
        .disabled(!store.canNavigate)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Display navigation")
    }

    private func row(_ destination: DisplayDestination, title: String, symbol: String,
                     detail: String? = nil) -> some View {
        NavigationRow(title: title, symbol: symbol, detail: detail, active: store.destination == destination) {
            store.navigate(to: destination)
        }
        .id(destination)
        .focused($focus, equals: destination)
        .onMoveCommand { direction in
            guard store.canNavigate, direction == .up || direction == .down,
                  let current = destinations.firstIndex(of: destination) else { return }
            let next = current + (direction == .up ? -1 : 1)
            guard destinations.indices.contains(next) else { return }
            let target = destinations[next]
            focus = target
            store.navigate(to: target)
        }
    }
}

private struct NavigationRow: View {
    @Environment(\.controlActiveState) private var windowState
    @Environment(\.colorScheme) private var scheme

    private var symbolColor: Color {
        guard windowState == .inactive else { return .accentColor }
        // Inactive sidebars can apply vibrancy twice to secondary symbols.
        return (scheme == .dark ? Color.white : Color.black).opacity(0.74)
    }

    let title: String
    let symbol: String
    let detail: String?
    let active: Bool
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.title3).frame(width: 16)
                    .symbolRenderingMode(.monochrome).foregroundStyle(symbolColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(active ? .semibold : .regular)).foregroundStyle(Color.primary.opacity(0.96))
                        .lineLimit(2).truncationMode(.middle)
                    if let detail {
                        Text(detail).monospacedDigit().font(.subheadline).foregroundStyle(.supporting)
                            .lineLimit(2)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if active && differentiate { Image(systemName: "checkmark").font(.headline) }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .background {
                let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
                if active {
                    shape.fill(Color.primary.opacity(windowState == .inactive ? 0.055 : 0.10))
                    if contrast == .increased { shape.strokeBorder(Color.primary, lineWidth: 1.5) }
                } else if hovered {
                    shape.fill(.primary.opacity(0.07))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityValue(detail ?? "")
        .accessibilityAddTraits(active ? [.isSelected] : [])
    }
}
