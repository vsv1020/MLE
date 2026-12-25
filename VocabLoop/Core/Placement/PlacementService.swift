import Foundation
import SwiftData

/// One placement question: a headword and four Chinese meanings. "不认识" is always offered
/// beside the options and is not one of them.
public struct PlacementItem: Identifiable, Hashable, Sendable {
    public let entryStableID: String
    public let headword: String
    public let languageCode: String
    public let band: CEFRLevel
    public let options: [QuestionOption]
    public let correctIndex: Int
    /// Thai only: the romanization under the word.
    public let reading: String?

    public var id: String { entryStableID }

    public init(
        entryStableID: String, headword: String, languageCode: String, band: CEFRLevel,
        options: [QuestionOption], correctIndex: Int, reading: String? = nil
    ) {
        self.entryStableID = entryStableID
        self.headword = headword
        self.languageCode = languageCode
        self.band = band
        self.options = options
        self.correctIndex = correctIndex
        self.reading = reading
    }
}

/// Picks placement words: for each band, spread across the band's frequency range rather than
/// all from its common end, so the share it measures is the band's and not its top hundred.
///
/// Main-actor isolated because distractors come from ``QuestionGenerator``, which is.
@MainActor
public struct PlacementSampler {
    /// Frequency strata per band, visited in an order that alternates common and rare halves.
    static let strataOrder = [0, 3, 1, 4, 2, 5]

    private let languageCode: String
    private let byBand: [CEFRLevel: [DistractorCandidate]]
    private let pool: [DistractorCandidate]
    private var drawn: [CEFRLevel: Int] = [:]
    private var used: Set<String> = []
    private var generator: SeededGenerator

    /// - Parameter candidates: The language's words, each with a level. Sorted here, so their
    ///   order does not matter.
    public init(languageCode: String, candidates: [DistractorCandidate], seed: UInt64) {
        self.languageCode = languageCode
        self.pool = candidates
        var byBand: [CEFRLevel: [DistractorCandidate]] = [:]
        for candidate in candidates {
            guard let band = candidate.cefr, PlacementEngine.bands.contains(band) else { continue }
            byBand[band, default: []].append(candidate)
        }
        self.byBand = byBand
        self.generator = SeededGenerator(seed: seed)
        self.ranks = [:]
    }

    /// Frequency ranks by stable ID, for ordering within a band. Filled by ``init(languageCode:entries:nativeCodes:seed:)``;
    /// candidates without one sort by ID.
    private var ranks: [String: Int]

    /// Build from entries: the words of every installed pack, user-added words left out.
    public init(languageCode: String, entries: [Entry], nativeCodes: [String], seed: UInt64) {
        var candidates: [DistractorCandidate] = []
        var ranks: [String: Int] = [:]
        for entry in entries where !entry.isUserCreated {
            guard let candidate = QuestionGenerator.candidate(from: entry, nativeCodes: nativeCodes, isEnrolled: false)
            else { continue }
            candidates.append(candidate)
            if let rank = entry.frequencyRank { ranks[entry.stableID] = rank }
        }
        self.init(languageCode: languageCode, candidates: candidates, seed: seed)
        self.ranks = ranks
    }

    /// `true` when `band` has at least one word.
    public func hasWords(in band: CEFRLevel) -> Bool {
        !(byBand[band] ?? []).isEmpty
    }

    /// The next item at `band`, never repeating a word. `nil` when the band has no word left
    /// that can be asked (one with three valid distractors).
    public mutating func nextItem(band: CEFRLevel) -> PlacementItem? {
        let words = (byBand[band] ?? []).sorted { lhs, rhs in
            let a = ranks[lhs.stableID] ?? Int.max
            let b = ranks[rhs.stableID] ?? Int.max
            return a == b ? lhs.stableID < rhs.stableID : a < b
        }
        guard !words.isEmpty else { return nil }
        let strata = Self.strataOrder.count
        let draw = drawn[band, default: 0]
        drawn[band] = draw + 1

        // Start at this draw's stratum; if it is used up, walk on through the others.
        for offset in 0..<strata {
            let stratum = Self.strataOrder[(draw + offset) % strata]
            let lower = stratum * words.count / strata
            let upper = (stratum + 1) * words.count / strata
            guard lower < upper else { continue }
            let slice = words[lower..<upper].filter { !used.contains($0.stableID) }
            for candidate in slice.shuffled(using: &generator) {
                let distractors = QuestionGenerator.pickDistractors(
                    answer: candidate, pool: pool, seed: generator.next()
                )
                guard distractors.count >= 3 else {
                    used.insert(candidate.stableID)
                    continue
                }
                used.insert(candidate.stableID)
                let correctIndex = Int(generator.next() % 4)
                var options = distractors.map { QuestionOption(id: $0.stableID, text: $0.optionText) }
                options.insert(QuestionOption(id: candidate.stableID, text: candidate.optionText), at: correctIndex)
                return PlacementItem(
                    entryStableID: candidate.stableID, headword: candidate.headword,
                    languageCode: languageCode, band: band,
                    options: options, correctIndex: correctIndex, reading: candidate.reading
                )
            }
        }
        return nil
    }
}

