import UIKit

/// Haptic feedback for review actions.
///
/// Generators are created per call rather than cached: a long-lived
/// `UIImpactFeedbackGenerator` keeps the Taptic Engine warm and measurably drains
/// battery, which is not a trade worth making for a tap that happens a few times a minute.
@MainActor
public enum Haptics {
    /// Set from `StudyPreferences.hapticsEnabled` so a single flag silences everything.
    public static var isEnabled = true

    /// Rating a card.
    public static func tap() {
        guard isEnabled else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    /// Revealing an answer.
    public static func reveal() {
        guard isEnabled else { return }
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
    }

    /// Finishing a session, or hitting the daily goal.
    public static func success() {
        guard isEnabled else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    /// A failed action — never for rating a flip card `Again` in classic style. Guided sets
    /// (1.1) use it for a wrong answer, as docs/STUDY-LOOP-1.1.md §4 asks: an adult learner wants
    /// to feel the miss, and the word panel that follows does the teaching.
    public static func error() {
        guard isEnabled else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }
}
