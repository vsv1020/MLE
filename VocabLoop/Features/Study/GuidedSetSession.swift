import Foundation
import SwiftData
import Observation

/// What the screen shows after an answer.
public struct GuidedFeedback: Equatable, Sendable {
    public var isCorrect: Bool
    /// The grade sent to the scheduler; `nil` for a retest, which is practice only.
    public var rating: Rating?
    /// The option tapped, for red/green. `nil` for typed, tiles, "不知道" and self-grading.
    public var chosenIndex: Int?
    /// What was typed, for a `typed` question.
    public var typedAnswer: String?
    /// A typo one edit away from a long word: accepted, graded `hard`.
    public var wasNearMiss: Bool
    public var hintsUsed: Int

    /// Right answers move on by themselves after ``GuidedSetSession/autoAdvanceDelay`` (the
    /// screen may hold while touched); wrong ones wait for "继续" under the word panel. So does a
    /// near miss: the right spelling has to be readable for as long as it takes.
    public var autoAdvances: Bool { isCorrect && !wasNearMiss }
}

/// The numbers on the set summary (docs/STUDY-LOOP-1.1.md §5).
public struct SetSummary: Equatable, Sendable {
    public var itemCount: Int
    /// New words met in this set, not counting ones marked known.
    public var newWords: Int
    public var wordsMarkedKnown: Int
    /// Right answers and answers, leaving out new words' first appearances: a word never seen
    /// before says nothing about how much was remembered.
    public var correctCount: Int
    public var answeredCount: Int
    public var durationSeconds: Int
    /// `nil` when the set had no speed round or it was skipped.
    public var speedScore: Int?
    /// The language's best, including this round. `nil` without a round.
    public var speedBest: Int?
    public var isNewSpeedBest: Bool
    public var vocabularyEstimate: Int
    public var vocabularyChangeToday: Int
    /// Words of this language still in the learning steps. Shown where the estimate or today's
    /// change would read as zero.
    public var wordsInLearning: Int
    /// The band bar: "B1 已掌握 37%".
    public var currentBand: BandProgress?
    /// This set was today's first: the day's goal, and what keeps the streak.
    public var isFirstSetToday: Bool
    public var streak: Int

    public var accuracy: Double? {
        answeredCount > 0 ? Double(correctCount) / Double(answeredCount) : nil
    }
}

/// One guided set: intro line → items → speed round → summary (docs/STUDY-LOOP-1.1.md §4).
///
/// Owned by ``StudyViewModel`` while the study style is guided. Every answer is graded the moment
/// it is given — nothing waits on a Continue tap — so leaving mid-feedback loses nothing. The
/// plan is fixed up front; the only change mid-set is "我认识", which swaps the word for the next
/// new one. There is no undo: a set is short, and every grade is the app's, not the learner's.
@MainActor
@Observable
final class GuidedSetSession {
    enum Stage: Equatable {
        case loading
        /// "这一组 12 题 · 约 2 分钟". Wait for a tap only when ``introRequiresTap``.
        case intro
        /// An item, unanswered or showing ``feedback``.
        case item
        /// The speed round: ready (``speedRoundEndsAt`` is `nil`) or running.
        case speedRound
        case summary
        /// Nothing due, no new word left, nothing to re-test.
        case nothingToStudy
    }

    /// How long a right answer stays on screen before the set moves on.
    static let autoAdvanceDelay: TimeInterval = 0.8

    private(set) var stage: Stage = .loading
    var errorMessage: String?

    // MARK: Plan

    private(set) var plan: SetPlan = .empty
    /// The plan's items as they now stand ("我认识" can swap one).
    private(set) var items: [SetItem] = []
    private(set) var index = 0
    /// "这一组 12 题 · 约 2 分钟".
    private(set) var introLine = ""
    /// `false` only for a set asked for with "再来一组", which goes straight from the line into
    /// the first item. A set built on launch or on coming back to the screen waits for "开始".
    private(set) var introRequiresTap = true
    /// Counts the sets built, so the intro on screen is a new view for each one.
    private(set) var setNumber = 0
    /// When the current set was built.
    private(set) var builtAt: Date?
    /// The topic new words came from, when the learner studies by topic and may.
    private(set) var topic: String?
    /// The language the set was built for.
    private(set) var languageCode: String?
    /// The set is studied in the beginner track (入门模式, docs/STUDY-LOOP-1.1.md §8).
    private(set) var isBeginner = false

