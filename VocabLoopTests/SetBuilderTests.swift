import XCTest
@testable import VocabLoop

/// Sets and the speed round (docs/STUDY-LOOP-1.1.md §4). Pure: no store.
final class SetBuilderTests: XCTestCase {
    private func review(_ id: String, r: Double) -> SetCandidate {
        SetCandidate(cardID: "\(id)#recognition", entryStableID: id, phase: .review, retrievability: r)
    }

    private func fresh(_ id: String, tags: [String] = []) -> SetCandidate {
        SetCandidate(cardID: "\(id)#recognition", entryStableID: id, phase: .new, retrievability: 1, tags: tags)
    }

    private func input(
        size: Int = 12, newPerSet: Int = 4, due: [SetCandidate] = [], new: [SetCandidate] = [],
        retests: [SetCandidate] = [], learned: Int = 0, topic: String? = nil
    ) -> SetBuilder.Input {
        SetBuilder.Input(
            setSize: size, newPerSet: newPerSet, due: due, newWords: new,
            retests: retests, learnedWordCount: learned, topic: topic
        )
    }

    /// Positions of each new word's two appearances.
    private func appearances(_ plan: SetPlan) -> [String: (first: Int, second: Int)] {
        var result: [String: (first: Int, second: Int)] = [:]
        for (index, item) in plan.items.enumerated() where item.role == .newWord {
            let second = plan.items.firstIndex { $0.entryStableID == item.entryStableID && $0.role == .newWordRecall }
            result[item.entryStableID] = (index, second ?? -1)
        }
        return result
    }

    // MARK: - Plan

    func testATypicalSet() {
        let due = (0..<10).map { review("d\($0)", r: Double($0) / 10) }
        let new = (0..<6).map { fresh("n\($0)") }
        let plan = SetBuilder.build(input(due: due, new: new, learned: 20))

        XCTAssertEqual(plan.items.count, 12)
        XCTAssertEqual(plan.items.prefix(3).map(\.role), [.warmUp, .warmUp, .warmUp])
        XCTAssertEqual(plan.items.prefix(3).map(\.entryStableID), ["d9", "d8", "d7"], "warm-up: highest retrievability")
        XCTAssertEqual(plan.newWordCount, 4)
        let pairs = appearances(plan)
        XCTAssertEqual(Set(pairs.keys), ["n0", "n1", "n2", "n3"], "most useful new words first")
        for (word, pair) in pairs {
            XCTAssertGreaterThanOrEqual(pair.second - pair.first, SetBuilder.minimumRecallGap, word)
        }
        let reviews = plan.items.filter { $0.role == .review }.map(\.entryStableID)
        XCTAssertEqual(reviews, ["d0"], "the rest: most at risk first")
        XCTAssertTrue(plan.hasSpeedRound)
        XCTAssertEqual(plan.estimatedMinutes, 2, "12 seconds an item")
    }

    func testSetSizeAndNewPerSetAreHonoured() {
        let due = (0..<30).map { review("d\($0)", r: 0.5) }
        let small = SetBuilder.build(input(size: 8, newPerSet: 2, due: due.prefix(10).map { $0 }, new: [fresh("a"), fresh("b"), fresh("c")]))
        XCTAssertEqual(small.items.count, 8)
        XCTAssertEqual(small.items.filter { $0.role == .warmUp }.count, 2, "a small set warms up with two")
        XCTAssertEqual(small.newWordCount, 2)

        let big = SetBuilder.build(input(size: 16, due: due.prefix(20).map { $0 }))
        XCTAssertEqual(big.items.count, 16)
    }

    func testALargeBacklogIntroducesNothingAndTakesTheMostAtRisk() {
        let due = (0..<40).map { review("d\($0)", r: Double($0) / 40) }
        let plan = SetBuilder.build(input(due: due, new: [fresh("n")]))
        XCTAssertTrue(plan.isBacklogLarge)
        XCTAssertEqual(plan.newWordCount, 0)
        XCTAssertEqual(plan.items.count, 12)
        let rest = plan.items.filter { $0.role == .review }.map(\.entryStableID)
        XCTAssertEqual(rest.first, "d0")
        XCTAssertFalse(plan.items.contains { $0.entryStableID == "d20" }, "the rest of the backlog waits")
    }

    func testNothingDueIsNewWordsPlusRetestsOfToday() {
        let retests = (0..<6).map { review("t\($0)", r: 0.99) }
        let plan = SetBuilder.build(input(new: (0..<4).map { fresh("n\($0)") }, retests: retests))
        XCTAssertEqual(plan.items.count, 12)
        XCTAssertFalse(plan.items.contains { $0.role == .warmUp }, "no due card to warm up with")
        XCTAssertEqual(plan.items.filter { $0.role == .retest }.count, 4)
        XCTAssertTrue(plan.items.filter { $0.role == .retest }.allSatisfy { !$0.role.isGraded })
    }

