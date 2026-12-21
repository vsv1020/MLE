import XCTest
import SwiftData
@testable import VocabLoop

/// Guided formats and grading (docs/STUDY-LOOP-1.1.md §3). Classic style's rules are pinned by
/// `QuestionGeneratorTests` and `AutoGraderTests` and must not move.
@MainActor
final class GuidedFormatTests: XCTestCase {
    private let everything = FormatAvailability(
        distractorCount: 3, hasSpeech: true, hasLocatableExample: true, canBuildSentence: true, canType: true
    )

    private func kinds(
        phase: LearningPhase, interval: Double, previous: QuestionKind? = nil,
        availability: FormatAvailability? = nil
    ) -> Set<QuestionKind> {
        Set((0..<200).map { seed in
            QuestionGenerator.guidedKind(
                phase: phase, intervalDays: interval, seed: UInt64(seed),
                previous: previous, availability: availability ?? everything
            )
        })
    }

    // MARK: - Selection table

    func testTheTableByCardState() {
        XCTAssertEqual(kinds(phase: .new, interval: 0), [.contextGuess])
        XCTAssertEqual(kinds(phase: .learning, interval: 0), [.clozeChoose, .multipleChoice, .listenChoose])
        XCTAssertEqual(kinds(phase: .relearning, interval: 0), [.clozeChoose, .multipleChoice, .listenChoose])
        XCTAssertEqual(kinds(phase: .review, interval: 10), [.clozeChoose, .multipleChoice, .listenChoose, .typed])
        XCTAssertEqual(kinds(phase: .review, interval: 21), [.typed, .sentenceBuild, .clozeChoose, .listenChoose])
    }

    func testNeverTheSameFormatTwiceWhenAnotherFits() {
        for previous in QuestionKind.allCases {
            for (phase, interval) in [(LearningPhase.learning, 0.0), (.review, 5), (.review, 40)] {
                XCTAssertFalse(
                    kinds(phase: phase, interval: interval, previous: previous).contains(previous),
                    "\(phase) \(interval) after \(previous)"
                )
            }
        }
        // A new word allows only one format, so it repeats rather than failing.
        XCTAssertEqual(kinds(phase: .new, interval: 0, previous: .contextGuess), [.contextGuess])
    }

    func testFallsBackToMultipleChoiceThenFlip() {
        let nothing = FormatAvailability(
            distractorCount: 3, hasSpeech: false, hasLocatableExample: false, canBuildSentence: false, canType: false
        )
        XCTAssertEqual(kinds(phase: .new, interval: 0, availability: nothing), [.multipleChoice], "no example: a plain choice")
        XCTAssertEqual(kinds(phase: .review, interval: 40, availability: nothing), [.multipleChoice])
        XCTAssertEqual(kinds(phase: .learning, interval: 0, availability: nothing), [.multipleChoice])

        let noDistractors = FormatAvailability(
            distractorCount: 2, hasSpeech: true, hasLocatableExample: true, canBuildSentence: false, canType: false
        )
        XCTAssertEqual(kinds(phase: .learning, interval: 0, availability: noDistractors), [.flip], "the last resort")
        XCTAssertEqual(kinds(phase: .new, interval: 0, availability: noDistractors), [.flip], "a new word is never typed")
    }

    func testNoVoiceMeansNoListening() {
        let mute = FormatAvailability(
            distractorCount: 3, hasSpeech: false, hasLocatableExample: true, canBuildSentence: true, canType: true
        )
        XCTAssertFalse(kinds(phase: .learning, interval: 0, availability: mute).contains(.listenChoose))
    }

    // MARK: - Building

    private func prepared(_ context: ModelContext) throws -> QuestionGenerator {
        try StudyLoopFixtures.makeWords(in: context, prefix: "other", count: 6, firstRank: 50)
        let generator = QuestionGenerator(context: context)
        try generator.prepare(languageCode: "en", nativeCodes: ["zh"])
        return generator
    }

    func testANewWordIsAskedInContextWithChineseOptions() throws {
        let context = try TestStore.makeContext()
        let entry = try StudyLoopFixtures.makeWord(in: context, headword: "harbour", meaning: "港口")
        let card = try TestStore.makeCard(in: context, for: entry, phase: .new, due: referenceDate, intervalDays: 0)
        let generator = try prepared(context)

        let question = generator.makeGuided(for: card, previous: nil, hasSpeech: true)
        XCTAssertEqual(question.kind, .contextGuess)
        XCTAssertEqual(question.options.count, 4)
        XCTAssertEqual(question.options[question.correctIndex].text, "港口")
        XCTAssertEqual(question.contextPrompt?.answer, "harbour")
        XCTAssertEqual(question.contextPrompt.map { $0.before + $0.answer + $0.after }, "I saw the harbour in the park today.")
        XCTAssertEqual(question, generator.makeGuided(for: card, previous: nil, hasSpeech: true), "deterministic")
    }

