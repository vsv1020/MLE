import Foundation
import SwiftData

/// The guided-style question rules (docs/STUDY-LOOP-1.1.md §3).
///
/// Classic style keeps ``QuestionGenerator/kind(for:policy:distractorCount:canCloze:)`` and
/// ``QuestionGenerator/make(for:policy:)`` untouched. Guided style never flips a card when anything
/// else can be built: the format follows the card's state, never repeats the previous item's
/// format when another one fits, and falls back to `multipleChoice` when the chosen one cannot be
/// built.
extension QuestionGenerator {
    /// Example sentences longer or shorter than this many tiles are not offered as
    /// `sentenceBuild`: three words is not a sentence to build, ten is a memory test.
    static let sentenceTileRange = 4...9

    /// The guided format for a card in this state.
    ///
    /// | phase | formats |
    /// |---|---|
    /// | new (first appearance) | `contextGuess` |
    /// | learning / relearning | `clozeChoose`, `multipleChoice`, `listenChoose` |
    /// | review, interval < 21 d | those three + `typed` |
    /// | review, interval ≥ 21 d | `typed`, `sentenceBuild`, `clozeChoose`, `listenChoose` |
    ///
    /// In the beginner track (`isBeginner`, docs/STUDY-LOOP-1.1.md §8) the table is instead:
    ///
    /// | phase | formats |
    /// |---|---|
    /// | new (first appearance) | `introduce` |
    /// | learning / relearning | `listenChoose`, `multipleChoice` |
    /// | review, interval < 21 d | those two + `clozeChoose` |
    /// | review, interval ≥ 21 d | those three + `typed`, `sentenceBuild` |
    ///
    /// (Thai allows neither `typed` nor `sentenceBuild` — see `availability`.)
    ///
    /// Of the row's formats that can be built, `previous` is dropped when another remains, and
    /// the seed picks one. When none can be built: `multipleChoice`, then `flip` (self-graded) as
    /// the last resort for a word with fewer than three distractors and nothing else.
    public static func guidedKind(
        phase: LearningPhase,
        intervalDays: Double,
        seed: UInt64,
        previous: QuestionKind?,
        availability: FormatAvailability,
        isBeginner: Bool = false
    ) -> QuestionKind {
        var row: [QuestionKind]
        switch phase {
        case .new:
            row = [.contextGuess]
        case .learning, .relearning:
            row = [.clozeChoose, .multipleChoice, .listenChoose]
        case .review:
            if intervalDays < CardMaturity.matureThresholdDays {
                row = [.clozeChoose, .multipleChoice, .listenChoose, .typed]
            } else {
                row = [.typed, .sentenceBuild, .clozeChoose, .listenChoose]
            }
        }
        if isBeginner {
            switch phase {
            case .new:
                row = [.introduce]
            case .learning, .relearning:
                row = [.listenChoose, .multipleChoice]
            case .review:
                row = [.listenChoose, .multipleChoice, .clozeChoose]
                if intervalDays >= CardMaturity.matureThresholdDays { row += [.typed, .sentenceBuild] }
            }
        }
        let buildable = row.filter { availability.allows($0) }
        let varied = buildable.filter { $0 != previous }
        let pool = varied.isEmpty ? buildable : varied
        if !pool.isEmpty {
            return pool[Int(seed % UInt64(pool.count))]
        }
        if availability.allows(.multipleChoice) { return .multipleChoice }
        // A word can only be typed once it has been seen.
        if phase != .new, availability.allows(.typed) { return .typed }
        return .flip
    }

