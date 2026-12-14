import CoreGraphics
import SwiftUI

/// Mirroring shares one desktop. Only touch a separate, enumerated connection
/// mode on the receiving external monitor. No CG desktop or mirror-set writes.
extension NativeOutput {
    static func attachMirror(to display: inout Display, source: Display.Identity) {
        let id = display.id
        guard !id.simulated, !source.simulated, display.mirrored, !display.builtIn,
              Display.Identity.live(id.number) == id, Display.Identity.live(source.number) == source,
              let snapshot = MDLinkSnapshot.readMirror(id.number, source: source.number),
              Display.Identity.live(id.number) == id, Display.Identity.live(source.number) == source else { return }
        var link = display.link ?? DisplayLink()
        link.physical = PhysicalModes(current: snapshot.current, modes: snapshot.modes, writable: snapshot.writable)
        link.currentRange = SystemSignal.videoRange(snapshot.current)
        link.reportedRanges = Set(snapshot.modes.compactMap(SystemSignal.videoRange))
        if link.now == nil { link.now = link.physical?.active.timing }
        display.link = link
    }
}

extension MacDisplays {
    func setMirrorSignal(_ signal: SystemSignal, on id: Display.Identity, source: Display.Identity,
                         expecting previous: SystemSignal) throws {
        func valid() -> Bool {
            !id.simulated && !source.simulated && id.number != source.number &&
            CGDisplayMirrorsDisplay(id.number) == source.number &&
            Display.Identity.live(id.number) == id && Display.Identity.live(source.number) == source
        }
        guard valid(), signal != previous, signal.hasSameTransport(as: previous),
              let snap = MDLinkSnapshot.readMirror(id.number, source: source.number),
              let modes = PhysicalModes(current: snap.current, modes: snap.modes, writable: snap.writable),
              modes.writable, modes.active == previous, modes.options.contains(signal),
              let index = snap.modes.firstIndex(where: { SystemSignal($0, allowDolby: true) == signal }),
              valid() else { throw DisplayFailure.changed }
        guard snap.requestPhysical(UInt(index)) else { throw DisplayFailure.rejected }
    }
}

struct MirrorSource: Equatable {
    let id: Display.Identity
    let desktop: Mode
    let resolution: OutputSize
    let signal: SystemSignal?
    let timing: SignalTiming?
    let connection: DisplayLink.Connection?

    init?(_ display: Display) {
        guard display.mirrored, !display.inactive, display.placement?.source == nil,
              let current = display.current, current.valid else { return nil }
        let physical = display.link?.physical?.active
        let timing = display.link?.now
        if display.builtIn {
            guard let size = display.panelPixels else { return nil }
            resolution = size
        } else if let physical {
            guard timing.map(physical.matches) != false else { return nil }
            resolution = physical.resolution
        } else if let timing {
            resolution = OutputSize(width: timing.width, height: timing.height)
        } else { return nil } // The backing buffer can be much larger than the actual output.
        id = display.id
        desktop = current
        signal = physical
        self.timing = timing
        connection = display.link?.connection
    }
}

struct MirrorOutputOptions {
    let id: Display.Identity
    let layout: DisplayLayout
    let source: MirrorSource
    let name: String
    let connection: DisplayLink.Connection
    let active: SystemSignal
    let targets: [SystemSignal]

    init?(_ displays: [Display], for id: Display.Identity) {
        guard let layout = DisplayLayout(displays), case .mirror(let root) = layout.role(of: id),
              let sourceDisplay = displays.first(where: { $0.id == root }), let source = MirrorSource(sourceDisplay),
              let receiver = displays.first(where: { $0.id == id }), !receiver.builtIn, receiver.mirrored,
              let link = receiver.link, let list = link.physical, list.writable, link.reports(list.active),
              link.now.map(list.active.matches) != false,
              !list.active.dolby || link.advertised?.dolbyConfiguration == true else { return nil }
        self.layout = layout
        self.source = source
        self.name = sourceDisplay.builtIn ? "Built-in Display" : sourceDisplay.name
        self.id = id
        self.connection = link.connection
        self.active = list.active
        // A larger current signal can always be restored after a preview, but
        // is never offered as a new output that exceeds the source pixels.
        let supported = list.options.filter { signal in
            signal.resolution.width <= source.resolution.width &&
            signal.resolution.height <= source.resolution.height &&
            signal.resolution != list.active.resolution &&
            signal.hasSameTransport(as: list.active) && link.reports(signal)
        }
        let groups = Dictionary(grouping: supported, by: \.resolution)
        targets = groups.values.compactMap { modes in
            modes.min { a, b in
                let x = abs(a.refresh - list.active.refresh), y = abs(b.refresh - list.active.refresh)
                if x != y { return x < y }
                if a.refresh != b.refresh { return a.refresh > b.refresh }
                return a.format.id < b.format.id
            }
        }.sorted {
            if $0.resolution.area == $1.resolution.area { return $0.width > $1.width }
            return $0.resolution.area > $1.resolution.area
        }
    }
}

