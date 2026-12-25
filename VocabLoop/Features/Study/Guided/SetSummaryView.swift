import SwiftUI

/// The end of a set (docs/STUDY-LOOP-1.1.md §5): what this set did, the vocabulary estimate with
/// today's change, the current band's bar and the streak — numbers, no adjectives, no confetti.
///
/// A day-7 or day-14 report that is ready is offered here, after the set, never inside it.
/// Without Plus it is named and explained once, with a lock that opens 麻薯 Plus.
struct SetSummaryView: View {
    let summary: SetSummary
    let onNextSet: () -> Void
    let onRest: () -> Void

    @Environment(\.appDependencies) private var dependencies
    @State private var pendingReport: ProgressReport?
    @State private var openReport: ProgressReport?
    @State private var isShowingPlus = false
    @State private var checkIn: CheckInCard?
    /// The buttons appear where the last answer was just tapped, so they wait a moment.
    @State private var acceptsInput = false

    private var hasReports: Bool { dependencies.entitlements.has(.progressReports) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.lg) {
                    Text("这一组完成")
                        .font(Typography.screenTitle)
                        .foregroundStyle(Palette.textPrimary)
                        .accessibilityIdentifier("guided.summary.title")

                    numbers
                    estimate
                    if let report = pendingReport {
                        reportRow(report)
                            .disabled(!acceptsInput)
                    }
                    // In the scrolling part, so it never competes with the two buttons below.
                    if let checkIn {
                        ShareCardButton(card: .checkIn(checkIn), label: "分享打卡", style: .quiet)
                            .accessibilityIdentifier("guided.summary.share")
                            .frame(maxWidth: .infinity)
                            .disabled(!acceptsInput)
                    }
                }
                .padding(Spacing.md)
                .readableWidth()
            }
            .scrollBounceBehavior(.basedOnSize)

            VStack(spacing: Spacing.sm) {
                PrimaryButton("再来一组") { onNextSet() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("guided.summary.next")
                PrimaryButton("今天到这里", role: .secondary) { onRest() }
                    .accessibilityIdentifier("guided.summary.done")
            }
            .disabled(!acceptsInput)
            .padding(Spacing.md)
            .readableWidth()
        }
        .task { loadReport() }
        .task { checkIn = CheckInCardBuilder.today(dependencies: dependencies) }
        .task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            acceptsInput = true
        }
        .sheet(item: $openReport, onDismiss: { loadReport() }) { report in
            NavigationStack {
                ProgressReportView(report: report)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { openReport = nil }
                        }
                    }
            }
        }
        .sheet(isPresented: $isShowingPlus) {
            NavigationStack {
                PlusView()
            }
        }
    }

    // MARK: - Numbers

    private var numbers: some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: Spacing.xs), GridItem(.flexible(), spacing: Spacing.xs)],
            alignment: .leading,
            spacing: Spacing.xs
        ) {
            StatTile(value: "\(summary.newWords)", label: "新学的词")
            StatTile(value: summary.accuracy.map(GuidedDisplay.percent) ?? "—", label: "正确率")
            StatTile(value: GuidedCopy.duration(summary.durationSeconds), label: "用时")
            if let score = summary.speedScore {
                StatTile(
                    value: "\(score)",
                    label: summary.isNewSpeedBest ? "快答 · 新的最好成绩" : "快答 · 最好 \(summary.speedBest ?? score)"
                )
            } else {
                StatTile(value: "\(summary.streak)", label: "连续天数")
            }
            if summary.wordsMarkedKnown > 0 {
                StatTile(value: "\(summary.wordsMarkedKnown)", label: "标为认识")
            }
            if summary.speedScore != nil {
                StatTile(value: "\(summary.streak)", label: "连续天数")
            }
        }
    }

    private var estimate: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            // An estimate of zero says nothing: lead with the words being learned instead.
            let leadsWithLearning = summary.vocabularyEstimate == 0 && summary.wordsInLearning > 0
            Text(leadsWithLearning ? "学习中的词" : "词汇量估计")
                .font(Typography.caption)
                .foregroundStyle(Palette.textSecondary)
            HStack(alignment: .firstTextBaseline, spacing: Spacing.sm) {
                Text((leadsWithLearning ? summary.wordsInLearning : summary.vocabularyEstimate).formatted())
                    .font(Typography.statValue)
                    .foregroundStyle(Palette.textPrimary)
                if !leadsWithLearning {
                    if summary.vocabularyChangeToday != 0 {
                        Text("今天 \(GuidedDisplay.signed(summary.vocabularyChangeToday))")
                            .font(Typography.bodyEmphasis)
                            .monospacedDigit()
                            .foregroundStyle(summary.vocabularyChangeToday > 0 ? Palette.success : Palette.textSecondary)
                    } else if summary.wordsInLearning > 0 {
                        Text(GuidedCopy.learningLine(summary.wordsInLearning))
                            .font(Typography.bodyEmphasis)
                            .monospacedDigit()
                            .foregroundStyle(Palette.textSecondary)
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(GuidedCopy.estimateLine(summary))
            .accessibilityIdentifier("guided.summary.estimate")

            if let band = summary.currentBand {
                VStack(alignment: .leading, spacing: Spacing.xxs) {
                    Text(GuidedCopy.bandLine(band))
                        .font(Typography.caption)
                        .foregroundStyle(Palette.textSecondary)
                    ThinBar(value: band.masteredShare, height: 6)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(GuidedCopy.bandLine(band))
            }
        }
        .padding(Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - Report

    private func reportRow(_ report: ProgressReport) -> some View {
        Button {
            if hasReports {
                openReport = report
            } else {
                isShowingPlus = true
            }
        } label: {
            HStack(alignment: .top, spacing: Spacing.sm) {
                Image(systemName: hasReports ? "chart.line.uptrend.xyaxis" : "lock.fill")
                    .foregroundStyle(Palette.brandPrimary)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: Spacing.xs) {
                        Text("第 \(report.day) 天进度报告")
                            .font(Typography.bodyEmphasis)
                            .foregroundStyle(Palette.textPrimary)
                        if !hasReports { PlusBadge() }
                    }
                    Text(hasReports
                         ? "和第 1 天比：词汇量、正确率、各题型的表现。"
                         : "和第 1 天对比词汇量、正确率和各题型的表现。属于麻薯 Plus。")
                        .font(Typography.caption)
                        .foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(Palette.textTertiary)
            }
            .padding(Spacing.md)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("guided.summary.report")
    }

    /// The report ready now, if any. Without Plus it is offered once: shown here, then counted as
    /// seen, so the lock does not come back after every set. It stays reachable from 进度.
    private func loadReport() {
        guard let preferences = dependencies.preferences else { return }
        let report = try? dependencies.progress.pendingReport(
            languageCode: preferences.activeLanguageCode, preferences: preferences
        )
        pendingReport = report
        if let report, !hasReports {
            try? dependencies.progress.markReportSeen(day: report.day, languageCode: report.languageCode)
        }
    }
}
