import SwiftUI
import UIKit

/// One item of a guided set: the question in its format, then the feedback.
///
/// Right answers turn green and move on by themselves after
/// ``GuidedSetSession/autoAdvanceDelay``; a tap during that moment holds the item, shows the
/// word panel, and "继续" moves on. Wrong answers show the word panel and wait for "继续"; a near
/// miss and VoiceOver wait for it too. The engine
/// grades and plays the haptic the moment an answer is given; nothing here grades.
///
/// Identity is keyed on the item by the caller (`.id`), so the typed text, the hold and the
/// flip's reveal start fresh on every item.
struct GuidedItemView: View {
    let session: GuidedSetSession
    let card: Card
    let question: Question

    @Environment(\.appDependencies) private var dependencies
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Right answer, tapped during the auto-advance moment: stay and show "继续".
    @State private var isHolding = false
    /// `flip` fallback: the answer side is showing.
    @State private var isFlipRevealed = false
    /// `typed`: the text field.
    @State private var typedText = ""
    @FocusState private var isFieldFocused: Bool
    /// `false` for the first moment of an item, so a second tap meant for the last one lands on
    /// nothing.
    @State private var acceptsInput = false

    private var entry: Entry? { card.entry }
    private var feedback: GuidedFeedback? { session.feedback }
    private var isAnswered: Bool { feedback != nil }

    private var language: LearningLanguage {
        entry?.language ?? dependencies.preferences?.activeLanguage ?? .english
    }

    private var showPhonetics: Bool {
        dependencies.preferences?.showPhonetics ?? true
    }

