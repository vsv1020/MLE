import Foundation

/// Why an item is in a set.
public enum SetItemRole: String, Codable, Hashable, Sendable {
    /// One of the first two or three: a due review the learner is most likely to get right.
    case warmUp
    /// A new word's first appearance, asked as `contextGuess`. Offers "我认识".
    case newWord
    /// The same word again, at least ``SetBuilder/minimumRecallGap`` items later, in a learning
    /// format.
    case newWordRecall
    /// A due card, most at risk first.
    case review
    /// One of today's words asked again when nothing more is due. Practice only: it is not sent
    /// to the scheduler, so it cannot pull a card's next review forward.
    case retest

    /// `false` for ``retest``, the one role that never reaches ``ReviewService``.
    public var isGraded: Bool { self != .retest }
}

/// A card as the set builder sees it: no SwiftData, so the planning rules are pure.
public struct SetCandidate: Hashable, Sendable {
    public var cardID: String
    public var entryStableID: String
    public var phase: LearningPhase
    /// Recall probability now, `0…1`.
    public var retrievability: Double
    /// The word's topic tags (``Entry/tags``). Only new words need them.
    public var tags: [String]

    public init(
        cardID: String, entryStableID: String, phase: LearningPhase, retrievability: Double,
        tags: [String] = []
    ) {
        self.cardID = cardID
        self.entryStableID = entryStableID
        self.phase = phase
        self.retrievability = retrievability
        self.tags = tags
    }
}

/// One planned item.
public struct SetItem: Identifiable, Hashable, Sendable {
    public var cardID: String
    public var entryStableID: String
    public var role: SetItemRole

    /// A new word appears twice under two roles, so the role is part of the identity.
    public var id: String { "\(role.rawValue)|\(cardID)" }

    public init(cardID: String, entryStableID: String, role: SetItemRole) {
        self.cardID = cardID
        self.entryStableID = entryStableID
        self.role = role
    }

    init(_ candidate: SetCandidate, role: SetItemRole) {
        self.init(cardID: candidate.cardID, entryStableID: candidate.entryStableID, role: role)
    }
}

/// A set, decided up front (docs/STUDY-LOOP-1.1.md §4).
public struct SetPlan: Hashable, Sendable {
    public var items: [SetItem]
    /// Finish with a speed round: at least ``SpeedRound/minimumLearnedWords`` learned words.
    public var hasSpeedRound: Bool
    /// New words in the set (each appears twice).
    public var newWordCount: Int
    /// More due than this set can hold several times over: no new words this set. Never shown as
    /// a number.
    public var isBacklogLarge: Bool

    public static let empty = SetPlan(items: [], hasSpeedRound: false, newWordCount: 0, isBacklogLarge: false)

    public var isEmpty: Bool { items.isEmpty }

    /// For the intro line: "这一组 12 题 · 约 2 分钟".
    public var estimatedMinutes: Int {
        SetBuilder.estimatedMinutes(itemCount: items.count)
    }
}

/// Builds sets. Pure: the caller fetches cards and computes retrievability; this decides which
/// go in and in what order.
public enum SetBuilder {
    /// Due cards beyond this many sets' worth make the backlog "large": the set spends every
    /// slot on reviews and introduces nothing.
    public static let largeBacklogSets = 2
    /// A new word's second appearance comes at least this many positions after its first.
    public static let minimumRecallGap = 4
    /// Seconds an item takes, for the intro line's estimate. 12 items ≈ 2 minutes.
    public static let secondsPerItem = 12.0

    public struct Input: Sendable {
        public var setSize: Int
        public var newPerSet: Int
        /// Due now: reviews and learning steps. Any order.
        public var due: [SetCandidate]
        /// Words to introduce, most useful first: never-answered cards already enrolled, then
        /// words the caller has just enrolled.
        public var newWords: [SetCandidate]
        /// Today's words that are not due, for filling a set when too little is due.
        public var retests: [SetCandidate]
        /// Words past the learning steps, for the speed round rule.
        public var learnedWordCount: Int
        /// Study by topic: new words only from candidates tagged with it. Reviews are unaffected.
        /// Whether the learner may (``PlusFeature/topicStudy``) is the caller's decision.
        public var topic: String?

