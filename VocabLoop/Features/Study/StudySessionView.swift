import SwiftUI

/// A review session, full-screen.
///
/// Chrome is one progress bar, a close button and an overflow menu. Nothing else may compete
/// for the moment where the user asks themselves "do I remember this?" — that is the single
/// decision the screen exists for.
struct StudySessionView: View {
    /// Where this session sits in the navigation stack, which decides what its leading button
    /// does and whether leaving is even a thing.
    enum Presentation {
        /// Pushed over something else — a deck, or Today. The X closes it.
        case sheet
        /// The root of the app. There is nothing behind it to go back to, so the leading
        /// control opens the library instead of dismissing.
        case root
    }

    let options: ReviewQueueBuilder.Options
    var presentation: Presentation = .sheet

    @Environment(\.appDependencies) private var dependencies
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    @State private var model = StudyViewModel()
    @State private var isConfirmingExit = false
    @State private var isShowingLibrary = false
    /// "Done for today" at the root: the goal screen stays up in its resting form.
    @State private var isRestingForToday = false
    @State private var isShowingMochi = false
    /// The celebration on screen now. The rest wait in ``StudyViewModel/events``.
    @State private var toast: ToastItem?
    @State private var isMochiHopping = false
    @State private var isShowingLanguages = false
    /// Guided style, root only: "今天到这里" was chosen, so the summary rests.
    @State private var isGuidedResting = false
    /// "再来一组" tapped on 今天, inside the library sheet.
    @State private var nextSetRequest = NextSetRequest()

