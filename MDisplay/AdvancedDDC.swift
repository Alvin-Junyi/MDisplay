import SwiftUI

/// A deliberately small MCCS allowlist. Power, source selection, resets,
/// vendor commands, momentary commands and unknown controls are never sent.
enum MonitorFeature: UInt8, CaseIterable, Identifiable {
    case contrast = 0x12, sharpness = 0x87, saturation = 0x8A
    case red = 0x16, green = 0x18, blue = 0x1A, volume = 0x62

    var id: UInt8 { rawValue }
    var title: String {
        switch self {
        case .contrast: return "Contrast"
        case .sharpness: return "Sharpness"
        case .saturation: return "Saturation"
        case .red: return "Red gain"
        case .green: return "Green gain"
        case .blue: return "Blue gain"
        case .volume: return "Speaker volume"
        }
    }
    func valid(current: UInt16, maximum: UInt16) -> Bool {
        // Reject momentary/sentinel replies and reserved volume values.
        guard maximum > 1, maximum < UInt16.max, current <= maximum else { return false }
        return self != .volume || maximum < 0xFE
    }
}

struct MonitorReading: Identifiable, Equatable {
    let display: Display.Identity
    let port: UInt64
    let feature: MonitorFeature
    let level: Backlight
    var id: MonitorFeature { feature }
}

enum MonitorError: LocalizedError {
    case changed, unavailable, unconfirmed
    var errorDescription: String? {
        switch self {
        case .changed: return "The monitor or its controls changed. Check again before adjusting."
        case .unavailable: return "No additional controls responded. Check DDC/CI in the monitor’s menu and try a direct cable."
        case .unconfirmed: return "The monitor didn’t confirm the change. Check the current value on the monitor."
        }
    }
}

protocol MonitorControlDriver: Sendable {
    func discover(_ id: Display.Identity) async throws -> [MonitorReading]
    func adjust(_ target: UInt16, expecting previous: MonitorReading) async throws -> MonitorReading
}

struct AdvancedDDC: View {
    @ObservedObject var store: DisplayStore
    let display: Display
    @State private var expanded = false
    @State private var readings = [MonitorReading]()
    @State private var undo = [MonitorFeature: UInt16]()
    @State private var checking = false
    @State private var editing: MonitorFeature?
    @State private var issue: String?
    @State private var request = UUID()

    private struct Context: Equatable {
        let id: Display.Identity
        let desktop: Mode?
        let signal: SystemSignal?
        let hdr: Bool
        let token: UUID
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            if expanded {
                VStack(alignment: .leading, spacing: 12) {
                    if display.hdrActive {
                        Text("Picture controls are paused in HDR. Switch to SDR to check the monitor.")
                            .foregroundStyle(.supporting)
                    } else {
                        HStack {
                            if checking {
                                ProgressView().controlSize(.small)
                                Text("Checking monitor controls…")
                            } else {
                                Text(readings.isEmpty ? "Monitor controls" : "Changes apply on release and may persist on the monitor.")
                                    .font(.callout).foregroundStyle(.supporting)
                                Spacer()
                                Button("Check Again") { request = UUID() }.disabled(editing != nil)
                            }
                        }
                        if let issue {
                            Text(issue).foregroundStyle(.supporting).fixedSize(horizontal: false, vertical: true)
                        }
                        ForEach(readings) { reading in
                            MonitorSlider(reading: reading, name: display.name, previous: undo[reading.feature]) {
                                commit($0, reading: reading)
                            }
                        }
                        .disabled(checking || editing != nil)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 12).padding(.bottom, 5)
                .task(id: Context(id: display.id, desktop: display.current, signal: display.link?.physical?.active,
                                  hdr: display.hdrActive, token: request)) {
                    readings = []
                    undo = [:]
                    issue = nil
                    guard !display.hdrActive else { checking = false; return }
                    checking = true
                    do {
                        let found = try await store.detectControls(for: display.id)
                        guard !Task.isCancelled else { return }
                        readings = found
                        if found.isEmpty { issue = MonitorError.unavailable.localizedDescription }
                    } catch {
                        guard !Task.isCancelled else { return }
                        issue = error.localizedDescription
                    }
                    checking = false
                }
            }
        } label: {
            Text("Advanced DDC/CI Settings").font(.headline).contentShape(Rectangle())
                .accessibilityIdentifier("advanced-ddc")
        }
    }

    private func commit(_ target: UInt16, reading: MonitorReading) {
        guard target != reading.level.current, editing == nil, !checking,
              readings.contains(reading), display.id == store.selection else { return }
        editing = reading.feature
        issue = nil
        Task {
            defer { editing = nil }
            do {
                let result = try await store.setControl(target, expecting: reading)
                guard let index = readings.firstIndex(of: reading) else { return }
                readings[index] = result
                undo[reading.feature] = target == undo[reading.feature] ? nil : reading.level.current
            } catch {
                readings = []
                undo = [:]
                issue = error.localizedDescription
            }
        }
    }
}

private struct MonitorSlider: View {
    let reading: MonitorReading
    let name: String
    let previous: UInt16?
    let change: (UInt16) -> Void
    @State private var draft: Double?

    var body: some View {
        HStack(spacing: 9) {
            Text(reading.feature.title).frame(width: 113, alignment: .leading)
            BrightnessSlider(name: name, value: draft ?? reading.level.percent, limits: BrightnessRange(),
                             feature: reading.feature, onDraft: { draft = $0 }) { percent, release in
                if release { change(reading.level.value(at: percent)) }
                return true
            }
            Text("\(reading.level.value(at: draft ?? reading.level.percent)) / \(reading.level.maximum)")
                .monospacedDigit().foregroundStyle(.supporting).frame(minWidth: 69, alignment: .trailing)
            Button("Undo", systemImage: "arrow.uturn.backward") {
                if let previous { change(previous) }
            }.labelStyle(.iconOnly).help("Undo " + reading.feature.title).disabled(previous == nil)
        }
    }
}

#if DEBUG
extension AdvancedDDC {
    init(previewExpanded store: DisplayStore, display: Display) {
        self.init(store: store, display: display)
        _expanded = State(initialValue: true)
    }
}
#endif
