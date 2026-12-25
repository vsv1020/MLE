import SwiftUI
import Observation

/// Formatting shared by the guided set, placement and the 进度 tab (docs/STUDY-LOOP-1.1.md §6):
/// plain numbers, no adjectives, no exclamation marks.
///
/// Pure, so the rules are pinned by `GuidedDisplayTests` rather than discovered on a device.
enum GuidedDisplay {
    /// "83%". Clamped to 0…100.
    static func percent(_ value: Double) -> String {
        let clamped = min(max(value, 0), 1)
        return "\(Int((clamped * 100).rounded()))%"
    }

    /// "+12", "−3", "+0". A real minus sign, as `GuidedCopy.estimateLine` writes it.
    static func signed(_ value: Int) -> String {
        value >= 0 ? "+\(value)" : "−\(abs(value))"
    }

    /// "9/12": the answers behind a percentage. `nil` when nothing was answered.
    static func tally(correct: Int, answered: Int) -> String? {
        answered > 0 ? "\(correct)/\(answered)" : nil
    }

    /// The name of a question format, for the report's per-format table.
    static func formatName(_ kind: QuestionKind) -> String {
        switch kind {
        case .flip: return "翻卡自评"
        case .multipleChoice: return "看词选义"
        case .listenChoose: return "听音选词"
        case .clozeChoose: return "例句填空"
        case .typed: return "拼写"
        case .contextGuess: return "语境猜义"
        case .sentenceBuild: return "组句"
        case .introduce: return "认识卡"
        }
    }

    /// The formats in the order the report lists them: the order a word meets them.
    static let reportFormatOrder: [QuestionKind] = [
        .introduce, .contextGuess, .multipleChoice, .clozeChoose, .listenChoose, .typed, .sentenceBuild, .flip,
    ]

    /// Chinese names for the content's topic tags. A tag not listed here is shown as the content
    /// spells it, so a new tag never disappears from the picker.
    static func topicName(_ tag: String) -> String {
        TopicTag.displayName(tag)
    }

    /// "剩 120 个 · 共 340 个".
    static func topicCounts(remaining: Int, total: Int) -> String {
        remaining == 0 ? "共 \(total) 个，已全部开始学习" : "剩 \(remaining) 个 · 共 \(total) 个"
    }

    /// How far through placement the thin line is. Never full until the check has finished,
    /// because the staircase usually stops before the maximum.
    static func placementProgress(itemNumber: Int, maxItems: Int) -> Double {
        guard maxItems > 0 else { return 0 }
        let answered = max(itemNumber - 1, 0)
        return min(Double(answered) / Double(maxItems), 1)
    }

    /// The share of the speed round's clock still left, 0…1.
    static func remainingFraction(endsAt: Date, now: Date, duration: TimeInterval) -> Double {
        guard duration > 0 else { return 0 }
        return min(max(endsAt.timeIntervalSince(now) / duration, 0), 1)
    }

    /// Whole seconds left on the speed round's clock, rounded up so it reads 45 at the start
    /// and 0 only when time is up.
    static func secondsLeft(endsAt: Date, now: Date) -> Int {
        max(Int(endsAt.timeIntervalSince(now).rounded(.up)), 0)
    }

    /// Today's change in the vocabulary estimate, given the estimate before today's first set
    /// (`nil` when there was no set today, which is no change).
    static func changeToday(estimate: Int, estimateAtDayStart: Int?) -> Int {
        guard let start = estimateAtDayStart else { return 0 }
        return estimate - start
    }

    /// "从 B1 开始" — the placement result.
    static func placementHeadline(floor: CEFRLevel) -> String {
        "从 \(floor.rawValue) 开始"
    }

    /// What applying a placement result does, in one plain sentence.
    static func placementExplanation(floor: CEFRLevel, ceiling: CEFRLevel, knownBands: [CEFRLevel]) -> String {
        let range = floor == ceiling ? floor.rawValue : "\(floor.rawValue)–\(ceiling.rawValue)"
        guard !knownBands.isEmpty else {
            return "新词从 \(range) 里选。"
        }
        let known = knownBands.map(\.rawValue).joined(separator: "、")
        return "新词从 \(range) 里选。\(known) 的词算作已认识，计入词汇量，不再作为新词出现。"
    }
}

/// Where the root session's guided set stands, for the call to action on 今天 (which lives in the
/// library sheet and cannot see the session itself).
struct GuidedSetStatus: Equatable {
    /// "这一组 12 题 · 约 4 分钟", or how far the set has got.
    var line: String
    /// The button that closes the library and returns to the set.
    var actionTitle: String
    /// Items or the speed round are on screen: there is a set to go back to.
    var isUnderWay: Bool = false

    /// Once a set has been finished today, 今天 offers the next one rather than the way back: one
    /// tap, not a return to the summary followed by 再来一组. A set under way is still continued.
    func startsNextSet(setsToday: Int) -> Bool {
        setsToday > 0 && !isUnderWay
    }

    /// The title of 今天's button.
    func buttonTitle(setsToday: Int) -> String {
        startsNextSet(setsToday: setsToday) ? "再来一组" : actionTitle
    }

    /// The status for a session in `stage`. `nil` stage (no session, loading, nothing to study)
    /// falls back to the set the preferences would build.
    static func make(
        stage: GuidedSetSession.Stage?,
        introLine: String,
        itemNumber: Int,
        itemCount: Int,
        setSize: Int
    ) -> GuidedSetStatus {
        switch stage {
        case .intro?:
            return GuidedSetStatus(line: introLine, actionTitle: "开始这一组")
        case .item?:
            return GuidedSetStatus(
                line: "这一组做到第 \(itemNumber) / \(itemCount) 题", actionTitle: "继续这一组", isUnderWay: true
            )
        case .speedRound?:
            return GuidedSetStatus(line: "这一组只剩快答", actionTitle: "继续这一组", isUnderWay: true)
        case .summary?:
            return GuidedSetStatus(line: "这一组已经做完", actionTitle: "回到学习")
        case .loading?, .nothingToStudy?, nil:
            let minutes = SetBuilder.estimatedMinutes(itemCount: setSize)
            return GuidedSetStatus(line: "每组 \(setSize) 题 · 约 \(minutes) 分钟", actionTitle: "开始一组")
        }
    }
}

