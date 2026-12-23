import SwiftUI
import Charts

/// Progress.
///
/// Everything here is computed locally from ``ReviewLog`` and ``StudyDay`` — no server, no
/// network, and identical whether or not the user has an account.
struct StatsView: View {
    @Environment(\.appDependencies) private var dependencies
    @State private var statistics: StudyStatistics = .empty
    @State private var isLoading = true
    /// The rolling seven-day recap (engagement plan §1.9). `nil` until loaded or if it fails —
    /// the rest of Progress never waits on it.
    @State private var recap: WeeklyRecap?
    /// Mochi as they look now and their level, for the streak share card.
    @State private var look: MochiLook = .default
    @State private var level = 1

    // MARK: Proof of progress (1.1)

    @State private var estimate: VocabularyEstimate?
    @State private var changeToday = 0
    @State private var hasPlacement = false
    @State private var reports: [ProgressReport] = []
    @State private var daysUntilFirstReport: Int?
    @State private var isPlacing = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.lg) {
                    if !isLoading, let estimate {
                        VocabularyEstimateCard(
                            estimate: estimate,
                            changeToday: changeToday,
                            hasPlacement: hasPlacement,
                            onPlacement: { isPlacing = true }
                        )
                        ProgressReportsCard(
                            reports: reports,
                            hasAccess: dependencies.entitlements.has(.progressReports),
                            daysUntilFirstReport: daysUntilFirstReport
                        )
                    }
                    if isLoading {
                        ProgressView().frame(maxWidth: .infinity)
                    } else if statistics.totalEnrolled == 0 {
                        EmptyStateView(
                            systemImage: "chart.bar",
                            title: "还没有可显示的内容",
                            message: "在“今天”页添加几个单词，第一次复习后，你的进度就会出现在这里。"
                        )
                    } else {
                        if let recap {
                            weekCard(recap)
                        }
                        // A percentage of a handful of answers says nothing yet.
                        if statistics.reviewsLast30Days >= Self.retentionMinimumReviews {
                            retentionCard
                        }
                        streakCard
                        forecastCard
                        heatmapCard
                        collectionCard
                    }
                }
                .padding(Spacing.md)
                .readableWidth()
            }
            .screenBackground()
            .navigationTitle("进度")
            .refreshable { reload() }
            // On appear rather than `.task`: it also runs when a report or the Plus page is popped,
            // and the report list and the lock may have changed there.
            // Back from a report or the Plus page: the report list and the lock may have changed.
            .onAppear { reload() }
            .fullScreenCover(isPresented: $isPlacing, onDismiss: reload) {
                PlacementView { _ in isPlacing = false }
            }
        }
    }

    /// Reviews in the last 30 days before 记忆正确率 is shown.
    static let retentionMinimumReviews = 50

    // MARK: - This week

    /// The last seven days as numbers: days studied, reviews, minutes, and a strip of which days.
    /// Same quiet surface as the estimate card above; the illustrated recap is one tap away.
    private func weekCard(_ recap: WeeklyRecap) -> some View {
        let studied: Int = recap.studiedDays.filter { $0 }.count
        return StatsCard {
            VStack(alignment: .leading, spacing: Spacing.md) {
                Text("最近 7 天")
                    .font(Typography.sectionHeader)
                    .foregroundStyle(Palette.textPrimary)
                HStack(alignment: .top, spacing: Spacing.md) {
                    weekFigure("\(studied)", "学习天数")
                    weekFigure("\(recap.reviews)", "复习次数")
                    weekFigure(
                        "\(RecapCopy.displayMinutes(recap.minutes, reviews: recap.reviews))", "分钟"
                    )
                    weekFigure(RecapCopy.percent(recap.accuracy), "正确率")
                }
                HStack(spacing: Spacing.xxs) {
                    ForEach(Array(recap.dayKeys.enumerated()), id: \.offset) { index, key in
                        let didStudy: Bool = index < recap.studiedDays.count && recap.studiedDays[index]
                        VStack(spacing: Spacing.xxs) {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(didStudy ? Palette.brandPrimary : Palette.barTrack)
                                .frame(height: 6)
                            Text(RecapCopy.weekdayInitial(dayKey: key))
                                .font(Typography.chip)
                                .foregroundStyle(didStudy ? Palette.textSecondary : Palette.textTertiary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(RecapCopy.daysStudied(recap.studiedDays))
                NavigationLink {
                    WeeklyRecapView(recap: recap)
                } label: {
                    HStack(spacing: Spacing.xxs) {
                        Text("本周详情")
                        Image(systemName: "chevron.right")
                    }
                    .font(Typography.caption)
                    .foregroundStyle(Palette.brandPrimary)
                    .frame(minHeight: LayoutMetrics.minimumTapTarget)
                }
            }
        }
    }

    private func weekFigure(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(Typography.statValueSmall)
                .monospacedDigit()
                .foregroundStyle(Palette.textPrimary)
            Text(label)
                .font(Typography.caption)
                .foregroundStyle(Palette.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Retention

    private var retentionCard: some View {
        StatsCard {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text("记忆正确率")
                    .font(Typography.sectionHeader)
                HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
                    Text(statistics.retentionLast30Days.map { "\(Int($0 * 100))%" } ?? "—")
                        .font(Typography.statValue)
                        .foregroundStyle(Palette.textPrimary)
                    Text("最近 30 天")
                        .font(Typography.caption)
                        .foregroundStyle(Palette.textSecondary)
                }
                // Compare against what the user asked for, not against 100%. Someone targeting
                // 90% who scores 89% is on target, and telling them otherwise would push them
                // toward over-reviewing.
                if let retention = statistics.retentionLast30Days,
                   let target = dependencies.preferences?.desiredRetention {
                    Text(retentionCommentary(actual: retention, target: target))
                        .font(Typography.caption)
                        .foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("\(statistics.reviewsLast30Days) 次复习 · 平均每天 \(String(format: "%.0f", statistics.averageDailyReviews)) 次")
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textTertiary)
            }
        }
    }

    private func retentionCommentary(actual: Double, target: Double) -> String {
        let delta = actual - target
        if abs(delta) <= 0.03 {
            return "正好达到你 \(Int(target * 100))% 的目标，复习安排很适合你。"
        }
        if delta > 0 {
            return "高于你 \(Int(target * 100))% 的目标。可以在“设置”里调低目标，用更少的复习达到同样的效果。"
        }
        return "低于你 \(Int(target * 100))% 的目标。在“设置”里调高目标，复习就会安排得更早。"
    }

    // MARK: - Streak

    private var streakCard: some View {
        StatsCard {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                streakNumbers
                // Offered from three days: one or two is not yet a habit worth posting.
                if statistics.currentStreak >= StreakCard.minimumToShare {
                    ShareCardButton(
                        card: .streak(StreakCard(
                            streak: statistics.currentStreak,
                            longest: statistics.longestStreak,
                            look: look,
                            level: level
                        )),
                        label: "分享连续天数"
                    )
                }
            }
        }
    }

    private var streakNumbers: some View {
        Group {
            HStack(spacing: Spacing.md) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(statistics.currentStreak)")
                        .font(Typography.statValue)
                        .monospacedDigit()
                        .foregroundStyle(Palette.textPrimary)
                    Text("连续天数")
                        .font(Typography.caption)
                        .foregroundStyle(Palette.textSecondary)
                }
                Divider().frame(height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(statistics.longestStreak)")
                        .font(Typography.statValueSmall)
                        .monospacedDigit()
                        .foregroundStyle(Palette.textPrimary)
                    Text("最长")
                        .font(Typography.caption)
                        .foregroundStyle(Palette.textSecondary)
                }
                Spacer()
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("连续 \(statistics.currentStreak) 天。最长 \(statistics.longestStreak) 天。")
        }
    }

    // MARK: - Forecast

    private var forecastCard: some View {
        StatsCard {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                SectionHeader(
                    "接下来",
                    subtitle: "未来 30 天已安排的卡片"
                )
                Chart {
                    ForEach(statistics.forecast) { day in
                        // Stacked by maturity, so a wall of red learning cards reads
                        // differently from a wall of mature ones.
                        BarMark(
                            x: .value("天", day.dayOffset),
                            y: .value("卡片", day.learningCount)
                        )
                        .foregroundStyle(Palette.maturity(.learning))

                        BarMark(
                            x: .value("天", day.dayOffset),
                            y: .value("卡片", day.youngCount)
                        )
                        .foregroundStyle(Palette.maturity(.young))

                        BarMark(
                            x: .value("天", day.dayOffset),
                            y: .value("卡片", day.matureCount)
                        )
                        .foregroundStyle(Palette.maturity(.mature))
                    }
                }
                .chartXAxis {
                    AxisMarks(values: [0, 7, 14, 21, 29]) { value in
                        AxisValueLabel {
                            if let offset = value.as(Int.self) {
                                Text(offset == 0 ? "今天" : "+\(offset) 天")
                            }
                        }
                    }
                }
                .chartYAxis { AxisMarks(position: .leading) }
                .frame(height: 160)
                .accessibilityLabel("复习预测")
                .accessibilityValue(forecastSummary)

                legend
            }
        }
    }

    private var forecastSummary: String {
        let total = statistics.forecast.reduce(0) { $0 + $1.total }
        let peak = statistics.forecast.max { $0.total < $1.total }
        guard let peak else { return "没有安排卡片。" }
        return "30 天内共 \(total) 张卡片。最多的一天是\(peak.dayOffset == 0 ? "今天" : " \(peak.dayOffset) 天后")，有 \(peak.total) 张。"
    }

    private var legend: some View {
        HStack(spacing: Spacing.sm) {
            legendItem("学习中", .learning)
            legendItem("巩固中", .young)
            legendItem("已记牢", .mature)
        }
        .accessibilityHidden(true)
    }

    private func legendItem(_ label: String, _ maturity: CardMaturity) -> some View {
        HStack(spacing: Spacing.xxs) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Palette.maturity(maturity))
                .frame(width: 10, height: 10)
            Text(label)
                .font(Typography.chip)
                .foregroundStyle(Palette.textSecondary)
        }
    }

    // MARK: - Heatmap

    private var heatmapCard: some View {
        StatsCard {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                SectionHeader("复习记录", subtitle: "最近 12 个月")
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        // Seven rows, one per weekday, filled column by column — the layout every
                        // contribution graph uses, and the only one that fits a year on a phone.
                        LazyHGrid(rows: Array(repeating: GridItem(.fixed(12), spacing: 3), count: 7), spacing: 3) {
                            ForEach(statistics.heatmap) { day in
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(day.reviews > 0
                                        ? Palette.heatmapLevel(day.reviews, max: heatmapPeak)
                                        : Palette.barTrack)
                                    .frame(width: 12, height: 12)
                                    .id(day.dayKey)
                                    .accessibilityLabel("\(day.dayKey)：\(day.reviews) 次复习")
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .onAppear {
                        // Land on today, not on twelve months ago.
                        if let last = statistics.heatmap.last {
                            proxy.scrollTo(last.dayKey, anchor: .trailing)
                        }
                    }
                }
                Text("过去一年里有 \(statistics.heatmap.filter { $0.reviews > 0 }.count) 天在学习")
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textTertiary)
            }
        }
    }

    private var heatmapPeak: Int {
        max(statistics.heatmap.map(\.reviews).max() ?? 1, 1)
    }

    // MARK: - Collection

    private var collectionCard: some View {
        StatsCard {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                SectionHeader("你的卡片", subtitle: "\(statistics.totalEnrolled) 张卡片")
                ForEach(CardMaturity.allCases, id: \.self) { maturity in
                    let count = statistics.countsByMaturity[maturity] ?? 0
                    HStack(spacing: Spacing.sm) {
                        MaturityDot(maturity)
                        Text(maturityLabel(maturity))
                            .font(Typography.body)
                            .foregroundStyle(Palette.textPrimary)
                        Spacer()
                        Text("\(count)")
                            .font(Typography.bodyEmphasis)
                            .monospacedDigit()
                            .foregroundStyle(Palette.textSecondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                Text("“已记牢”指复习间隔达到 \(Int(CardMaturity.matureThresholdDays)) 天或以上。")
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textTertiary)
            }
        }
    }

    private func maturityLabel(_ maturity: CardMaturity) -> String {
        switch maturity {
        case .new: "未开始"
        case .learning: "学习中"
        case .young: "巩固中"
        case .mature: "已记牢"
        }
    }

    private func reload() {
        guard let account = dependencies.account, let preferences = account.preferences else {
            isLoading = false
            return
        }
        statistics = (try? dependencies.stats.statistics(for: account, preferences: preferences)) ?? .empty
        recap = try? dependencies.recap.recap(for: account, preferences: preferences, endingAt: Date())
        let engagement = dependencies.engagement
        look = engagement.currentLook()
        if let profile = try? engagement.profile() {
            level = profile.level
        }
        loadProgress(preferences: preferences)
        isLoading = false
    }

    /// The estimate, today's change and the reports for the active language.
    private func loadProgress(preferences: StudyPreferences, now: Date = Date()) {
        let code = preferences.activeLanguageCode
        let progress = dependencies.progress
        estimate = try? progress.vocabularyEstimate(languageCode: code, preferences: preferences)
        let calendar = StudyCalendar(preferences: preferences)
        let todayKey = calendar.dayKey(for: now)
        let snapshots = (try? progress.snapshots(languageCode: code)) ?? []
        let today = snapshots.first { $0.dayKey == todayKey }
        changeToday = GuidedDisplay.changeToday(
            estimate: estimate?.total ?? 0, estimateAtDayStart: today?.estimateAtDayStart
        )
        reports = (try? progress.reports(languageCode: code, preferences: preferences, now: now)) ?? []

        var profile: LanguageProfile?
        if let account = try? dependencies.context.activeAccount() {
            profile = try? dependencies.context.languageProfile(
                userID: account.userID, languageCode: code, create: false
            )
        }
        hasPlacement = profile?.hasPlacement ?? false
        if let firstKey = profile?.firstSetDayKey, !firstKey.isEmpty,
           let first = snapshots.first(where: { $0.dayKey == firstKey }) {
            let elapsed = calendar.dayDifference(from: first.dayStart, to: now)
            let firstReportDay = ProgressService.reportDays.first ?? 7
            daysUntilFirstReport = max(firstReportDay - 1 - elapsed, 0)
        } else {
            daysUntilFirstReport = nil
        }
    }
}

/// The surface every card on 进度 sits on: flat, one radius, no outline — the same as the
/// vocabulary estimate at the top of the page.
private struct StatsCard<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        CardContainer(style: .plain) { content() }
    }
}

#Preview {
    StatsView()
}