    /// A set is under way or finished and on its summary: reopening the screen (closing the
    /// library, returning from a sheet) must not throw it away. ``StudyViewModel`` keeps it.
    var shouldResume: Bool {
        shouldResume(now: Date())
    }

    /// An intro has cost the learner nothing, so it is rebuilt (placement or a topic change may
    /// have moved what the set should hold). A summary is kept only for the day it was earned.
    func shouldResume(now: Date) -> Bool {
        switch stage {
        case .item, .speedRound: return true
        case .summary:
            guard let started = setStartedAt else { return false }
            return isSameStudyDay(started, now)
        case .intro, .loading, .nothingToStudy: return false
        }
    }

    /// An intro or a summary (the resting screen included) left over from an earlier study day,
    /// which the screen replaces when the app comes back.
    func isFromEarlierStudyDay(now: Date) -> Bool {
        guard stage == .intro || stage == .summary, let date = setStartedAt ?? builtAt else { return false }
        return !isSameStudyDay(date, now)
    }

    /// The study day starts at the learner's day-start hour, not at midnight.
    private func isSameStudyDay(_ a: Date, _ b: Date) -> Bool {
        let calendar = dependencies.preferences.map { StudyCalendar(preferences: $0) } ?? StudyCalendar()
        return calendar.isSameDay(a, b)
    }

    var itemCount: Int { items.count }
    /// 1-based, for "3 / 12".
    var itemNumber: Int { min(index + 1, items.count) }

    // MARK: Current item

    private(set) var currentItem: SetItem?
    private(set) var currentCard: Card?
    private(set) var currentQuestion: Question?
    private(set) var questionShownAt: Date?
    private(set) var feedback: GuidedFeedback?
    /// "现在不方便听" was chosen: no more listening questions in this set.
    private(set) var isListeningOff = false
    /// `typed`: hints shown so far, `0…TypedHint.maxLevel`.
    private(set) var hintLevel = 0
    /// `sentenceBuild`: tiles placed, in order.
    private(set) var placedTiles: [SentenceTile] = []

    var isAnswered: Bool { feedback != nil }
    /// "我认识" is offered on a new word's first appearance, until it is answered.
    var canMarkKnown: Bool { currentItem?.role == .newWord && feedback == nil }
    /// `true` when the card is a new word — show "新词" and the band.
    var isNewWord: Bool { currentItem?.role == .newWord }
    var hintText: String {
        guard let question = currentQuestion, question.kind == .typed else { return "" }
        return TypedHint.text(for: question.answerText, level: hintLevel)
    }
    var canRequestHint: Bool {
        currentQuestion?.kind == .typed && feedback == nil && hintLevel < TypedHint.maxLevel
    }
    /// `sentenceBuild`: every tile is placed and the sentence waits for "确定".
    var canSubmitTiles: Bool {
        guard let question = currentQuestion, question.kind == .sentenceBuild, feedback == nil else { return false }
        return !question.tiles.isEmpty && placedTiles.count == question.tiles.count
    }
    /// `sentenceBuild`: tiles not yet placed, in their shuffled order.
    var remainingTiles: [SentenceTile] {
        let placed = Set(placedTiles.map(\.id))
        return (currentQuestion?.tiles ?? []).filter { !placed.contains($0.id) }
    }

    // MARK: Speed round

    private(set) var speedRound: SpeedRound?
    /// `nil` until ``beginSpeedRound(now:)``.
    private(set) var speedRoundEndsAt: Date?
    private(set) var lastSpeedAnswerWasRight: Bool?
    /// The round started without the "开始" screen, so "跳过" stays on offer while it runs.
    private(set) var speedRoundStartedItself = false

    /// UserDefaults key: the learner has started a speed round before.
    static let speedRoundStartedKey = "study.speedRoundStarted"

    // MARK: Results

    private(set) var results: [SetItemResult] = []
    private(set) var wordsMarkedKnown = 0
    private(set) var summary: SetSummary?
    private(set) var setStartedAt: Date?

    // MARK: Internals

    private let dependencies: AppDependencies
    private let defaults: UserDefaults
    @ObservationIgnored private var cardsByID: [String: Card] = [:]
    /// Enrolled never-answered cards the plan did not use: the first stand-ins for "我认识".
    @ObservationIgnored private var spareNewCards: [Card] = []
    @ObservationIgnored private var previousKind: QuestionKind?
    @ObservationIgnored private var hasSpeech = true
    @ObservationIgnored private var setRecord: SetRecord?
    @ObservationIgnored private var speedBestAfterRound: Int?
    @ObservationIgnored private var isNewSpeedBest = false