    var body: some View {
        VStack(spacing: 0) {
            // A guided set draws its own, quieter chrome (`GuidedSetView`).
            if model.phase != .guided {
                topBar
            }

            // Wrapped so the toast overlays the content area — under the top bar, over the top of
            // the card, and never over the rating bar at the bottom.
            VStack(spacing: 0) {
                phaseContent
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .top) {
                // No toasts in guided style (docs/STUDY-LOOP-1.1.md §6).
                if let toast, model.phase != .guided, !hidesRewardChrome {
                    RewardToast(event: toast.event) { showNextToast() }
                        .id(toast.id)
                        .padding(.horizontal, Spacing.md)
                        .padding(.top, Spacing.xs)
                        .transition(
                            reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity)
                        )
                }
            }
        }
        // What makes `cardTransition` actually play.
        //
        // The transition has been declared since the first version of this screen and has never
        // once run: a transition only animates inside an animation transaction, and nothing
        // provided one — no `.animation(_:value:)` here, no `withAnimation` around `grade`. Every
        // card change has been a hard cut. Keyed on the card's identity, so revealing an answer
        // or updating a count does not trigger it.
        .animation(Motion.pop(reduceMotion), value: model.currentCard?.cardID)
        .screenBackground()
        // Resting is a property of *this* goal screen. Without the reset it would outlive it —
        // an app left open overnight would greet tomorrow's goal already asleep.
        .onChange(of: model.phase) { _, phase in
            if phase != .goalReached { isRestingForToday = false }
        }
        // Resting belongs to one summary: a new set, or leaving guided style, ends it.
        .onChange(of: model.guided?.stage) { _, stage in
            if stage != .summary { isGuidedResting = false }
        }
        // Drained one at a time; a new event never interrupts the one being shown.
        .onChange(of: model.events) { _, _ in
            if toast == nil { showNextToast() }
        }
        // Mochi hops on a combo milestone. Keyed on the review count so the same milestone
        // reached again later in the session hops again.
        .onChange(of: model.reviewedCount) { _, _ in
            if model.lastComboMilestone != nil { hopMochi() }
        }
        .task { startSession() }
        // "Hey Siri, start reviewing" used to be consumed by Today, which was the app's entry
        // point. It no longer is — at launch this screen is what exists — so the note would have
        // sat unread and the intent would have done nothing at all.
        //
        // Only the root session takes it. A deck-scoped session presented over the root must not
        // swallow an instruction meant for the app as a whole.
        .task { consumeIntentRequest() }
        // A widget tap on a warm app can deliver its URL after the scene is already active, so
        // the note is also picked up the moment it is written.
        .onChange(of: IntentLaunchRequest.shared.pendingAction) { _, action in
            if action != nil { consumeIntentRequest() }
        }
        .onChange(of: scenePhase) { _, phase in
            // A warm launch may have run the task above before the intent wrote its note.
            if phase == .active {
                consumeIntentRequest()
                // A Lock Screen activity that went stale while the app was away is ended rather
                // than revived; the next grade starts a fresh one.
                model.liveActivityDidBecomeActive()
                // An intro, summary or resting screen left from an earlier study day is
                // replaced with today's set.
                if model.phase == .guided, model.guided?.isFromEarlierStudyDay(now: Date()) == true {
                    isGuidedResting = false
                    startSession()
                }
                // Time spent in another app is not recall time; the quiz on screen starts its
                // response clock again rather than grading the answer "slow".
                model.restartQuestionClock()
                model.guided?.restartQuestionClock()
            }
            // The widget reads this file and never the store, so it is refreshed on the way out as
            // well as after each grade. Backgrounding ends nothing on the Lock Screen: the glance
            // is the point.
            if phase == .background, let preferences = dependencies.preferences {
                dependencies.engagement.writeWidgetSnapshot(preferences: preferences, now: Date())
                // The evening "keep your streak" nudge is scheduled on the way out — the only
                // moment we know today's studying is finished for now.
                Task { await dependencies.engagement.refreshStreakReminder(preferences: preferences, now: Date()) }
            }
        }
        .sheet(isPresented: $isShowingLibrary, onDismiss: {
            // Words may have been added, enrolled or suspended in there, so the queue is
            // rebuilt rather than resumed. Reviews already graded are in the store, not in
            // this queue, so nothing is lost by starting again.
            startSession()
            startRequestedSet()
            // A set in progress is kept as it was; the time in the library is not thinking time.
            model.restartQuestionClock()
            model.guided?.restartQuestionClock()
        }) {
            MainTabView()
                .environment(\.guidedSetStatus, guidedStatus)
                .environment(nextSetRequest)
        }
        .sheet(isPresented: $isShowingLanguages, onDismiss: {
            model.restartQuestionClock()
            model.guided?.restartQuestionClock()
        }) {
            LanguageSwitcherSheet {
                // The queue on screen was built for the old language. Same rebuild as closing
                // the library after a switch in Settings: graded reviews are already stored.
                model.start(dependencies: dependencies, options: sessionOptions)
            }
        }
        .sheet(isPresented: $isShowingMochi, onDismiss: {
            // A new outfit or colour should be on the Mochi peeking over the card at once.
            model.refreshEngagement(dependencies: dependencies)
            // Dressing Mochi is not recall time either: the quiz underneath restarts its clock.
            model.restartQuestionClock()
            model.guided?.restartQuestionClock()
        }) {
            MochiHomeView()
        }
        // Leaving a pushed session — "End session", the X, or a swipe — leaves its activity on the
        // Lock Screen for five minutes. The root session never leaves.
        .onDisappear {
            if presentation == .sheet { model.endLiveActivity(.left) }
        }
        .alert("结束这次学习？", isPresented: $isConfirmingExit) {
            Button("继续学习", role: .cancel) {}
            Button("结束学习") { dismiss() }
        } message: {
            Text("已经答过的都保存好了。剩下的 \(model.queue.count) 张卡片仍待复习。")
        }
        .alert("出了点问题", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("好") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    @ViewBuilder
    private var phaseContent: some View {
        switch model.phase {
        case .loading:
            Spacer()
            ProgressView()
            Spacer()

        case .reviewing:
            if let card = model.currentCard {
                QuestionCardView(
                    card: card,
                    question: model.currentQuestion,
                    isAnswerRevealed: model.isAnswerRevealed,
                    isQuestionAnswered: model.isQuestionAnswered,
                    selectedOption: model.selectedOption,
                    typedAnswer: model.typedAnswer,
                    reduceMotion: reduceMotion,
                    onPick: { model.answer(optionIndex: $0) },
                    onSubmitTyped: { model.submitTyped($0) },
                    onGiveUp: { model.giveUpOnQuestion() }
                )
                // Mochi peeks over the card's top edge and reacts to the last answer.
                // Trailing, because the direction badge and headword are centred and the
                // leading corner is under the library button.
                .overlay(alignment: .topTrailing) {
                    if !hidesRewardChrome {
                        mochiButton
                            .offset(x: -18, y: -12)
                    }
                }
                // Identity keyed on the card so SwiftUI treats each card as a new view.
                .id(card.cardID)
                .transition(cardTransition)
                Spacer(minLength: 0)
                bottomControls
            } else {
                Spacer()
            }

        case .goalReached:
            GoalCompleteView(
                model: model,
                onContinue: {
                    isRestingForToday = false
                    model.continueAfterGoal()
                },
                onDone: {
                    // "Done for today" — wired here rather than inside `GoalCompleteView`, which
                    // the sharing workstream owns.
                    model.endLiveActivity(.resting)
                    switch presentation {
                    case .sheet: dismiss()
                    case .root: isRestingForToday = true
                    }
                },
                isResting: isRestingForToday
            )

        case .guided:
            if let guided = model.guided {
                GuidedSetView(
                    session: guided,
                    presentation: presentation,
                    activeLanguage: activeLanguage,
                    look: model.look,
                    isResting: isGuidedResting,
                    onLeading: {
                        switch presentation {
                        case .root: isShowingLibrary = true
                        // Every answer is graded the moment it is given: nothing to confirm.
                        case .sheet: dismiss()
                        }
                    },
                    onLanguage: { isShowingLanguages = true },
                    onMochi: { isShowingMochi = true },
                    onNextSet: {
                        isGuidedResting = false
                        // `startNextSet` reads the topic afresh, so a switch to 不限主题 counts.
                        guided.startNextSet()
                    },
                    onRetry: {
                        isGuidedResting = false
                        guided.start(topic: dependencies.preferences?.studyTopic)
                    },
                    onRest: {
                        switch presentation {
                        case .root: isGuidedResting = true
                        case .sheet: dismiss()
                        }
                    }
                )
            } else {
                Spacer()
                ProgressView()
                Spacer()
            }

        case .finished:
            SessionSummaryView(model: model) {
                switch presentation {
                case .sheet:
                    dismiss()
                case .root:
                    // Nothing behind the root to dismiss to. Re-run `start` first: a card
                    // may have come due, and it introduces new words if any are left. If
                    // there is still nothing, open the library — re-rendering the same
                    // summary made the button look broken, which is exactly how it was
                    // reported.
                    startSession()
                    if model.phase == .finished { isShowingLibrary = true }
                }
            }
        }
    }

    /// Builds the queue, and at the root opens on today's goal screen at rest when the goal is
    /// already met — reopening the app after "Done for today" must not start more cards.
    private func startSession() {
        model.start(dependencies: dependencies, options: sessionOptions)
        if presentation == .root, model.restIfGoalAlreadyMet() {
            isRestingForToday = true
        }
    }

    /// The next set asked for on 今天: the summary's 再来一组 by another door, so it goes straight
    /// in. Taken after the session has rebuilt, which may have changed the style or language.
    private func startRequestedSet() {
        guard nextSetRequest.take(), model.phase == .guided, let guided = model.guided else { return }
        isGuidedResting = false
        guided.startNextSet()
    }

    /// Act on a one-shot instruction left by an App Intent.
    ///
    /// "Start reviewing" no longer has to *start* anything: the root of the app is already a
    /// session holding a card. So the whole job is to make that card visible — close the library
    /// if it is covering it, and re-run `start` if the session had finished.
    private func consumeIntentRequest() {
        guard presentation == .root else { return }
        guard let action = IntentLaunchRequest.shared.take() else { return }
        switch action {
        case .startReview:
            isShowingLibrary = false
            // Asking to study is an answer to "今天到这里" as well.
            isGuidedResting = false
            if model.phase == .finished {
                model.start(dependencies: dependencies, options: sessionOptions)
            } else if model.phase == .goalReached {
                // Asking to review is an answer to "stop or keep going?".
                model.continueAfterGoal()
            }
        case .showMochi:
            // The Mochi widget. Two sheets cannot change in one transaction, so when the library
            // is covering the session it closes first and Mochi's room follows it.
            if isShowingLibrary {
                isShowingLibrary = false
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(450))
                    isShowingMochi = true
                }
            } else {
                isShowingMochi = true
            }
        }
    }

    /// The options the queue is actually built with.
    ///
    /// The root session studies the *active* language only — the one the chip in the top bar
    /// names. Left unscoped it used to mix in every language ever enrolled, so one accidental
    /// switch to Thai, which enrols a batch of Thai words, kept Thai cards coming after switching
    /// back. Read at each `start`, so a switch made in Settings or from the chip applies to the
    /// next rebuild. A session that names its own language — a deck — keeps it.
    private var sessionOptions: ReviewQueueBuilder.Options {
        guard presentation == .root, options.languageCode == nil,
              let code = dependencies.preferences?.activeLanguageCode else { return options }
        var scoped = options
        scoped.languageCode = code
        return scoped
    }

    /// Where the guided set stands, for 今天's call to action in the library sheet. `nil` in
    /// classic style.
    private var guidedStatus: GuidedSetStatus? {
        guard model.phase == .guided else { return nil }
        let guided = model.guided
        return GuidedSetStatus.make(
            stage: guided?.stage,
            introLine: guided?.introLine ?? "",
            itemNumber: guided?.itemNumber ?? 0,
            itemCount: guided?.itemCount ?? 0,
            setSize: dependencies.preferences?.effectiveSetSize ?? StudyPreferences.defaultSetSize
        )
    }

    /// Guided style keeps its quiet screen in the sessions that still run on the classic queue
    /// (a deck, study-ahead): no candy, combo, toasts, flame or Mochi.
    static func hidesRewardChrome(style: StudyStyle, phase: StudyViewModel.Phase) -> Bool {
        style == .guided && phase != .guided
    }

    private var hidesRewardChrome: Bool {
        guard let preferences = dependencies.preferences else { return false }
        return Self.hidesRewardChrome(style: dependencies.studyStyle(for: preferences), phase: model.phase)
    }

    /// The chip naming the language being studied. Root only: a deck session is one deck in one
    /// language, and switching underneath it would leave it studying nothing.
    private var activeLanguage: LearningLanguage? {
        presentation == .root ? dependencies.preferences?.activeLanguage : nil
    }

    /// Spoken instead of the raw glyphs, which VoiceOver would read as "12 slash 30".
    private var countLabel: String {
        let stage = model.hasMovedPastDue ? "，现在在学新词" : ""
        if let goal = model.goalTarget {
            return model.isGoalMet
                ? "今天复习了 \(model.reviewsToday) 张，每日目标 \(goal) 张已完成\(stage)"
                : "今天复习了 \(model.reviewsToday) 张，目标 \(goal) 张\(stage)"
        }
        return "这次复习了 \(model.reviewedCount) 张\(stage)"
    }

    /// Slide when motion is allowed, cross-fade when it is not. Never a 3D flip — it obscures
    /// the text mid-rotation, which is the one thing the user is trying to read.
    private var cardTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(
                // The new card pops up from the table; the old one is flicked away. Scaled from
                // the bottom edge so it grows *up* into place rather than inflating from its
                // middle, which reads as a toy being set down rather than as a zoom.
                insertion: .scale(scale: 0.86, anchor: .bottom).combined(with: .opacity),
                removal: .move(edge: .leading).combined(with: .opacity)
            )
    }

    /// Mochi's reaction to the most recent answer.
    ///
    /// "Forgot" maps to `.encourage`, never to anything sad. A companion that looks disappointed
    /// at an honest answer teaches people to stop answering honestly, and inflated grades are the
    /// one input that quietly ruins every interval FSRS computes afterwards.
    ///
    /// An answered quiz reacts to that answer before it is graded — happy when right, encouraging
    /// when not, exactly like the self-graded faces. A combo milestone outranks the plain rating:
    /// three in a row is a happy hop, five and up a cheer (engagement plan §1.1).
    private var mascotMood: Mascot.Mood {
        if model.isQuestionAnswered, let pending = model.pendingAutoRating {
            return pending == .again ? .encourage : .happy
        }
        if let milestone = model.lastComboMilestone {
            return milestone >= 5 ? .cheer : .happy
        }
        switch model.lastRating {
        case .none: return model.isAnswerRevealed ? .happy : .curious
        case .again?: return .encourage
        case .hard?: return .curious
        case .good?: return .happy
        case .easy?: return .cheer
        }
    }

    /// Mochi, peeking over the card. A button into Mochi's room — the wardrobe, stickers and
    /// badges — so the companion is something to visit, not only something to look at.
    private var mochiButton: some View {
        Button {
            isShowingMochi = true
        } label: {
            Mascot(mood: mascotMood, look: model.look)
                .frame(width: 58, height: 48)
                .contentShape(Rectangle())
        }
        .pressable(scale: 0.92)
        .background { mochiCelebration }
        .offset(y: isMochiHopping ? -10 : 0)
        .accessibilityLabel("麻薯")
        .accessibilityHint("打开麻薯的小屋")
    }

    /// Confetti behind Mochi from a combo of 10, plus a sparkle ring from 20.
    ///
    /// A `background` with its own larger frame, so it spills around Mochi without growing the
    /// button's tap area or moving the card. Keyed on the review count so each milestone plays
    /// its own burst from the start.
    @ViewBuilder
    private var mochiCelebration: some View {
        if let milestone = model.lastComboMilestone, milestone >= 10 {
            ZStack {
                SummaryBurst(count: 12, seed: UInt64(milestone) &* 0x9E37_79B9_7F4A_7C15)
                if milestone >= 20 {
                    SparkleRing()
                }
            }
            .frame(width: 150, height: 150)
            .id(model.reviewedCount)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func hopMochi() {
        guard !reduceMotion else { return }
        withAnimation(Motion.pop(false)) { isMochiHopping = true }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(220))
            withAnimation(Motion.pop(false)) { isMochiHopping = false }
        }
    }

    /// Show the next event that has words, skipping the ones that do not (plain candy).
    private func showNextToast() {
        while let next = model.takeNextEvent() {
            if RewardToast.message(for: next) != nil {
                withAnimation(Motion.pop(reduceMotion)) { toast = ToastItem(event: next) }
                return
            }
        }
        withAnimation(Motion.value(reduceMotion)) { toast = nil }
    }

    // MARK: - Chrome

    private var topBar: some View {
        VStack(spacing: Spacing.xs) {
            HStack(spacing: Spacing.sm) {
                Button {
                    switch presentation {
                    case .root:
                        // No confirmation and no warning about "ending" anything. At the root
                        // the session never ends — you are opening the library and coming back,
                        // and every answer is already written to the store.
                        isShowingLibrary = true
                    case .sheet:
                        // Only confirm when there is something to lose.
                        if model.phase == .reviewing && !model.queue.isEmpty {
                            isConfirmingExit = true
                        } else {
                            dismiss()
                        }
                    }
                } label: {
                    Image(systemName: presentation == .root ? "books.vertical" : "xmark")
                        .font(.body.weight(.semibold))
                        .frame(width: LayoutMetrics.minimumTapTarget, height: LayoutMetrics.minimumTapTarget)
                }
                .foregroundStyle(Palette.textSecondary)
                .accessibilityLabel(presentation == .root ? "打开词库" : "关闭学习")

                // Both hidden once the session is over, so the summary is not read through a
                // 100%-full bar and a redundant count.
                //
                // The overflow `Menu` and the X deliberately stay: `lastGraded` is only cleared
                // inside `undo()`, so `canUndo` survives into `.finished`, and `undo()` sets the
                // phase back to `.reviewing`. This screen is the one place a mis-tapped final
                // grade can be taken back before it reaches FSRS.
                if model.phase == .reviewing || model.phase == .loading {
                    // The bar exists only when there is a goal to fill.
                    //
                    // With an endless queue there is no denominator to invent. The old bar
                    // measured progress through one batch, and batches now refill silently —
                    // so it would have filled up and reset several times a session, which is
                    // worse than showing nothing.
                    if let goalProgress = model.goalProgress {
                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Palette.surfaceRaised)
                                Capsule()
                                    .fill(Palette.brandPrimary)
                                    .frame(width: proxy.size.width * goalProgress)
                                    .animation(Motion.value(reduceMotion), value: goalProgress)
                            }
                        }
                        .frame(height: 5)
                    } else {
                        Spacer()
                    }

                    // A count, never a fraction. Studying as much as you like means the number
                    // has nothing to be out of — and a counter that ticks upward with no ceiling
                    // is the honest readout for it.
                    // With a goal it counts *today*, the same number the bar fills with — it used
                    // to count this session, so a second session read "4 / 30" over a full bar.
                    // Past the goal the fraction gives way to a tick: "34 / 30" looked like the
                    // app had not noticed.
                    HStack(spacing: 2) {
                        if let goal = model.goalTarget {
                            CountingNumber(model.reviewsToday)
                            if model.isGoalMet {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Palette.success)
                            } else {
                                Text("/ \(goal)")
                            }
                        } else {
                            CountingNumber(model.reviewedCount)
                        }
                    }
                    .font(Typography.buttonInterval)
                    // Quietly recoloured once the due pile is done and the session has moved on
                    // to words you have never seen. Colour alone would be a poor signal, which
                    // is why the accessibility label says it in words too.
                    .foregroundStyle(model.hasMovedPastDue ? Palette.brandSecondary : Palette.textSecondary)
                    .animation(Motion.value(reduceMotion), value: model.hasMovedPastDue)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(countLabel)
                } else {
                    Spacer()
                }

                // On every phase, goal screen included: the flame is how today's effort shows up
                // after the session as well as during it.
                if !hidesRewardChrome {
                    StreakFlame(streak: model.streak.current, isLit: model.studiedToday)
                }

                Menu {
                    if model.canUndo {
                        Button {
                            model.undo(dependencies: dependencies)
                        } label: {
                            Label("撤销上一个回答", systemImage: "arrow.uturn.backward")
                        }
                    }
                    if let card = model.currentCard {
                        Button {
                            model.toggleFlag(dependencies: dependencies)
                        } label: {
                            Label(
                                card.isFlagged ? "取消标记" : "标记一下，稍后再看",
                                systemImage: card.isFlagged ? "flag.slash" : "flag"
                            )
                        }
                        Button {
                            model.bury(dependencies: dependencies)
                        } label: {
                            Label("今天先跳过", systemImage: "moon.zzz")
                        }
                        Button(role: .destructive) {
                            model.suspend(dependencies: dependencies)
                        } label: {
                            Label("不再学习这个单词", systemImage: "pause.circle")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.body)
                        .frame(width: LayoutMetrics.minimumTapTarget, height: LayoutMetrics.minimumTapTarget)
                }
                .foregroundStyle(Palette.textSecondary)
                .accessibilityLabel("学习选项")
            }

            // Under the progress row rather than in it, so the row keeps its one job — and on a
            // 375pt phone it has no room left. The combo and candy are reviewing only: the goal
            // and summary screens show their own numbers. The language chip stays on every phase,
            // because "nothing to study" in the wrong language is exactly when it is needed.
            if (model.phase == .reviewing && !hidesRewardChrome) || activeLanguage != nil {
                HStack(spacing: Spacing.xs) {
                    if let activeLanguage {
                        LanguageChip(language: activeLanguage) { isShowingLanguages = true }
                    }
                    if model.phase == .reviewing && !hidesRewardChrome {
                        ComboBanner(combo: model.combo, candy: model.candyTotal)
                    } else {
                        Spacer(minLength: 0)
                    }
                }
            }

            if model.deferredCount > 0 {
                // Say so explicitly. Capping the session and then implying the backlog is
                // gone would be dishonest.
                Text("这次学完后还有 \(model.deferredCount) 张待复习")
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textTertiary)
            }
        }
        .padding(.horizontal, Spacing.md)
        .padding(.bottom, Spacing.xs)
    }

    // MARK: - Bottom controls

    /// Show answer and the rating bar for a flip card; a single Continue for an answered quiz.
    ///
    /// A quiz never shows the rating bar: the app has already graded it (``AutoGrader``), and
    /// offering four faces afterwards would invite regrading a wrong pick as "Got it". Before it is
    /// answered a quiz has nothing down here — its options and "I don't know" are the controls.
    @ViewBuilder
    private var bottomControls: some View {
        if model.isQuizQuestion {
            if model.isQuestionAnswered {
                controlBar {
                    PrimaryButton("继续") {
                        model.continueAfterAnswer(dependencies: dependencies)
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
        } else {
            controlBar {
                if model.isAnswerRevealed {
                    RatingBar(
                        showsIntervals: dependencies.preferences?.showIntervalPreview ?? true,
                        intervalLabel: model.intervalLabel(for:)
                    ) { rating in
                        model.grade(rating, dependencies: dependencies)
                    }
                } else {
                    PrimaryButton("显示答案") {
                        model.revealAnswer()
                    }
                }
            }
        }
    }

    private func controlBar<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: Spacing.sm) {
            content()
        }
        .padding(Spacing.md)
        .readableWidth()
        .background(Palette.canvas)
    }
}