        public init(
            setSize: Int, newPerSet: Int, due: [SetCandidate], newWords: [SetCandidate],
            retests: [SetCandidate], learnedWordCount: Int, topic: String? = nil
        ) {
            self.setSize = setSize
            self.newPerSet = newPerSet
            self.due = due
            self.newWords = newWords
            self.retests = retests
            self.learnedWordCount = learnedWordCount
            self.topic = topic
        }
    }

    /// Warm-up length: three in a set of 12 or more, two in a smaller one.
    public static func warmUpCount(setSize: Int) -> Int {
        setSize >= 12 ? 3 : 2
    }

    public static func isBacklogLarge(dueCount: Int, setSize: Int) -> Bool {
        dueCount > largeBacklogSets * max(1, setSize)
    }

    /// How many new words a set of this size takes, given what is due. With nothing due a set
    /// would be thin, so it takes up to half its size, but never more than two over `newPerSet`
    /// (and none when `newPerSet` is zero).
    public static func newWordAllowance(setSize: Int, newPerSet: Int, dueCount: Int) -> Int {
        guard !isBacklogLarge(dueCount: dueCount, setSize: setSize) else { return 0 }
        let usual = max(0, newPerSet)
        guard dueCount == 0, usual > 0 else { return usual }
        return min(max(1, setSize) / 2, usual + 2)
    }

    public static func estimatedMinutes(itemCount: Int) -> Int {
        guard itemCount > 0 else { return 0 }
        return max(1, Int((Double(itemCount) * secondsPerItem / 60).rounded()))
    }

    /// The plan:
    ///
    /// 1. warm-up — the two or three due reviews with the highest retrievability;
    /// 2. new words — up to ``newWordAllowance(setSize:newPerSet:dueCount:)``, each appearing
    ///    twice;
    /// 3. the rest — learning steps that are due, then due reviews, lowest retrievability first;
    ///    then, when too little is due, re-tests of today's words;
    /// 4. a speed round when at least eight words are learned.
    ///
    /// One card per word per set (its other directions wait for the next set). New words'
    /// first appearances are spread across the set and their second appearances come after,
    /// so the gap holds whenever the set has room for it.
    public static func build(_ input: Input) -> SetPlan {
        let size = max(1, input.setSize)
        var usedEntries = Set<String>()
        func unique(_ candidates: [SetCandidate]) -> [SetCandidate] {
            var result: [SetCandidate] = []
            for candidate in candidates where !usedEntries.contains(candidate.entryStableID) {
                usedEntries.insert(candidate.entryStableID)
                result.append(candidate)
            }
            return result
        }

        let reviews = input.due.filter { $0.phase == .review }
        let intraday = input.due.filter { $0.phase.isIntraday }
        let backlog = isBacklogLarge(dueCount: input.due.count, setSize: size)

        // 1. Warm-up.
        let byConfidence = reviews.sorted {
            $0.retrievability == $1.retrievability ? $0.cardID < $1.cardID : $0.retrievability > $1.retrievability
        }
        let warmUp = unique(Array(byConfidence.prefix(min(warmUpCount(setSize: size), size))))

        // 2. New words, two slots each.
        let allowance = newWordAllowance(setSize: size, newPerSet: input.newPerSet, dueCount: input.due.count)
        let newSlots = min(allowance, max(0, size - warmUp.count) / 2)
        var newWords: [SetCandidate] = []
        for candidate in input.newWords where candidate.phase == .new && newWords.count < newSlots {
            if let topic = input.topic, !candidate.tags.contains(topic) { continue }
            guard !usedEntries.contains(candidate.entryStableID) else { continue }
            usedEntries.insert(candidate.entryStableID)
            newWords.append(candidate)
        }

        // 3. The rest.
        let warmIDs = Set(warmUp.map(\.cardID))
        let atRisk = reviews.filter { !warmIDs.contains($0.cardID) }.sorted {
            $0.retrievability == $1.retrievability ? $0.cardID < $1.cardID : $0.retrievability < $1.retrievability
        }
        var restSlots = max(0, size - warmUp.count - 2 * newWords.count)
        var rest: [SetItem] = []
        for candidate in unique(intraday + atRisk) {
            guard restSlots > 0 else { break }
            rest.append(SetItem(candidate, role: .review))
            restSlots -= 1
        }
        if restSlots > 0 {
            let lowestFirst = input.retests.sorted {
                $0.retrievability == $1.retrievability ? $0.cardID < $1.cardID : $0.retrievability < $1.retrievability
            }
            for candidate in unique(lowestFirst) {
                guard restSlots > 0 else { break }
                rest.append(SetItem(candidate, role: .retest))
                restSlots -= 1
            }
        }

        let body = layout(
            newWords: newWords.map { SetItem($0, role: .newWord) },
            recalls: newWords.map { SetItem($0, role: .newWordRecall) },
            rest: rest
        )
        let items = warmUp.map { SetItem($0, role: .warmUp) } + body
        return SetPlan(
            items: items,
            hasSpeedRound: input.learnedWordCount >= SpeedRound.minimumLearnedWords && !items.isEmpty,
            newWordCount: newWords.count,
            isBacklogLarge: backlog
        )
    }

