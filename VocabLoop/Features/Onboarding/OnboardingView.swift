import SwiftUI

/// Two questions, asked once, each of which changes what the app does: the language, and a
/// two-minute placement check (skippable).
///
/// Nothing is asked here that could be inferred or defaulted well — an onboarding flow
/// that collects information it does not use is pure friction. Every answer writes to
/// ``StudyPreferences`` and takes effect on the first Today screen.
///
/// Notification permission is *not* requested here. Asking before the user has any reason
/// to want reminders is how apps get permanently denied; the Settings toggle asks instead.
struct OnboardingView: View {
    let onFinish: () -> Void

    @Environment(\.appDependencies) private var dependencies
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var step = 0

    @State private var language: LearningLanguage = .english
    /// "开始定级" was tapped: the chosen language's packs are being installed.
    @State private var isPreparingPlacement = false
    /// The placement check is on screen.
    @State private var isPlacing = false

    /// Two: the language, then placement (1.1). Placement replaced the self-declared level —
    /// two minutes of answers say more than a guess at "B1" — and the goal and new-words
    /// numbers stay in Settings for someone who has seen a set.
    private let stepCount = 2

    var body: some View {
        if isPlacing {
            PlacementView { outcome in
                if outcome != nil {
                    // Placement set the level range; finishing must not overwrite it.
                    applyAndFinish(level: nil)
                } else {
                    isPlacing = false
                }
            }
        } else {
            VStack(spacing: Spacing.lg) {
                progressBar

                TabView(selection: $step) {
                    languageStep.tag(0)
                    placementStep.tag(1)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .animation(Motion.phase(reduceMotion), value: step)

                controls
            }
            .padding(Spacing.md)
            .readableWidth()
            .screenBackground()
        }
    }

    private var progressBar: some View {
        HStack(spacing: Spacing.xxs) {
            ForEach(0..<stepCount, id: \.self) { index in
                Capsule()
                    .fill(index <= step ? Palette.brandPrimary : Palette.surfaceRaised)
                    .frame(height: 4)
            }
        }
        .padding(.top, Spacing.md)
        .accessibilityLabel("第 \(step + 1) 步，共 \(stepCount) 步")
    }

    // MARK: - Steps

    private var languageStep: some View {
        OnboardingStep(
            title: "你想学哪种语言？",
            subtitle: "三种语言都有 A1 到 C1 的完整词库，全部免费。"
        ) {
            VStack(spacing: Spacing.sm) {
                ForEach(LearningLanguage.allCases) { candidate in
                    SelectableRow(
                        isSelected: language == candidate,
                        title: candidate.displayName,
                        subtitle: candidate.endonym
                    ) {
                        language = candidate
                    }
                }
            }
        }
    }

    private var placementStep: some View {
        OnboardingStep(
            title: "先测一下你的水平",
            subtitle: "约 2 分钟，最多 24 个词。每个词选出它的中文意思，不认识就选“不认识”。结果决定新词从哪个级别开始，已经认识的级别直接计入词汇量。"
        ) {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                PrimaryButton("开始定级", isLoading: isPreparingPlacement) {
                    startPlacement()
                }
                .accessibilityIdentifier("onboarding.placement.start")
                Text("之后也可以在设置或进度页定级。")
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textTertiary)
            }
        }
    }

    // MARK: - Controls

    private var controls: some View {
        HStack(spacing: Spacing.sm) {
            if step > 0 {
                PrimaryButton("上一步", role: .secondary) {
                    step -= 1
                }
                .frame(maxWidth: 120)
            }
            if step == stepCount - 1 {
                PrimaryButton("跳过，从基础开始", isEnabled: !isPreparingPlacement, role: .secondary) {
                    applyAndFinish(level: .a1)
                }
                .accessibilityIdentifier("onboarding.placement.skip")
            } else {
                PrimaryButton("继续") {
                    step += 1
                }
            }
        }
    }

    /// Make the chosen language active and installed, then show the check: placement samples
    /// the active language's words.
    private func startPlacement() {
        guard !isPreparingPlacement else { return }
        isPreparingPlacement = true
        if let preferences = dependencies.preferences {
            preferences.activeLanguage = language
            if !preferences.installedLanguageCodes.contains(language.rawValue) {
                preferences.installedLanguageCodes.append(language.rawValue)
            }
            dependencies.savePreferences()
        }
        Task {
            await dependencies.installLanguage(language)
            isPreparingPlacement = false
            isPlacing = true
        }
    }

    /// - Parameter level: The floor to start from, or `nil` to keep what placement wrote.
    private func applyAndFinish(level: CEFRLevel?) {
        if let preferences = dependencies.preferences {
            preferences.activeLanguage = language
            if !preferences.installedLanguageCodes.contains(language.rawValue) {
                preferences.installedLanguageCodes.append(language.rawValue)
            }
            if let level {
                preferences.cefrFloor = level
                // Offer a band rather than a single level: a learner at B1 still benefits from
                // A2 words they have not met.
                preferences.cefrCeiling = Self.ceiling(for: level)
            }
            dependencies.savePreferences()
        }
        Task {
            // The chosen language may not be the one imported at bootstrap.
            await dependencies.installLanguage(language)
            onFinish()
        }
    }

    /// One band above the declared level, capped at C2.
    static func ceiling(for level: CEFRLevel) -> CEFRLevel {
        let all = CEFRLevel.allCases
        guard let index = all.firstIndex(of: level) else { return .b2 }
        return all[min(index + 1, all.count - 1)]
    }
}

// MARK: - Building blocks

private struct OnboardingStep<Content: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.md) {
                Text(title)
                    .font(Typography.screenTitle)
                    .foregroundStyle(Palette.textPrimary)
                Text(subtitle)
                    .font(Typography.body)
                    .foregroundStyle(Palette.textSecondary)
                content
                    .padding(.top, Spacing.xs)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, Spacing.md)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

private struct SelectableRow: View {
    let isSelected: Bool
    let title: String
    let subtitle: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(Typography.bodyEmphasis)
                        .foregroundStyle(Palette.textPrimary)
                    if let subtitle {
                        Text(subtitle)
                            .font(Typography.caption)
                            .foregroundStyle(Palette.textSecondary)
                    }
                }
                Spacer()
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Palette.brandPrimary : Palette.textTertiary)
                    .font(.title3)
            }
            .padding(Spacing.md)
            .frame(minHeight: LayoutMetrics.minimumTapTarget)
            .background(Palette.surface)
            .clipShape(RoundedRectangle(cornerRadius: Radius.nested, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Radius.nested, style: .continuous)
                    .stroke(isSelected ? Palette.brandPrimary : Palette.separator, lineWidth: isSelected ? 2 : 1)
            )
        }
        .pressable(scale: 0.985)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }
}

#Preview {
    OnboardingView(onFinish: {})
}
