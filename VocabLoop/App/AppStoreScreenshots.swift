import Foundation
import SwiftData
import OSLog

/// App Store screenshot mode: `-appStoreScreenshots`.
///
/// Launched with that argument (by `VocabLoopUITests/AppStoreScreenshotTests`, run from
/// `.github/workflows/screenshots.yml`), a debug build wipes itself to a fresh install, skips the
/// first run and seeds a believable adult learner of English in guided style: placed at B1 three
/// weeks ago, a few hundred words learned or marked known, 21 study days at about 85 % accuracy,
/// and one set waiting — so every screenshot is a real frame of the real app, with numbers the
/// app's own services computed.
///
/// The waiting set is fixed: items 1–3 are warm-up reviews, 4, 6 and 8 the new words
/// (``newHeadwords``), 5, 7 and 9 the other reviews, 10–12 the new words again.
///
/// Everything that acts lives under `#if DEBUG`; in a release build ``isActive`` is a constant
/// `false` and the argument does nothing. Without the argument nothing here runs at all, so the
/// unit and UI suites see the app exactly as before.
enum AppStoreScreenshots {
    static let launchArgument = "-appStoreScreenshots"

    /// `true` only in a debug build launched with ``launchArgument``.
    static let isActive: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains(launchArgument)
        #else
        return false
        #endif
    }()

    #if DEBUG

    /// What the purchase button shows, since the simulator has no App Store product to load.
    /// The U.S. price of the Plus lifetime purchase (`docs/APP-STORE-LISTING.md` §4).
    static let displayPrice = "¥198"

    static let languageCode = LearningLanguage.english.rawValue

    /// Due reviews the set warms up with: the three most likely to be remembered.
    static let warmUpHeadwords = ["improve", "require", "benefit"]
    /// The other due reviews, most at risk first. The first is item 5, answered wrongly for the
    /// second screenshot.
    static let reviewHeadwords = ["avoid", "recommend", "encourage"]
    /// The set's new words, in frequency order. The first is item 4, the first screenshot.
    static let newHeadwords = ["afford", "appreciate", "deadline"]

    /// The placement check as it was answered: from A2, right up to B2 and back, settling
    /// between B1 and B2. ``PlacementEngine`` reads it as "从 B1 开始".
    static let placementAnswers: [PlacementAnswer] = [
        .right, .right, .right, .right, .right, .wrong, .wrong,
        .right, .right, .right, .dontKnow, .right, .right, .dontKnow, .dontKnow,
    ]

    private static let studiedDaysBeforeToday = 21
    private static let learnedB1 = 290
    private static let knownB1 = 240
    private static let learnedB2 = 80
    private static let knownB2 = 70
    private static let candyTotal = 1_520

    private static let seededKey = "appStoreScreenshots.seeded"
    private static let logger = Logger(subsystem: "com.vocabloop.app", category: "screenshots")

    /// The guided formats a screenshot run asks, first buildable one first. Only choice formats,
    /// so the capture can answer every item by tapping an option.
    static func guidedFormats(for phase: LearningPhase) -> [QuestionKind] {
        phase == .new ? [.contextGuess, .multipleChoice] : [.clozeChoose, .multipleChoice]
    }

    /// The engine after ``placementAnswers``. Used to seed the profile and to show the result
    /// screen, so the two agree.
    static func placementEngine() -> PlacementEngine {
        var engine = PlacementEngine()
        for answer in placementAnswers {
            engine.record(answer)
        }
        return engine
    }

    // MARK: - Reset

    /// Put the app back to a fresh install with the first run already finished.
    ///
    /// Runs in `VocabLoopApp.init`, before the store is opened: the store files are deleted, the
    /// defaults domain is cleared (which also forgets the content-pack versions, so the packs
    /// re-import), and onboarding and the auth landing are marked done. The Live Activity toggle
    /// is switched off so nothing appears on the Lock Screen or asks for anything mid-capture.
    /// Notification permission is only ever requested from Settings, so nothing to do there.
    static func resetToFreshInstall() {
        let defaults = UserDefaults.standard
        if let domain = Bundle.main.bundleIdentifier {
            defaults.removePersistentDomain(forName: domain)
        }
        let fileManager = FileManager.default
        let store = PersistenceController.storeURL.path(percentEncoded: false)
        for suffix in ["", "-wal", "-shm"] where fileManager.fileExists(atPath: store + suffix) {
            try? fileManager.removeItem(atPath: store + suffix)
        }
        defaults.set(true, forKey: "onboarding.completed")
        defaults.set(true, forKey: "auth.landingShown")
        defaults.set(false, forKey: StudyActivityController.enabledKey)
        defaults.set(false, forKey: seededKey)
    }

    // MARK: - Seed

    /// Seed the demo learner into the active (guest) account. Once per launch.
    @MainActor
    static func seedDemoLibrary(into dependencies: AppDependencies, now: Date = Date()) {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: seededKey) else { return }
        do {
            try seed(dependencies, now: now)
            defaults.set(true, forKey: seededKey)
        } catch {
            logger.error("Screenshot seed failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    @MainActor
    private static func seed(_ dependencies: AppDependencies, now: Date) throws {
        let context = dependencies.context
        let account = try context.activeAccount()
        guard let preferences = account.preferences else { return }

        // Preferences: English, guided sets of 12 with 3 new words.
        preferences.activeLanguageCode = languageCode
        preferences.studyStyle = .guided
        preferences.setSize = 12
        preferences.newPerSet = newHeadwords.count
        preferences.quizModesEnabled = true
        preferences.enabledDirections = [.recognition]
        preferences.touch(now)
        try context.save()

        // Placement: the floor, ceiling and known bands come from the real service.
        try dependencies.placement.apply(placementEngine().result, preferences: preferences, now: now)

        let calendar = StudyCalendar(preferences: preferences)
        let day: TimeInterval = 86_400

        // MARK: Words

        let scripted = warmUpHeadwords + reviewHeadwords + newHeadwords
        let scriptedIDs = Set(scripted.map { Entry.makeStableID(language: languageCode, headword: $0) })
        let code = languageCode
        let entries = try context.fetch(
            FetchDescriptor<Entry>(predicate: #Predicate { $0.languageCode == code })
        )
        func words(in band: CEFRLevel) -> [Entry] {
            entries
                .filter { $0.cefr == band && !scriptedIDs.contains($0.stableID) }
                .sorted { lhs, rhs in
                    let a = lhs.frequencyRank ?? Int.max
                    let b = rhs.frequencyRank ?? Int.max
                    return a == b ? lhs.stableID < rhs.stableID : a < b
                }
        }
        let b1 = words(in: .b1)
        let b2 = words(in: .b2)

        // Learned in the app: in review, the next one days or weeks away, never today.
        let learned: [Entry] = Array(b1.prefix(learnedB1)) + Array(b2.prefix(learnedB2))
        var matureWords = 0
        for (index, entry) in learned.enumerated() {
            let cards = try dependencies.review.enroll(entry: entry, preferences: preferences, now: now)
            let isMature = index % 3 == 0
            if isMature { matureWords += 1 }
            let interval: Double = isMature ? Double(25 + (index * 7) % 40) : Double(8 + index % 12)
            let reviewedDaysAgo: Double = Double(index % 4 + 1)
            let reviewedAt = now.addingTimeInterval(-reviewedDaysAgo * day)
            for card in cards {
                card.schedulingState = SchedulingState(
                    phase: .review,
                    stability: interval,
                    difficulty: 4 + Double(index % 4) * 0.5,
                    intervalDays: interval,
                    due: reviewedAt.addingTimeInterval(interval * day),
                    lastReviewedAt: reviewedAt,
                    reps: isMature ? 6 + index % 4 : 3 + index % 2,
                    lapses: index % 9 == 0 ? 1 : 0,
                    stepIndex: 0
                )
                card.touch(now)
            }
        }

        // The six due reviews. All on a 10-day interval, so the longer ago one was seen the less
        // likely it is remembered: that orders the set (see `SetBuilder.build`).
        let elapsed: [Double] = [10.1, 10.2, 10.3, 14.0, 12.0, 11.0]
        for (headword, elapsedDays) in zip(warmUpHeadwords + reviewHeadwords, elapsed) {
            guard let entry = try scriptedEntry(headword, context: context) else { continue }
            let cards = try dependencies.review.enroll(entry: entry, preferences: preferences, now: now)
            let reviewedAt = now.addingTimeInterval(-elapsedDays * day)
            for card in cards {
                card.schedulingState = SchedulingState(
                    phase: .review,
                    stability: 10,
                    difficulty: 5,
                    intervalDays: 10,
                    due: reviewedAt.addingTimeInterval(10 * day),
                    lastReviewedAt: reviewedAt,
                    reps: 4,
                    lapses: 0,
                    stepIndex: 0
                )
                card.touch(now)
            }
        }

        // The new words: enrolled and never answered, so the set takes exactly these.
        for headword in newHeadwords {
            guard let entry = try scriptedEntry(headword, context: context) else { continue }
            _ = try dependencies.review.enroll(entry: entry, preferences: preferences, now: now)
        }

        // Words marked "我认识".
        let known: [Entry] = Array(b1.dropFirst(learnedB1).prefix(knownB1))
            + Array(b2.dropFirst(learnedB2).prefix(knownB2))
        let profile = try dependencies.placement.profile(languageCode: languageCode)
        profile.knownEntryStableIDs = known.map(\.stableID)
        profile.touch(now)
        try context.save()

        // MARK: Study days and daily snapshots

        // Today is left empty: the set the capture plays is today's.
        let estimate = try dependencies.progress.vocabularyEstimate(
            languageCode: languageCode, preferences: preferences
        )
        let todayNoon = calendar.dayStart(for: now).addingTimeInterval(8 * 3_600)
        let setsPerDay = [1, 2, 1, 3, 2, 1, 2]
        var lifetimeReviews = 0
        var goalDays = 0
        for offset in 1...studiedDaysBeforeToday {
            let date = todayNoon.addingTimeInterval(-Double(offset) * day)
            guard let studyDay = try dependencies.review.studyDay(
                for: date, preferences: preferences, createIfMissing: true
            ) else { continue }
            let sets = setsPerDay[offset % setsPerDay.count]
            let reviews = sets * 12
            let correct = Int((Double(reviews) * 0.85).rounded())
            studyDay.reviewsCompleted = reviews
            studyDay.setReviewsCompleted = reviews
            studyDay.setsCompleted = sets
            studyDay.correctCount = correct
            studyDay.newCardsIntroduced = sets * 3
            studyDay.studySeconds = reviews * 13
            studyDay.goalMet = true
            goalDays += 1
            lifetimeReviews += reviews

            let snapshot = ProgressSnapshot(
                userID: account.userID, dayKey: calendar.dayKey(for: date), languageCode: languageCode,
                dayStart: calendar.dayStart(for: date), now: date
            )
            snapshot.estimateAtDayStart = max(0, estimate.total - offset * 14)
            snapshot.vocabularyEstimate = max(0, estimate.total - (offset - 1) * 14)
            snapshot.learnedAtDayStart = max(0, estimate.learnedCount - offset * 9)
            snapshot.learnedCount = max(0, estimate.learnedCount - (offset - 1) * 9)
            snapshot.formatAnswered = [QuestionKind.clozeChoose.rawValue: reviews]
            snapshot.formatCorrect = [QuestionKind.clozeChoose.rawValue: correct]
            snapshot.setsCompleted = sets
            context.insert(snapshot)

            if offset == studiedDaysBeforeToday {
                profile.firstSetDayKey = snapshot.dayKey
            }
        }
        // Both reports were opened when they were due, so the set summary does not offer one.
        profile.seenReportDays = ProgressService.reportDays
        try context.save()

        // MARK: Badges

        // Every badge this history has earned, plus the two clock badges — granted up front so
        // nothing pops up over a screenshot.
        let engagementProfile = try dependencies.engagement.profile()
        engagementProfile.candyTotal = candyTotal
        engagementProfile.candyThisWeek = 164
        engagementProfile.lifetimeReviews = lifetimeReviews
        engagementProfile.quizCorrectTotal = Int((Double(lifetimeReviews) * 0.85).rounded())
        engagementProfile.goalDaysTotal = goalDays
        engagementProfile.bestCombo = 23
        engagementProfile.bestComboThisWeek = 14
        engagementProfile.weekKey = EngagementService.weekKey(for: now, calendar: calendar)
        engagementProfile.lastStudiedAt = now.addingTimeInterval(-day)

        let albums = try dependencies.collection.allProgress(languageCode: languageCode)
        engagementProfile.completedAlbumIDs = albums.filter(\.isComplete).map(\.album.id)

        let earned = AchievementCatalog.evaluate(
            AchievementContext(
                lifetimeReviews: engagementProfile.lifetimeReviews,
                currentStreak: studiedDaysBeforeToday + 1,
                longestStreak: studiedDaysBeforeToday + 1,
                bestCombo: engagementProfile.bestCombo,
                matureWords: matureWords,
                completedAlbums: engagementProfile.completedAlbumIDs.count,
                goalDaysTotal: engagementProfile.goalDaysTotal,
                quizCorrectTotal: engagementProfile.quizCorrectTotal,
                level: RewardEngine.level(forCandy: candyTotal),
                localHour: 12
            ),
            alreadyUnlocked: []
        )
        var unlocked: [UnlockedAchievement] = []
        for (index, id) in (earned + [AchievementID.night_owl, .early_bird]).enumerated() {
            if unlocked.contains(where: { $0.id == id.rawValue }) { continue }
            let daysAgo = Double(max(1, studiedDaysBeforeToday - index))
            unlocked.append(UnlockedAchievement(id: id.rawValue, unlockedAt: now.addingTimeInterval(-daysAgo * day)))
        }
        engagementProfile.unlockedAchievements = unlocked
        engagementProfile.touch(now)
        try context.save()

        dependencies.collection.invalidateCache()
        dependencies.engagement.invalidateAlbumCache()
        logger.info("Screenshot seed: \(learned.count) learned, \(known.count) known, estimate \(estimate.total)")
    }

    @MainActor
    private static func scriptedEntry(_ headword: String, context: ModelContext) throws -> Entry? {
        let entry = try context.entry(stableID: Entry.makeStableID(language: languageCode, headword: headword))
        if entry == nil {
            logger.error("Screenshot seed: no entry for \(headword, privacy: .public)")
        }
        return entry
    }

    #endif
}

/// Guided preview mode, for the second run of `VocabLoopUITests/GuidedWalkthroughTests`: screens a
/// fresh install does not reach by itself. Same rule as ``AppStoreScreenshots``: everything acts
/// only in a debug build, and only with its launch argument.
enum GuidedPreview {
    /// Start from a wiped install; ask recalls as `typed` / `sentenceBuild`, end every set with a
    /// speed round, hold its brief states long enough to photograph, and seed a day-7 report.
    static let richFormatsArgument = "-uiTestingRichFormats"
    /// Start from a wiped install with onboarding still to do, so the beginner walkthrough can
    /// pick Thai and see the placement screen as a new learner does.
    static let freshOnboardingArgument = "-uiTestingFreshOnboarding"
    /// Behave as if Plus had been bought, without writing that anywhere.
    static let plusArgument = "-uiTestingPlus"

    static let richFormats: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains(richFormatsArgument)
        #else
        return false
        #endif
    }()

    static let freshOnboarding: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains(freshOnboardingArgument)
        #else
        return false
        #endif
    }()

    static let grantsPlus: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains(plusArgument)
        #else
        return false
        #endif
    }()

    #if DEBUG
    /// B1–B2 words (long enough for a one-letter typo to count as a near miss), and a first set
    /// dated six study days ago so the day-7 report exists.
    @MainActor
    static func seed(into dependencies: AppDependencies, now: Date = Date()) {
        do {
            let account = try dependencies.context.activeAccount()
            guard let preferences = account.preferences else { return }
            preferences.cefrFloor = .b1
            preferences.cefrCeiling = .b2
            preferences.touch(now)

            let calendar = StudyCalendar(preferences: preferences)
            let firstDay = now.addingTimeInterval(-6 * 86_400)
            let languageCode = preferences.activeLanguageCode
            let dayKey = calendar.dayKey(for: firstDay)
            let profile = try dependencies.context.languageProfile(
                userID: account.userID, languageCode: languageCode, create: true
            )
            profile?.firstSetDayKey = dayKey

            let snapshot = ProgressSnapshot(
                userID: account.userID, dayKey: dayKey, languageCode: languageCode,
                dayStart: calendar.dayStart(for: firstDay), now: firstDay
            )
            snapshot.formatAnswered = [
                QuestionKind.multipleChoice.rawValue: 8, QuestionKind.typed.rawValue: 4,
            ]
            snapshot.formatCorrect = [
                QuestionKind.multipleChoice.rawValue: 6, QuestionKind.typed.rawValue: 2,
            ]
            snapshot.speedBest = 5
            snapshot.speedBestToday = 5
            snapshot.speedScoringVersion = SpeedRound.scoringVersion
            snapshot.setsCompleted = 1
            dependencies.context.insert(snapshot)
            try dependencies.context.save()
        } catch {
            Logger(subsystem: "com.vocabloop.app", category: "preview")
                .error("Guided preview seed failed: \(error.localizedDescription, privacy: .public)")
        }
    }
    #endif
}
