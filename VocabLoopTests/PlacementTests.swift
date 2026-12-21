import XCTest
import SwiftData
@testable import VocabLoop

/// Placement (docs/STUDY-LOOP-1.1.md §2): the staircase, the result, applying it, "我认识", and
/// the vocabulary estimate.
@MainActor
final class PlacementTests: XCTestCase {
    // MARK: - Staircase

    func testStartsAtA2AndMovesUpAfterTwoRight() {
        var engine = PlacementEngine()
        XCTAssertEqual(engine.band, .a2)
        engine.record(.right)
        XCTAssertEqual(engine.band, .a2, "one right answer is not enough to move")
        engine.record(.right)
        XCTAssertEqual(engine.band, .b1)
    }

    func testMovesDownAfterAMissOrDontKnow() {
        var engine = PlacementEngine()
        engine.record(.wrong)
        XCTAssertEqual(engine.band, .a1)

        var other = PlacementEngine(startBand: .b1)
        other.record(.dontKnow)
        XCTAssertEqual(other.band, .a2)
    }

    func testAMissResetsTheRunOfRightAnswers() {
        var engine = PlacementEngine(startBand: .b1)
        engine.record(.right)
        engine.record(.wrong)   // down to A2
        engine.record(.right)
        XCTAssertEqual(engine.band, .a2, "the right answer before the miss does not count toward the next move")
    }

    func testEdgesHoldAndDoNotCountAsReversals() {
        var bottom = PlacementEngine(startBand: .a1)
        for _ in 0..<3 { bottom.record(.wrong) }
        XCTAssertEqual(bottom.band, .a1)
        XCTAssertEqual(bottom.reversals, 0)

        var top = PlacementEngine(startBand: .c1)
        for _ in 0..<4 { top.record(.right) }
        XCTAssertEqual(top.band, .c1)
        XCTAssertEqual(top.reversals, 0)
    }

    func testStopsAtTwentyFourItemsAtMost() {
        var engine = PlacementEngine()
        // Right, right, wrong, repeated: up, down, up, down — but never fewer than ten items.
        var asked = 0
        while !engine.isFinished && asked < 100 {
            engine.record(asked % 3 == 2 ? .wrong : .right)
            asked += 1
        }
        XCTAssertLessThanOrEqual(engine.itemCount, PlacementEngine.maxItems)
        XCTAssertGreaterThanOrEqual(engine.itemCount, PlacementEngine.minItems)
        engine.record(.right)
        XCTAssertEqual(engine.itemCount, asked, "a finished check records nothing more")
    }

    func testSettlesOnReversalsAfterTheMinimum() {
        var engine = PlacementEngine()
        // A2 → B1 → A2 → B1 …: a reversal on every move after the first.
        var count = 0
        while !engine.isFinished {
            engine.record(engine.band == .a2 ? .right : .wrong)
            count += 1
            XCTAssertLessThan(count, 30)
        }
        XCTAssertGreaterThanOrEqual(engine.reversals, PlacementEngine.settledReversals)
        XCTAssertLessThan(engine.itemCount, PlacementEngine.maxItems, "settled before the cap")
        XCTAssertEqual(engine.result.floor, .b1, "knows A2, misses B1")
    }

    func testSettlesAtTheBottomForSomeoneWhoKnowsNothing() {
        var engine = PlacementEngine()
        while !engine.isFinished { engine.record(.dontKnow) }
        XCTAssertEqual(engine.itemCount, PlacementEngine.minItems)
        let result = engine.result
        XCTAssertEqual(result.floor, .a1)
        XCTAssertEqual(result.ceiling, .a2)
        XCTAssertTrue(result.knownBands.isEmpty)
    }

    func testSettlesAtTheTopForSomeoneWhoKnowsEverything() {
        var engine = PlacementEngine()
        while !engine.isFinished { engine.record(.right) }
        let result = engine.result
        XCTAssertEqual(result.floor, .c1, "every band known: the floor is the top")
        XCTAssertEqual(result.ceiling, .c1, "C1 at most")
        XCTAssertEqual(result.shares[.a1], 1, "never asked below the start, and never missed there")
    }

    // MARK: - Result

