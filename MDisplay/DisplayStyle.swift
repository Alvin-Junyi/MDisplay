import SwiftUI

enum DisplayPaneMetrics {
    static let minimumWidth: CGFloat = 440
}

/// In small labels, the standard secondary style can fall below 4.5:1
/// on a window background. Preserve the system hue and raise its opacity.
struct SupportingTextStyle: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color {
        Color.primary.opacity(environment.colorSchemeContrast == .increased ? 0.95 : 0.74)
    }
}

extension ShapeStyle where Self == SupportingTextStyle {
    static var supporting: Self { Self() }
}

/// A quiet, opaque surface for related settings. Only system navigation
/// and floating controls use material.
private struct DisplayGroupStyle: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    let inset: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(inset)
            .background {
                shape.fill(Color(nsColor: .windowBackgroundColor))
                shape.fill(Color.primary.opacity(0.03))
            }
            .overlay {
                shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.55 : 0),
                                   lineWidth: contrast == .increased ? 1.5 : 1)
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    func displayGroup(inset: CGFloat = 15) -> some View {
        modifier(DisplayGroupStyle(inset: inset))
    }
}

/// Place status beside the affected controls, including when the window
/// is too small to see the bottom of the document.
struct DisplayFeedback: View {
    @ObservedObject var store: DisplayStore

    var body: some View {
        if let busy = store.busy {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(busy).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
        } else if let message = store.message, store.preview == nil {
            HStack(spacing: 10) {
                Image(systemName: "info.circle").foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                Text(message).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button { store.message = nil } label: {
                    Label("Dismiss", systemImage: "xmark.circle.fill")
                        .labelStyle(.iconOnly).foregroundStyle(.supporting)
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Dismiss message")
            }
        }
    }
}
