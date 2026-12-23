import Foundation
import Observation

/// What VocabLoop Plus unlocks, and whether this device has it.
///
/// One lifetime, non-consumable purchase. Since 1.1 every word is free: all three languages'
/// A1–C1 packs introduce new words for everyone, because placement puts many learners at B1 or
/// above and a paywall there would leave them nothing to learn. Studying itself — every card,
/// every review, the daily goal, pronunciation, the set summary, the vocabulary estimate and the
/// band bars — is never behind Plus. Plus sells depth instead: the features in ``PlusFeature``.
/// Anyone who bought Plus for the packs before 1.1 keeps it and gains those features.
public enum PlusCatalog {
    /// App Store Connect product ID. Must match the in-app purchase exactly.
    public static let lifetimeProductID = "com.vocabloop.app.plus.lifetime"

    /// Mochi accessories that are Plus extras (``MochiAccessory`` raw values).
    ///
    /// Only the closet: every level- and achievement-unlocked item stays free, because a child
    /// must never earn something they then cannot wear.
    public static let plusClosetAccessoryIDs: Set<String> = [
        "wizardHat", "halo", "rainbowScarf", "astronautHelmet",
    ]

    /// Mochi body colours that are Plus extras (``MochiBodyColor`` raw values).
    public static let plusClosetColorIDs: Set<String> = ["lavender", "mint", "cocoa", "galaxy"]
}

/// What Plus adds. Ask ``Entitlements/has(_:)`` rather than reading ``Entitlements/isPlus`` at a
/// call site, so a feature can change hands without hunting for every check.
public enum PlusFeature: String, CaseIterable, Hashable, Sendable {
    /// Studying by topic tag (business, travel, …): new words from one topic only.
    case topicStudy
    /// The day-7 and day-14 progress reports and the per-format accuracy breakdown.
    case progressReports
    /// Fitting the scheduler to the learner's own review history (``OptimizerService``).
    case memoryTuning
    /// The Mochi Plus closet (``plusClosetAccessoryIDs``, ``plusClosetColorIDs``).
    case closet
}

/// The unlock flag, cached so the app knows it offline and before StoreKit answers.
///
/// StoreKit's `Transaction.currentEntitlements` is the source of truth and is re-read at every
/// launch by ``PurchaseService``; this only remembers the last answer so a cold start on a plane
/// does not briefly lock a paying user out of their packs.
@MainActor
@Observable
public final class Entitlements {
    public static let shared = Entitlements()

    public private(set) var isPlus: Bool

    private let defaults: UserDefaults?
    private static let key = "plus.lifetime.unlocked"

    /// - Parameter defaults: `nil` keeps the flag in memory only, which is what tests want.
    public init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        self.isPlus = GuidedPreview.grantsPlus || (defaults?.bool(forKey: Self.key) ?? false)
    }

    /// `true` when this device may use `feature`. Every feature comes with Plus.
    public func has(_ feature: PlusFeature) -> Bool {
        isPlus
    }

    public func setPlus(_ value: Bool) {
        // The UI-test grant (debug builds only) outlasts StoreKit's "not owned" and is never cached.
        guard !GuidedPreview.grantsPlus, value != isPlus else { return }
        isPlus = value
        defaults?.set(value, forKey: Self.key)
    }
}