    init(dependencies: AppDependencies, defaults: UserDefaults = .standard) {
        self.dependencies = dependencies
        self.defaults = defaults
    }

    // MARK: - Starting

    /// Build a set and show its intro line, or ``Stage/nothingToStudy``.
    ///
    /// - Parameter topic: The topic the learner chose. Applied only with
    ///   ``PlusFeature/topicStudy``; ignored otherwise.
    /// - Parameter beginsByItself: The learner asked for another set, so the intro line needs
    ///   no tap.
    func start(topic: String? = nil, now: Date = Date(), beginsByItself: Bool = false) {
        reset()
        setNumber += 1
        builtAt = now
        guard let preferences = dependencies.preferences else {
            stage = .nothingToStudy
            return
        }
        self.topic = dependencies.entitlements.has(.topicStudy) ? topic : nil
        languageCode = preferences.activeLanguageCode
        isBeginner = dependencies.placement.isBeginner(languageCode: preferences.activeLanguageCode, now: now)
        hasSpeech = dependencies.speech.isSupported(preferences.activeLanguage)
        do {
            _ = try dependencies.progress.beginDay(preferences: preferences, now: now)
            introRequiresTap = !beginsByItself
            // One fetch for the set; a failure only narrows the formats to typed and flip.
            try? dependencies.questions.prepare(
                languageCode: preferences.activeLanguageCode,
                nativeCodes: preferences.readingLanguageCodes
            )
            plan = try buildPlan(preferences: preferences, now: now)
            // A topic with no words left must not starve the set of new words.
            if self.topic != nil, plan.newWordCount == 0, !plan.isBacklogLarge,
               preferences.effectiveNewPerSet > 0 {
                self.topic = nil
                plan = try buildPlan(preferences: preferences, now: now)
            }
        } catch {
            errorMessage = error.localizedDescription
            plan = .empty
        }
        items = plan.items
        guard !items.isEmpty else {
            stage = .nothingToStudy
            return
        }
        introLine = "这一组 \(items.count) 题 · 约 \(plan.estimatedMinutes) 分钟"
        stage = .intro
    }

    /// Leave the intro line for the first item.
    func beginItems(now: Date = Date()) {
        guard stage == .intro else { return }
        setStartedAt = now
        stage = .item
        showCurrentItem(now: now)
    }

    /// "再来一组".
    func startNextSet(now: Date = Date()) {
        start(topic: dependencies.preferences?.studyTopic, now: now, beginsByItself: true)
    }

    private func reset() {
        stage = .loading
        errorMessage = nil
        plan = .empty
        items = []
        index = 0
        introLine = ""
        currentItem = nil
        currentCard = nil
        currentQuestion = nil
        questionShownAt = nil
        feedback = nil
        hintLevel = 0
        placedTiles = []
        isListeningOff = false
        introRequiresTap = true
        speedRoundStartedItself = false
        speedRound = nil
        speedRoundEndsAt = nil
        lastSpeedAnswerWasRight = nil
        results = []
        wordsMarkedKnown = 0
        summary = nil
        setStartedAt = nil
        cardsByID = [:]
        spareNewCards = []
        previousKind = nil
        setRecord = nil
        speedBestAfterRound = nil
        isNewSpeedBest = false
    }

