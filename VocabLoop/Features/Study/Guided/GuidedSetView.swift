import SwiftUI

/// A guided set on screen (docs/STUDY-LOOP-1.1.md §4–§6): the intro line, the items, the speed
/// round and the summary.
///
/// Quiet on purpose. The chrome is one leading button, a thin progress line with "7 / 12", the
/// language and — only when the learner wants it — a small still Mochi. No candy, no combo, no
/// toasts, no particles: the question is the whole screen.
struct GuidedSetView: View {
    let session: GuidedSetSession
    let presentation: StudySessionView.Presentation
    /// The language being studied, named at the root only.
    let activeLanguage: LearningLanguage?
    let look: MochiLook
    /// "今天到这里" was chosen at the root: the summary gives way to a resting screen.
    let isResting: Bool
    let onLeading: () -> Void
    let onLanguage: () -> Void
    let onMochi: () -> Void
    /// "再来一组".
    let onNextSet: () -> Void
    /// "再试一次", and coming back from placement: build again, and wait for "开始".
    let onRetry: () -> Void
    /// "今天到这里".
    let onRest: () -> Void

    @Environment(\.appDependencies) private var dependencies
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPlacing = false

    /// A sheet opened now would eat the round's clock, so the ways into one are hidden.
    private var isSpeedRoundRunning: Bool {
        session.stage == .speedRound && session.speedRoundEndsAt != nil
    }

    /// Switching language mid-set would throw the set away.
    private var canSwitchLanguage: Bool {
        session.stage != .item && session.stage != .speedRound
    }

