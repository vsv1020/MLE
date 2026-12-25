import SwiftUI
import SwiftData

/// Today — the only screen most users see on most days.
///
/// Layout priority is deliberate: the review CTA is above the daily words, because skipping
/// reviews is what actually loses progress, whereas a new word can wait a day with no cost.
struct HomeView: View {
    @Environment(\.appDependencies) private var dependencies
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = HomeViewModel()
    @State private var isStudying = false
    @State private var studyOptions = ReviewQueueBuilder.Options()
    @State private var isConfirmingStudyAhead = false
    @State private var isShowingMochi = false

    // MARK: Study loop (1.1)

    /// Set by the root session on the library sheet; `nil` in classic style.
    @Environment(\.guidedSetStatus) private var guidedSetStatus
    /// Set alongside ``guidedSetStatus``: how "再来一组" reaches the root session.
    @Environment(NextSetRequest.self) private var nextSetRequest: NextSetRequest?
    @State private var isGuided = false
    @State private var setsToday = 0
    @State private var vocabularyEstimate: Int?
    /// Today's check-in poster, once a set is finished today.
    @State private var checkIn: CheckInCard?
    @State private var showsPlacementInvite = false
    @State private var isPlacing = false

    /// Today lives inside the library sheet presented by the root session, so dismissing it is
    /// how you get back to a card.
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.lg) {
                    header
                    if isGuided {
                        guidedStatusCard
                    } else {
                        statusCard
                    }
                    if showsPlacementInvite {
                        PlacementInviteCard(
                            onStart: { isPlacing = true },
                            onDismiss: dismissPlacementInvite
                        )
                    }
                    // A set picks and introduces its own new words; offering them one by one here
                    // as well would be a second, competing way to start a word.
                    if !isGuided, !visibleDailyEntries.isEmpty {
                        dailyWordsSection
                    }
                    statsRow
                    if isGuided {
                        guidedMochiRow
                    } else {
                        mochiRow
                    }
                    // Study-ahead is about the due pile, which guided style never shows.
                    if !isGuided {
                        studyAheadFooter
                    }
                }
                .padding(Spacing.md)
                .readableWidth()
            }
            .screenBackground()
            .navigationTitle("今天")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if isGuided {
                        streakText
                    } else {
                        streakChip
                    }
                }
            }
            .refreshable { reload() }
            .task { reload() }
            // Reload when the app comes forward — the badge and the due count go stale while
            // it is in the background.
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { reload() }
            }
            .fullScreenCover(isPresented: $isStudying, onDismiss: reload) {
                StudySessionView(options: studyOptions)
            }
            .sheet(isPresented: $isShowingMochi, onDismiss: reload) {
                MochiHomeView()
            }
            .fullScreenCover(isPresented: $isPlacing, onDismiss: reload) {
                PlacementView { _ in isPlacing = false }
            }
            .overlay {
                if model.isLoading && !dependencies.isContentReady {
                    loadingOverlay
                }
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(model.greeting)
                .font(Typography.screenTitle)
                .foregroundStyle(Palette.textPrimary)
            Text(model.todayDescription)
                .font(Typography.caption)
                .foregroundStyle(Palette.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var streakChip: some View {
        HStack(spacing: Spacing.xxs) {
            Image(systemName: "flame.fill")
            Text("\(model.statistics.currentStreak)")
                .monospacedDigit()
        }
        .font(Typography.caption)
        // Grey when the streak is alive but today has no reviews yet — a nudge, not a threat.
        .foregroundStyle(
            model.statistics.currentStreak > 0 && model.statistics.reviewsToday == 0
                ? Palette.textSecondary
                : Palette.brandSecondary
        )
        .accessibilityLabel(streakAccessibilityLabel)
    }

    private var streakText: some View {
        Text("连续 \(model.statistics.currentStreak) 天")
            .font(Typography.caption)
            .monospacedDigit()
            .foregroundStyle(Palette.textSecondary)
            .accessibilityLabel(streakAccessibilityLabel)
    }

    private var streakAccessibilityLabel: String {
        let days = model.statistics.currentStreak
        guard days > 0 else { return "还没有开始连续学习" }
        let suffix = model.statistics.reviewsToday == 0 ? "。今天还没学习。" : ""
        return "连续 \(days) 天\(suffix)"
    }

    // MARK: - Guided status

    /// Guided style: the next set, not the backlog. No due count, no ring — a set takes the most
    /// at-risk cards and leaves the rest, so the pile is not the learner's number to carry
    /// (docs/STUDY-LOOP-1.1.md §4).
    private var guidedStatusCard: some View {
        let status = guidedSetStatus ?? GuidedSetStatus.make(
            stage: nil, introLine: "", itemNumber: 0, itemCount: 0,
            setSize: dependencies.preferences?.effectiveSetSize ?? StudyPreferences.defaultSetSize
        )
        return CardContainer(style: .plain) {
            VStack(alignment: .leading, spacing: Spacing.md) {
                Text(setsToday == 0 ? "今天还没有完成一组" : "今天完成了 \(setsToday) 组")
                    .font(Typography.sectionHeader)
                    .foregroundStyle(Palette.textPrimary)

                // Dismisses: the set lives in the root session behind this sheet. After a finished
                // set it also asks that session for the next one.
                let startsNext: Bool = nextSetRequest != nil && status.startsNextSet(setsToday: setsToday)
                PrimaryButton(
                    startsNext ? status.buttonTitle(setsToday: setsToday) : status.actionTitle,
                    systemImage: startsNext ? "arrow.right" : "arrow.uturn.backward"
                ) {
                    if startsNext { nextSetRequest?.isPending = true }
                    dismiss()
                }
                .accessibilityIdentifier("home.startSet")

                if let checkIn {
                    ShareCardButton(card: .checkIn(checkIn), label: "分享打卡", style: .quiet)
                        .accessibilityIdentifier("today.share.checkin")
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func dismissPlacementInvite() {
        guard let code = dependencies.preferences?.activeLanguageCode else { return }
        try? dependencies.placement.dismissPlacementInvite(languageCode: code)
        showsPlacementInvite = false
    }

    // MARK: - Status

    /// What is waiting, and the way back to it.
    ///
    /// This was one big `Button` covering the whole card, because Today was the app's entry
    /// point and its entire job was to launch a session. The session is the root now, so the
    /// card reports state and the *button inside it* takes you back. Tapping a status readout
    /// and being thrown into a review is the kind of surprise a dashboard should not contain.
    private var statusCard: some View {
        CardContainer(style: .crayon, wobbleSeed: 0x60E0_0001) {
            VStack(alignment: .leading, spacing: Spacing.md) {
                HStack(spacing: Spacing.md) {
                    ZStack {
                        // Only drawn when there is a goal. An empty ring around the due count
                        // would imply the user is failing at a target they never set.
                        if let progress = model.goalProgress {
                            ProgressRing(progress: progress)
                                .frame(width: 92, height: 92)
                        }
                        VStack(spacing: 0) {
                            Text("\(model.reviewsDue)")
                                .font(Typography.statValue)
                                .foregroundStyle(Palette.textPrimary)
                            Text("待复习")
                                .font(Typography.caption)
                                .foregroundStyle(Palette.textSecondary)
                        }
                        .frame(width: 92, height: 92)
                    }

                    VStack(alignment: .leading, spacing: Spacing.xxs) {
                        Text(model.statusTitle)
                            .font(Typography.sectionHeader)
                            .foregroundStyle(Palette.textPrimary)
                        if let goal = model.goalTarget {
                            Text("今天已复习 \(model.statistics.reviewsToday) 张，目标 \(goal) 张")
                                .font(Typography.caption)
                                .foregroundStyle(Palette.textSecondary)
                        } else {
                            Text("今天已复习 \(model.statistics.reviewsToday) 张")
                                .font(Typography.caption)
                                .foregroundStyle(Palette.textSecondary)
                        }
                        if let nextDue = model.nextDueDescription(dependencies: dependencies) {
                            Text(nextDue)
                                .font(Typography.caption)
                                .foregroundStyle(Palette.textTertiary)
                        }
                        if model.statistics.goalMetToday {
                            Chip("目标达成", color: Palette.success, systemImage: "checkmark")
                                .padding(.top, 2)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)

                // Dismisses rather than presenting. The session behind this sheet never ended —
                // it is still holding a card — so "back" is literally what happens, and
                // `StudySessionView` rebuilds its queue on dismiss to pick up anything changed
                // in here. Presenting a second session on top would stack a session over a
                // sheet over a session.
                PrimaryButton("回去学习", systemImage: "arrow.uturn.backward") {
                    dismiss()
                }
            }
        }
    }

    /// Study-ahead, offered only when there is genuinely nothing else, and never silently.
    ///
    /// This used to be the *default*: `startSession(includeAhead: !model.hasWorkToDo)` meant
    /// that the moment you were caught up, tapping the card reviewed cards that were not due
    /// yet. That made the most damaging action in the app its own fallback.
    ///
    /// It is damaging because FSRS derives intervals from reviews that happen near the due
    /// date. Answering a card twelve days early and reporting "I remembered it" tells the model
    /// you retained it for twelve days when you retained it for minutes; stability is
    /// over-estimated and the schedule eventually collapses.
    ///
    /// It stays available because the need is real — a flight tomorrow, no signal — but it is
    /// now an explicit choice with the cost written next to it.
    @ViewBuilder
    private var studyAheadFooter: some View {
        if !model.hasWorkToDo {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text("没有待复习的卡片，也没有新词可以开始了。")
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textSecondary)
                Button("还是想提前学习") { isConfirmingStudyAhead = true }
                    .font(Typography.caption)
                    .foregroundStyle(Palette.brandPrimary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .confirmationDialog(
                "要在卡片到期前提前学习吗？",
                isPresented: $isConfirmingStudyAhead,
                titleVisibility: .visible
            ) {
                Button("提前学习") { startStudyAhead() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("提前回答卡片，会让复习安排以为你记住它的时间比实际更长，之后的间隔就不够准了。出门旅行前可以用一下，但别每天都这样。")
            }
        }
    }

    // MARK: - Daily words

    /// Dismissed words disappear; accepted ones stay put with a check mark for the rest of
    /// the day. Content vanishing the moment you tap it reads as a bug.
    private var visibleDailyEntries: [Entry] {
        model.dailyEntries.filter { !model.dismissedStableIDs.contains($0.stableID) }
    }

    private var dailyWordsSection: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(
                "今日单词",
                subtitle: "已添加 \(model.acceptedStableIDs.count)/\(visibleDailyEntries.count)"
            )

            TabView {
                ForEach(visibleDailyEntries) { entry in
                    DailyWordCard(
                        entry: entry,
                        isAccepted: model.acceptedStableIDs.contains(entry.stableID),
                        onAccept: { model.accept(entry, dependencies: dependencies) },
                        onDismiss: { model.dismiss(entry, dependencies: dependencies) }
                    )
                    .padding(.horizontal, 2)
                    .padding(.bottom, Spacing.lg)
                }
            }
            .tabViewStyle(.page)
            // Fixed height because a paging TabView cannot size to its tallest page, and a
            // varying height would make the whole screen jump between cards.
            .frame(height: 340)
        }
    }

    // MARK: - Stats row

    private var statsRow: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader("你的单词", subtitle: estimateSubtitle)
            HStack(spacing: Spacing.xs) {
                StatTile(
                    value: "\(model.statistics.countsByMaturity[.learning] ?? 0)",
                    label: "学习中",
                    tint: Palette.maturity(.learning)
                )
                StatTile(
                    value: "\(model.statistics.countsByMaturity[.young] ?? 0)",
                    label: "巩固中",
                    tint: Palette.maturity(.young)
                )
                StatTile(
                    value: "\(model.statistics.countsByMaturity[.mature] ?? 0)",
                    label: "已记牢",
                    tint: Palette.maturity(.mature)
                )
            }
        }
    }

    /// Guided style only, and only once there is something to estimate: "0" says nothing.
    private var estimateSubtitle: String? {
        guard isGuided, let vocabularyEstimate, vocabularyEstimate > 0 else { return nil }
        return "词汇量估计 \(vocabularyEstimate.formatted())"
    }

    // MARK: - Mochi

    /// Guided style: a plain row into Mochi's room, at the bottom of the page.
    private var guidedMochiRow: some View {
        Button {
            isShowingMochi = true
        } label: {
            CardContainer(style: .plain) {
                HStack(spacing: Spacing.sm) {
                    Text("麻薯 · \(model.mochiLevel) 级")
                        .font(Typography.bodyEmphasis)
                        .foregroundStyle(Palette.textPrimary)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(Palette.textTertiary)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("麻薯，\(model.mochiLevel) 级")
        .accessibilityHint("打开麻薯的衣橱、贴纸和徽章")
        .accessibilityAddTraits(.isButton)
    }

    /// Mochi's level and star candy, and the door to the wardrobe, stickers and badges.
    private var mochiRow: some View {
        Button {
            isShowingMochi = true
        } label: {
            CardContainer(style: .crayon, wobbleSeed: 0x60E0_0002) {
                HStack(spacing: Spacing.md) {
                    Mascot(mood: .happy, look: model.mochiLook)
                        .frame(width: 58, height: 48)
                    VStack(alignment: .leading, spacing: Spacing.xxs) {
                        Text("麻薯 · \(model.mochiLevel) 级")
                            .font(Typography.sectionHeader)
                            .foregroundStyle(Palette.textPrimary)
                        HStack(spacing: Spacing.xxs) {
                            Image(systemName: "star.fill")
                                .foregroundStyle(Palette.brandSecondary)
                            Text("\(model.candyTotal.formatted()) 颗星星糖")
                                .foregroundStyle(Palette.textSecondary)
                        }
                        .font(Typography.caption)
                        ProgressView(value: model.levelProgress)
                            .tint(Palette.brandSecondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(Palette.textTertiary)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("麻薯，\(model.mochiLevel) 级，\(model.candyTotal) 颗星星糖")
        .accessibilityHint("打开麻薯的衣橱、贴纸和徽章")
        .accessibilityAddTraits(.isButton)
    }

    private var loadingOverlay: some View {
        VStack(spacing: Spacing.sm) {
            ProgressView()
            Text("正在加载词典…")
                .font(Typography.caption)
                .foregroundStyle(Palette.textSecondary)
        }
        .padding(Spacing.lg)
        .background(Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }

    // MARK: - Actions

    private func reload() {
        model.goalTarget = dependencies.preferences.flatMap(\.dailyGoalTarget)
        model.load(dependencies: dependencies)
        loadStudyLoop()
        Task {
            await dependencies.notifications.updateBadge(to: model.statistics.dueNow)
        }
    }

    /// Style, today's sets, the estimate and whether to invite to placement.
    private func loadStudyLoop() {
        guard let preferences = dependencies.preferences else { return }
        let code = preferences.activeLanguageCode
        isGuided = dependencies.studyStyle(for: preferences) == .guided
        showsPlacementInvite = isGuided && dependencies.placement.shouldInviteToPlacement(languageCode: code)
        checkIn = isGuided ? CheckInCardBuilder.today(dependencies: dependencies) : nil
        guard isGuided else { return }
        // `try?` flattens to `StudyDay?`; opening Today is not activity, so nothing is created.
        setsToday = (try? dependencies.review.studyDay(
            for: Date(), preferences: preferences, createIfMissing: false
        ))?.setsCompleted ?? 0
        vocabularyEstimate = (try? dependencies.progress.vocabularyEstimate(
            languageCode: code, preferences: preferences
        ))?.total
    }

    /// The one path that still presents its own session, because it is genuinely a different
    /// one: `includeAhead` pulls cards the root session deliberately refuses to show.
    private func startStudyAhead() {
        guard let preferences = dependencies.preferences else { return }
        studyOptions = ReviewQueueBuilder.Options(
            maxCards: preferences.maxReviewsPerSession,
            maxNewCards: preferences.newWordsPerDay,
            languageCode: preferences.activeLanguageCode,
            includeAhead: true
        )
        isStudying = true
    }
}

#Preview {
    HomeView()
}
