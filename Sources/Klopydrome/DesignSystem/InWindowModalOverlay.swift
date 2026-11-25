import AppKit
import NavidromeClient
import SwiftUI

struct InWindowModalCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(AMColor.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.35), radius: 30, x: 0, y: 12)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .onTapGesture {
            }
    }
}

extension View {
    func inWindowModalCardStyle() -> some View {
        modifier(InWindowModalCardModifier())
    }
}

struct InWindowModalOverlay<Content: View>: View {
    @Binding var isPresented: Bool
    var alignment: Alignment = .center
    var topPadding: CGFloat = 0
    @ViewBuilder let content: () -> Content

    init(
        isPresented: Binding<Bool>,
        alignment: Alignment = .center,
        topPadding: CGFloat = 0,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self._isPresented = isPresented
        self.alignment = alignment
        self.topPadding = topPadding
        self.content = content
    }

    var body: some View {
        ZStack(alignment: alignment) {
            if isPresented {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        dismiss()
                    }
                    .transition(.opacity)

                content()
                    .inWindowModalCardStyle()
                    .accessibilityAddTraits(.isModal)
                    .padding(.top, topPadding)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .animation(Motion.spring(.snappy(duration: 0.2)), value: isPresented)
        .allowsHitTesting(isPresented)
        .onKeyPress(.escape) {
            guard isPresented else { return .ignored }
            dismiss()
            return .handled
        }
        .background {
            if isPresented {
                Button("") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .opacity(0)
                    .allowsHitTesting(false)
            }
        }
    }

    private func dismiss() {
        withAnimation(Motion.spring(.snappy(duration: 0.2))) {
            isPresented = false
        }
    }
}

extension View {
    func inWindowModal<Content: View>(
        isPresented: Binding<Bool>,
        alignment: Alignment = .center,
        topPadding: CGFloat = 0,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        overlay {
            InWindowModalOverlay(
                isPresented: isPresented,
                alignment: alignment,
                topPadding: topPadding,
                content: content
            )
        }
    }
}