    /// The guided question for `card`, asked after a question of kind `previous`.
    ///
    /// Deterministic from the card and `previous`, like ``make(for:policy:)``. Needs
    /// ``prepare(languageCode:nativeCodes:)`` for distractors; without it every choice format is
    /// unavailable and the card is typed or flipped.
    ///
    /// - Parameter forcing: A format to use instead of the card's own choice, when it can be
    ///   built.
    /// - Parameter isBeginner: Ask by the beginner track's table; `listenChoose` then offers
    ///   Chinese meanings and `clozeChoose` carries the sentence's translation.
    public func makeGuided(
        for card: Card, previous: QuestionKind?, hasSpeech: Bool, forcing: QuestionKind? = nil,
        isBeginner: Bool = false
    ) -> Question {
        let seed = Self.seed(for: card)
        let headword = card.entry?.headword ?? ""
        let flip = Question(
            kind: .flip, cardID: card.cardID, options: [], correctIndex: 0,
            answerText: headword, clozePrompt: nil, seed: seed
        )
        guard let entry = card.entry else { return flip }
        let language = entry.language

        let answer = byStableID[entry.stableID]
            ?? Self.candidate(from: entry, nativeCodes: nativeCodes, isEnrolled: true)
        var distractors = answer.map { Self.pickDistractors(answer: $0, pool: pool, seed: seed) } ?? []
        // A beginner's first words are greetings, of which there are too few to fill four
        // options with one part of speech. Any word will do then: a flip card teaches nothing.
        if isBeginner, distractors.count < 3, let answer {
            let anyPartOfSpeech = pool.map { candidate -> DistractorCandidate in
                var copy = candidate
                copy.pos = answer.pos
                return copy
            }
            distractors = Self.pickDistractors(answer: answer, pool: anyPartOfSpeech, seed: seed)
        }

        let examples = Self.guidedExamples(for: entry)
        let rotation = card.reps
        let located = language.flatMap { Self.locatedExample(examples, headword: entry.headword, language: $0, rotation: rotation) }
        let readingCodes = StudyPreferences.readingCodes(nativeCodes)
        let buildable = language.flatMap {
            Self.buildableExample(examples, language: $0, readingCodes: readingCodes, rotation: rotation)
        }

        let availability = FormatAvailability(
            distractorCount: answer == nil ? 0 : distractors.count,
            hasSpeech: hasSpeech,
            hasLocatableExample: located != nil,
            canBuildSentence: buildable != nil,
            canType: language.map(Self.canType) ?? false
        )
        var forced: QuestionKind? = forcing.flatMap { availability.allows($0) ? $0 : nil }
        #if DEBUG
        // The guided preview photographs the formats a fresh install would not reach for weeks.
        if GuidedPreview.richFormats, forcing == nil, card.phase != .new {
            let preferred: [QuestionKind] = previous == .typed ? [.sentenceBuild, .typed] : [.typed, .sentenceBuild]
            forced = preferred.first { availability.allows($0) }
        }
        // App Store screenshots ask only choice formats — see `AppStoreScreenshots`. Never in a
        // release build, and never without the launch argument.
        if forced == nil, AppStoreScreenshots.isActive {
            forced = AppStoreScreenshots.guidedFormats(for: card.phase).first { availability.allows($0) }
        }
        #endif
        let kind = forced ?? Self.guidedKind(
            phase: card.phase, intervalDays: card.intervalDays, seed: seed,
            previous: previous, availability: availability, isBeginner: isBeginner
        )
        let correctIndex = Int(seed % 4)

        switch kind {
        case .flip:
            return flip
        case .introduce:
            return Question(
                kind: .introduce, cardID: card.cardID, options: [], correctIndex: 0,
                answerText: entry.headword, clozePrompt: nil, seed: seed,
                exampleIndex: Self.shortestExampleIndex(examples)
            )
        case .multipleChoice, .contextGuess:
            guard let answer else { return flip }
            var options = distractors.map { QuestionOption(id: $0.stableID, text: $0.optionText) }
            let index = min(correctIndex, options.count)
            options.insert(QuestionOption(id: answer.stableID, text: answer.optionText), at: index)
            return Question(
                kind: kind, cardID: card.cardID, options: options, correctIndex: index,
                answerText: answer.optionText, clozePrompt: nil, seed: seed,
                contextPrompt: kind == .contextGuess ? located?.prompt : nil,
                exampleIndex: kind == .contextGuess ? located?.index : nil
            )
        case .listenChoose, .clozeChoose:
            guard let answer else { return flip }
            let offersMeanings = isBeginner && kind == .listenChoose
            func option(_ candidate: DistractorCandidate) -> QuestionOption {
                offersMeanings
                    ? QuestionOption(id: candidate.stableID, text: candidate.optionText)
                    : QuestionOption(id: candidate.stableID, text: candidate.headword, reading: candidate.reading)
            }
            var options = distractors.map(option)
            let index = min(correctIndex, options.count)
            options.insert(option(answer), at: index)
            var question = Question(
                kind: kind, cardID: card.cardID, options: options, correctIndex: index,
                // Still the word, also when the options are meanings: it is what is spoken.
                answerText: answer.headword,
                clozePrompt: kind == .clozeChoose ? located?.prompt : nil, seed: seed,
                exampleIndex: kind == .clozeChoose ? located?.index : nil
            )
            question.offersMeanings = offersMeanings
            // No romanization exists for whole sentences; the translation makes one readable.
            if isBeginner, kind == .clozeChoose, let located, examples.indices.contains(located.index) {
                question.prompt = examples[located.index].translation(preferring: ["zh"])
            }
            return question
        case .typed:
            // A cloze card keeps its sentence and asks for the surface form, as in classic style.
            // Every other card asks for the headword from its Chinese meaning.
            let isCloze = card.direction == .cloze && located != nil
            return Question(
                kind: .typed, cardID: card.cardID, options: [], correctIndex: 0,
                answerText: isCloze ? (located?.prompt.answer ?? entry.headword) : entry.headword,
                clozePrompt: isCloze ? located?.prompt : nil, seed: seed,
                prompt: entry.primarySense?.meaning,
                exampleIndex: isCloze ? located?.index : nil
            )
        case .sentenceBuild:
            guard let buildable else { return flip }
            return Question(
                kind: .sentenceBuild, cardID: card.cardID, options: [], correctIndex: 0,
                answerText: buildable.example.text, clozePrompt: nil, seed: seed,
                tiles: Self.shuffledTiles(buildable.tokens, seed: seed),
                prompt: buildable.translation,
                exampleIndex: buildable.index
            )
        }
    }