/// One toast on screen, with its own identity so two identical events in a row still each get
/// their full time on screen instead of the second silently reusing the first one's timer.
private struct ToastItem: Identifiable, Equatable {
    let id = UUID()
    let event: EngagementEvent
}

/// The "superstar" ring behind Mochi from a combo of 20: a dotted circle that turns once.
private struct SparkleRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isTurned = false

    var body: some View {
        Circle()
            .stroke(
                Palette.brandSecondary,
                style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [1, 9])
            )
            .frame(width: 84, height: 84)
            .rotationEffect(.degrees(isTurned ? 120 : 0))
            .scaleEffect(isTurned || reduceMotion ? 1 : 0.7)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeOut(duration: 1.4)) { isTurned = true }
            }
    }
}

/// The four rating buttons.
///
/// Fixed order, always labelled, each showing the interval it would produce. Showing the
/// consequence of every choice is what makes a scheduler feel trustworthy rather than
/// arbitrary — it is the difference between "why is this due again already?" and "because I
/// pressed Hard".
struct RatingBar: View {
    let showsIntervals: Bool
    let intervalLabel: (Rating) -> String
    let onRate: (Rating) -> Void

    var body: some View {
        HStack(spacing: Spacing.xs) {
            ForEach(Rating.allCases) { rating in
                Button {
                    onRate(rating)
                } label: {
                    VStack(spacing: 1) {
                        // Words only since 1.1: the emoji faces read as a children's app
                        // (docs/STUDY-LOOP-1.1.md §6). The accessibility labels are unchanged.
                        Text(rating.shortLabel)
                            .font(Typography.buttonLabel)
                        if showsIntervals {
                            Text(intervalLabel(rating))
                                .font(Typography.buttonInterval)
                                .opacity(0.8)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: LayoutMetrics.minimumTapTarget + 22)
                    // Dark ink on a bright fill — see `Palette.onRating`. 5.28:1 at worst.
                    .foregroundStyle(Palette.onRating)
                    .background(Palette.rating(rating))
                    // Each button gets its own wobble seed, so the four read as four separate
                    // drawn shapes rather than one stamp repeated. Derived from `rawValue`, so it
                    // is stable across launches — a border that re-rolls on every appearance
                    // looks like a glitch, not like pencil.
                    //
                    // Amplitude 0.8 against the card's 1.5. The wobble is an absolute distance,
                    // so the same value is a much larger *proportion* of a 66pt button than of a
                    // full-width card: at 1.2 these read as melted rather than drawn.
                    .clipShape(WobbleShape(cornerRadius: Radius.button, amplitude: 0.8, seed: seed(for: rating)))
                    // One stroke doing two jobs.
                    //
                    // It is mandatory, not decorative: a 400-weight fill is only 1.46:1 against
                    // paper, so `Palette.ratingEdge` is what gives the button a boundary at all.
                    //
                    // Its *weight* then carries the emphasis on `Got it`, which in a well-scheduled
                    // deck is the answer four times out of five and which nothing said so.
                    //
                    // Deliberately *only* visual. Making it easier to physically hit needs the row
                    // to reflow, which is a decision worth feeling on a device first.
                    .overlay(
                        WobbleShape(cornerRadius: Radius.button, amplitude: 0.8, seed: seed(for: rating))
                            .stroke(
                                Palette.ratingEdge(rating),
                                lineWidth: rating == .good ? 3.5 : 2
                            )
                    )
                }
                // A candy button: it sits on a base in its own darker edge colour and squashes
                // down into it. The base is the same wobble as the button, or it would peek out
                // as a mismatched second outline.
                .buttonStyle(SquishButtonStyle(
                    base: WobbleShape(cornerRadius: Radius.button, amplitude: 0.8, seed: seed(for: rating)),
                    baseColor: Palette.ratingEdge(rating)
                ))
                .accessibilityLabel(rating.accessibilityDescription)
                .accessibilityValue(showsIntervals ? "下次复习：\(intervalLabel(rating))" : "")
                // Hardware keyboard shortcuts, for iPad and Mac. Free to add, and the way
                // anyone reviewing hundreds of cards a day will actually work.
                .keyboardShortcut(KeyEquivalent(Character("\(rating.rawValue)")), modifiers: [])
            }
        }
    }

    /// A distinct, stable wobble per button.
    ///
    /// Multiplied by a large odd constant rather than used raw: `SeededGenerator` is SplitMix64,
    /// and seeds 1…4 are close enough in its state space that the first few outputs come out
    /// visibly similar — which would defeat the whole point of seeding them separately.
    private func seed(for rating: Rating) -> UInt64 {
        UInt64(rating.rawValue) &* 0x9E37_79B9_7F4A_7C15
    }
}

#Preview {
    StudySessionView(options: ReviewQueueBuilder.Options())
}
