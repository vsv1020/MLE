import SwiftUI

/// The daily check-in poster (docs/STUDY-LOOP-1.1.md §5–§6): flat cream paper, ink and blue,
/// numbers only. It does not use ``ShareCardFrame``, whose crayon border, grain and Mochi belong
/// to the other posters; the size, sharer line and QR code are the same.
struct CheckInShareCardView: View {
    let card: CheckInCard

    /// Who is sharing, set by ``ShareCardRenderer``; `nil` prints no name.
    @Environment(\.shareSharerName) private var sharerName

    var body: some View {
        VStack(spacing: 0) {
            header
            Spacer(minLength: Spacing.sm)
            figure
            Spacer(minLength: Spacing.sm)
            tiles
            Spacer(minLength: Spacing.sm)
            if card.vocabularyEstimate > 0 {
                estimateRow
                Spacer(minLength: Spacing.sm)
            }
            week
            Spacer(minLength: Spacing.sm)
            footer
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.top, Spacing.lg)
        .padding(.bottom, Spacing.md)
        .frame(width: ShareCardMetrics.pointSize.width, height: ShareCardMetrics.pointSize.height)
        .background(Palette.canvas)
    }

    private var header: some View {
        HStack(spacing: Spacing.xs) {
            if let sharerName {
                Text(sharerName)
                    .font(Typography.sectionHeader)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            Spacer(minLength: 0)
            Text([card.dateText, card.languageName].compactMap { $0 }.joined(separator: " · "))
                .font(Typography.caption)
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(1)
        }
    }

    private var figure: some View {
        VStack(spacing: Spacing.xxs) {
            Text(ShareCopy.eyebrow(.checkIn))
                .font(Typography.caption)
                .foregroundStyle(Palette.textSecondary)
            Text(ShareCopy.checkInFigure(streak: card.streak, sets: card.setsToday))
                .font(.system(size: 40, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Palette.brandPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    private var tiles: some View {
        VStack(spacing: Spacing.xs) {
            HStack(spacing: Spacing.xs) {
                tile("\(card.setsToday)", "今天组数")
                tile("\(card.newWordsToday)", "新学的词")
            }
            HStack(spacing: Spacing.xs) {
                tile("\(card.reviewsToday)", "复习次数")
                tile(card.accuracy.map(GuidedDisplay.percent) ?? "—", "正确率")
            }
        }
    }

    private func tile(_ value: String, _ label: String) -> some View {
        VStack(spacing: 0) {
            Text(value)
                .font(Typography.statValue)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(Typography.caption)
                .foregroundStyle(Palette.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Spacing.xs)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var estimateRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.sm) {
            Text("词汇量估计 \(card.vocabularyEstimate.formatted())")
                .font(Typography.bodyEmphasis)
                .monospacedDigit()
                .foregroundStyle(Palette.textPrimary)
            if card.estimateGainToday > 0 {
                Text("今天 \(GuidedDisplay.signed(card.estimateGainToday))")
                    .font(Typography.bodyEmphasis)
                    .monospacedDigit()
                    .foregroundStyle(Palette.brandPrimary)
            }
        }
        .lineLimit(1)
    }

    private var week: some View {
        HStack(spacing: Spacing.xs) {
            ForEach(Array(card.studiedDays.enumerated()), id: \.offset) { index, didStudy in
                VStack(spacing: Spacing.xxs) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(didStudy ? Palette.brandPrimary : Palette.barTrack)
                        .frame(height: 8)
                    Text(index < card.weekdayLabels.count ? card.weekdayLabels[index] : "")
                        .font(Typography.chip)
                        .foregroundStyle(didStudy ? Palette.textSecondary : Palette.textTertiary)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var footer: some View {
        HStack(alignment: .center, spacing: Spacing.sm) {
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                HStack(spacing: Spacing.xs) {
                    Image("AppLogo")
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 30, height: 30)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    Text(ShareCopy.appName)
                        .font(Typography.sectionHeader)
                        .foregroundStyle(Palette.brandPrimary)
                        .lineLimit(1)
                }
                Text(ShareCopy.qrHint)
                    .font(Typography.chip)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            ShareQRCodeView(side: ShareCardMetrics.qrSide)
        }
    }
}