    // MARK: - Pure parts

    /// Typing is not offered in Thai: a learner reading Chinese rarely has a Thai keyboard, and
    /// producing tone and vowel marks in order is a keyboard test, not a vocabulary one.
    static func canType(_ language: LearningLanguage) -> Bool {
        language != .thai
    }

    /// The sentences guided questions draw from: the primary sense's examples, or the first
    /// sense that has any.
    static func guidedExamples(for entry: Entry) -> [ExampleSentence] {
        if let primary = entry.primarySense, !primary.examples.isEmpty { return primary.examples }
        return entry.orderedSenses.first { !$0.examples.isEmpty }?.examples ?? []
    }

    /// The example a 认识卡 shows: the shortest one with a Chinese translation, else the first.
    static func shortestExampleIndex(_ examples: [ExampleSentence]) -> Int? {
        let translated = examples.indices.filter {
            !(examples[$0].translation(preferring: ["zh"]) ?? "").isEmpty
        }
        return translated.min { examples[$0].text.count < examples[$1].text.count }
            ?? examples.indices.first
    }

    /// The order examples are tried in: starting at `rotation % count` and wrapping, so a sense
    /// with two examples alternates between them from one repetition to the next.
    static func rotatedIndices(count: Int, rotation: Int) -> [Int] {
        guard count > 0 else { return [] }
        let start = ((rotation % count) + count) % count
        return (0..<count).map { (start + $0) % count }
    }