/// How a placement result was applied.
public struct PlacementOutcome: Hashable, Sendable {
    public var result: PlacementResult
    /// The band new words now come from: the first band below 80 % known.
    public var floor: CEFRLevel
    public var ceiling: CEFRLevel
    /// Bands below this one are known. `nil` when placement found nothing known wholesale.
    public var knownBelow: CEFRLevel?
}

/// Placement, known words and the bands studied (docs/STUDY-LOOP-1.1.md §2).
///
/// No entitlement check anywhere: since 1.1 every pack is free (see ``PlusCatalog``), so a
/// learner placed at C1 always has C1 words to learn.
@MainActor
public final class PlacementService {
    private let context: ModelContext

    public init(context: ModelContext) {
        self.context = context
    }

    // MARK: - Profile

    /// The active account's profile for `languageCode`, created on first use.
    public func profile(languageCode: String) throws -> LanguageProfile {
        let userID = try context.activeAccount().userID
        // `create: true` never returns nil.
        return try context.languageProfile(userID: userID, languageCode: languageCode, create: true)!
    }

    /// The one-time "take the placement check" card: shown until placement is taken or the card
    /// is dismissed. Never forced.
    public func shouldInviteToPlacement(languageCode: String) -> Bool {
        guard let userID = try? context.activeAccount().userID,
              let profile = try? context.languageProfile(userID: userID, languageCode: languageCode, create: false)
        else { return true }
        return !profile.hasPlacement && !profile.placementInviteDismissed
    }

    public func dismissPlacementInvite(languageCode: String, now: Date = Date()) throws {
        let profile = try profile(languageCode: languageCode)
        profile.placementInviteDismissed = true
        profile.touch(now)
        try context.save()
    }

    // MARK: - Beginner track

    /// Whether the active account studies `languageCode` in the beginner track (入门模式).
    ///
    /// Also where the track switches itself off: with ``LanguageProfile/beginnerWordLimit``
    /// words in review the choice is written as off, once.
    @discardableResult
    public func isBeginner(languageCode: String, now: Date = Date()) -> Bool {
        guard LearningLanguage(code: languageCode)?.hasBeginnerTrack == true,
              let userID = try? context.activeAccount().userID
        else { return false }
        let existing = (try? context.languageProfile(userID: userID, languageCode: languageCode, create: false)) ?? nil
        guard existing?.isBeginner ?? true else { return false }
        if existing?.beginnerPastLimit == true { return true }
        guard learnedWordCount(languageCode: languageCode) >= LanguageProfile.beginnerWordLimit else { return true }
        if let profile = try? self.profile(languageCode: languageCode) {
            profile.beginnerChoice = false
            profile.beginnerPastLimit = true
            profile.touch(now)
            try? context.save()
        }
        return false
    }

    /// 设置 ▸ 每一组 ▸ 入门模式.
    public func setBeginner(_ isOn: Bool, languageCode: String, now: Date = Date()) throws {
        let profile = try profile(languageCode: languageCode)
        choose(beginner: isOn, on: profile)
        profile.touch(now)
        try context.save()
    }

    private func choose(beginner: Bool, on profile: LanguageProfile) {
        profile.beginnerChoice = beginner
        profile.beginnerPastLimit =
            learnedWordCount(languageCode: profile.languageCode) >= LanguageProfile.beginnerWordLimit
    }

    private func learnedWordCount(languageCode: String) -> Int {
        (try? ProgressService(context: context).learnedEntryIDs(languageCode: languageCode).count) ?? 0
    }

    /// "零基础，从头学": no quiz. New words start at A1 and the beginner track is on. Words
    /// marked "我认识" stay known.
    ///
    /// Does not queue the preferences for sync; the caller does.
    @discardableResult
    public func startFromZero(preferences: StudyPreferences, now: Date = Date()) throws -> PlacementOutcome {
        let profile = try profile(languageCode: preferences.activeLanguageCode)
        let range = Self.range(measured: .a1)
        profile.placedAt = now
        profile.measuredBandRaw = CEFRLevel.a1.rawValue
        profile.bandSharesRaw = [:]
        profile.knownBelowBand = nil
        profile.placementInviteDismissed = true
        choose(beginner: true, on: profile)
        profile.touch(now)
        preferences.cefrFloor = range.floor
        preferences.cefrCeiling = range.ceiling
        preferences.touch(now)
        try context.save()
        return PlacementOutcome(
            result: PlacementResult(responses: []), floor: range.floor, ceiling: range.ceiling, knownBelow: nil
        )
    }

    // MARK: - Running placement

