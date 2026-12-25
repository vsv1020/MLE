import SwiftUI

/// 设置 ▸ 学习方式, 每一组 and 定级 (docs/STUDY-LOOP-1.1.md §1, §2, §4, §7).
///
/// Several `Section`s in one view, so `SettingsView`'s `Form` stays readable. Every change goes
/// through ``AppDependencies/savePreferences()``; the root session picks the style up the next
/// time it rebuilds, which is when the library sheet closes.
struct StudyLoopSettingsSections: View {
    @Environment(\.appDependencies) private var dependencies
    @State private var topics: [StudyTopic] = []
    @State private var hasPlacement = false
    @State private var isPlacing = false
    @State private var isBeginner = false

    var body: some View {
        if let preferences = dependencies.preferences {
            Group {
                styleSection(preferences)
                if preferences.studyStyle == .guided {
                    setSection(preferences)
                    if preferences.activeLanguage.hasBeginnerTrack {
                        beginnerSection(preferences)
                    }
                }
                // The loading and the cover hang off one section: modifiers on a `Group` are
                // applied to each of its children, which would present the cover three times.
                placementSection
                    .onAppear { load() }
                    .onChange(of: preferences.activeLanguageCode) { _, _ in load() }
                    .fullScreenCover(isPresented: $isPlacing, onDismiss: load) {
                        PlacementView { _ in isPlacing = false }
                    }
            }
        }
    }

    // MARK: - Style