    func testFormulaScoringDiscountsGuessesButNotDontKnow() {
        XCTAssertEqual(PlacementResult.knownShare([.right, .right, .right, .wrong]), (3 - 1.0 / 3) / 4, accuracy: 1e-9)
        XCTAssertEqual(PlacementResult.knownShare([.right, .right, .right, .dontKnow]), 0.75, accuracy: 1e-9)
        XCTAssertEqual(PlacementResult.knownShare([.wrong, .wrong]), 0, "never negative")
        XCTAssertEqual(PlacementResult.knownShare([]), 0)
    }

    func testSharesNeverRiseWithTheBand() {
        let responses: [PlacementResponse] = [
            .init(band: .a2, answer: .right), .init(band: .a2, answer: .wrong),
            .init(band: .b1, answer: .right), .init(band: .b1, answer: .right),
        ]
        let result = PlacementResult(responses: responses)
        for (lower, higher) in zip(PlacementEngine.bands, PlacementEngine.bands.dropFirst()) {
            XCTAssertGreaterThanOrEqual(result.shares[lower] ?? 0, result.shares[higher] ?? 0, "\(lower) vs \(higher)")
        }
        XCTAssertEqual(result.shares[.b1] ?? -1, result.shares[.a2] ?? -2, accuracy: 1e-9, "a lucky B1 is capped at A2")
        XCTAssertEqual(result.floor, .a2)
        XCTAssertEqual(result.ceiling, .b1)
    }

    func testUntestedBandsAboveAreAFractionOfTheHighestAsked() {
        let responses: [PlacementResponse] = [
            .init(band: .a2, answer: .right), .init(band: .a2, answer: .right),
            .init(band: .b1, answer: .right), .init(band: .b1, answer: .dontKnow),
        ]
        let result = PlacementResult(responses: responses)
        XCTAssertEqual(result.shares[.a1], 1)
        XCTAssertEqual(result.shares[.b1] ?? 0, 0.5, accuracy: 1e-9)
        XCTAssertEqual(result.shares[.b2] ?? 0, 0.25, accuracy: 1e-9)
        XCTAssertEqual(result.floor, .b1)
        XCTAssertEqual(result.knownBands, [.a1, .a2])
    }

    // MARK: - Sampler

    func testSamplerNeverRepeatsAndSpreadsAcrossTheBand() throws {
        let context = try TestStore.makeContext()
        let words = try StudyLoopFixtures.makeWords(in: context, prefix: "band", count: 60, cefr: .a2)
        var sampler = PlacementSampler(languageCode: "en", entries: words, nativeCodes: ["zh"], seed: 42)
        var asked: [String] = []
        for _ in 0..<12 {
            let item = try XCTUnwrap(sampler.nextItem(band: .a2))
            XCTAssertEqual(item.options.count, 4)
            XCTAssertEqual(item.options[item.correctIndex].id, item.entryStableID)
            XCTAssertEqual(Set(item.options.map(\.text)).count, 4, "four different meanings")
            asked.append(item.entryStableID)
        }
        XCTAssertEqual(Set(asked).count, asked.count, "no word twice")
        let ranks = asked.compactMap { id in words.first { $0.stableID == id }?.frequencyRank }
        XCTAssertLessThan(ranks.min() ?? 0, 20, "some common words")
        XCTAssertGreaterThan(ranks.max() ?? 0, 40, "and some rare ones")
        XCTAssertNil(sampler.nextItem(band: .c1), "an empty band has nothing to ask")
    }

    // MARK: - Applying

    func testApplySetsTheRangeAndTheKnownMarkerWithoutAnyEntitlementCheck() throws {
        let dependencies = try StudyLoopFixtures.makeDependencies()
        let preferences = try XCTUnwrap(dependencies.preferences)
        let result = PlacementResult(responses: [
            .init(band: .a2, answer: .right), .init(band: .a2, answer: .right),
            .init(band: .b1, answer: .right), .init(band: .b1, answer: .right),
            .init(band: .b2, answer: .wrong), .init(band: .b2, answer: .dontKnow),
        ])
        XCTAssertEqual(result.floor, .b2)

        let outcome = try dependencies.placement.apply(result, preferences: preferences, now: referenceDate)
        XCTAssertEqual(outcome.floor, .b2, "a learner without Plus is placed where they measured: every pack is free")
        XCTAssertEqual(outcome.ceiling, .c1)
        XCTAssertEqual(outcome.knownBelow, .b2)
        XCTAssertEqual(preferences.cefrFloor, .b2)
        XCTAssertEqual(preferences.cefrCeiling, .c1)
        let profile = try dependencies.placement.profile(languageCode: "en")
        XCTAssertTrue(profile.hasPlacement)
        XCTAssertEqual(profile.knownBelowBand, .b2)
        XCTAssertFalse(dependencies.placement.shouldInviteToPlacement(languageCode: "en"))
    }

