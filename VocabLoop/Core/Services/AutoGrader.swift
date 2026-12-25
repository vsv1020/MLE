import Foundation

/// How close an answer was.
public enum MatchQuality: Sendable {
    case exact
    /// One edit away from a word of five or more letters — a typo, not a different word.
    case nearMiss
    case wrong
}

/// Compares a typed answer with the expected word.
///
/// Case, surrounding and repeated whitespace, diacritics and character width are all ignored:
/// a child who types "cafe" for "café", or "Apple " for "apple", has remembered the word, and
/// marking that wrong would teach them the keyboard is the test.
public enum TypedAnswerMatcher {
    /// Words shorter than this get no typo allowance: one edit turns "cat" into "car", which is a
    /// different word, while one edit in "beautiful" is a slip.
    static let nearMissMinimumLength = 5

    public static func match(typed: String, answer: String) -> MatchQuality {
        let given = fold(typed)
        let expected = fold(answer)
        guard !given.isEmpty, !expected.isEmpty else { return .wrong }
        if given == expected { return .exact }
        if expected.count >= nearMissMinimumLength && editDistance(given, expected) == 1 {
            return .nearMiss
        }
        return .wrong
    }

    /// The beginner track's French spelling rule (docs/STUDY-LOOP-1.1.md §8): an answer that
    /// misses only accents or a ligature (cafe for café, soeur for sœur) is a near miss, so it
    /// is accepted as `hard` and the right spelling is shown. Everything else is ``match(typed:answer:)``.
    public static func beginnerFrenchMatch(typed: String, answer: String) -> MatchQuality {
        let quality = match(typed: typed, answer: answer)
        if strict(typed) == strict(answer) { return quality }
        return match(typed: spellingOutLigatures(typed), answer: spellingOutLigatures(answer)) == .exact
            ? .nearMiss : quality
    }

    /// Case and spacing ignored, accents kept.
    private static func strict(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    private static func spellingOutLigatures(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "œ", with: "oe")
            .replacingOccurrences(of: "æ", with: "ae")
    }

    /// Levenshtein distance over `Character`s, so a composed letter counts as one edit.
    static func editDistance(_ a: String, _ b: String) -> Int {
        let lhs = Array(a)
        let rhs = Array(b)
        if lhs.isEmpty { return rhs.count }
        if rhs.isEmpty { return lhs.count }

        var previous = Array(0...rhs.count)
        var current = Array(repeating: 0, count: rhs.count + 1)
        for i in 1...lhs.count {
            current[0] = i
            for j in 1...rhs.count {
                let substitution = previous[j - 1] + (lhs[i - 1] == rhs[j - 1] ? 0 : 1)
                current[j] = min(substitution, previous[j] + 1, current[j - 1] + 1)
            }
            swap(&previous, &current)
        }
        return previous[rhs.count]
    }

    /// Folded, trimmed, with internal runs of whitespace collapsed to one space.
    static func fold(_ text: String) -> String {
        let folded = Entry.normalize(text)
        return folded
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }
}

/// Turns a quiz answer into the `1…4` grade FSRS expects.
///
/// **Never `.easy`.** Recognising a word among four is weaker evidence than free recall — a
/// guess is right a quarter of the time — so the ceiling is `good`, the outcome FSRS treats as
/// expected. `easy` would inflate stability from a 25 % guess floor. Slow-but-correct is `hard`,
/// which is the paper's own definition of it; wrong is `again`, a normal lapse.
///
/// Response time matters only as this one threshold, measured from the moment the question
/// appeared.
public enum AutoGrader {
    /// Choice questions answered within this many milliseconds are `good`; slower is `hard`.
    public static let choiceFastMS = 6_000
    /// Typed answers get longer: finding letters on a keyboard is not recall time.
    public static let typedFastMS = 12_000

    public static func rating(kind: QuestionKind, quality: MatchQuality, responseMS: Int) -> Rating {
        switch kind {
        case .typed, .sentenceBuild:
            // `sentenceBuild` is guided-only and graded by `guidedRating`; here only so this
            // function stays total and keeps its never-`easy` promise.
            switch quality {
            case .exact: return responseMS <= typedFastMS ? .good : .hard
            case .nearMiss: return .hard
            case .wrong: return .again
            }
        case .multipleChoice, .listenChoose, .clozeChoose, .contextGuess, .flip, .introduce:
            // `introduce` is never answered; it is here so the switch stays total.
            // A pick is right or wrong; there is no near miss among four options, so anything but
            // an exact match is a lapse. `flip` is self-graded and never asks — it is answered
            // like a choice only so this function is total.
            switch quality {
            case .exact: return responseMS <= choiceFastMS ? .good : .hard
            case .nearMiss, .wrong: return .again
            }
        }
    }

    // MARK: - Guided (1.1)

    /// Guided choice answers within this many milliseconds are `good`; slower is `hard`.
    public static let guidedChoiceFastMS = 8_000
    /// Guided `typed`: right, no hints, within this → `easy`; within ``typedFastMS`` → `good`.
    public static let guidedTypedEasyMS = 5_000
    /// Guided `sentenceBuild`: right within this → `easy`; within ``guidedSentenceFastMS`` → `good`.
    /// Tapping five to nine tiles takes longer than typing one word.
    public static let guidedSentenceEasyMS = 10_000
    public static let guidedSentenceFastMS = 25_000

    /// The grade for a guided answer (docs/STUDY-LOOP-1.1.md §3).
    ///
    /// - Wrong → `again`, always.
    /// - `isIntroduction` (a new word's first answer) right → `good`, whatever the time: it moves
    ///   to the first learning step exactly as Good on a flip card does.
    /// - Choice formats: right → `good`, right but slower than ``guidedChoiceFastMS`` → `hard`.
    ///   Never `easy`: a pick among four has a 25 % guess floor.
    /// - `typed` / `sentenceBuild` are free recall, so `easy` is allowed: right, no hints and fast
    ///   → `easy`; right → `good`; slow, a near miss, or any hint → `hard`.
    public static func guidedRating(
        kind: QuestionKind,
        quality: MatchQuality,
        responseMS: Int,
        hintsUsed: Int = 0,
        isIntroduction: Bool = false
    ) -> Rating {
        guard quality != .wrong else { return .again }
        if isIntroduction { return quality == .exact ? .good : .again }
        switch kind {
        case .multipleChoice, .listenChoose, .clozeChoose, .contextGuess, .flip, .introduce:
            guard quality == .exact else { return .again }
            return responseMS <= guidedChoiceFastMS ? .good : .hard
        case .typed, .sentenceBuild:
            if hintsUsed > 0 || quality == .nearMiss { return .hard }
            let easyMS = kind == .typed ? guidedTypedEasyMS : guidedSentenceEasyMS
            let fastMS = kind == .typed ? typedFastMS : guidedSentenceFastMS
            if responseMS <= easyMS { return .easy }
            return responseMS <= fastMS ? .good : .hard
        }
    }
}