    private var showsMochi: Bool {
        dependencies.preferences?.showsMochiOnStudyScreen ?? true
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .animation(Motion.phase(reduceMotion), value: session.stage)
        .fullScreenCover(isPresented: $isPlacing, onDismiss: onRetry) {
            PlacementView { _ in isPlacing = false }
        }
        .alert("出了点问题", isPresented: Binding(
            get: { session.errorMessage != nil },
            set: { if !$0 { session.errorMessage = nil } }
        )) {
            Button("好") { session.errorMessage = nil }
        } message: {
            Text(session.errorMessage ?? "")
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch session.stage {
        case .loading:
            ProgressView()
        case .intro:
            GuidedIntroView(
                line: session.introLine,
                requiresTap: session.introRequiresTap,
                onBegin: { session.beginItems() }
            )
            // A rebuilt set (a language switch) gets a new view, so its auto-start runs again.
            .id(session.setNumber)
        case .item:
            if let card = session.currentCard, let question = session.currentQuestion {
                GuidedItemView(session: session, card: card, question: question)
                    // A new view per item: typed text, the hold and the flip start fresh.
                    .id("\(session.itemNumber)|\(card.cardID)|\(question.kind.rawValue)")
                    .transition(.opacity)
            } else {
                ProgressView()
            }
        case .speedRound:
            SpeedRoundView(session: session)
        case .summary:
            if let summary = session.summary {
                if isResting {
                    GuidedRestView(summary: summary, onNextSet: onNextSet)
                } else {
                    SetSummaryView(summary: summary, onNextSet: onNextSet, onRest: onRest)
                }
            } else {
                ProgressView()
            }
        case .nothingToStudy:
            nothingToStudy
        }
    }

    private var nothingToStudy: some View {
        VStack(spacing: Spacing.md) {
            Spacer()
            Text("现在没有可学的词")
                .font(Typography.sectionHeader)
                .foregroundStyle(Palette.textPrimary)
            Text("没有到期的复习，也没有可以开始的新词。重新定级会更新新词的级别范围。")
                .font(Typography.body)
                .foregroundStyle(Palette.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            PrimaryButton("重新定级") { isPlacing = true }
                .frame(maxWidth: 220)
                .accessibilityIdentifier("guided.placement")
            PrimaryButton("再试一次", role: .secondary) { onRetry() }
                .frame(maxWidth: 220)
                .accessibilityIdentifier("guided.retry")
            Spacer()
        }
        .padding(Spacing.lg)
        .readableWidth()
    }

    // MARK: - Chrome

    private var topBar: some View {
        HStack(spacing: Spacing.sm) {
            Button(action: onLeading) {
                Image(systemName: presentation == .root ? "books.vertical" : "xmark")
                    .font(.body.weight(.semibold))
                    .frame(width: LayoutMetrics.minimumTapTarget, height: LayoutMetrics.minimumTapTarget)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(Palette.textSecondary)
            .accessibilityLabel(presentation == .root ? "打开词库" : "关闭学习")
            // At the root this opens the library sheet; in a pushed session it only closes.
            .opacity(isSpeedRoundRunning && presentation == .root ? 0 : 1)
            .disabled(isSpeedRoundRunning && presentation == .root)
            .accessibilityHidden(isSpeedRoundRunning && presentation == .root)

            if session.stage == .item, session.itemCount > 0 {
                ThinBar(value: progress, height: 3)
                Text("\(session.itemNumber) / \(session.itemCount)")
                    .font(Typography.caption)
                    .monospacedDigit()
                    .foregroundStyle(Palette.textSecondary)
                    .accessibilityLabel("第 \(session.itemNumber) 题，共 \(session.itemCount) 题")
                    .accessibilityIdentifier("guided.progress")
            } else {
                Spacer()
            }

            if let activeLanguage, canSwitchLanguage {
                Button(action: onLanguage) {
                    HStack(spacing: 2) {
                        Text(activeLanguage.displayName)
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                    }
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textTertiary)
                    .frame(minHeight: LayoutMetrics.minimumTapTarget)
                    .contentShape(Rectangle())
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("正在学\(activeLanguage.displayName)，点按切换")
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("study.language")
            }

            if showsMochi {
                Button(action: onMochi) {
                    Mascot(mood: .curious, look: look)
                        .still()
                        .frame(width: 30, height: 26)
                        .frame(width: LayoutMetrics.minimumTapTarget, height: LayoutMetrics.minimumTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("麻薯")
                .accessibilityHint("打开麻薯的小屋")
                .opacity(isSpeedRoundRunning ? 0 : 1)
                .disabled(isSpeedRoundRunning)
                .accessibilityHidden(isSpeedRoundRunning)
            }
        }
        .padding(.horizontal, Spacing.sm)
        .padding(.bottom, Spacing.xxs)
    }

    /// Items answered over items in the set: empty on the first question.
    private var progress: Double {
        guard session.itemCount > 0 else { return 0 }
        let answered = session.itemNumber - 1 + (session.isAnswered ? 1 : 0)
        return Double(answered) / Double(session.itemCount)
    }
}

/// "这一组 12 题 · 约 2 分钟". Waits for a tap, except after "再来一组", when the line shows for a
/// moment and the set goes straight in.
struct GuidedIntroView: View {
    let line: String
    let requiresTap: Bool
    let onBegin: () -> Void

    var body: some View {
        VStack(spacing: Spacing.lg) {
            Spacer()
            Text(line)
                .font(Typography.wordTitle)
                .foregroundStyle(Palette.textPrimary)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("guided.intro.line")
            if requiresTap {
                Text("答对自动进入下一题，答错会显示这个词的解释。\n答对后点一下屏幕可以停留。")
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .multilineTextAlignment(.center)
            }
            Spacer()
            if requiresTap {
                PrimaryButton("开始") { onBegin() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("guided.intro.start")
            }
        }
        .padding(Spacing.md)
        .readableWidth()
        .task(id: requiresTap) {
            guard !requiresTap else { return }
            // Long enough to read one line, short enough not to be a step.
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard !Task.isCancelled else { return }
            onBegin()
        }
    }
}

/// After "今天到这里" at the root: what today came to, and the way to one more set.
struct GuidedRestView: View {
    let summary: SetSummary
    let onNextSet: () -> Void
    @Environment(\.appDependencies) private var dependencies
    @State private var checkIn: CheckInCard?
    /// 再来一组 sits where 今天到这里 was a moment ago; a double tap must not start a set.
    @State private var acceptsInput = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.lg) {
            Spacer()
            Text("今天到这里")
                .font(Typography.screenTitle)
                .foregroundStyle(Palette.textPrimary)
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(GuidedCopy.estimateLine(summary))
                    .font(Typography.body)
                    .foregroundStyle(Palette.textSecondary)
                Text("连续 \(summary.streak) 天")
                    .font(Typography.body)
                    .foregroundStyle(Palette.textSecondary)
            }
            if let checkIn {
                ShareCardButton(card: .checkIn(checkIn), label: "分享打卡", style: .quiet)
                    .accessibilityIdentifier("guided.rest.share")
                    .disabled(!acceptsInput)
            }
            Spacer()
            PrimaryButton("再来一组", role: .secondary) { onNextSet() }
                .accessibilityIdentifier("guided.rest.next")
                .disabled(!acceptsInput)
        }
        .task { checkIn = CheckInCardBuilder.today(dependencies: dependencies) }
        .task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            acceptsInput = true
        }
        .padding(Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .readableWidth()
    }
}
