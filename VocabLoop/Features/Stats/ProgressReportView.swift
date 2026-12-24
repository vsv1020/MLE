import SwiftUI

/// The day-7 or day-14 report (docs/STUDY-LOOP-1.1.md §5): today against day 1, and accuracy per
/// question format. A Plus feature (``PlusFeature/progressReports``); callers check before
/// showing it.
struct ProgressReportView: View {
    let report: ProgressReport

    @Environment(\.appDependencies) private var dependencies

    /// "9/12" per format, on day 1 and on the latest study day in the window.
    @State private var talliesStart: [QuestionKind: String] = [:]
    @State private var talliesEnd: [QuestionKind: String] = [:]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.lg) {
                Text("第 1 天到第 \(report.day) 天")
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textSecondary)

                VStack(spacing: 0) {
                    comparisonRow("词汇量估计", start: "\(report.estimateStart.formatted())",
                                  end: "\(report.estimateEnd.formatted())",
                                  change: GuidedDisplay.signed(report.estimateGain))
                    Divider()
                    comparisonRow("已学会的词", start: "\(report.learnedStart)", end: "\(report.learnedEnd)",
                                  change: GuidedDisplay.signed(report.learnedGain))
                    Divider()
                    comparisonRow("正确率",
                                  start: report.accuracyStart.map(GuidedDisplay.percent) ?? "—",
                                  end: report.accuracyEnd.map(GuidedDisplay.percent) ?? "—",
                                  change: accuracyChange(report.accuracyStart, report.accuracyEnd))
                    Divider()
                    // A side with no score under the current rule shows as a dash, not as a drop to 0.
                    comparisonRow("快答最好",
                                  start: report.speedBestStart > 0 ? "\(report.speedBestStart)" : "—",
                                  end: report.speedBestEnd > 0 ? "\(report.speedBestEnd)" : "—",
                                  change: report.speedBestStart > 0 && report.speedBestEnd > 0
                                      ? GuidedDisplay.signed(report.speedBestEnd - report.speedBestStart) : "")
                }
                .padding(.horizontal, Spacing.md)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                Text("\(report.day) 天里有 \(report.daysWithSets) 天学习，共完成 \(report.setsCompleted) 组。")
                    .font(Typography.body)
                    .foregroundStyle(Palette.textSecondary)

                formats
            }
            .padding(Spacing.md)
            .readableWidth()
        }
        .screenBackground()
        .navigationTitle("第 \(report.day) 天报告")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            try? dependencies.progress.markReportSeen(day: report.day, languageCode: report.languageCode)
            loadTallies()
        }
    }

    private var formats: some View {
        let kinds = GuidedDisplay.reportFormatOrder.filter {
            report.accuracyByFormatStart[$0] != nil || report.accuracyByFormatEnd[$0] != nil
        }
        return CardContainer(style: .plain) {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                Text("各题型正确率")
                    .font(Typography.sectionHeader)
                    .foregroundStyle(Palette.textPrimary)
                if kinds.isEmpty {
                    Text("还没有足够的答题记录。")
                        .font(Typography.caption)
                        .foregroundStyle(Palette.textSecondary)
                } else {
                    HStack {
                        Text("题型")
                        Spacer()
                        Text("第 1 天").frame(width: 64, alignment: .trailing)
                        Text("第 \(report.day) 天").frame(width: 64, alignment: .trailing)
                    }
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textTertiary)
                    ForEach(kinds, id: \.self) { kind in
                        HStack {
                            Text(GuidedDisplay.formatName(kind))
                                .font(Typography.body)
                                .foregroundStyle(Palette.textPrimary)
                            Spacer()
                            formatFigure(report.accuracyByFormatStart[kind], talliesStart[kind])
                            formatFigure(report.accuracyByFormatEnd[kind], talliesEnd[kind])
                        }
                        .font(Typography.body)
                        .monospacedDigit()
                        .foregroundStyle(Palette.textSecondary)
                        .accessibilityElement(children: .combine)
                    }
                    Text("第 1 天和最近一个学习日的数字。")
                        .font(Typography.caption)
                        .foregroundStyle(Palette.textTertiary)
                }
            }
        }
    }

    private func loadTallies() {
        let snapshots = (try? dependencies.progress.snapshots(languageCode: report.languageCode)) ?? []
        talliesStart = tallies(snapshots.first { $0.dayKey == report.startDayKey })
        talliesEnd = tallies(snapshots.first { $0.dayKey == report.endDayKey })
    }

    private func tallies(_ snapshot: ProgressSnapshot?) -> [QuestionKind: String] {
        guard let snapshot else { return [:] }
        var result: [QuestionKind: String] = [:]
        for kind in QuestionKind.allCases {
            result[kind] = GuidedDisplay.tally(
                correct: snapshot.formatCorrect[kind.rawValue] ?? 0,
                answered: snapshot.formatAnswered[kind.rawValue] ?? 0
            )
        }
        return result
    }

    private func formatFigure(_ accuracy: Double?, _ tally: String?) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(accuracy.map(GuidedDisplay.percent) ?? "—")
            if let tally {
                Text(tally)
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textTertiary)
            }
        }
        .frame(width: 64, alignment: .trailing)
    }

    private func comparisonRow(_ label: String, start: String, end: String, change: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(Typography.body)
                .foregroundStyle(Palette.textSecondary)
            Spacer()
            Text("\(start) → \(end)")
                .font(Typography.bodyEmphasis)
                .monospacedDigit()
                .foregroundStyle(Palette.textPrimary)
            Text(change)
                .font(Typography.caption)
                .monospacedDigit()
                .foregroundStyle(Palette.textTertiary)
                .frame(minWidth: 48, alignment: .trailing)
        }
        .padding(.vertical, Spacing.sm)
        .accessibilityElement(children: .combine)
    }

    private func accuracyChange(_ start: Double?, _ end: Double?) -> String {
        guard let start, let end else { return "" }
        let points = Int(((end - start) * 100).rounded())
        return "\(GuidedDisplay.signed(points)) 个百分点"
    }
}