    /// The right answer is on screen and the set is about to move on. Never with VoiceOver,
    /// which needs longer than a moment to read it out.
    private var isAutoAdvancing: Bool {
        (feedback?.autoAdvances ?? false) && !isHolding && !UIAccessibility.isVoiceOverRunning
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { (proxy: ScrollViewProxy) in
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.lg) {
                    metaRow
                    formatBody
                    if let feedback {
                        VStack(alignment: .leading, spacing: Spacing.lg) {
                            resultLine(feedback)
                            // A wrong answer always teaches; a right one when it is held.
                            if !feedback.isCorrect || isHolding {
                                GuidedWordPanel(card: card, question: question, language: language)
                                    .transition(.opacity)
                            }
                        }
                        .id("guided.resultAnchor")
                    }
                }
                .padding(.horizontal, Spacing.md)
                .padding(.vertical, Spacing.md)
                .readableWidth()
            }
            .scrollBounceBehavior(.basedOnSize)
            // A wrong answer's explanation sits below the options; bring it into view rather
            // than leave it under the "继续" button.
            .onChange(of: session.feedback) { (_: GuidedFeedback?, newValue: GuidedFeedback?) in
                guard let newValue else { return }
                announce(newValue)
                guard !newValue.isCorrect else { return }
                scrollToResult(proxy)
            }
            .onChange(of: isHolding) { (_: Bool, holding: Bool) in
                if holding { scrollToResult(proxy) }
            }
            }
            // Only while the right answer is showing: a tap holds the item. Added after the
            // answer, so the tap that answered can never land on it.
            .overlay {
                if isAutoAdvancing {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { isHolding = true }
                        .accessibilityHidden(true)
                }
            }

            bottomBar
        }
        // A wrong answer changes the layout (two options stay, the word panel appears): that is
        // shown at once, not animated, so nothing passes through anything else.
        .animation(isWrongAnswered ? nil : Motion.reveal(reduceMotion), value: isAnswered)
        .animation(Motion.reveal(reduceMotion), value: isHolding)
        .task(id: isAnswered) {
            await autoAdvanceIfRight()
        }
        .task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            acceptsInput = true
        }
    }

    private func scrollToResult(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            withAnimation(.easeOut(duration: 0.25)) {
                proxy.scrollTo("guided.resultAnchor", anchor: .top)
            }
        }
    }

    private func announce(_ feedback: GuidedFeedback) {
        guard UIAccessibility.isVoiceOverRunning else { return }
        // A self-graded card's answer is its meaning, not the word on screen.
        var answer = question.kind == .flip ? (entry?.primarySense?.meaning ?? question.answerText) : question.answerText
        if question.offersMeanings, question.options.indices.contains(question.correctIndex) {
            answer = question.options[question.correctIndex].text
        }
        let text = GuidedCopy.announcement(
            isCorrect: feedback.isCorrect, wasNearMiss: feedback.wasNearMiss, answer: answer
        )
        // After the screen has changed, or the change talks over it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            UIAccessibility.post(notification: .announcement, argument: text)
        }
    }

    // MARK: - Header

    /// "新词 · n. · B2" — quiet, beside the part of speech.
    private var metaRow: some View {
        HStack(spacing: Spacing.xs) {
            if session.isNewWord {
                Text("新词")
                    .font(Typography.chip)
                    .foregroundStyle(Palette.brandPrimary)
                    .padding(.horizontal, Spacing.xs)
                    .padding(.vertical, 2)
                    .overlay(Capsule().strokeBorder(Palette.brandPrimary.opacity(0.5), lineWidth: 1))
            }
            if let meta = metaText {
                Text(meta)
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textTertiary)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var metaText: String? {
        var parts: [String] = []
        // The part of speech would give the answer away in nothing here, but in `listenChoose`
        // the word is not on screen, so its metadata is left out.
        if question.kind != .listenChoose {
            if let pos = entry?.primarySense?.partOfSpeech { parts.append(pos.displayName) }
        }
        if let band = entry?.cefr { parts.append(band.rawValue) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: - Formats

    @ViewBuilder
    private var formatBody: some View {
        switch question.kind {
        case .contextGuess:
            contextGuess
        case .multipleChoice:
            multipleChoice
        case .listenChoose:
            listenChoose
        case .clozeChoose:
            clozeChoose
        case .typed:
            typed
        case .sentenceBuild:
            sentenceBuild
        case .flip:
            flip
        case .introduce:
            introduce
        }
    }

    /// 认识卡 (docs/STUDY-LOOP-1.1.md §8): the word taught before it is ever asked. The word is
    /// spoken once as the card appears, and again from its speaker.
    private var introduce: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            headwordBlock
            Text(entry?.primarySense?.meaning ?? "")
                .font(Typography.wordTitle)
                .foregroundStyle(Palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if let example = introductionExample {
                Divider()
                Text(example.text)
                    .font(sentenceFont)
                    .foregroundStyle(Palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let reading = example.reading, !reading.isEmpty {
                    Text(reading)
                        .font(Typography.caption)
                        .foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("guided.introduce.exampleReading")
                }
                if let translation = example.translation(preferring: ["zh"]), !translation.isEmpty {
                    Text(translation)
                        .font(Typography.body)
                        .foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let note = entry?.primarySense?.usageNote, !note.isEmpty {
                Text(note)
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if session.canMarkKnown {
                HStack {
                    Spacer()
                    QuietButton("我认识") {
                        guard acceptsInput else { return }
                        session.markKnown()
                    }
                    .accessibilityHint("跳过这个词，计入已认识，换下一个新词")
                    .accessibilityIdentifier("guided.markKnown")
                }
            }
        }
        .task(id: question.cardID) { speak(entry?.headword ?? "") }
    }

    private var introductionExample: ExampleSentence? {
        guard let entry, let index = question.exampleIndex else { return nil }
        let examples = QuestionGenerator.guidedExamples(for: entry)
        return examples.indices.contains(index) ? examples[index] : nil
    }

    private var contextGuess: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            if let context = question.contextPrompt {
                emphasisedSentence(context)
                HStack(spacing: Spacing.xxs) {
                    Text(entry?.headword ?? "")
                        .font(Typography.bodyEmphasis)
                        .foregroundStyle(Palette.textSecondary)
                    SpeakerButton(text: entry?.headword ?? "", language: language, size: .body)
                }
                if language == .thai, showPhonetics, let reading = entry?.reading {
                    Text(reading)
                        .font(Typography.phonetic)
                        .foregroundStyle(Palette.textSecondary)
                }
            } else {
                headwordBlock
            }
            instruction(question.contextPrompt != nil ? "这个词在这里的意思是" : "这个词的意思是")
            options
            if !isWrongAnswered {
                HStack {
                    QuietButton("不知道") { session.giveUp() }
                        .opacity(isAnswered ? 0 : 1)
                        .disabled(isAnswered)
                        .accessibilityIdentifier("guided.dontKnow")
                    Spacer()
                    if session.canMarkKnown {
                        QuietButton("我认识") {
                            guard acceptsInput else { return }
                            session.markKnown()
                        }
                        .accessibilityHint("跳过这个词，计入已认识，换下一个新词")
                        .accessibilityIdentifier("guided.markKnown")
                    }
                }
                // The button's own padding would set its text in from the options' edge.
                .padding(.leading, -Spacing.sm)
            }
        }
    }

    private var multipleChoice: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            headwordBlock
            instruction("这个词是什么意思")
            options
            dontKnowRow
        }
    }

    private var listenChoose: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            instruction(question.offersMeanings ? "听音，选出它的意思" : "听音，选出这个词")
            Button {
                speak(question.answerText)
            } label: {
                Image(systemName: "speaker.wave.2")
                    .font(.system(.title, weight: .medium))
                    .foregroundStyle(Palette.brandPrimary)
                    .frame(width: 88, height: 88)
                    .background(Palette.brandPrimary.opacity(0.1), in: Circle())
                    .contentShape(Circle())
            }
            .pressable(scale: 0.95)
            .frame(maxWidth: .infinity)
            .accessibilityLabel("再听一遍")
            .accessibilityIdentifier("guided.listen")
            .task(id: question.cardID) { speak(question.answerText) }
            options
            if !isAnswered {
                HStack {
                    QuietButton("不知道") { session.giveUp() }
                        .accessibilityIdentifier("guided.dontKnow")
                    Spacer()
                    QuietButton("现在不方便听") {
                        guard acceptsInput else { return }
                        session.optOutOfListening()
                    }
                    .accessibilityHint("这个词改为看词选义，本组不再出听音题")
                    .accessibilityIdentifier("guided.listen.optOut")
                }
                .padding(.leading, -Spacing.sm)
            }
        }
    }

    private var clozeChoose: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            instruction("选出空缺的词")
            if let cloze = question.clozePrompt {
                clozeSentence(cloze)
            }
            // Beginner track: what the sentence says.
            if let translation = question.prompt, !translation.isEmpty {
                Text(translation)
                    .font(Typography.body)
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            options
            dontKnowRow
        }
    }

    private var typed: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            instruction("写出这个词")
            #if DEBUG
            // Invisible: lets the guided preview type a right answer and a near miss.
            if GuidedPreview.richFormats {
                Color.clear
                    .frame(width: 1, height: 1)
                    .accessibilityElement()
                    .accessibilityLabel(question.answerText)
                    .accessibilityIdentifier("guided.debug.answer")
            }
            #endif
            if let cloze = question.clozePrompt {
                clozeSentence(cloze)
                Text(question.prompt ?? entry?.primarySense?.meaning ?? "")
                    .font(Typography.body)
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(question.prompt ?? entry?.primarySense?.meaning ?? "—")
                    .font(Typography.wordTitle)
                    .foregroundStyle(Palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !session.hintText.isEmpty {
                Text(session.hintText)
                    .font(.system(.title3, design: .monospaced))
                    .foregroundStyle(Palette.textSecondary)
                    .accessibilityLabel("提示：\(session.hintText)")
                    .accessibilityIdentifier("guided.hintText")
            }

            if !isAnswered {
                TextField("输入单词", text: $typedText)
                    .font(Typography.wordTitle)
                    .keyboardType(.asciiCapable)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($isFieldFocused)
                    .onSubmit { submitTyped() }
                    .padding(.horizontal, Spacing.md)
                    .padding(.vertical, Spacing.sm)
                    .frame(minHeight: LayoutMetrics.minimumTapTarget + 6)
                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Palette.separator.opacity(0.35), lineWidth: 1)
                    )
                    .accessibilityLabel("你的答案")
                    .accessibilityIdentifier("guided.typedField")
                    .task {
                        try? await Task.sleep(for: .milliseconds(350))
                        if !isAnswered { isFieldFocused = true }
                    }

                HStack(spacing: Spacing.sm) {
                    if session.canRequestHint {
                        QuietButton("提示（降一档）") { session.requestHint() }
                            .accessibilityHint("用过提示，这一题的评分降一档")
                            .accessibilityIdentifier("guided.hint")
                    }
                    QuietButton("不知道") {
                        isFieldFocused = false
                        session.giveUp()
                    }
                    .accessibilityIdentifier("guided.dontKnow")
                    Spacer()
                    PrimaryButton("确定", isEnabled: !trimmedTyped.isEmpty) { submitTyped() }
                        .frame(maxWidth: 140)
                        .accessibilityIdentifier("guided.submit")
                }
                .padding(.leading, -Spacing.sm)
            }
        }
    }

    private var trimmedTyped: String {
        typedText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func submitTyped() {
        guard !trimmedTyped.isEmpty else {
            // Return on an empty field keeps the keyboard up. Set after the submit, which
            // takes the focus away first.
            DispatchQueue.main.async { isFieldFocused = true }
            return
        }
        isFieldFocused = false
        session.submitTyped(trimmedTyped)
    }

    private var sentenceBuild: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            instruction("把这句话拼出来")
            Text(question.prompt ?? "")
                .font(Typography.wordTitle)
                .foregroundStyle(Palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            // The answer row: placed tiles in order. Tap one to take it back.
            FlowLayout(spacing: Spacing.xs) {
                ForEach(session.placedTiles) { tile in
                    tileButton(tile, isPlaced: true) { session.removeTile(id: tile.id) }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .topLeading)
            .padding(Spacing.sm)
            .background(Palette.surfaceRaised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(answerRowEdge, lineWidth: isAnswered ? 2 : 1)
            )
            .accessibilityElement(children: .contain)
            .accessibilityLabel("你的句子")

            if !isAnswered {
                FlowLayout(spacing: Spacing.xs) {
                    ForEach(session.remainingTiles) { tile in
                        tileButton(tile, isPlaced: false) { session.placeTile(id: tile.id) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // With every tile placed, "确定" below is the way on.
                if !session.canSubmitTiles {
                    dontKnowRow
                }
            }
        }
    }

    private var answerRowEdge: Color {
        guard let feedback else { return Palette.separator.opacity(0.35) }
        return feedback.isCorrect ? Palette.success : Palette.danger
    }

    private func tileButton(_ tile: SentenceTile, isPlaced: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(tile.text)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .padding(.horizontal, Spacing.sm)
                .padding(.vertical, Spacing.xs)
                .frame(minWidth: LayoutMetrics.minimumTapTarget, minHeight: LayoutMetrics.minimumTapTarget)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Palette.separator.opacity(isPlaced ? 0.5 : 0.3), lineWidth: 1)
                )
        }
        .pressable(scale: 0.96)
        .disabled(isAnswered)
        .accessibilityLabel(tile.text)
        .accessibilityHint(isPlaced ? "点按移回" : "点按放进句子")
        .accessibilityIdentifier(isPlaced ? "guided.placed.\(tile.id)" : "guided.tile.\(tile.id)")
    }

    /// The last resort for a word with nothing else to ask: look, recall, say honestly.
    private var flip: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            headwordBlock
            if isFlipRevealed || isAnswered {
                Text(entry?.primarySense?.meaning ?? "")
                    .font(Typography.wordTitle)
                    .foregroundStyle(Palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                instruction("先想一想它的意思")
            }
        }
    }

    // MARK: - Shared pieces

    private var headwordBlock: some View {
        VStack(alignment: .leading, spacing: Spacing.xxs) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
                Text(entry?.headword ?? "—")
                    .font(Typography.wordDisplay)
                    .foregroundStyle(Palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                SpeakerButton(text: entry?.headword ?? "", language: language, size: .title3)
            }
            if showPhonetics, let reading = entry?.reading {
                Text(reading)
                    .font(Typography.phonetic)
                    .foregroundStyle(Palette.textSecondary)
            }
        }
    }

    /// The example with the word in bold and in the brand colour. Nothing is blanked.
    private func emphasisedSentence(_ prompt: ClozePrompt) -> some View {
        (Text(prompt.before)
            + Text(prompt.answer).bold().foregroundColor(Palette.brandPrimary)
            + Text(prompt.after))
            .font(sentenceFont)
            .foregroundStyle(Palette.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(prompt.revealed)
    }

    /// The blank until answered, then the sentence with the right word filled in and emphasised.
    @ViewBuilder
    private func clozeSentence(_ cloze: ClozePrompt) -> some View {
        if isAnswered {
            emphasisedSentence(cloze)
        } else {
            Text(cloze.masked)
                .font(sentenceFont)
                .foregroundStyle(Palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(cloze.accessibleMasked)
        }
    }

    private var sentenceFont: Font {
        .system(.title3, design: .serif)
    }

    private func instruction(_ text: String) -> some View {
        Text(text)
            .font(Typography.caption)
            .foregroundStyle(Palette.textTertiary)
    }

    private var options: some View {
        VStack(spacing: Spacing.xs) {
            ForEach(Array(question.options.enumerated()), id: \.element.id) { index, option in
                // After a wrong answer only the pick and the right option stay, so the word's
                // explanation below fits on screen without scrolling.
                if !isWrongAnswered || optionState(index) != .dimmed {
                GuidedOptionButton(
                    text: option.text, reading: showPhonetics ? option.reading : nil,
                    state: optionState(index)
                ) {
                    guard acceptsInput else { return }
                    session.choose(optionIndex: index)
                }
                // The others go at once: sliding them out draws the eye away from the answer.
                .transition(.identity)
                .disabled(isAnswered)
                .accessibilityLabel(
                    "选项 \(index + 1)：\(option.text)" + (showPhonetics ? option.reading.map { "，\($0)" } ?? "" : "")
                )
                .accessibilityIdentifier(optionIdentifier(index))
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [])
                }
            }
        }
        // The options that go away must not slide: an outer animation would otherwise carry the
        // two that stay through each other.
        .transaction { $0.animation = nil }
    }

    /// `guided.option.<index>`. In an App Store screenshot run (debug builds only) the right
    /// answer is named `guided.option.correct`, so the capture can pick right and wrong.
    private func optionIdentifier(_ index: Int) -> String {
        #if DEBUG
        if AppStoreScreenshots.isActive && index == question.correctIndex { return "guided.option.correct" }
        #endif
        return "guided.option.\(index)"
    }

    private var isWrongAnswered: Bool {
        guard let feedback else { return false }
        return !feedback.isCorrect
    }

    private func optionState(_ index: Int) -> GuidedOptionButton.Appearance {
        guard let feedback else { return .idle }
        if index == question.correctIndex { return .correct }
        if index == feedback.chosenIndex { return .wrongPick }
        return .dimmed
    }

    @ViewBuilder
    private var dontKnowRow: some View {
        if !isAnswered {
            HStack {
                QuietButton("不知道") { session.giveUp() }
                    .accessibilityIdentifier("guided.dontKnow")
                Spacer()
            }
            .padding(.leading, -Spacing.sm)
        }
    }

    /// One line under the question once it is answered, in words as well as colour.
    @ViewBuilder
    private func resultLine(_ feedback: GuidedFeedback) -> some View {
        if feedback.isCorrect {
            HStack(spacing: Spacing.xs) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Palette.success)
                    .accessibilityHidden(true)
                Text(correctText(feedback))
                    .font(Typography.bodyEmphasis)
                    .foregroundStyle(Palette.success)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("guided.result.correct")
        } else if let wrong = wrongAnswerText(feedback) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(Palette.danger)
                    .accessibilityHidden(true)
                Text(wrong)
                    .font(Typography.body)
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("guided.result.wrong")
        }
    }

    private func correctText(_ feedback: GuidedFeedback) -> String {
        if feedback.wasNearMiss {
            return "拼写接近，正确拼写是 \(question.answerText)"
        }
        if question.kind == .typed {
            return "正确：\(question.answerText)"
        }
        return "正确"
    }

    /// What the learner answered, so a wrong answer is seen against the right one. Nothing for
    /// a picked option: it is already marked red.
    private func wrongAnswerText(_ feedback: GuidedFeedback) -> String? {
        if feedback.chosenIndex != nil { return nil }
        if let typed = feedback.typedAnswer, !typed.isEmpty {
            return "你写的是：\(typed)"
        }
        if question.kind == .sentenceBuild, !session.placedTiles.isEmpty,
           session.placedTiles.count == question.tiles.count {
            return "你的句子：\(session.placedTiles.map(\.text).joined(separator: " "))"
        }
        if question.kind == .flip {
            return "没想起来"
        }
        return "不知道"
    }

    // MARK: - Bottom bar

    @ViewBuilder
    private var bottomBar: some View {
        if feedback != nil {
            if !isAutoAdvancing {
                controlBar {
                    PrimaryButton("继续") { session.advance() }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("guided.continue")
                }
            }
        } else if question.kind == .introduce {
            controlBar {
                PrimaryButton("记住了") {
                    guard acceptsInput else { return }
                    session.finishIntroduction()
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("guided.introduce.next")
            }
        } else if session.canSubmitTiles {
            controlBar {
                PrimaryButton("确定") { session.submitTiles() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("guided.tiles.submit")
            }
        } else if question.kind == .flip {
            controlBar {
                if isFlipRevealed {
                    HStack(spacing: Spacing.sm) {
                        PrimaryButton("没想起来", role: .secondary) { session.selfGrade(remembered: false) }
                            .accessibilityIdentifier("guided.flip.forgot")
                        PrimaryButton("想起来了") { session.selfGrade(remembered: true) }
                            .accessibilityIdentifier("guided.flip.remembered")
                    }
                } else {
                    PrimaryButton("看答案") { isFlipRevealed = true }
                        .accessibilityIdentifier("guided.flip.reveal")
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

    // MARK: - Actions

    private func speak(_ text: String) {
        guard !text.isEmpty else { return }
        dependencies.speech.speak(text, language: language)
    }

    /// Wait out the engine's delay, then move on — unless the learner held the item, or it has
    /// already moved on some other way.
    private func autoAdvanceIfRight() async {
        guard let feedback = session.feedback, feedback.autoAdvances,
              !UIAccessibility.isVoiceOverRunning else { return }
        let nanoseconds = UInt64(GuidedSetSession.autoAdvanceDelay * 1_000_000_000)
        try? await Task.sleep(nanoseconds: nanoseconds)
        guard !Task.isCancelled, !isHolding, session.feedback != nil else { return }
        session.advance()
    }
}

/// The compact word panel after a wrong answer (or a held right one): the word, its reading,
/// the Chinese meaning, the example the question used and a speak button (docs/STUDY-LOOP-1.1.md §4).
struct GuidedWordPanel: View {
    let card: Card
    let question: Question
    let language: LearningLanguage

    @Environment(\.appDependencies) private var dependencies

    private var entry: Entry? { card.entry }

    /// The sentence the question used, or the word's first example.
    private var example: ExampleSentence? {
        guard let entry else { return nil }
        let examples = QuestionGenerator.guidedExamples(for: entry)
        if let index = question.exampleIndex, examples.indices.contains(index) {
            return examples[index]
        }
        return examples.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
                Text(entry?.headword ?? "")
                    .font(Typography.wordTitle)
                    .foregroundStyle(Palette.textPrimary)
                SpeakerButton(text: entry?.headword ?? "", language: language, size: .body)
                Spacer(minLength: 0)
                if let meta = metaText {
                    Text(meta)
                        .font(Typography.caption)
                        .foregroundStyle(Palette.textTertiary)
                }
            }
            if dependencies.preferences?.showPhonetics ?? true,
               let reading = entry?.reading {
                Text(reading)
                    .font(Typography.phonetic)
                    .foregroundStyle(Palette.textSecondary)
            }
            Text(entry?.primarySense?.meaning ?? "")
                .font(Typography.bodyEmphasis)
                .foregroundStyle(Palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if let example {
                Divider()
                Text(example.text)
                    .font(Typography.example)
                    .foregroundStyle(Palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let reading = example.reading, !reading.isEmpty {
                    Text(reading)
                        .font(Typography.caption)
                        .foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let translation = example.translation(preferring: ["zh"]), !translation.isEmpty {
                    Text(translation)
                        .font(Typography.caption)
                        .foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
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
        .accessibilityIdentifier("guided.wordPanel")
    }

    private var metaText: String? {
        var parts: [String] = []
        if let pos = entry?.primarySense?.partOfSpeech { parts.append(pos.displayName) }
        if let band = entry?.cefr { parts.append(band.rawValue) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