    /// A sampler over the language's words. One fetch; call when the check starts.
    public func makeSampler(languageCode: String, nativeCodes: [String], seed: UInt64) throws -> PlacementSampler {
        let entries = try context.fetch(
            FetchDescriptor<Entry>(predicate: #Predicate { $0.languageCode == languageCode })
        )
        return PlacementSampler(languageCode: languageCode, entries: entries, nativeCodes: nativeCodes, seed: seed)
    }

    // MARK: - Applying a result

    /// Store `result` for the active language and point new words at the measured band.
    ///
    /// - The floor becomes the first band below 80 % known, the ceiling one above it (C1 at most).
    /// - Bands below the floor become known: never introduced, counted in the estimate.
    ///
    /// Does not queue the preferences for sync; the caller does, through
    /// ``AppDependencies/savePreferences()``.
    @discardableResult
    public func apply(_ result: PlacementResult, preferences: StudyPreferences, now: Date = Date()) throws -> PlacementOutcome {
        let profile = try profile(languageCode: preferences.activeLanguageCode)
        profile.placedAt = now
        profile.measuredBandRaw = result.floor.rawValue
        profile.bandSharesRaw = Dictionary(uniqueKeysWithValues: result.shares.map { ($0.key.rawValue, $0.value) })
        let outcome = Self.outcome(for: result)
        profile.knownBelowBand = outcome.knownBelow
        // "学过一些，测一下": the beginner track is off unless the check found only A1.
        if LearningLanguage(code: profile.languageCode)?.hasBeginnerTrack == true {
            choose(beginner: outcome.floor == .a1, on: profile)
        }
        profile.touch(now)
        preferences.cefrFloor = outcome.floor
        preferences.cefrCeiling = outcome.ceiling
        preferences.touch(now)
        try context.save()
        return outcome
    }

    /// How a result applies. Pure.
    public static func outcome(for result: PlacementResult) -> PlacementOutcome {
        PlacementOutcome(
            result: result,
            floor: result.floor,
            ceiling: result.ceiling,
            knownBelow: result.floor > .a1 ? result.floor : nil
        )
    }

    /// The floor and ceiling placement measured at `band`.
    static func range(measured band: CEFRLevel) -> (floor: CEFRLevel, ceiling: CEFRLevel) {
        let bands = PlacementEngine.bands
        let index = bands.firstIndex(of: band) ?? 0
        return (band, bands[min(index + 1, bands.count - 1)])
    }

    /// Point the band range at the newly active language's placement.
    ///
    /// The floor and ceiling are one pair for every language, while placement is per language: a
    /// B2 English learner switching to Thai must not be offered B2 Thai. With a placement for the
    /// new language, its bands apply; without one, a range that came from the previous language's
    /// placement goes back to the defaults (A1–B2). A range the learner set by hand is kept.
    /// Returns `true` when the preferences changed.
    @discardableResult
    public func languageDidChange(from previousCode: String, preferences: StudyPreferences, now: Date = Date()) throws -> Bool {
        let userID = try context.activeAccount().userID
        let newCode = preferences.activeLanguageCode
        guard newCode != previousCode else { return false }
        let floor: CEFRLevel
        let ceiling: CEFRLevel
        if let target = try context.languageProfile(userID: userID, languageCode: newCode, create: false),
           let measured = target.measuredBand {
            let range = Self.range(measured: measured)
            floor = range.floor
            ceiling = range.ceiling
        } else if let previous = try context.languageProfile(userID: userID, languageCode: previousCode, create: false),
                  previous.hasPlacement {
            floor = .a1
            ceiling = .b2
        } else {
            return false
        }
        guard preferences.cefrFloor != floor || preferences.cefrCeiling != ceiling else { return false }
        preferences.cefrFloor = floor
        preferences.cefrCeiling = ceiling
        preferences.touch(now)
        try context.save()
        return true
    }
    // MARK: - Known words

    /// "我认识": the word is known. It is never introduced again and counts in the vocabulary
    /// estimate. Cards created for it that were never answered are removed — they were made a
    /// moment ago by the set that offered it — so neither style can introduce it later.
    public func markKnown(entry: Entry, review: ReviewService, now: Date = Date()) throws {
        let profile = try profile(languageCode: entry.languageCode)
        if !profile.knownEntryStableIDs.contains(entry.stableID) {
            profile.knownEntryStableIDs.append(entry.stableID)
        }
        profile.touch(now)
        try context.save()
        if !entry.cards.isEmpty, entry.cards.allSatisfy({ $0.phase == .new }) {
            try review.unenroll(entry: entry)
        }
    }

    /// Undo "我认识" for one word, e.g. from its detail page.
    public func unmarkKnown(entryStableID: String, languageCode: String, now: Date = Date()) throws {
        let profile = try profile(languageCode: languageCode)
        profile.knownEntryStableIDs.removeAll { $0 == entryStableID }
        profile.touch(now)
        try context.save()
    }

    /// `true` when the word counts as known for the active account.
    public func isKnown(_ entry: Entry) -> Bool {
        let known = (try? context.knownWords(languageCode: entry.languageCode)) ?? .none
        return known.contains(entryStableID: entry.stableID, cefr: entry.cefr)
    }
}