    private func buildPlan(preferences: StudyPreferences, now: Date) throws -> SetPlan {
        let context = dependencies.context
        let languageCode = preferences.activeLanguageCode
        let scheduler = preferences.makeScheduler()
        let known = try context.knownWords(languageCode: languageCode)
        let dayStart = StudyCalendar(preferences: preferences).dayStart(for: now)
        let size = preferences.effectiveSetSize

        var cards = try context.fetch(
            FetchDescriptor<Card>(predicate: #Predicate { $0.languageCode == languageCode })
        ).filter(\.isAvailable)

        func candidate(_ card: Card) -> SetCandidate {
            SetCandidate(
                cardID: card.cardID,
                entryStableID: card.entry?.stableID ?? card.cardID,
                phase: card.phase,
                retrievability: scheduler.retrievability(of: card.schedulingState, at: now),
                tags: card.entry?.tags ?? []
            )
        }
        func isKnownNew(_ card: Card) -> Bool {
            guard card.phase == .new, let entry = card.entry else { return false }
            return known.contains(entryStableID: entry.stableID, cefr: entry.cefr)
        }

        let due = cards.filter { $0.phase != .new && $0.isDue(at: now) }
        var newCards = cards.filter { $0.phase == .new && !isKnownNew($0) }
        if let topic = self.topic { newCards = newCards.filter { $0.entry?.tags.contains(topic) ?? false } }

        // Enrol more words only when the cards already waiting cannot fill the set's allowance.
        let allowance = SetBuilder.newWordAllowance(
            setSize: size, newPerSet: preferences.effectiveNewPerSet, dueCount: due.count
        )
        let waitingWords = Set(newCards.compactMap { $0.entry?.stableID }).count
        // In the beginner track, words already waiting without an `introRank` (enrolled before
        // the track, or by classic study) must not keep the curated first words out.
        let waitingInOrder = isBeginner
            ? Set(newCards.compactMap { $0.entry }.filter { $0.introRank != nil }.map(\.stableID)).count
            : waitingWords
        if waitingInOrder < allowance {
            let account = try context.activeAccount()
            let found = try dependencies.dailyWords.nextEntriesToIntroduce(
                for: account, preferences: preferences, limit: allowance - waitingInOrder, topic: topic
            )
            // Words outside the curated order only fill slots nothing waiting can fill.
            let spareSlots = max(0, allowance - waitingWords)
            let entries = isBeginner
                ? found.enumerated().filter { $0.element.introRank != nil || $0.offset < spareSlots }.map(\.element)
                : found
            for entry in entries {
                let created = try dependencies.review.enroll(entry: entry, preferences: preferences, now: now)
                newCards += created
                cards += created
            }
        }
        // Most useful first; a word's recognition card before its other directions.
        let beginner = isBeginner
        newCards.sort { lhs, rhs in
            let a = DailyWordService.introductionKey(
                introRank: lhs.entry?.introRank, frequencyRank: lhs.entry?.frequencyRank, beginner: beginner
            )
            let b = DailyWordService.introductionKey(
                introRank: rhs.entry?.introRank, frequencyRank: rhs.entry?.frequencyRank, beginner: beginner
            )
            if a != b { return a < b }
            if (lhs.direction == .recognition) != (rhs.direction == .recognition) {
                return lhs.direction == .recognition
            }
            return lhs.cardID < rhs.cardID
        }

        let retests = cards.filter { card in
            guard card.phase != .new, !card.isDue(at: now), let last = card.lastReviewedAt else { return false }
            return last >= dayStart
        }
        let learned = try dependencies.progress.learnedEntryIDs(languageCode: languageCode)

        let plan = SetBuilder.build(SetBuilder.Input(
            setSize: size,
            newPerSet: preferences.effectiveNewPerSet,
            due: due.map(candidate),
            newWords: newCards.map(candidate),
            retests: retests.map(candidate),
            learnedWordCount: learned.count,
            topic: topic
        ))
        cardsByID = Dictionary(cards.map { ($0.cardID, $0) }, uniquingKeysWith: { first, _ in first })
        let plannedEntries = Set(plan.items.map(\.entryStableID))
        spareNewCards = newCards.filter { !plannedEntries.contains($0.entry?.stableID ?? $0.cardID) }
        return plan
    }

    // MARK: - Items

    private func showCurrentItem(now: Date) {
        feedback = nil
        hintLevel = 0
        placedTiles = []
        while items.indices.contains(index) {
            let item = items[index]
            if let card = cardsByID[item.cardID], card.entry != nil {
                currentItem = item
                currentCard = card
                currentQuestion = dependencies.questions.makeGuided(
                    for: card, previous: previousKind, hasSpeech: hasSpeech && !isListeningOff,
                    isBeginner: isBeginner
                )
                questionShownAt = now
                return
            }
            // The card went away (deleted from the library mid-set): skip it.
            items.remove(at: index)
        }
        currentItem = nil
        currentCard = nil
        currentQuestion = nil
        questionShownAt = nil
        finishItems(now: now)
    }

    /// A choice question's option.
    func choose(optionIndex: Int, now: Date = Date()) {
        guard let question = currentQuestion, question.kind.isChoice, feedback == nil,
              question.options.indices.contains(optionIndex) else { return }
        answer(quality: optionIndex == question.correctIndex ? .exact : .wrong, chosenIndex: optionIndex, now: now)
    }

    /// A `typed` question's answer.
    func submitTyped(_ text: String, now: Date = Date()) {
        guard let question = currentQuestion, question.kind == .typed, feedback == nil else { return }
        let strictAccents = isBeginner && currentCard?.entry?.language == .french
        let quality = strictAccents
            ? TypedAnswerMatcher.beginnerFrenchMatch(typed: text, answer: question.answerText)
            : TypedAnswerMatcher.match(typed: text, answer: question.answerText)
        answer(quality: quality, typedAnswer: text, now: now)
    }

    /// The next hint for a `typed` question. Each one lowers the grade.
    func requestHint() {
        guard canRequestHint else { return }
        hintLevel += 1
    }

    /// Place a tile. Nothing is submitted until ``submitTiles(now:)``.
    func placeTile(id: Int) {
        guard let question = currentQuestion, question.kind == .sentenceBuild, feedback == nil,
              let tile = remainingTiles.first(where: { $0.id == id }) else { return }
        placedTiles.append(tile)
    }

    /// "确定" under a built sentence.
    func submitTiles(now: Date = Date()) {
        guard canSubmitTiles, let question = currentQuestion else { return }
        let correct = QuestionGenerator.isSentenceCorrect(placed: placedTiles, answer: question.answerText)
        answer(quality: correct ? .exact : .wrong, now: now)
    }

    /// Take a placed tile back.
    func removeTile(id: Int) {
        guard feedback == nil else { return }
        placedTiles.removeAll { $0.id == id }
    }

    /// "不知道": graded as a miss.
    func giveUp(now: Date = Date()) {
        guard currentQuestion != nil, feedback == nil else { return }
        answer(quality: .wrong, gaveUp: true, now: now)
    }

    /// "现在不方便听": the same word as a plain multiple choice, not counted as anything, and no
    /// more listening questions in this set.
    func optOutOfListening(now: Date = Date()) {
        guard stage == .item, feedback == nil, currentQuestion?.kind == .listenChoose,
              let card = currentCard else { return }
        isListeningOff = true
        currentQuestion = dependencies.questions.makeGuided(
            for: card, previous: previousKind, hasSpeech: false, forcing: .multipleChoice,
            isBeginner: isBeginner
        )
        questionShownAt = now
    }

    /// The flip fallback (a word with too few distractors and nothing else to ask): the learner
    /// says whether they remembered.
    func selfGrade(remembered: Bool, now: Date = Date()) {
        guard currentQuestion?.kind == .flip, feedback == nil else { return }
        answer(quality: remembered ? .exact : .wrong, now: now)
    }

    /// "记住了" on a 认识卡: the word goes onto its first learning step, nothing is graded, and
    /// the set moves on. Its second appearance is its first question.
    func finishIntroduction(now: Date = Date()) {
        guard stage == .item, feedback == nil, currentQuestion?.kind == .introduce,
              let card = currentCard, let item = currentItem,
              let preferences = dependencies.preferences else { return }
        let readMS = questionShownAt.map { max(0, Int(now.timeIntervalSince($0) * 1000)) } ?? 0
        if item.role.isGraded {
            do {
                try dependencies.review.introduce(
                    card: card, preferences: preferences, durationMS: readMS, now: now
                )
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        // Kept so the summary counts the new word; accuracy and the format tallies skip it.
        results.append(SetItemResult(
            cardID: card.cardID, role: item.role, kind: .introduce,
            isCorrect: false, responseMS: readMS, rating: nil
        ))
        previousKind = .introduce
        Haptics.tap()
        index += 1
        showCurrentItem(now: now)
    }

    private func answer(
        quality: MatchQuality, chosenIndex: Int? = nil, typedAnswer: String? = nil, gaveUp: Bool = false, now: Date
    ) {
        guard let question = currentQuestion, let card = currentCard, let item = currentItem,
              let preferences = dependencies.preferences else { return }
        let responseMS = questionShownAt.map { max(0, Int(now.timeIntervalSince($0) * 1000)) } ?? 0
        let phaseBefore = card.phase
        let maturityBefore = card.maturity
        let rating = AutoGrader.guidedRating(
            kind: question.kind, quality: quality, responseMS: responseMS,
            hintsUsed: hintLevel, isIntroduction: phaseBefore == .new
        )
        let isCorrect = quality != .wrong && rating != .again

        var sent: Rating?
        if item.role.isGraded {
            do {
                try dependencies.review.grade(
                    card: card, rating: rating, preferences: preferences,
                    durationMS: responseMS, inGuidedSet: true, now: now
                )
                sent = rating
                // Candy, levels, stickers and badges keep working; nothing is shown here.
                _ = try? dependencies.engagement.record(
                    ReviewOutcomeEvent(
                        cardID: card.cardID,
                        entryStableID: card.entry?.stableID ?? "",
                        rating: rating,
                        questionKind: question.kind,
                        wasAutoGraded: question.kind.isAutoGraded,
                        responseMS: responseMS,
                        phaseBefore: phaseBefore,
                        maturityBefore: maturityBefore,
                        maturityAfter: card.maturity,
                        comboAfter: 0,
                        justReachedGoal: false,
                        reviewsToday: 0
                    ),
                    preferences: preferences, now: now
                )
            } catch {
                errorMessage = error.localizedDescription
            }
        }

        results.append(SetItemResult(
            cardID: card.cardID, role: item.role, kind: question.kind,
            isCorrect: isCorrect, responseMS: responseMS, rating: sent
        ))
        feedback = GuidedFeedback(
            isCorrect: isCorrect, rating: sent, chosenIndex: chosenIndex, typedAnswer: typedAnswer,
            wasNearMiss: quality == .nearMiss, hintsUsed: hintLevel
        )
        previousKind = question.kind
        // The spec's feedback: a light tap for right, the error haptic for a wrong answer.
        // "不知道" is honest, not a mistake, and gets none.
        if isCorrect {
            Haptics.tap()
        } else if !gaveUp {
            Haptics.error()
        }
    }

    /// Move on from an answered item: by itself after ``autoAdvanceDelay`` when right, on
    /// "继续" when wrong.
    func advance(now: Date = Date()) {
        guard stage == .item, feedback != nil else { return }
        index += 1
        showCurrentItem(now: now)
    }

    /// "我认识" on a new word: it leaves the set at no cost and the next new word takes its place.
    func markKnown(now: Date = Date()) {
        guard canMarkKnown, let card = currentCard, let entry = card.entry,
              let preferences = dependencies.preferences else { return }
        do {
            try dependencies.placement.markKnown(entry: entry, review: dependencies.review, now: now)
            wordsMarkedKnown += 1
            let replacement = try nextNewWord(preferences: preferences, excluding: entry.stableID, now: now)
            let candidate = replacement.map {
                SetCandidate(
                    cardID: $0.cardID, entryStableID: $0.entry?.stableID ?? $0.cardID,
                    phase: $0.phase, retrievability: 1
                )
            }
            if let replacement { cardsByID[replacement.cardID] = replacement }
            cardsByID[card.cardID] = nil
            items = SetBuilder.replacingNewWord(in: items, at: index, with: candidate)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        showCurrentItem(now: now)
    }

    private func nextNewWord(preferences: StudyPreferences, excluding stableID: String, now: Date) throws -> Card? {
        let planned = Set(items.map(\.entryStableID))
        while let spare = spareNewCards.first {
            spareNewCards.removeFirst()
            guard let entry = spare.entry, entry.stableID != stableID, !planned.contains(entry.stableID),
                  spare.phase == .new, !dependencies.placement.isKnown(entry)
            else { continue }
            return spare
        }
        let account = try dependencies.context.activeAccount()
        guard let entry = try dependencies.dailyWords.nextEntriesToIntroduce(
            for: account, preferences: preferences, limit: 1, topic: topic
        ).first else { return nil }
        let created = try dependencies.review.enroll(entry: entry, preferences: preferences, now: now)
        return created.first { $0.direction == .recognition } ?? created.first
    }

    /// Time away from the question (a sheet, another app) is not recall time.
    func restartQuestionClock(now: Date = Date()) {
        guard stage == .item, feedback == nil, currentQuestion != nil else { return }
        questionShownAt = now
    }

    // MARK: - End of items

    private func finishItems(now: Date) {
        guard let preferences = dependencies.preferences else { return }
        do {
            setRecord = try dependencies.progress.recordSet(results: results, preferences: preferences, now: now)
        } catch {
            errorMessage = error.localizedDescription
        }
        dependencies.engagement.writeWidgetSnapshot(preferences: preferences, now: now)
        Haptics.success()

        if plan.hasSpeedRound || GuidedPreview.richFormats, let round = makeSpeedRound(preferences: preferences, now: now) {
            speedRound = round
            stage = .speedRound
            // From the second round on there is no "开始" screen.
            if hasStartedSpeedRound {
                speedRoundStartedItself = true
                beginSpeedRound(now: now)
            }
        } else {
            makeSummary(now: now)
        }
    }

    private func makeSpeedRound(preferences: StudyPreferences, now: Date) -> SpeedRound? {
        let languageCode = preferences.activeLanguageCode
        let reviewPhase = LearningPhase.review.rawValue
        let relearningPhase = LearningPhase.relearning.rawValue
        guard let cards = try? dependencies.context.fetch(
            FetchDescriptor<Card>(predicate: #Predicate {
                $0.languageCode == languageCode && ($0.phaseRaw == reviewPhase || $0.phaseRaw == relearningPhase)
            })
        ) else { return nil }
        var pool: [Card] = cards
        var minimum = SpeedRound.minimumLearnedWords
        #if DEBUG
        // The guided preview always has a round: any enrolled word of the language will do.
        if GuidedPreview.richFormats {
            let all = FetchDescriptor<Card>(predicate: #Predicate { $0.languageCode == languageCode })
            pool = (try? dependencies.context.fetch(all)) ?? cards
            minimum = 2
        }
        #endif
        let reading = preferences.readingLanguageCodes
        var words: [SpeedWord] = []
        for card in pool {
            guard let entry = card.entry, let sense = entry.primarySense else { continue }
            words.append(SpeedWord(
                entryStableID: entry.stableID, headword: entry.headword,
                meaning: QuestionGenerator.optionText(for: sense, nativeCodes: reading),
                partOfSpeech: sense.partOfSpeech,
                reading: entry.language == .thai ? entry.reading : nil
            ))
        }
        guard Set(words.map(\.entryStableID)).count >= minimum else { return nil }
        let seed = UInt64(bitPattern: Int64(now.timeIntervalSince1970 * 1000))
        let round = SpeedRound(words: words, seed: seed)
        return round.items.isEmpty ? nil : round
    }

    /// The learner has started a round before, on this device or (a best score) on another.
    private var hasStartedSpeedRound: Bool {
        if defaults.bool(forKey: Self.speedRoundStartedKey) { return true }
        guard let code = languageCode else { return false }
        return ((try? dependencies.progress.speedBest(languageCode: code)) ?? 0) > 0
    }

    /// Start the 45-second clock.
    func beginSpeedRound(now: Date = Date()) {
        guard stage == .speedRound, speedRoundEndsAt == nil else { return }
        speedRoundEndsAt = now.addingTimeInterval(SpeedRound.duration)
        defaults.set(true, forKey: Self.speedRoundStartedKey)
    }

    /// "对" (`true`) or "不对". After the clock runs out the round finishes instead.
    func answerSpeed(saysMatch: Bool, now: Date = Date()) {
        guard stage == .speedRound, let endsAt = speedRoundEndsAt else { return }
        guard now < endsAt else {
            finishSpeedRound(now: now)
            return
        }
        lastSpeedAnswerWasRight = speedRound?.answer(saysMatch: saysMatch)
        if speedRound?.current == nil { finishSpeedRound(now: now) }
    }

    /// The clock ran out (the screen calls this from its timer), or every item was answered.
    /// Records the score and shows the summary. Never touches scheduling.
    func finishSpeedRound(now: Date = Date()) {
        guard stage == .speedRound else { return }
        if speedRoundEndsAt != nil, let round = speedRound, let preferences = dependencies.preferences {
            if let outcome = try? dependencies.progress.recordSpeedRound(
                score: round.score, preferences: preferences, now: now
            ) {
                speedBestAfterRound = outcome.best
                isNewSpeedBest = outcome.isNewBest
            }
        }
        makeSummary(now: now)
    }

    /// Skip the speed round: before it starts, or while a round that started by itself runs.
    /// Nothing is recorded.
    func skipSpeedRound(now: Date = Date()) {
        guard stage == .speedRound, speedRoundEndsAt == nil || speedRoundStartedItself else { return }
        speedRound = nil
        speedRoundEndsAt = nil
        makeSummary(now: now)
    }

    private func makeSummary(now: Date) {
        let preferences = dependencies.preferences
        let estimate = preferences.flatMap {
            try? dependencies.progress.vocabularyEstimate(languageCode: $0.activeLanguageCode, preferences: $0)
        }
        let streak = preferences.flatMap { try? dependencies.engagement.streak(preferences: $0, now: now) }
        let snapshot = setRecord?.snapshot
        let total = estimate?.total ?? snapshot?.vocabularyEstimate ?? 0
        let ranRound = speedRoundEndsAt != nil && speedRound != nil
        let scored = results.filter { $0.role != .newWord }
        summary = SetSummary(
            itemCount: results.count,
            newWords: results.filter { $0.role == .newWord }.count,
            wordsMarkedKnown: wordsMarkedKnown,
            correctCount: scored.filter(\.isCorrect).count,
            answeredCount: scored.count,
            durationSeconds: setStartedAt.map { max(0, Int(now.timeIntervalSince($0))) } ?? 0,
            speedScore: ranRound ? speedRound?.score : nil,
            speedBest: ranRound ? speedBestAfterRound : nil,
            isNewSpeedBest: ranRound && isNewSpeedBest,
            vocabularyEstimate: total,
            vocabularyChangeToday: total - (snapshot?.estimateAtDayStart ?? total),
            wordsInLearning: wordsInLearning(languageCode: preferences?.activeLanguageCode),
            currentBand: estimate?.currentBand,
            isFirstSetToday: setRecord?.isFirstSetToday ?? false,
            streak: streak?.current ?? 0
        )
        stage = .summary
    }

    private func wordsInLearning(languageCode: String?) -> Int {
        guard let languageCode else { return 0 }
        let learningPhase = LearningPhase.learning.rawValue
        guard let cards = try? dependencies.context.fetch(
            FetchDescriptor<Card>(predicate: #Predicate {
                $0.languageCode == languageCode && $0.phaseRaw == learningPhase
            })
        ) else { return 0 }
        return Set(cards.compactMap { $0.entry?.stableID }).count
    }
}

/// Plain, adult copy for the guided screens (docs/STUDY-LOOP-1.1.md §6): numbers over adjectives,
/// no 啦 / 哦, no exclamation marks.
enum GuidedCopy {
    /// "新学 4 个词 · 正确率 83% · 用时 4 分 12 秒 · 快答 18（最好 21）".
    static func summaryLine(_ summary: SetSummary) -> String {
        var parts = ["新学 \(summary.newWords) 个词"]
        if let accuracy = summary.accuracy {
            parts.append("正确率 \(Int((accuracy * 100).rounded()))%")
        }
        parts.append("用时 \(duration(summary.durationSeconds))")
        if let score = summary.speedScore {
            parts.append("快答 \(score)（最好 \(summary.speedBest ?? score)）")
        }
        return parts.joined(separator: " · ")
    }

    /// "词汇量估计 2,340（今天 +12）". Where a number would read as zero, the words in learning
    /// take its place: "词汇量估计 2,340（4 个词学习中）", or "4 个词学习中" alone.
    static func estimateLine(_ summary: SetSummary) -> String {
        let change = summary.vocabularyChangeToday
        let learning = summary.wordsInLearning
        if summary.vocabularyEstimate == 0, learning > 0 { return learningLine(learning) }
        if change == 0 {
            let base = "词汇量估计 \(summary.vocabularyEstimate.formatted())"
            return learning > 0 ? "\(base)（\(learningLine(learning))）" : base
        }
        let sign = change >= 0 ? "+" : "−"
        return "词汇量估计 \(summary.vocabularyEstimate.formatted())（今天 \(sign)\(abs(change))）"
    }

    /// "4 个词学习中".
    static func learningLine(_ count: Int) -> String {
        "\(count) 个词学习中"
    }

    /// "时间到 · 得分 12".
    static func timeUpLine(score: Int) -> String {
        "时间到 · 得分 \(score)"
    }

    /// What VoiceOver says once an item is answered.
    static func announcement(isCorrect: Bool, wasNearMiss: Bool, answer: String) -> String {
        if wasNearMiss { return "答对，拼写接近，正确拼写是 \(answer)" }
        return isCorrect ? "答对" : "答错，正确答案是 \(answer)"
    }

    /// "B1 已掌握 37%".
    static func bandLine(_ band: BandProgress) -> String {
        "\(band.band.rawValue) 已掌握 \(Int((band.masteredShare * 100).rounded()))%"
    }

    static func duration(_ seconds: Int) -> String {
        let minutes = seconds / 60
        let rest = seconds % 60
        if minutes == 0 { return "\(rest) 秒" }
        return rest == 0 ? "\(minutes) 分钟" : "\(minutes) 分 \(rest) 秒"
    }
}