    func testAnA1ResultMarksNothingKnown() {
        let result = PlacementResult(responses: [.init(band: .a1, answer: .dontKnow)])
        XCTAssertNil(PlacementService.outcome(for: result).knownBelow)
    }

    func testKnownBandsAndMarkedWordsAreNeverIntroduced() throws {
        let dependencies = try StudyLoopFixtures.makeDependencies()
        let context = dependencies.context
        let preferences = try XCTUnwrap(dependencies.preferences)
        let a1 = try StudyLoopFixtures.makeWord(in: context, headword: "easy", cefr: .a1, rank: 1)
        let marked = try StudyLoopFixtures.makeWord(in: context, headword: "marked", cefr: .a2, rank: 2)
        let open = try StudyLoopFixtures.makeWord(in: context, headword: "open", cefr: .a2, rank: 3)

        let profile = try dependencies.placement.profile(languageCode: "en")
        profile.knownBelowBand = .a2
        try dependencies.placement.markKnown(entry: marked, review: dependencies.review, now: referenceDate)

        let account = try context.activeAccount()
        let offered = try dependencies.dailyWords.nextEntriesToIntroduce(
            for: account, preferences: preferences, limit: 10
        ).map(\.stableID)
        XCTAssertEqual(offered, [open.stableID])
        XCTAssertTrue(dependencies.placement.isKnown(a1))
        XCTAssertTrue(dependencies.placement.isKnown(marked))
        XCTAssertFalse(dependencies.placement.isKnown(open))

        // A never-answered card enrolled before placement is not introduced by the classic queue.
        try TestStore.makeCard(in: context, for: a1, phase: .new, due: referenceDate, intervalDays: 0)
        try TestStore.makeCard(in: context, for: open, phase: .new, due: referenceDate, intervalDays: 0)
        let queue = try ReviewQueueBuilder().build(
            in: context, at: referenceDate,
            options: .init(languageCode: "en", knownWords: try context.knownWords(languageCode: "en"))
        )
        XCTAssertEqual(queue.items.map(\.entryStableID), [open.stableID])
    }

    func testMarkKnownRemovesUnansweredCardsOnly() throws {
        let dependencies = try StudyLoopFixtures.makeDependencies()
        let context = dependencies.context
        let fresh = try StudyLoopFixtures.makeWord(in: context, headword: "fresh")
        try TestStore.makeCard(in: context, for: fresh, phase: .new, due: referenceDate, intervalDays: 0)
        let studied = try StudyLoopFixtures.makeWord(in: context, headword: "studied")
        try TestStore.makeCard(in: context, for: studied, phase: .review, due: referenceDate)

        try dependencies.placement.markKnown(entry: fresh, review: dependencies.review, now: referenceDate)
        try dependencies.placement.markKnown(entry: studied, review: dependencies.review, now: referenceDate)

        XCTAssertFalse(fresh.isEnrolled, "a card made a moment ago and never answered goes")
        XCTAssertTrue(studied.isEnrolled, "a word with history keeps its cards")
        XCTAssertEqual(try dependencies.placement.profile(languageCode: "en").knownEntryStableIDs.count, 2)

        try dependencies.placement.unmarkKnown(entryStableID: fresh.stableID, languageCode: "en")
        XCTAssertFalse(dependencies.placement.isKnown(fresh))
    }

