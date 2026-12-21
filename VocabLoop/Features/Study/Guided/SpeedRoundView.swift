import SwiftUI

/// The 45-second speed round at the end of a set (docs/STUDY-LOOP-1.1.md §4): a word and one
/// meaning, 对 / 不对. Learned words only; it never changes scheduling.
///
/// The clock belongs to this screen: ``GuidedSetSession`` knows when the round ends, and this
/// view calls ``GuidedSetSession/finishSpeedRound(now:)`` when it does.
struct SpeedRoundView: View {
    let session: GuidedSetSession

    @Environment(\.appDependencies) private var dependencies
    @State private var best = 0

    var body: some View {
        Group {
            if let endsAt = session.speedRoundEndsAt {
                running(endsAt: endsAt)
            } else {
                ready
            }
        }
        .padding(Spacing.md)
        .readableWidth()
        .task {
            if let code = session.languageCode {
                best = (try? dependencies.progress.speedBest(languageCode: code)) ?? 0
            }
        }
    }

    // MARK: - Ready

    private var ready: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            Spacer()
            Text("快答")
                .font(Typography.screenTitle)
                .foregroundStyle(Palette.textPrimary)
            Text("\(Int(SpeedRound.duration)) 秒。每题一个词和一个意思，判断对不对。只用已经学会的词，不影响复习安排。")
                .font(Typography.body)
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if best > 0 {
                Text("最好 \(best)")
                    .font(Typography.bodyEmphasis)
                    .monospacedDigit()
                    .foregroundStyle(Palette.textSecondary)
            }
            Spacer()
            PrimaryButton("开始") { session.beginSpeedRound() }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("guided.speed.start")
            HStack {
                Spacer()
                QuietButton("跳过") { session.skipSpeedRound() }
                    .accessibilityIdentifier("guided.speed.skip")
                Spacer()
            }
        }
    }

    // MARK: - Running

    private func running(endsAt: Date) -> some View {
        VStack(spacing: Spacing.lg) {
            TimelineView(.periodic(from: Date(), by: 0.1)) { context in
                VStack(spacing: Spacing.xs) {
                    ThinBar(
                        value: GuidedDisplay.remainingFraction(
                            endsAt: endsAt, now: context.date, duration: SpeedRound.duration
                        ),
                        height: 4
                    )
                    HStack {
                        Text("\(GuidedDisplay.secondsLeft(endsAt: endsAt, now: context.date)) 秒")
                        Spacer()
                        Text("得分 \(session.speedRound?.score ?? 0)")
                            .accessibilityIdentifier("guided.speed.score")
                    }
                    .font(Typography.caption)
                    .monospacedDigit()
                    .foregroundStyle(Palette.textSecondary)
                }
            }

            Spacer()

            if let item = session.speedRound?.current {
                VStack(spacing: Spacing.md) {
                    Text(item.headword)
                        .font(Typography.wordDisplay)
                        .foregroundStyle(Palette.textPrimary)
                        .multilineTextAlignment(.center)
                    Text(item.shownMeaning)
                        .font(Typography.wordTitle)
                        .foregroundStyle(Palette.textSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("这个词是这个意思吗")
                        .font(Typography.caption)
                        .foregroundStyle(Palette.textTertiary)
                }
                .frame(maxWidth: .infinity)
                .id(item.id)
                .accessibilityElement(children: .combine)
            }

            Spacer()

            HStack(spacing: Spacing.sm) {
                answerButton("不对", saysMatch: false, shortcut: "f")
                    .accessibilityIdentifier("guided.speed.no")
                answerButton("对", saysMatch: true, shortcut: "j")
                    .accessibilityIdentifier("guided.speed.yes")
            }
        }
        .task(id: endsAt) {
            let interval = endsAt.timeIntervalSinceNow
            if interval > 0 {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            session.finishSpeedRound()
        }
    }

    private func answerButton(_ title: String, saysMatch: Bool, shortcut: Character) -> some View {
        Button {
            session.answerSpeed(saysMatch: saysMatch)
            if session.lastSpeedAnswerWasRight == true { Haptics.tap() }
        } label: {
            Text(title)
                .font(Typography.wordTitle)
                .foregroundStyle(saysMatch ? Palette.onBrand : Palette.textPrimary)
                .frame(maxWidth: .infinity, minHeight: 72)
                .background(
                    saysMatch ? Palette.brandPrimary : Palette.surface,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Palette.separator.opacity(saysMatch ? 0 : 0.35), lineWidth: 1)
                )
        }
        .pressable(scale: 0.98)
        .keyboardShortcut(KeyEquivalent(shortcut), modifiers: [])
    }
}
