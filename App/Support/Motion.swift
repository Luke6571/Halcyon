import SwiftUI

/// Short, non-blocking animations that turn into nothing (or a plain fade) with Reduce Motion on.
enum Motion {
    static let quick = Animation.snappy(duration: 0.25)
}

extension View {
    /// Animates changes of `value` with `Motion.quick`; no animation with Reduce Motion.
    func motion<V: Equatable>(_ value: V) -> some View { modifier(MotionModifier(value: value)) }

    /// Numbers in this text roll when they change.
    func rollingNumbers<V: Equatable>(_ value: V) -> some View {
        contentTransition(.numericText()).motion(value)
    }

    /// Fades and scales in from 96% when the view appears (a fade only with Reduce Motion).
    func entrance() -> some View { modifier(EntranceModifier()) }
}

private struct MotionModifier<V: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let value: V

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : Motion.quick, value: value)
    }
}

private struct EntranceModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(shown || reduceMotion ? 1 : 0.96)
            .opacity(shown ? 1 : 0)
            .onAppear {
                withAnimation(reduceMotion ? .linear(duration: 0.12) : .snappy(duration: 0.2)) { shown = true }
            }
    }
}
