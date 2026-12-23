import SwiftUI

/// The top of 进度 (docs/STUDY-LOOP-1.1.md §5): the vocabulary estimate as one large number,
/// today's change, and a bar per band.
struct VocabularyEstimateCard: View {
    let estimate: VocabularyEstimate
    let changeToday: Int
    let hasPlacement: Bool
    let onPlacement: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Text("词汇量估计")
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textSecondary)
                HStack(alignment: .firstTextBaseline, spacing: Spacing.sm) {
                    Text(estimate.total.formatted())
                        .font(.system(.largeTitle, design: .rounded, weight: .bold).monospacedDigit())
                        .foregroundStyle(Palette.textPrimary)
                    Text("今天 \(GuidedDisplay.signed(changeToday))")
                        .font(Typography.bodyEmphasis)
                        .monospacedDigit()
                        .foregroundStyle(changeToday > 0 ? Palette.success : Palette.textSecondary)
                }
                Text("在 App 里学会 \(estimate.learnedCount) 个 · 标为认识 \(estimate.knownCount) 个")
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textTertiary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("stats.estimate")

            VStack(alignment: .leading, spacing: Spacing.sm) {
                ForEach(estimate.bands) { band in
                    BandShareRow(
                        band: band.band,
                        share: shownShare(band),
                        note: note(for: band),
                        isHighlighted: band.isStudied
                    )
                }
            }

            Text(hasPlacement
                 ? "已认识的级别按定级结果计入；在学的级别只算你学会和标为认识的词。"
                 : "还没有定级。定级后，已经认识的级别会计入词汇量，新词从你的水平开始。")
                .font(Typography.caption)
                .foregroundStyle(Palette.textTertiary)
                .fixedSize(horizontal: false, vertical: true)

            Button(hasPlacement ? "重新定级" : "定级", action: onPlacement)
                .font(Typography.caption)
                .foregroundStyle(Palette.brandPrimary)
                .frame(minHeight: LayoutMetrics.minimumTapTarget)
                .accessibilityIdentifier("stats.placement")
        }
        .padding(Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func note(for band: BandProgress) -> String? {
        if band.isKnownWholesale { return "已认识" }
        if band.isStudied { return "在学" }
        if band.placementShare > 0 { return "推算" }
        return nil
    }

    /// What the bar shows, so that the bars add up to the number above them: a band outside the
    /// studied range counts its placement share of the words not yet learned, exactly as
    /// `VocabularyEstimator.estimate` does.
    private func shownShare(_ band: BandProgress) -> Double {
        guard !band.isStudied, !band.isKnownWholesale else { return band.masteredShare }
        let placement: Double = min(max(band.placementShare, 0), 1)
        return min(band.masteredShare + (1 - band.masteredShare) * placement, 1)
    }
}

/// The 7- and 14-day reports on 进度. With Plus each opens; without, the feature is named and
/// explained once, with a lock that opens 麻薯 Plus.
struct ProgressReportsCard: View {
    let reports: [ProgressReport]
    let hasAccess: Bool
    /// Days since the first finished set, for "还有 n 天". `nil` before the first set.
    let daysUntilFirstReport: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            HStack(spacing: Spacing.xs) {
                Text("进度报告")
                    .font(Typography.sectionHeader)
                    .foregroundStyle(Palette.textPrimary)
                if !hasAccess { PlusBadge() }
            }
            Text("第 7 天和第 14 天各一份，和第 1 天对比词汇量、正确率和各题型的表现。")
                .font(Typography.caption)
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if !hasAccess {
                NavigationLink {
                    PlusView()
                } label: {
                    row(icon: "lock.fill", title: "用麻薯 Plus 查看报告", detail: availability)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("stats.reports.locked")
            } else if reports.isEmpty {
                Text(availability)
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textTertiary)
            } else {
                ForEach(reports) { report in
                    NavigationLink {
                        ProgressReportView(report: report)
                    } label: {
                        row(
                            icon: "chart.line.uptrend.xyaxis",
                            title: "第 \(report.day) 天报告",
                            detail: "词汇量 \(GuidedDisplay.signed(report.estimateGain)) · 学会 \(GuidedDisplay.signed(report.learnedGain)) 个"
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("stats.report.\(report.day)")
                }
            }
        }
        .padding(Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var availability: String {
        if !reports.isEmpty {
            return "已有 \(reports.count) 份报告。"
        }
        guard let days = daysUntilFirstReport else {
            return "完成第一组后开始计算第 1 天。"
        }
        return days > 0 ? "第一份报告还有 \(days) 天。" : "第一份报告今天生成。"
    }

    private func row(icon: String, title: String, detail: String) -> some View {
        HStack(spacing: Spacing.sm) {
            Image(systemName: icon)
                .foregroundStyle(Palette.brandPrimary)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Typography.bodyEmphasis)
                    .foregroundStyle(Palette.textPrimary)
                Text(detail)
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textSecondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(Palette.textTertiary)
        }
        .frame(minHeight: LayoutMetrics.minimumTapTarget)
        .contentShape(Rectangle())
    }
}