    /// First appearances spread evenly through the first `n + r` positions, the rest filling the
    /// gaps in order, second appearances after them in a different order from the first
    /// (``recallOrder(introPositions:firstRecallPosition:)``).
    ///
    /// With `n` new words and `r` other items, the shortest gap between a word's two appearances
    /// is at least `n + r/n - 1`, which is ``minimumRecallGap`` or more whenever the set has room
    /// for it at all.
    static func layout(newWords: [SetItem], recalls: [SetItem], rest: [SetItem]) -> [SetItem] {
        let n = newWords.count
        guard n > 0 else { return rest }
        let m = n + rest.count
        var introPositions = Set<Int>()
        for i in 0..<n { introPositions.insert(i * m / n) }
        var head: [SetItem] = []
        var nextIntro = 0
        var nextRest = 0
        for position in 0..<m {
            if introPositions.contains(position), nextIntro < n {
                head.append(newWords[nextIntro])
                nextIntro += 1
            } else if nextRest < rest.count {
                head.append(rest[nextRest])
                nextRest += 1
            }
        }
        let order = recallOrder(introPositions: (0..<n).map { $0 * m / n }, firstRecallPosition: m)
        return head + order.map { recalls[$0] }
    }

    /// The order the second appearances come in, as indices into the words: reversed, or else
    /// rotated, taking the first order in which every word still waits ``minimumRecallGap``
    /// items. The first appearances' own order when no other one does (four new words and
    /// nothing else leave no room to move).
    static func recallOrder(introPositions: [Int], firstRecallPosition: Int) -> [Int] {
        let n = introPositions.count
        let same = Array(0..<n)
        guard n > 1 else { return same }
        var candidates: [[Int]] = [Array(same.reversed())]
        for shift in 1..<n {
            candidates.append(same.map { ($0 + shift) % n })
        }
        let fits = candidates.first { order in
            order.enumerated().allSatisfy { slot, word in
                firstRecallPosition + slot - introPositions[word] >= minimumRecallGap
            }
        }
        return fits ?? same
    }

    /// The set after the new word at `index` was marked known: that word's two appearances go,
    /// and `replacement` — the next new word, already enrolled — takes the first one's place,
    /// with its second appearance where the old one was (or later, to keep the gap). Items before
    /// `index` are untouched. Without a replacement the set is simply two items shorter.
    public static func replacingNewWord(
        in items: [SetItem], at index: Int, with replacement: SetCandidate?
    ) -> [SetItem] {
        guard items.indices.contains(index), items[index].role == .newWord else { return items }
        let entry = items[index].entryStableID
        let recallIndex = items.indices.first { $0 > index && items[$0].entryStableID == entry && items[$0].role == .newWordRecall }
        var result = items
        if let recallIndex { result.remove(at: recallIndex) }
        result.remove(at: index)
        guard let replacement else { return result }
        result.insert(SetItem(replacement, role: .newWord), at: index)
        let wanted = max(recallIndex ?? result.count, index + minimumRecallGap)
        result.insert(SetItem(replacement, role: .newWordRecall), at: min(wanted, result.count))
        return result
    }
}