struct MirrorOutputChange {
    let id: Display.Identity
    let source: MirrorSource
    let connection: DisplayLink.Connection
    let layout: DisplayLayout
    let previous: SystemSignal
    let proposed: SystemSignal

    init?(_ menu: MirrorOutputOptions, target: SystemSignal) {
        guard menu.targets.contains(target) else { return nil }
        id = menu.id
        source = menu.source
        connection = menu.connection
        layout = menu.layout
        previous = menu.active
        proposed = target
    }

    func current(_ displays: [Display]) -> SystemSignal? {
        guard let graph = DisplayLayout(displays), graph.matchesFrames(layout),
              let parent = displays.first(where: { $0.id == source.id }), MirrorSource(parent) == source,
              let output = displays.first(where: { $0.id == id }), !output.builtIn, output.mirrored,
              let link = output.link, link.connection == connection,
              let list = link.physical, list.writable, list.options.contains(previous),
              link.now.map(list.active.matches) != false, link.reports(list.active),
              !list.active.dolby || link.advertised?.dolbyConfiguration == true else { return nil }
        return list.active
    }

    func valid(_ displays: [Display]) -> Bool {
        current(displays) == previous && MirrorOutputOptions(displays, for: id)?.targets.contains(proposed) == true
    }
}

@MainActor
struct MirrorTransaction {
    let service: DisplayService
    let change: MirrorOutputChange
    let delay: Duration

    private func verify(_ target: SystemSignal) async -> Bool {
        // Allow macOS to re-establish the physical link before checking it.
        for _ in 0..<4 {
            if !change.id.simulated && delay != .zero { try? await Task.sleep(for: delay) }
            if let screens = try? service.scan(), change.current(screens) == target { return true }
        }
        return false
    }

    enum Result { case verified, failed(restored: Bool) }

    func apply() async -> Result {
        guard let before = try? service.scan(), change.valid(before) else { return .failed(restored: false) }
        do {
            try service.setMirrorSignal(change.proposed, on: change.id, source: change.source.id, expecting: change.previous)
            if await verify(change.proposed) { return .verified }
        } catch {
            // A driver may commit before returning an error.
            if !change.id.simulated && delay != .zero { try? await Task.sleep(for: delay) }
        }
        return .failed(restored: await restore())
    }

    func restore() async -> Bool {
        guard let screens = try? service.scan(), let actual = change.current(screens) else { return false }
        if actual == change.previous { return true }
        guard actual == change.proposed else { return false }
        do {
            try service.setMirrorSignal(change.previous, on: change.id, source: change.source.id, expecting: actual)
        } catch { /* Verify the state even when the driver reports an error. */ }
        return await verify(change.previous)
    }
}

struct MirrorOutputControls: View {
    @ObservedObject var store: DisplayStore
    let display: Display
    let options: MirrorOutputOptions

    var body: some View {
        let selected = store.pendingMirror?.proposed ?? options.active
        VStack(alignment: .leading, spacing: 11) {
            LabeledContent("Source", value: options.name + " · " + options.source.resolution.label)
            let picker = Picker("Output resolution", selection: Binding(get: { selected }, set: { store.stageMirror($0, on: display.id) })) {
                Text(options.active.resolution.label).tag(options.active)
                ForEach(options.targets, id: \.self) { target in Text(target.resolution.label).tag(target) }
            }
            .disabled(options.targets.isEmpty || store.pendingRole != nil)
            .accessibilityIdentifier("mirror-output-size")
            OutputPickerRow(wide: selected.variable, resolution: picker,
                            density: ReportedValue(title: "HiDPI", value: "Shared"),
                            rate: ReportedValue(title: "Refresh rate", value: selected.rate.label))
            Text(options.targets.isEmpty
                 ? "No other reversible resolution fits this source and signal format."
                 : "Only this monitor’s signal changes. The source controls the shared desktop and zoom. A different aspect ratio may add black bars.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if selected != options.active && display.link?.needsReview(selected) == true {
                Label("The driver flags this color depth for review.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(15).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 16))
    }
}