    func testNothingDueAndNoRetestsIsAShortSetOfNewWords() {
        let plan = SetBuilder.build(input(new: (0..<4).map { fresh("n\($0)") }))
        XCTAssertEqual(plan.items.count, 8)
        for (word, pair) in appearances(plan) {
            XCTAssertGreaterThanOrEqual(pair.second - pair.first, SetBuilder.minimumRecallGap, word)
        }
        XCTAssertFalse(plan.hasSpeedRound, "fewer than eight learned words")
    }

    func testWithNothingDueASetTakesMoreNewWords() {
        XCTAssertEqual(SetBuilder.newWordAllowance(setSize: 12, newPerSet: 4, dueCount: 0), 6)
        XCTAssertEqual(SetBuilder.newWordAllowance(setSize: 8, newPerSet: 4, dueCount: 0), 4, "half the set")
        XCTAssertEqual(SetBuilder.newWordAllowance(setSize: 16, newPerSet: 4, dueCount: 0), 6, "two over newPerSet")
        XCTAssertEqual(SetBuilder.newWordAllowance(setSize: 12, newPerSet: 2, dueCount: 0), 4)
        XCTAssertEqual(SetBuilder.newWordAllowance(setSize: 12, newPerSet: 0, dueCount: 0), 0, "none asked for")
        XCTAssertEqual(SetBuilder.newWordAllowance(setSize: 12, newPerSet: 4, dueCount: 1), 4)

        let plan = SetBuilder.build(input(new: (0..<8).map { fresh("n\($0)") }))
        XCTAssertEqual(plan.newWordCount, 6)
        XCTAssertEqual(plan.items.count, 12)
    }

    func testRecallsDoNotFollowTheOrderOfFirstAppearances() {
        let due = (0..<10).map { review("d\($0)", r: Double($0) / 10) }
        let withReviews = SetBuilder.build(input(due: due, new: (0..<4).map { fresh("n\($0)") }))
        let onlyNew = SetBuilder.build(input(new: (0..<6).map { fresh("n\($0)") }))
        for plan in [withReviews, onlyNew] {
            let firsts = plan.items.filter { $0.role == .newWord }.map(\.entryStableID)
            let recalls = plan.items.filter { $0.role == .newWordRecall }.map(\.entryStableID)
            XCTAssertNotEqual(firsts, recalls)
            XCTAssertEqual(Set(firsts), Set(recalls))
            for (word, pair) in appearances(plan) {
                XCTAssertGreaterThanOrEqual(pair.second - pair.first, SetBuilder.minimumRecallGap, word)
            }
        }
        XCTAssertEqual(
            SetBuilder.recallOrder(introPositions: [0, 1, 2, 3], firstRecallPosition: 4), [0, 1, 2, 3],
            "four words and nothing else: any other order breaks the gap"
        )
    }

    func testNothingAtAllIsAnEmptyPlan() {
        let plan = SetBuilder.build(input())
        XCTAssertTrue(plan.isEmpty)
        XCTAssertFalse(plan.hasSpeedRound)
        XCTAssertEqual(plan.estimatedMinutes, 0)
    }

    func testIntradayStepsComeBeforeReviewsInTheRest() {
        let learning = SetCandidate(cardID: "l#recognition", entryStableID: "l", phase: .learning, retrievability: 0.99)
        let due = [review("a", r: 0.9), review("b", r: 0.8), review("c", r: 0.7), review("d", r: 0.1), learning]
        let plan = SetBuilder.build(input(newPerSet: 0, due: due))
        XCTAssertEqual(plan.items.map(\.entryStableID), ["a", "b", "c", "l", "d"])
    }

    func testOneCardPerWord() {
        let recognition = review("w", r: 0.5)
        let production = SetCandidate(cardID: "w#production", entryStableID: "w", phase: .review, retrievability: 0.4)
        let plan = SetBuilder.build(input(newPerSet: 0, due: [recognition, production, review("x", r: 0.3)]))
        XCTAssertEqual(plan.items.filter { $0.entryStableID == "w" }.count, 1)
    }

    func testATopicLimitsNewWordsButNotReviews() {
        let new = [fresh("plain"), fresh("deal", tags: ["business"]), fresh("loan", tags: ["finance", "business"])]
        let plan = SetBuilder.build(input(due: [review("old", r: 0.5)], new: new, topic: "business"))
        let introduced = plan.items.filter { $0.role == .newWord }.map(\.entryStableID)
        XCTAssertEqual(introduced, ["deal", "loan"])
        XCTAssertTrue(plan.items.contains { $0.entryStableID == "old" }, "reviews are unaffected by the topic")
    }