    /// The first example, in rotation order, whose headword can be located.
    static func locatedExample(
        _ examples: [ExampleSentence], headword: String, language: LearningLanguage, rotation: Int
    ) -> (index: Int, prompt: ClozePrompt)? {
        for index in rotatedIndices(count: examples.count, rotation: rotation) {
            let example = examples[index]
            if let prompt = ClozeMasker.makePrompt(
                headword: headword, sentence: example.text, language: language, authored: example.cloze
            ) {
                return (index, prompt)
            }
        }
        return nil
    }

    /// The first example, in rotation order, that makes a fair `sentenceBuild`: a language with
    /// spaces between words, 4–9 tiles, and a Chinese translation to build it from.
    static func buildableExample(
        _ examples: [ExampleSentence], language: LearningLanguage, readingCodes: [String], rotation: Int
    ) -> (index: Int, example: ExampleSentence, tokens: [String], translation: String)? {
        guard language.isWordSeparated, language != .thai else { return nil }
        for index in rotatedIndices(count: examples.count, rotation: rotation) {
            let example = examples[index]
            let tokens = sentenceTokens(example.text)
            guard sentenceTileRange.contains(tokens.count),
                  let translation = example.translation(preferring: ["zh"])?
                      .trimmingCharacters(in: .whitespacesAndNewlines),
                  !translation.isEmpty
            else { continue }
            return (index, example, tokens, translation)
        }
        return nil
    }

    /// Split on whitespace; punctuation stays attached to its word ("bag." is one tile).
    static func sentenceTokens(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    /// The tiles in a seeded order that is never the sentence's own order (when another order
    /// reads differently), so the answer is never on screen before the first tap.
    static func shuffledTiles(_ tokens: [String], seed: UInt64) -> [SentenceTile] {
        let tiles = tokens.enumerated().map { SentenceTile(id: $0.offset, text: $0.element) }
        guard tiles.count > 1, Set(tokens).count > 1 else { return tiles }
        var generator = SeededGenerator(seed: seed)
        var shuffled = tiles.shuffled(using: &generator)
        if shuffled.map(\.text) == tokens {
            shuffled.append(shuffled.removeFirst())
        }
        return shuffled
    }

    /// `true` when the tiles, in the order placed, read as the sentence. Compared by text, so two
    /// identical words may be placed either way round.
    public static func isSentenceCorrect(placed: [SentenceTile], answer: String) -> Bool {
        placed.map(\.text) == sentenceTokens(answer)
    }
}

/// Progressive hints for a guided `typed` question: first letter → length. A hint lowers the grade (``AutoGrader/guidedRating(kind:quality:responseMS:hintsUsed:isIntroduction:)``).
public enum TypedHint {
    public static let maxLevel = 2

    /// One position of the hint.
    public enum Slot: Hashable, Sendable {
        case shown(Character)
        case hidden
        /// A space inside a multi-word answer, always shown.
        case gap
    }

    /// The hint at `level` (`0` none, `1` first letter, `2` length).
    /// At level 1 only the first slot is returned — the length is level 2's hint.
    public static func slots(for answer: String, level: Int) -> [Slot] {
        let level = min(max(level, 0), maxLevel)
        guard level > 0 else { return [] }
        let characters = Array(answer.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let first = characters.first else { return [] }
        if level == 1 { return [.shown(first)] }
        var slots: [Slot] = []
        var letterIndex = 0
        for character in characters {
            if character.isWhitespace {
                slots.append(.gap)
                continue
            }
            let shown = letterIndex == 0
            slots.append(shown ? .shown(character) : .hidden)
            letterIndex += 1
        }
        return slots
    }

    /// The hint as text: `"a…"`, `"a _ _ _ _"`. Empty at level 0.
    public static func text(for answer: String, level: Int) -> String {
        let slots = slots(for: answer, level: level)
        guard !slots.isEmpty else { return "" }
        if level == 1, case .shown(let first) = slots[0] { return "\(first)…" }
        return slots.map { slot -> String in
            switch slot {
            case .shown(let character): return String(character)
            case .hidden: return "_"
            case .gap: return " "
            }
        }
        .joined(separator: " ")
    }
}
