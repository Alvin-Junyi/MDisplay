import SwiftUI

/// Compare complete physical modes. A scaled desktop, a cable label and the
/// rate the user happens to be running cannot establish a connection limit.
struct ConnectionLimit: Equatable {
    enum Kind { case resolution, refreshRate }
    let kind: Kind
    let advertised: SignalTiming
    let offered: SignalTiming

    var title: String {
        switch kind {
        case .resolution: "Lower resolution on this connection"
        case .refreshRate: "Lower refresh rate on this connection"
        }
    }

    var guidance: String {
        "Check the Mac’s port, the cable and the display input. If you use a dock or adapter, try a direct connection."
    }

    var summary: String {
        "\(title). The display reports \(advertised.label). macOS offers up to \(offered.label) here. \(guidance)"
    }
}

private extension SignalTiming {
    var validTiming: Bool {
        (1...65535).contains(width) && (1...65535).contains(height) && (1...2000).contains(hz)
    }
    var dimensions: OutputSize { OutputSize(width: width, height: height) }

    func faster(than other: Self) -> Bool {
        // Fractional video rates and whole-number labels can describe the same mode.
        hz - other.hz > max(0.5, hz * 0.0011)
    }
}

extension DisplayLink {
    var advertisedTiming: SignalTiming? { advertised?.highTiming ?? fallbackTiming }

    /// Drivers can expose more timings through one API than the other. A
    /// single QuartzCore timing with many color formats isn't a mode list.
    private var offeredTimings: [SignalTiming] {
        var rows = timings.filter(\.validTiming)
        if let maximum, maximum.validTiming { rows.append(maximum) }
        if let physical, physical.writable {
            let distinct = Set(physical.options.lazy.map(\.timing).filter(\.validTiming))
            if distinct.count > 1 { rows.append(contentsOf: distinct) }
        }
        return rows
    }

    private func highest(_ rows: [SignalTiming]) -> SignalTiming? {
        rows.max {
            if $0.area != $1.area { return $0.area < $1.area }
            if $0.hz != $1.hz { return $0.hz < $1.hz }
            return $0.width < $1.width
        }
    }

    var reportedMaximum: SignalTiming? { highest(offeredTimings) }

    var connectionLimit: ConnectionLimit? {
        guard let high = advertisedTiming, high.validTiming else { return nil }
        let offered = offeredTimings
        let size = high.dimensions
        let active = [now, physical?.active.timing].compactMap { $0 }.filter(\.validTiming)
        let matching = offered.filter { $0.dimensions == size }
        if let rate = matching.max(by: { $0.hz < $1.hz }) {
            guard high.faster(than: rate),
                  !active.contains(where: { $0.dimensions == size && $0.faster(than: rate) }) else { return nil }
            return ConnectionLimit(kind: .refreshRate, advertised: high, offered: rate)
        }
        // Don't rank an ultrawide against a taller mode by pixel count alone.
        guard let best = highest(offered),
              size.width >= best.dimensions.width, size.height >= best.dimensions.height,
              high.area > best.area, !active.contains(where: { $0.area > best.area }) else { return nil }
        return ConnectionLimit(kind: .resolution, advertised: high, offered: best)
    }
}

extension Display {
    /// Mirroring and sleep can restrict the system mode list independently
    /// of the physical connection. Avoid drawing conclusions in those states.
    var connectionLimit: ConnectionLimit? { canConfigure ? link?.connectionLimit : nil }
}

struct ConnectionLimitDetails: View {
    let limit: ConnectionLimit

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label {
                Text(limit.title)
            } icon: {
                Image(systemName: "info.circle").foregroundStyle(Color.accentColor)
            }.font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 5) {
                GridRow {
                    Text("Display reports").foregroundStyle(.secondary)
                    Text(limit.advertised.label).monospacedDigit()
                }
                GridRow {
                    Text("macOS offers").foregroundStyle(.secondary)
                    Text(limit.offered.label).monospacedDigit()
                }
            }
            Text(limit.guidance).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(limit.summary)
        .accessibilityIdentifier("link-limit-explanation")
    }
}