    // MARK: - "我认识"

    func testMarkingKnownSwapsInTheNextWordAndKeepsTheGap() {
        let plan = SetBuilder.build(input(due: (0..<6).map { review("d\($0)", r: 0.5) }, new: (0..<4).map { fresh("n\($0)") }))
        let index = try! XCTUnwrap(plan.items.firstIndex { $0.role == .newWord })
        let known = plan.items[index].entryStableID
        let replaced = SetBuilder.replacingNewWord(in: plan.items, at: index, with: fresh("spare"))

        XCTAssertEqual(replaced.count, plan.items.count)
        XCTAssertFalse(replaced.contains { $0.entryStableID == known })
        XCTAssertEqual(replaced[index].entryStableID, "spare")
        XCTAssertEqual(replaced[index].role, .newWord)
        let recall = try! XCTUnwrap(replaced.firstIndex { $0.entryStableID == "spare" && $0.role == .newWordRecall })
        XCTAssertGreaterThanOrEqual(recall - index, SetBuilder.minimumRecallGap)
        XCTAssertEqual(Array(replaced.prefix(index)), Array(plan.items.prefix(index)), "nothing already asked moves")
    }

    func testMarkingKnownWithNoWordLeftShortensTheSet() {
        let plan = SetBuilder.build(input(new: [fresh("only")], retests: [review("t", r: 1)]))
        let index = try! XCTUnwrap(plan.items.firstIndex { $0.role == .newWord })
        let replaced = SetBuilder.replacingNewWord(in: plan.items, at: index, with: nil)
        XCTAssertEqual(replaced.count, plan.items.count - 2)
        XCTAssertFalse(replaced.contains { $0.entryStableID == "only" })
    }

    func testMarkingKnownIgnoresAnythingButAFirstAppearance() {
        let items = [SetItem(cardID: "a#recognition", entryStableID: "a", role: .review)]
        XCTAssertEqual(SetBuilder.replacingNewWord(in: items, at: 0, with: fresh("x")), items)
        XCTAssertEqual(SetBuilder.replacingNewWord(in: items, at: 5, with: fresh("x")), items)
    }

    // MARK: - Speed round

    private func words(_ count: Int) -> [SpeedWord] {
        (0..<count).map {
            SpeedWord(entryStableID: "w\($0)", headword: "word\($0)", meaning: "意思\($0)", partOfSpeech: .noun)
        }
    }

    func testSpeedRoundIsRightExactlyHalfTheTime() {
        let items = SpeedRound.makeItems(words: words(10), seed: 3, count: 40)
        XCTAssertEqual(items.count, 40)
        XCTAssertEqual(items.filter(\.isMatch).count, 20)
        let byID = Dictionary(uniqueKeysWithValues: words(10).map { ($0.entryStableID, $0.meaning) })
        for item in items {
            XCTAssertEqual(item.shownMeaning == byID[item.entryStableID], item.isMatch, "a false pair never shows the word's own meaning")
        }
        for (a, b) in zip(items, items.dropFirst()) {
            XCTAssertNotEqual(a.entryStableID, b.entryStableID, "never the same word twice in a row")
        }
        XCTAssertEqual(items, SpeedRound.makeItems(words: words(10), seed: 3, count: 40), "seeded")
    }

    func testSpeedRoundScoresRightMinusWrongAndNeverBelowZero() {
        var round = SpeedRound(words: words(8), seed: 11, count: 6)
        var scores: [Int] = []
        // Wrong, right, right, right, wrong, wrong.
        for isRight in [false, true, true, true, false, false] {
            let item = round.current!
            XCTAssertEqual(round.answer(saysMatch: isRight ? item.isMatch : !item.isMatch), isRight)
            scores.append(round.score)
        }
        XCTAssertEqual(scores, [0, 0, 1, 2, 1, 0])
        XCTAssertEqual(round.rightCount, 3)
        XCTAssertEqual(round.answeredCount, 6)
        XCTAssertNil(round.answer(saysMatch: true), "nothing left to answer")
    }

    func testSpeedRoundNeedsTwoDifferentMeanings() {
        let same = [
            SpeedWord(entryStableID: "a", headword: "a", meaning: "同", partOfSpeech: nil),
            SpeedWord(entryStableID: "b", headword: "b", meaning: "同", partOfSpeech: nil),
        ]
        XCTAssertTrue(SpeedRound.makeItems(words: same, seed: 1, count: 10).isEmpty)
    }
}