    func testANewWordWithoutAnExampleIsAPlainChoice() throws {
        let context = try TestStore.makeContext()
        let entry = try StudyLoopFixtures.makeWord(in: context, headword: "bare", examples: [])
        let card = try TestStore.makeCard(in: context, for: entry, phase: .new, due: referenceDate, intervalDays: 0)
        let generator = try prepared(context)
        XCTAssertEqual(generator.makeGuided(for: card, previous: nil, hasSpeech: true).kind, .multipleChoice)
    }

    func testSentenceBuildTilesRebuildTheExample() throws {
        let context = try TestStore.makeContext()
        let entry = try StudyLoopFixtures.makeWord(in: context, headword: "ladder")
        let card = try TestStore.makeCard(in: context, for: entry, phase: .review, due: referenceDate, intervalDays: 40)
        let generator = try prepared(context)

        var built: Question?
        for reps in 0..<60 where built == nil {
            card.reps = reps
            let question = generator.makeGuided(for: card, previous: nil, hasSpeech: true)
            if question.kind == .sentenceBuild { built = question }
        }
        let question = try XCTUnwrap(built, "a mature card with a short translated example gets sentenceBuild sometimes")
        XCTAssertEqual(question.prompt, "我今天在公园看到了它。")
        XCTAssertEqual(question.tiles.count, 8)
        XCTAssertNotEqual(question.tiles.map(\.text), QuestionGenerator.sentenceTokens(question.answerText), "never shown in order")
        let inOrder = question.tiles.sorted { $0.id < $1.id }
        XCTAssertTrue(QuestionGenerator.isSentenceCorrect(placed: inOrder, answer: question.answerText))
        XCTAssertFalse(QuestionGenerator.isSentenceCorrect(placed: question.tiles, answer: question.answerText))
        XCTAssertTrue(inOrder.contains { $0.text == "today." }, "punctuation stays on its word")
    }

    func testSentenceBuildNeedsFourToNineTilesATranslationAndSpaces() {
        let short = ExampleSentence(text: "Open it now.", translations: ["zh": "现在打开。"])
        let long = ExampleSentence(text: "one two three four five six seven eight nine ten", translations: ["zh": "十"])
        let untranslated = ExampleSentence(text: "This one has no translation here.")
        let good = ExampleSentence(text: "The cat sat on the mat.", translations: ["zh": "猫坐在垫子上。"])
        XCTAssertNil(QuestionGenerator.buildableExample([short, long, untranslated], language: .english, readingCodes: ["zh"], rotation: 0))
        XCTAssertEqual(QuestionGenerator.buildableExample([short, good], language: .english, readingCodes: ["zh"], rotation: 0)?.index, 1)
        XCTAssertNotNil(QuestionGenerator.buildableExample([good], language: .french, readingCodes: ["zh"], rotation: 0))
        XCTAssertNil(QuestionGenerator.buildableExample([good], language: .thai, readingCodes: ["zh"], rotation: 0), "never for Thai")
    }

    func testThaiIsNeverTypedOrBuilt() {
        XCTAssertFalse(QuestionGenerator.canType(.thai))
        XCTAssertTrue(QuestionGenerator.canType(.english))
        XCTAssertTrue(QuestionGenerator.canType(.french))
    }

    func testTwoExamplesAlternateByRepetition() {
        XCTAssertEqual(QuestionGenerator.rotatedIndices(count: 2, rotation: 0), [0, 1])
        XCTAssertEqual(QuestionGenerator.rotatedIndices(count: 2, rotation: 1), [1, 0])
        XCTAssertEqual(QuestionGenerator.rotatedIndices(count: 2, rotation: 2), [0, 1])
        XCTAssertEqual(QuestionGenerator.rotatedIndices(count: 0, rotation: 3), [])

        let first = ExampleSentence(text: "The apple is red.")
        let second = ExampleSentence(text: "She ate an apple.")
        XCTAssertEqual(QuestionGenerator.locatedExample([first, second], headword: "apple", language: .english, rotation: 0)?.index, 0)
        XCTAssertEqual(QuestionGenerator.locatedExample([first, second], headword: "apple", language: .english, rotation: 1)?.index, 1)
        let missing = ExampleSentence(text: "Nothing to find here.")
        XCTAssertEqual(
            QuestionGenerator.locatedExample([missing, second], headword: "apple", language: .english, rotation: 0)?.index, 1,
            "an example without the word is skipped"
        )
    }

    func testGuidedTypedAsksForTheHeadwordFromItsMeaning() throws {
        let context = try TestStore.makeContext()
        let entry = try StudyLoopFixtures.makeWord(in: context, headword: "kettle", meaning: "水壶")
        let card = try TestStore.makeCard(in: context, for: entry, phase: .review, due: referenceDate, intervalDays: 5)
        let generator = try prepared(context)
        var typed: Question?
        for reps in 0..<60 where typed == nil {
            card.reps = reps
            let question = generator.makeGuided(for: card, previous: nil, hasSpeech: false)
            if question.kind == .typed { typed = question }
        }
        let question = try XCTUnwrap(typed)
        XCTAssertEqual(question.answerText, "kettle")
        XCTAssertEqual(question.prompt, "水壶")
    }