    func testSwitchingLanguageFollowsThatLanguagesPlacement() throws {
        let dependencies = try StudyLoopFixtures.makeDependencies()
        let preferences = try XCTUnwrap(dependencies.preferences)
        let result = PlacementResult(responses: [
            .init(band: .a2, answer: .right), .init(band: .a2, answer: .right),
            .init(band: .b1, answer: .wrong),
        ])
        try dependencies.placement.apply(result, preferences: preferences, now: referenceDate)
        XCTAssertEqual(preferences.cefrFloor, .b1)

        preferences.activeLanguage = .thai
        XCTAssertTrue(try dependencies.placement.languageDidChange(from: "en", preferences: preferences))
        XCTAssertEqual(preferences.cefrFloor, .a1, "no Thai placement: back to the defaults, not English B1")
        XCTAssertEqual(preferences.cefrCeiling, .b2)

        preferences.activeLanguage = .english
        XCTAssertTrue(try dependencies.placement.languageDidChange(from: "th", preferences: preferences))
        XCTAssertEqual(preferences.cefrFloor, .b1)
        XCTAssertEqual(preferences.cefrCeiling, .b2)
    }

    func testPlacementSessionAsksUntilSettledAndAppliesOnlyOnRequest() throws {
        let dependencies = try StudyLoopFixtures.makeDependencies()
        let context = dependencies.context
        for band in PlacementEngine.bands {
            try StudyLoopFixtures.makeWords(in: context, prefix: "w\(band.rawValue)-", count: 30, cefr: band)
        }
        let preferences = try XCTUnwrap(dependencies.preferences)
        let session = PlacementSession(dependencies: dependencies, seed: 7)
        var asked = 0
        while session.stage == .asking, let item = session.currentItem, asked < 30 {
            // Knows A1–A2, nothing above.
            if item.band <= .a2 { session.choose(optionIndex: item.correctIndex) } else { session.dontKnow() }
            asked += 1
        }
        XCTAssertEqual(session.stage, .finished)
        XCTAssertEqual(session.result?.floor, .b1)
        XCTAssertEqual(preferences.cefrFloor, .a1, "nothing written before apply")

        let outcome = try XCTUnwrap(session.apply(now: referenceDate))
        XCTAssertEqual(session.stage, .applied)
        XCTAssertEqual(outcome.floor, .b1)
        XCTAssertEqual(preferences.cefrFloor, .b1)
    }

    // MARK: - Vocabulary estimate

    func testEstimateCreditsPlacementOnlyOutsideTheStudiedBands() {
        let bands: [CEFRLevel: BandCount] = [
            .a1: BandCount(size: 600, learned: 10, known: 0),
            .a2: BandCount(size: 400, learned: 20, known: 5),
            .b1: BandCount(size: 800, learned: 30, known: 10),
            .b2: BandCount(size: 600, learned: 0, known: 0),
        ]
        let shares: [CEFRLevel: Double] = [.a1: 1, .a2: 0.9, .b1: 0.5, .b2: 0.2]
        let estimate = VocabularyEstimator.estimate(
            bands: bands, unbanded: 3, shares: shares, studied: [.b1, .b2]
        )
        // A1: 10 + 590 × 1 = 600; A2: 25 + 375 × 0.9 = 362.5; B1: 40; B2: 0; unbanded 3.
        XCTAssertEqual(estimate, 1006)
    }

    func testEstimateWithoutPlacementIsLearnedPlusKnown() {
        let bands: [CEFRLevel: BandCount] = [
            .a1: BandCount(size: 600, learned: 12, known: 4),
            .b1: BandCount(size: 800, learned: 3, known: 0),
        ]
        XCTAssertEqual(VocabularyEstimator.estimate(bands: bands, unbanded: 1, shares: [:], studied: [.a1]), 20)
    }

    func testEstimateNeverCountsMoreThanABandHolds() {
        let bands: [CEFRLevel: BandCount] = [.a1: BandCount(size: 5, learned: 4, known: 4)]
        XCTAssertEqual(VocabularyEstimator.estimate(bands: bands, unbanded: 0, shares: [.a1: 1], studied: []), 5)
    }

    func testBandShare() {
        XCTAssertEqual(VocabularyEstimator.bandShare(BandCount(size: 100, learned: 30, known: 7), isKnownWholesale: false), 0.37, accuracy: 1e-9)
        XCTAssertEqual(VocabularyEstimator.bandShare(BandCount(size: 100, learned: 0, known: 0), isKnownWholesale: true), 1)
        XCTAssertEqual(VocabularyEstimator.bandShare(BandCount(size: 0, learned: 0, known: 0), isKnownWholesale: false), 0)
    }
}
