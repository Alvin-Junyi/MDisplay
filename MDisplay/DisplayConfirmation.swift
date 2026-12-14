import SwiftUI

/// An inactive page never substitutes a recommendation for an edit.
struct EditActionBar: View {
    @ObservedObject var store: DisplayStore
    let display: Display

    private var changed: Bool { store.hasOutputEdits }
    private var canApply: Bool {
        changed && !store.locked && !store.levels.isSliding &&
            !store.keys.adjusting && (store.pendingRole != nil || store.pendingPanel != nil ||
                                     store.pendingMirror != nil || display.restriction == nil)
    }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Preview changes for 15 seconds").font(.headline)
                Text("The display may briefly go dark.")
                    .font(.callout).foregroundStyle(.supporting)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Revert") { store.discardEdits() }
                .buttonStyle(.bordered)
                .disabled(!changed || store.locked)
                .keyboardShortcut(.cancelAction)
                .help("Discard edits and show the current settings")
                .accessibilityIdentifier("discard-display-edits")
            Button("Apply") {
                Task { await store.applyEdits(on: display.id) }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!canApply)
            .help("Try these settings for 15 seconds")
            .accessibilityIdentifier("apply-display-edits")
        }
        .controlSize(.large)
    }
}

/// The same deadline controls the sheet, menu bar and automatic rollback.
struct DisplayConfirmation: View {
    @ObservedObject var store: DisplayStore

    var body: some View {
        if let pending = store.preview {
            let remaining = store.seconds == 1 ? "1 second" : "\(store.seconds) seconds"
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 15) {
                    ZStack {
                        Circle().stroke(.secondary.opacity(0.18), lineWidth: 4)
                        Circle().trim(from: 0, to: CGFloat(store.seconds) / 15)
                            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Text("\(store.seconds)").font(.system(.title, design: .rounded, weight: .semibold))
                            .monospacedDigit()
                    }
                    .frame(width: 54, height: 54)
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Keep these display settings?")
                            .font(.title3.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("display-confirmation")
                        Text(store.confirmed
                             ? "Unless you choose Keep, MDisplay will try to restore the previous settings in \(remaining)."
                             : "Checking the display. MDisplay will try to restore the previous settings in \(remaining).")
                            .font(.callout).foregroundStyle(.supporting).monospacedDigit()
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 7) {
                    if let screen = store.selected, screen.id == pending.id {
                        Label(screen.navigationName(in: store.displays), systemImage: screen.symbol(on: store.computer))
                            .font(.headline).lineLimit(2)
                    }
                    Text(pending.summary)
                        .monospacedDigit().lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .displayGroup()
                HStack(spacing: 12) {
                    Button { store.revert() } label: {
                        Text("Revert").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered).keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("revert-display-preview")
                    Button { store.keep() } label: {
                        Text("Keep").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!store.confirmed || store.seconds <= 0)
                    .accessibilityIdentifier("keep-display-preview")
                }
                .controlSize(.large)
            }
            .padding(22)
            .frame(width: 410)
        }
    }
}

extension DisplayStore.Preview {
    var summary: String {
        switch change {
        case .desktop(_, let mode): return mode.summary
        case .output(let change): return change.summary
        case .mirror(let change): return change.proposed.timing.label + "\n" + change.proposed.format.label
        case .role(let preview): return preview.change.positionsOnly ? "New display positions" : "Use as · " + preview.change.title
        case .panel(let panel): return panel.summary
        case .combined(let pair): return (pair.desktop?.summary ?? pair.mode.summary) + "\n" + pair.signal.label
        case .format(let change): return change.proposed.label
        case .hdr(let old): return old ? "HDR off" : "HDR on"
        }
    }
}
