import SwiftUI
import UIKit

/// The 45-second speed round at the end of a set (docs/STUDY-LOOP-1.1.md §4): a word and one
/// meaning, 对 / 不对. Learned words only; it never changes scheduling.
///
/// The clock belongs to this screen: ``GuidedSetSession`` knows when the round ends, and this
/// view shows "时间到" for a second and then calls ``GuidedSetSession/finishSpeedRound(now:)``.
struct SpeedRoundView: View {
    let session: GuidedSetSession

    @Environment(\.appDependencies) private var dependencies
    @State private var best = 0
    /// The last answer's ✓ or ✗, while it shows.
    @State private var flash: Bool?
    @State private var flashCount = 0
    @State private var isTimeUp = false
    /// A round that starts by itself puts "对" where "继续" was just tapped.
    @State private var acceptsInput = false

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
            Text("\(Int(SpeedRound.duration)) 秒。每题一个词和一个意思，判断对不对。答对加 1 分，答错减 1 分。只用已经学会的词，不影响复习安排。")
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
            if isTimeUp {
                Spacer()
                Text(GuidedCopy.timeUpLine(score: session.speedRound?.score ?? 0))
                    .font(Typography.screenTitle)
                    .monospacedDigit()
                    .foregroundStyle(Palette.textPrimary)
                    .accessibilityIdentifier("guided.speed.timeUp")
                Spacer()
            } else {
                questions(endsAt: endsAt)
            }
        }
        .frame(maxWidth: .infinity)
        .task(id: endsAt) {
            let interval = endsAt.timeIntervalSinceNow
            if interval > 0 {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            isTimeUp = true
            if UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(
                    notification: .announcement,
                    argument: GuidedCopy.timeUpLine(score: session.speedRound?.score ?? 0)
                )
            }
            // Longer in the guided preview, which has to photograph it.
            try? await Task.sleep(nanoseconds: GuidedPreview.richFormats ? 5_000_000_000 : 1_000_000_000)
            guard !Task.isCancelled else { return }
            session.finishSpeedRound()
        }
        .task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            acceptsInput = true
        }
        .task(id: flashCount) {
            try? await Task.sleep(for: .milliseconds(GuidedPreview.richFormats ? 2_500 : 180))
            guard !Task.isCancelled else { return }
            flash = nil
        }
    }

    @ViewBuilder
    private func questions(endsAt: Date) -> some View {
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
                if dependencies.preferences?.showPhonetics ?? true, let reading = item.reading {
                    Text(reading)
                        .font(Typography.phonetic)
                        .foregroundStyle(Palette.textSecondary)
                }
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

        // Shape as well as colour. It keeps its space, so nothing moves when it shows.
        Image(systemName: flash == false ? "xmark.circle.fill" : "checkmark.circle.fill")
            .font(.system(.largeTitle))
            .foregroundStyle(flash == false ? Palette.danger : Palette.success)
            .opacity(flash == nil ? 0 : 1)
            .accessibilityHidden(true)

        Spacer()

        HStack(spacing: Spacing.sm) {
            answerButton("不对", saysMatch: false, shortcut: "f", endsAt: endsAt)
                .accessibilityIdentifier("guided.speed.no")
            answerButton("对", saysMatch: true, shortcut: "j", endsAt: endsAt)
                .accessibilityIdentifier("guided.speed.yes")
        }

        if session.speedRoundStartedItself {
            QuietButton("跳过") { session.skipSpeedRound() }
                .accessibilityIdentifier("guided.speed.skip")
        }
    }

    /// Both answers look the same: neither is the expected one.
    private func answerButton(_ title: String, saysMatch: Bool, shortcut: Character, endsAt: Date) -> some View {
        Button {
            guard acceptsInput, Date() < endsAt else { return }
            session.answerSpeed(saysMatch: saysMatch)
            guard let wasRight = session.lastSpeedAnswerWasRight else { return }
            if wasRight { Haptics.tap() } else { Haptics.error() }
            flash = wasRight
            flashCount += 1
        } label: {
            Text(title)
                .font(Typography.wordTitle)
                .foregroundStyle(Palette.textPrimary)
                .frame(maxWidth: .infinity, minHeight: 72)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Palette.separator.opacity(0.35), lineWidth: 1)
                )
        }
        .pressable(scale: 0.98)
        .keyboardShortcut(KeyEquivalent(shortcut), modifiers: [])
    }
}
