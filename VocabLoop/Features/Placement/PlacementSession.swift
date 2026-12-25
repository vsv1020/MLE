import Foundation
import Observation

/// The placement check on screen (定级, docs/STUDY-LOOP-1.1.md §2): about two minutes, up to 24
/// words, each with four Chinese meanings and "不认识".
///
/// Offered at the end of onboarding, from 设置 and the 进度 tab ("重新定级"), and once to existing
/// learners through ``PlacementService/shouldInviteToPlacement(languageCode:)``. Nothing is
/// written until ``apply(now:)``: leaving half-way changes nothing.
@MainActor
@Observable
final class PlacementSession {
    enum Stage: Equatable {
        /// Thai and French: "零基础，从头学" or "学过一些，测一下", before any word.
        case choosing
        /// "零基础" was chosen and written; there is no quiz and no result to show.
        case startedFromZero
        case asking
        /// The staircase settled; ``result`` is ready to show and apply.
        case finished
        /// Written to the profile and the preferences; ``outcome`` says what changed.
        case applied
    }

    private(set) var stage: Stage = .asking
    private(set) var currentItem: PlacementItem?
    /// 1-based, for "第 5 题". The total is at most ``PlacementEngine/maxItems`` and usually less.
    var itemNumber: Int { engine.itemCount + 1 }
    static let maxItems = PlacementEngine.maxItems
    private(set) var result: PlacementResult?
    private(set) var outcome: PlacementOutcome?
    var errorMessage: String?

    private let dependencies: AppDependencies
    @ObservationIgnored private var engine = PlacementEngine()
    @ObservationIgnored private var sampler: PlacementSampler?

    /// - Parameter seed: Which words are asked. Random by default, so a retake is a new check.
    init(dependencies: AppDependencies, seed: UInt64 = UInt64.random(in: 1...UInt64.max)) {
        self.dependencies = dependencies
        guard let preferences = dependencies.preferences else {
            finish()
            return
        }
        #if DEBUG
        // App Store screenshots show the seeded result rather than asking random words.
        if AppStoreScreenshots.isActive {
            engine = AppStoreScreenshots.placementEngine()
            finish()
            return
        }
        #endif
        do {
            sampler = try dependencies.placement.makeSampler(
                languageCode: preferences.activeLanguageCode,
                nativeCodes: preferences.readingLanguageCodes,
                seed: seed
            )
        } catch {
            errorMessage = error.localizedDescription
        }
        if preferences.activeLanguage.hasBeginnerTrack {
            stage = .choosing
        } else {
            showNext()
        }
    }

    /// "学过一些，测一下".
    func takeQuiz() {
        guard stage == .choosing else { return }
        stage = .asking
        showNext()
    }

    /// "零基础，从头学": no quiz; start at A1 in the beginner track.
    @discardableResult
    func startFromZero(now: Date = Date()) -> PlacementOutcome? {
        guard stage == .choosing, let preferences = dependencies.preferences else { return nil }
        do {
            let outcome = try dependencies.placement.startFromZero(preferences: preferences, now: now)
            dependencies.savePreferences()
            self.outcome = outcome
            stage = .startedFromZero
            return outcome
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    /// One of the four meanings.
    func choose(optionIndex: Int) {
        guard stage == .asking, let item = currentItem, item.options.indices.contains(optionIndex) else { return }
        record(optionIndex == item.correctIndex ? .right : .wrong)
    }

    /// "不认识".
    func dontKnow() {
        guard stage == .asking, currentItem != nil else { return }
        record(.dontKnow)
    }

    private func record(_ answer: PlacementAnswer) {
        engine.record(answer)
        showNext()
    }

    private func showNext() {
        guard !engine.isFinished else {
            finish()
            return
        }
        guard let item = sampler?.nextItem(band: engine.band) else {
            // No word can be asked at this band: stop with what is known.
            engine.stop()
            finish()
            return
        }
        currentItem = item
    }

    private func finish() {
        currentItem = nil
        result = engine.result
        stage = .finished
    }

    /// Write the result: the level range, the known bands, the band shares. Saves and queues the
    /// preferences for sync.
    @discardableResult
    func apply(now: Date = Date()) -> PlacementOutcome? {
        guard stage == .finished, let result, let preferences = dependencies.preferences else { return outcome }
        do {
            let outcome = try dependencies.placement.apply(result, preferences: preferences, now: now)
            dependencies.savePreferences()
            self.outcome = outcome
            stage = .applied
            return outcome
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }
}