    func testClassicNeverAsksTheGuidedKinds() throws {
        let context = try TestStore.makeContext()
        let entry = try StudyLoopFixtures.makeWord(in: context, headword: "classic")
        let card = try TestStore.makeCard(in: context, for: entry, phase: .review, due: referenceDate, intervalDays: 40)
        let generator = try prepared(context)
        for reps in 0..<60 {
            card.reps = reps
            let kind = generator.make(for: card, policy: QuestionPolicy()).kind
            XCTAssertNotEqual(kind, .contextGuess)
            XCTAssertNotEqual(kind, .sentenceBuild)
        }
    }

    // MARK: - Hints

    func testHintsRevealFirstLetterThenLengthThenEveryOtherLetter() {
        XCTAssertEqual(TypedHint.text(for: "apple", level: 0), "")
        XCTAssertEqual(TypedHint.text(for: "apple", level: 1), "a…")
        XCTAssertEqual(TypedHint.text(for: "apple", level: 2), "a _ _ _ _")
        XCTAssertEqual(TypedHint.text(for: "apple", level: 3), "a _ p _ e")
        XCTAssertEqual(TypedHint.text(for: "apple", level: 9), "a _ p _ e", "clamped")
        XCTAssertEqual(TypedHint.slots(for: "ice cream", level: 3).filter { $0 == .gap }.count, 1, "the gap is shown")
        XCTAssertEqual(TypedHint.slots(for: "", level: 2), [])
    }

    // MARK: - Grading

    func testGuidedChoiceGrading() {
        for kind in [QuestionKind.multipleChoice, .listenChoose, .clozeChoose, .contextGuess] {
            XCTAssertEqual(AutoGrader.guidedRating(kind: kind, quality: .exact, responseMS: 8_000), .good, "\(kind)")
            XCTAssertEqual(AutoGrader.guidedRating(kind: kind, quality: .exact, responseMS: 8_001), .hard, "\(kind) slow")
            XCTAssertEqual(AutoGrader.guidedRating(kind: kind, quality: .wrong, responseMS: 500), .again, "\(kind)")
            for ms in [0, 100, 3_000, 60_000] {
                XCTAssertNotEqual(AutoGrader.guidedRating(kind: kind, quality: .exact, responseMS: ms), .easy, "never easy for a pick")
            }
        }
    }

    func testGuidedRecallGrading() {
        XCTAssertEqual(AutoGrader.guidedRating(kind: .typed, quality: .exact, responseMS: 4_000), .easy)
        XCTAssertEqual(AutoGrader.guidedRating(kind: .typed, quality: .exact, responseMS: 9_000), .good)
        XCTAssertEqual(AutoGrader.guidedRating(kind: .typed, quality: .exact, responseMS: 13_000), .hard)
        XCTAssertEqual(AutoGrader.guidedRating(kind: .typed, quality: .nearMiss, responseMS: 2_000), .hard)
        XCTAssertEqual(AutoGrader.guidedRating(kind: .typed, quality: .exact, responseMS: 2_000, hintsUsed: 1), .hard)
        XCTAssertEqual(AutoGrader.guidedRating(kind: .typed, quality: .exact, responseMS: 2_000, hintsUsed: 2), .hard)
        XCTAssertEqual(AutoGrader.guidedRating(kind: .typed, quality: .exact, responseMS: 2_000, hintsUsed: 3), .again)
        XCTAssertEqual(AutoGrader.guidedRating(kind: .typed, quality: .wrong, responseMS: 2_000), .again)

        XCTAssertEqual(AutoGrader.guidedRating(kind: .sentenceBuild, quality: .exact, responseMS: 9_000), .easy)
        XCTAssertEqual(AutoGrader.guidedRating(kind: .sentenceBuild, quality: .exact, responseMS: 20_000), .good)
        XCTAssertEqual(AutoGrader.guidedRating(kind: .sentenceBuild, quality: .exact, responseMS: 26_000), .hard)
        XCTAssertEqual(AutoGrader.guidedRating(kind: .sentenceBuild, quality: .wrong, responseMS: 5_000), .again)
    }

    func testANewWordRightInContextIsGoodHoweverSlow() {
        XCTAssertEqual(AutoGrader.guidedRating(kind: .contextGuess, quality: .exact, responseMS: 30_000, isIntroduction: true), .good)
        XCTAssertEqual(AutoGrader.guidedRating(kind: .contextGuess, quality: .wrong, responseMS: 1_000, isIntroduction: true), .again)
    }
}
