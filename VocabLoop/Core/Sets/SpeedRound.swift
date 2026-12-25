import Foundation

/// A learned word, reduced to what a speed-round item shows.
public struct SpeedWord: Hashable, Sendable {
    public var entryStableID: String
    public var headword: String
    /// The Chinese meaning, as a `multipleChoice` option would show it.
    public var meaning: String
    public var partOfSpeech: PartOfSpeech?
    /// Thai only: the romanization under the word.
    public var reading: String?

    public init(
        entryStableID: String, headword: String, meaning: String, partOfSpeech: PartOfSpeech?,
        reading: String? = nil
    ) {
        self.entryStableID = entryStableID
        self.headword = headword
        self.meaning = meaning
        self.partOfSpeech = partOfSpeech
        self.reading = reading
    }
}

/// "这个词是这个意思吗？" — a headword and a meaning, right half the time.
public struct SpeedRoundItem: Identifiable, Hashable, Sendable {
    public let id: Int
    public let entryStableID: String
    public let headword: String
    public let shownMeaning: String
    /// `true` when ``shownMeaning`` is the word's own meaning.
    public let isMatch: Bool
    public let reading: String?

    public init(
        id: Int, entryStableID: String, headword: String, shownMeaning: String, isMatch: Bool,
        reading: String? = nil
    ) {
        self.id = id
        self.entryStableID = entryStableID
        self.headword = headword
        self.shownMeaning = shownMeaning
        self.isMatch = isMatch
        self.reading = reading
    }
}

/// The 45-second speed round at the end of a set (docs/STUDY-LOOP-1.1.md §4).
///
/// Learned words only, and it never touches scheduling: a yes/no judgement under time pressure
/// says little about recall, and feeding it to FSRS would let a fun minute distort intervals.
/// Score is right answers minus wrong ones, never below zero, so guessing does not pay. The clock is the caller's: this type only knows the
/// items and the score.
public struct SpeedRound: Hashable, Sendable {
    /// Which scoring rule a stored best belongs to. `0` (the stored default) is the first rule,
    /// right answers only; `1` is right minus wrong. A best from another rule is not comparable
    /// and is read as no best at all. Raise this when the rule changes again.
    public static let scoringVersion = 1
    public static let duration: TimeInterval = 45
    /// Learned words needed before a set ends with a speed round.
    public static let minimumLearnedWords = 8
    /// More items than anyone answers in 45 seconds.
    public static let itemCount = 100

    public private(set) var items: [SpeedRoundItem]
    public private(set) var index = 0
    public private(set) var rightCount = 0
    public private(set) var answeredCount = 0

    /// Right minus wrong, never below zero.
    public var score: Int { max(0, rightCount - (answeredCount - rightCount)) }

    public init(words: [SpeedWord], seed: UInt64, count: Int = SpeedRound.itemCount) {
        self.items = Self.makeItems(words: words, seed: seed, count: count)
    }

    /// The item on screen, or `nil` once every item has been answered.
    public var current: SpeedRoundItem? {
        items.indices.contains(index) ? items[index] : nil
    }

    /// Answer the current item ("对" is `true`). Returns whether the answer was right, or `nil`
    /// when there is no item left.
    @discardableResult
    public mutating func answer(saysMatch: Bool) -> Bool? {
        guard let item = current else { return nil }
        let isRight = saysMatch == item.isMatch
        if isRight { rightCount += 1 }
        answeredCount += 1
        index += 1
        return isRight
    }

    /// `count` items over `words`: exactly half true pairs (the extra one of an odd count is
    /// false), in a seeded order. Words cycle in a shuffled order and never repeat back to back;
    /// a false pair borrows the meaning of another word — the same part of speech when one
    /// exists — whose meaning reads differently. Empty when no false pair can be made.
    public static func makeItems(words: [SpeedWord], seed: UInt64, count: Int) -> [SpeedRoundItem] {
        // One word per distinct headword and meaning, in a stable order before the seeded shuffle.
        var seen = Set<String>()
        let pool = words
            .filter { !$0.meaning.isEmpty && !$0.headword.isEmpty }
            .sorted { $0.entryStableID < $1.entryStableID }
            .filter { seen.insert($0.entryStableID).inserted }
        let meanings = Set(pool.map { Entry.normalize($0.meaning) })
        guard pool.count >= 2, meanings.count >= 2, count > 0 else { return [] }

        var generator = SeededGenerator(seed: seed)
        var truths = Array(repeating: true, count: count / 2) + Array(repeating: false, count: count - count / 2)
        truths.shuffle(using: &generator)

        var order: [SpeedWord] = []
        var items: [SpeedRoundItem] = []
        items.reserveCapacity(count)
        for (position, isMatch) in truths.enumerated() {
            if order.isEmpty {
                order = pool.shuffled(using: &generator)
                // A new cycle must not start with the word the last one ended on.
                if let last = items.last, order.first?.entryStableID == last.entryStableID {
                    order.append(order.removeFirst())
                }
            }
            let word = order.removeFirst()
            let shown: String
            if isMatch {
                shown = word.meaning
            } else {
                let own = Entry.normalize(word.meaning)
                let others = pool.filter { Entry.normalize($0.meaning) != own }
                let samePOS = others.filter { $0.partOfSpeech != nil && $0.partOfSpeech == word.partOfSpeech }
                let candidates = samePOS.isEmpty ? others : samePOS
                shown = candidates[Int(generator.next() % UInt64(candidates.count))].meaning
            }
            items.append(SpeedRoundItem(
                id: position, entryStableID: word.entryStableID, headword: word.headword,
                shownMeaning: shown, isMatch: isMatch, reading: word.reading
            ))
        }
        return items
    }
}
