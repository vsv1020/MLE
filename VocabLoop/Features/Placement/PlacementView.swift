import SwiftUI

/// The placement check on screen (定级, docs/STUDY-LOOP-1.1.md §2): one word, four Chinese
/// meanings and "不认识", a thin progress line and no score until the end. The result shows the
/// band to start from and the known share of each band, and one button that applies it.
///
/// Nothing is written until "开始学习": closing half-way changes nothing.
struct PlacementView: View {
    /// Called once the result is applied (with what changed) or when the check is closed
    /// without applying (`nil`).
    let onFinish: (PlacementOutcome?) -> Void

    @Environment(\.appDependencies) private var dependencies
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var session: PlacementSession?
    /// The item that may be answered. Set a moment after it appears, so a double tap on one
    /// item cannot answer the next.
    @State private var readyItemID: String?

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Group {
                if let session {
                    switch session.stage {
                    case .choosing:
                        choosing(session: session)
                    case .startedFromZero:
                        // On its way out: `onFinish` has been called.
                        ProgressView()
                    case .asking:
                        if let item = session.currentItem {
                            asking(session: session, item: item)
                                .id(item.id)
                                .transition(.opacity)
                                .task(id: item.id) {
                                    try? await Task.sleep(for: .milliseconds(300))
                                    guard !Task.isCancelled else { return }
                                    readyItemID = item.id
                                }
                        } else {
                            ProgressView()
                        }
                    case .finished, .applied:
                        PlacementResultView(session: session) { outcome in
                            onFinish(outcome)
                        }
                    }
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .screenBackground()
        .animation(Motion.value(reduceMotion), value: session?.currentItem?.id)
        .task {
            // One fetch of the language's words; created here rather than in `init` so the
            // environment's dependencies are the real ones.
            if session == nil { session = PlacementSession(dependencies: dependencies) }
        }
    }

    /// Also refuses the outgoing item's buttons while it fades.
    private func accepts(_ item: PlacementItem, in session: PlacementSession) -> Bool {
        readyItemID == item.id && session.currentItem?.id == item.id
    }

    private var topBar: some View {
        HStack(spacing: Spacing.sm) {
            Button {
                onFinish(nil)
            } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .frame(width: LayoutMetrics.minimumTapTarget, height: LayoutMetrics.minimumTapTarget)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(Palette.textSecondary)
            .accessibilityLabel("关闭定级")
            .accessibilityIdentifier("placement.close")

            if let session, session.stage == .asking {
                ThinBar(
                    value: GuidedDisplay.placementProgress(
                        itemNumber: session.itemNumber, maxItems: PlacementSession.maxItems
                    ),
                    height: 3
                )
                .accessibilityHidden(true)
                Text("第 \(session.itemNumber) 题")
                    .font(Typography.caption)
                    .monospacedDigit()
                    .foregroundStyle(Palette.textTertiary)
            } else {
                Spacer()
            }
        }
        .padding(.horizontal, Spacing.sm)
    }

    /// The two ways in for a language that can be started from nothing (Thai, French).
    private func choosing(session: PlacementSession) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.md) {
                Text("你学过这门语言吗")
                    .font(Typography.screenTitle)
                    .foregroundStyle(Palette.textPrimary)
                    .padding(.top, Spacing.xl)
                PrimaryButton("零基础，从头学") {
                    if let outcome = session.startFromZero() { onFinish(outcome) }
                }
                .accessibilityIdentifier("placement.zero")
                Text("不用测。从打招呼和数字开始，每个词先看读音和意思，再出题。")
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                PrimaryButton("学过一些，测一下", role: .secondary) { session.takeQuiz() }
                    .accessibilityIdentifier("placement.quiz")
                    .padding(.top, Spacing.sm)
                Text("约 2 分钟，最多 24 个词。结果决定新词从哪个级别开始。")
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let message = session.errorMessage {
                    Text(message)
                        .font(Typography.caption)
                        .foregroundStyle(Palette.danger)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Spacing.md)
            .readableWidth()
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func asking(session: PlacementSession, item: PlacementItem) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.lg) {
                Text(item.headword)
                    .font(Typography.wordDisplay)
                    .foregroundStyle(Palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Spacing.xl)
                    .accessibilityIdentifier("placement.headword")
                if let language = LearningLanguage(code: item.languageCode), language == .thai {
                    HStack(spacing: Spacing.xs) {
                        if dependencies.preferences?.showPhonetics ?? true, let reading = item.reading {
                            Text(reading)
                                .font(Typography.phonetic)
                                .foregroundStyle(Palette.textSecondary)
                        }
                        SpeakerButton(text: item.headword, language: language, size: .title3)
                    }
                }
                Text("选出它的中文意思")
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textTertiary)
                VStack(spacing: Spacing.xs) {
                    ForEach(Array(item.options.enumerated()), id: \.element.id) { index, option in
                        GuidedOptionButton(text: option.text, state: .idle) {
                            guard accepts(item, in: session) else { return }
                            Haptics.tap()
                            session.choose(optionIndex: index)
                        }
                        .accessibilityLabel("选项 \(index + 1)：\(option.text)")
                        .accessibilityIdentifier("placement.option.\(index)")
                    }
                }
                // A fifth control, set apart from the four: an honest "no" is not a fifth guess.
                Button {
                    guard accepts(item, in: session) else { return }
                    Haptics.tap()
                    session.dontKnow()
                } label: {
                    Text("不认识")
                        .font(Typography.bodyEmphasis)
                        .foregroundStyle(Palette.textSecondary)
                        .frame(maxWidth: .infinity, minHeight: LayoutMetrics.minimumTapTarget + 6)
                        .background(Palette.surfaceRaised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .pressable(scale: 0.99, opacity: 0.85)
                .padding(.top, Spacing.sm)
                .accessibilityIdentifier("placement.dontKnow")
            }
            .padding(Spacing.md)
            .readableWidth()
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// "从 B1 开始", the known share per band, and "开始学习".
struct PlacementResultView: View {
    let session: PlacementSession
    let onApplied: (PlacementOutcome?) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.lg) {
                    if let result = session.result, result.itemCount > 0 {
                        Text(GuidedDisplay.placementHeadline(floor: result.floor))
                            .font(Typography.screenTitle)
                            .foregroundStyle(Palette.textPrimary)
                            .padding(.top, Spacing.xl)
                            .accessibilityIdentifier("placement.result")
                        Text(GuidedDisplay.placementExplanation(
                            floor: result.floor, ceiling: result.ceiling, knownBands: result.knownBands
                        ))
                        .font(Typography.body)
                        .foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                        VStack(alignment: .leading, spacing: Spacing.sm) {
                            Text("各级别估计认识的比例")
                                .font(Typography.caption)
                                .foregroundStyle(Palette.textTertiary)
                            ForEach(PlacementEngine.bands, id: \.self) { band in
                                BandShareRow(
                                    band: band,
                                    share: result.shares[band] ?? 0,
                                    note: (result.answered[band] ?? 0) > 0 ? "\(result.answered[band] ?? 0) 题" : "推算",
                                    isHighlighted: band == result.floor
                                )
                            }
                        }
                        .padding(Spacing.md)
                        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                        Text("共 \(result.itemCount) 题。之后可以在设置或进度页重新定级。")
                            .font(Typography.caption)
                            .foregroundStyle(Palette.textTertiary)
                    } else {
                        Text("没能完成定级")
                            .font(Typography.screenTitle)
                            .foregroundStyle(Palette.textPrimary)
                            .padding(.top, Spacing.xl)
                        Text(session.errorMessage ?? "这个语言的词库里暂时没有可以用来定级的词。新词会从基础开始。")
                            .font(Typography.body)
                            .foregroundStyle(Palette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(Spacing.md)
                .readableWidth()
            }
            .scrollBounceBehavior(.basedOnSize)

            Group {
                if let result = session.result, result.itemCount > 0 {
                    PrimaryButton("开始学习") {
                        let outcome = session.apply()
                        if outcome != nil || session.stage == .applied {
                            onApplied(outcome ?? session.outcome)
                        }
                    }
                    .accessibilityIdentifier("placement.apply")
                } else {
                    PrimaryButton("好", role: .secondary) { onApplied(nil) }
                }
            }
            .padding(Spacing.md)
            .readableWidth()
        }
        .alert("出了点问题", isPresented: Binding(
            get: { session.errorMessage != nil && (session.result?.itemCount ?? 0) > 0 },
            set: { if !$0 { session.errorMessage = nil } }
        )) {
            Button("好") { session.errorMessage = nil }
        } message: {
            Text(session.errorMessage ?? "")
        }
    }
}

/// The one-time invitation on 今天 for learners who have not taken placement. Never forced:
/// "不用了" dismisses it for good.
struct PlacementInviteCard: View {
    let onStart: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Text("测一下你的水平")
                .font(Typography.sectionHeader)
                .foregroundStyle(Palette.textPrimary)
            Text("约 2 分钟，最多 24 个词。已经认识的级别不再出新词，直接计入词汇量。")
                .font(Typography.caption)
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Spacing.sm) {
                PrimaryButton("开始定级") { onStart() }
                    .accessibilityIdentifier("home.placement.start")
                QuietButton("不用了") { onDismiss() }
                    .accessibilityIdentifier("home.placement.dismiss")
            }
        }
        .padding(Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Palette.separator.opacity(0.3), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.placementInvite")
    }
}