    private func styleSection(_ preferences: StudyPreferences) -> some View {
        Section {
            ForEach(StudyStyle.allCases) { style in
                Button {
                    guard preferences.studyStyle != style else { return }
                    preferences.studyStyle = style
                    dependencies.savePreferences()
                } label: {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(style.displayName)
                                .font(Typography.bodyEmphasis)
                                .foregroundStyle(Palette.textPrimary)
                            Text(style.explanation)
                                .font(Typography.caption)
                                .foregroundStyle(Palette.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        if preferences.studyStyle == style {
                            Image(systemName: "checkmark")
                                .foregroundStyle(Palette.brandPrimary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityAddTraits(preferences.studyStyle == style ? [.isSelected, .isButton] : .isButton)
                .accessibilityIdentifier("settings.studyStyle.\(style.rawValue)")
            }
        } header: {
            Text("学习方式")
        } footer: {
            Text("切换后，回到学习页时生效。两种方式共用同一份复习记录。")
        }
    }

    // MARK: - Sets

    private func setSection(_ preferences: StudyPreferences) -> some View {
        Section {
            Picker("每组题数", selection: Binding<Int>(
                get: { preferences.effectiveSetSize },
                set: { newValue in
                    preferences.setSize = newValue
                    dependencies.savePreferences()
                }
            )) {
                ForEach(StudyPreferences.setSizeOptions, id: \.self) { size in
                    Text("\(size) 题").tag(size)
                }
            }
            .accessibilityIdentifier("settings.setSize")

            Stepper(
                "每组新词：\(preferences.effectiveNewPerSet)",
                value: Binding<Int>(
                    get: { preferences.effectiveNewPerSet },
                    set: { newValue in
                        preferences.newPerSet = newValue
                        dependencies.savePreferences()
                    }
                ),
                in: 0...StudyPreferences.maxNewPerSet
            )
            .accessibilityIdentifier("settings.newPerSet")

            Toggle("学习页显示麻薯", isOn: Binding<Bool>(
                get: { preferences.showsMochiOnStudyScreen },
                set: { newValue in
                    preferences.showsMochiOnStudyScreen = newValue
                    dependencies.savePreferences()
                }
            ))
            .accessibilityIdentifier("settings.showsMochi")

            // Hidden until the content carries topic tags.
            if !topics.isEmpty {
                topicRow(preferences)
            }
        } header: {
            Text("每一组")
        } footer: {
            Text("每个新词在一组里出现两次。复习积压较多时，这一组不加新词，先把最容易忘的词复习掉。")
        }
    }

    /// Under 每一组, for Thai and French only (docs/STUDY-LOOP-1.1.md §8).
    private func beginnerSection(_ preferences: StudyPreferences) -> some View {
        Section {
            Toggle("入门模式", isOn: Binding<Bool>(
                get: { isBeginner },
                set: { newValue in
                    try? dependencies.placement.setBeginner(newValue, languageCode: preferences.activeLanguageCode)
                    isBeginner = newValue
                }
            ))
            .accessibilityIdentifier("settings.beginner")
        } footer: {
            Text("新词先看读音和意思，再出题。学会 \(LanguageProfile.beginnerWordLimit) 个词后自动关闭。")
        }
    }

    @ViewBuilder
    private func topicRow(_ preferences: StudyPreferences) -> some View {
        if dependencies.entitlements.has(.topicStudy) {
            NavigationLink {
                TopicPickerView(topics: topics)
            } label: {
                HStack {
                    Text("学习主题")
                    Spacer()
                    Text(preferences.studyTopic.map(GuidedDisplay.topicName) ?? "不限主题")
                        .foregroundStyle(Palette.textSecondary)
                }
            }
            .accessibilityIdentifier("settings.topic")
        } else {
            NavigationLink {
                PlusView()
            } label: {
                HStack(spacing: Spacing.xs) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("学习主题")
                        Text("新词只从一个主题里选，比如商务、旅行。属于麻薯 Plus。")
                            .font(Typography.caption)
                            .foregroundStyle(Palette.textSecondary)
                    }
                    Spacer()
                    Image(systemName: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(Palette.textTertiary)
                        .accessibilityHidden(true)
                    PlusBadge()
                }
            }
            .accessibilityIdentifier("settings.topic.locked")
        }
    }

    // MARK: - Placement

    private var placementSection: some View {
        Section {
            Button(hasPlacement ? "重新定级" : "定级") { isPlacing = true }
                .accessibilityIdentifier("settings.placement")
        } header: {
            Text("定级")
        } footer: {
            Text("约 2 分钟，最多 24 个词。结果决定新词从哪个级别开始；更低级别的词算作已认识，计入词汇量。只对当前学习的语言生效。")
        }
    }

    private func load() {
        guard let account = dependencies.account, let preferences = account.preferences else { return }
        topics = (try? dependencies.dailyWords.topics(for: account, preferences: preferences)) ?? []
        hasPlacement = placementTaken(preferences: preferences)
        isBeginner = dependencies.placement.isBeginner(languageCode: preferences.activeLanguageCode)
    }

    private func placementTaken(preferences: StudyPreferences) -> Bool {
        guard let account = dependencies.account,
              let profile = try? dependencies.context.languageProfile(
                  userID: account.userID, languageCode: preferences.activeLanguageCode, create: false
              )
        else { return false }
        return profile.hasPlacement
    }
}

/// 学习主题: "不限主题" or one topic, each with the words it still has to introduce. Only reached
/// with ``PlusFeature/topicStudy``.
struct TopicPickerView: View {
    let topics: [StudyTopic]

    @Environment(\.appDependencies) private var dependencies
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            if let preferences = dependencies.preferences {
                Section {
                    row(title: "不限主题", detail: "新词按常用程度来", isSelected: preferences.studyTopic == nil) {
                        select(nil, preferences: preferences)
                    }
                    .accessibilityIdentifier("topic.none")
                    ForEach(topics) { topic in
                        row(
                            title: GuidedDisplay.topicName(topic.tag),
                            detail: GuidedDisplay.topicCounts(remaining: topic.remainingWords, total: topic.totalWords),
                            isSelected: preferences.studyTopic == topic.tag
                        ) {
                            select(topic.tag, preferences: preferences)
                        }
                        .disabled(topic.remainingWords == 0 && preferences.studyTopic != topic.tag)
                        .accessibilityIdentifier("topic.\(topic.tag)")
                    }
                } footer: {
                    Text("选了主题，每组的新词只从这个主题里选；复习不受影响。这个主题的新词学完后，换一个主题或选不限主题。")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("学习主题")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(title: String, detail: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(Typography.bodyEmphasis)
                        .foregroundStyle(Palette.textPrimary)
                    Text(detail)
                        .font(Typography.caption)
                        .monospacedDigit()
                        .foregroundStyle(Palette.textSecondary)
                }
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Palette.brandPrimary)
                }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }

    private func select(_ tag: String?, preferences: StudyPreferences) {
        preferences.studyTopic = tag
        dependencies.savePreferences()
        dismiss()
    }
}