/// 今天 asking the root study screen for the next set. The screen takes the request when the
/// library sheet closes, and starts the set the same way the summary's 再来一组 does.
@MainActor
@Observable
final class NextSetRequest {
    var isPending = false

    /// Read and clear.
    func take() -> Bool {
        defer { isPending = false }
        return isPending
    }
}

private struct GuidedSetStatusKey: EnvironmentKey {
    static let defaultValue: GuidedSetStatus? = nil
}

extension EnvironmentValues {
    /// Set by the root study screen on the library sheet, so 今天 can name the set it returns to.
    var guidedSetStatus: GuidedSetStatus? {
        get { self[GuidedSetStatusKey.self] }
        set { self[GuidedSetStatusKey.self] = newValue }
    }
}

// MARK: - Small shared views

/// A thin horizontal bar: placement progress, the set's progress, band shares.
struct ThinBar: View {
    let value: Double
    var height: CGFloat = 4
    var tint: Color = Palette.brandPrimary

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.barTrack)
                Capsule()
                    .fill(tint)
                    .frame(width: proxy.size.width * CGFloat(min(max(value, 0), 1)))
            }
        }
        .frame(height: height)
        .animation(Motion.value(reduceMotion), value: value)
        .accessibilityHidden(true)
    }
}

/// One band's row: "B1", a bar, "37%". Used by the placement result, the 进度 tab and the
/// set summary.
struct BandShareRow: View {
    let band: CEFRLevel
    let share: Double
    /// A quiet note after the percentage: "在学", "已认识".
    var note: String?
    var isHighlighted: Bool = false

    var body: some View {
        HStack(spacing: Spacing.sm) {
            Text(band.rawValue)
                .font(Typography.bodyEmphasis)
                .monospacedDigit()
                .foregroundStyle(isHighlighted ? Palette.brandPrimary : Palette.textPrimary)
                .frame(width: 30, alignment: .leading)
            ThinBar(value: share, height: 8, tint: isHighlighted ? Palette.brandPrimary : Palette.textSecondary)
            Text(GuidedDisplay.percent(share))
                .font(Typography.caption)
                .monospacedDigit()
                .foregroundStyle(Palette.textSecondary)
                .frame(minWidth: 40, alignment: .trailing)
            if let note {
                Text(note)
                    .font(Typography.chip)
                    .foregroundStyle(Palette.textTertiary)
                    .frame(minWidth: 36, alignment: .leading)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        let base = "\(band.rawValue)，\(GuidedDisplay.percent(share))"
        guard let note else { return base }
        return base + "，" + note
    }
}

/// A plain answer button for the guided screens and placement: a rounded rectangle with a thin
/// edge, green when right, red when picked wrong. No wobble and no squish — this is the screen an
/// adult taps a hundred times a week.
struct GuidedOptionButton: View {
    enum Appearance {
        case idle
        case correct
        case wrongPick
        case dimmed
    }

    let text: String
    /// Under a Thai word: how it is read.
    var reading: String? = nil
    let state: Appearance
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.xs) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(text)
                        .font(Typography.body)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if let reading, !reading.isEmpty {
                        Text(reading)
                            .font(Typography.caption)
                            .foregroundStyle(Palette.textSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let symbol {
                    Image(systemName: symbol)
                        .font(.body.weight(.semibold))
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, Spacing.md)
            .padding(.vertical, Spacing.sm)
            .frame(maxWidth: .infinity, minHeight: LayoutMetrics.minimumTapTarget + 6)
            .foregroundStyle(foreground)
            .background(fill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(edge, lineWidth: state == .idle || state == .dimmed ? 1 : 2)
            )
            .opacity(state == .dimmed ? 0.5 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .pressable(scale: 0.99, opacity: 0.85)
        .accessibilityValue(accessibilityValue)
    }

    private var symbol: String? {
        switch state {
        case .correct: return "checkmark"
        case .wrongPick: return "xmark"
        case .idle, .dimmed: return nil
        }
    }

    private var fill: Color {
        switch state {
        case .idle, .dimmed: return Palette.surface
        case .correct: return Palette.success.opacity(0.16)
        case .wrongPick: return Palette.danger.opacity(0.12)
        }
    }

    private var foreground: Color {
        switch state {
        case .idle, .dimmed: return Palette.textPrimary
        case .correct: return Palette.success
        case .wrongPick: return Palette.danger
        }
    }

    private var edge: Color {
        switch state {
        case .idle, .dimmed: return Palette.separator.opacity(0.35)
        case .correct: return Palette.success
        case .wrongPick: return Palette.danger
        }
    }

    private var accessibilityValue: String {
        switch state {
        case .correct: return "正确答案"
        case .wrongPick: return "你的答案，不对"
        case .idle, .dimmed: return ""
        }
    }
}

/// A quiet text button: "我认识", "不知道", "跳过".
struct QuietButton: View {
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Typography.caption)
                .foregroundStyle(Palette.textSecondary)
                .padding(.horizontal, Spacing.sm)
                .frame(minHeight: LayoutMetrics.minimumTapTarget)
                .contentShape(Rectangle())
        }
        .pressable(scale: 0.97)
    }
}
