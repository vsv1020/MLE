import Foundation

/// One placement answer.
public enum PlacementAnswer: String, Codable, Hashable, Sendable {
    case right
    case wrong
    /// "不认识". Lowers the band like a miss, but is not counted as a guess.
    case dontKnow
}

/// An answer at the band it was asked in.
public struct PlacementResponse: Hashable, Sendable {
    public var band: CEFRLevel
    public var answer: PlacementAnswer

    public init(band: CEFRLevel, answer: PlacementAnswer) {
        self.band = band
        self.answer = answer
    }
}

/// The adaptive placement check, as a value type (docs/STUDY-LOOP-1.1.md §2).
///
/// A staircase over the CEFR bands A1…C1: start at A2, move up a band after two right answers in
/// a row, down a band after a miss or "不认识". It stops at ``maxItems`` or once the band has
/// settled — enough reversals that the staircase is oscillating around one boundary, or a run at
/// the top or bottom band that cannot move further.
///
/// Pure: no store, no clock, no randomness. Which word is asked at a band is
/// ``PlacementSampler``'s job; this type only decides the band and reads the result.
public struct PlacementEngine: Hashable, Sendable {
    /// The bands placement can measure. C2 has no bundled words.
    public static let bands: [CEFRLevel] = [.a1, .a2, .b1, .b2, .c1]
    public static let startBand: CEFRLevel = .a2
    public static let maxItems = 24
    /// Never stop before this many answers, so every visited band has some evidence.
    public static let minItems = 10
    /// Direction changes after which the staircase counts as settled.
    public static let settledReversals = 4
    /// Answers in a row at one band after which it counts as settled. Only reachable at A1 or
    /// C1: in between, two answers in a row always move the staircase one way or the other.
    public static let settledRun = 6
    /// A band is "known" from this share up; ``PlacementResult/floor`` is the first band below it.
    public static let knownShareThreshold = 0.8
    /// A band above every band asked is assumed to be known at this fraction of the highest
    /// band asked — the learner kept missing below it, so it cannot be better.
    static let untestedAboveFactor = 0.5

    /// The band the next item is asked in.
    public private(set) var band: CEFRLevel
    public private(set) var responses: [PlacementResponse] = []
    public private(set) var reversals = 0
    private var rightInARow = 0
    /// `+1` after a move up, `-1` after a move down, `0` before the first move.
    private var lastMove = 0
    private var stoppedEarly = false

    public init(startBand: CEFRLevel = PlacementEngine.startBand) {
        self.band = PlacementEngine.bands.contains(startBand) ? startBand : PlacementEngine.startBand
    }

    public var itemCount: Int { responses.count }

    public var isFinished: Bool {
        if stoppedEarly || itemCount >= Self.maxItems { return true }
        guard itemCount >= Self.minItems else { return false }
        if reversals >= Self.settledReversals { return true }
        let tail = responses.suffix(Self.settledRun)
        return tail.count == Self.settledRun && tail.allSatisfy { $0.band == band }
    }

    /// Record the answer to the item just asked at ``band`` and move the staircase.
    public mutating func record(_ answer: PlacementAnswer) {
        guard !isFinished else { return }
        responses.append(PlacementResponse(band: band, answer: answer))
        switch answer {
        case .right:
            rightInARow += 1
            if rightInARow >= 2 {
                rightInARow = 0
                move(by: 1)
            }
        case .wrong, .dontKnow:
            rightInARow = 0
            move(by: -1)
        }
    }

    /// End the check now — used when no item can be built for the current band.
    public mutating func stop() {
        stoppedEarly = true
    }

    private mutating func move(by step: Int) {
        guard let index = Self.bands.firstIndex(of: band) else { return }
        let target = index + step
        // At an edge the staircase cannot move, and a move that did not happen is not a reversal.
        guard Self.bands.indices.contains(target) else { return }
        if lastMove != 0 && lastMove != step { reversals += 1 }
        lastMove = step
        band = Self.bands[target]
    }

    /// The result so far. Meaningful once ``isFinished``; well-defined at any point.
    public var result: PlacementResult {
        PlacementResult(responses: responses)
    }
}

/// What placement measured.
public struct PlacementResult: Hashable, Sendable {
    /// Estimated share of each band's words the learner knows, for every band in
    /// ``PlacementEngine/bands``. Never increases from one band to the next.
    public var shares: [CEFRLevel: Double]
    /// Answers given per band.
    public var answered: [CEFRLevel: Int]
    /// The learner's band: the first whose known share is below
    /// ``PlacementEngine/knownShareThreshold``. C1 when every band is above it.
    public var floor: CEFRLevel
    /// One band above ``floor``, C1 at most.
    public var ceiling: CEFRLevel
    public var itemCount: Int

    public init(responses: [PlacementResponse]) {
        let bands = PlacementEngine.bands
        var answered: [CEFRLevel: Int] = [:]
        var raw: [CEFRLevel: Double] = [:]
        for band in bands {
            let here = responses.filter { $0.band == band }
            guard !here.isEmpty else { continue }
            answered[band] = here.count
            raw[band] = Self.knownShare(here.map(\.answer))
        }

        // Fill the bands that were never asked. Below the lowest band asked: the staircase never
        // needed to go there because it was never missed there, so known. Above the highest:
        // a fraction of the highest band asked.
        var shares: [CEFRLevel: Double] = [:]
        let tested = bands.filter { raw[$0] != nil }
        if let lowest = tested.first, let highest = tested.last {
            for band in bands {
                if let share = raw[band] {
                    shares[band] = share
                } else if band < lowest {
                    shares[band] = 1
                } else if band > highest {
                    shares[band] = (raw[highest] ?? 0) * PlacementEngine.untestedAboveFactor
                } else {
                    // Between two bands asked — impossible for a one-step staircase, but defined:
                    // the band below it.
                    shares[band] = shares[bands[max(0, (bands.firstIndex(of: band) ?? 1) - 1)]] ?? 0
                }
            }
        } else {
            for band in bands { shares[band] = 0 }
        }

        // Harder bands are never better known than easier ones. Small samples are noisy, and a
        // lucky streak at B2 should not make B2 look better known than B1.
        var previous = 1.0
        for band in bands {
            let share = min(shares[band] ?? 0, previous)
            shares[band] = share
            previous = share
        }

        let floor = bands.first { (shares[$0] ?? 0) < PlacementEngine.knownShareThreshold } ?? .c1
        let floorIndex = bands.firstIndex(of: floor) ?? 0
        self.shares = shares
        self.answered = answered
        self.floor = floor
        self.ceiling = bands[min(floorIndex + 1, bands.count - 1)]
        self.itemCount = responses.count
    }

    /// Formula scoring: a wrong pick among four options implies three lucky guesses for every
    /// one that was unlucky, so each wrong answer cancels a third of a right one. "不认识" is an
    /// honest zero and cancels nothing.
    static func knownShare(_ answers: [PlacementAnswer]) -> Double {
        guard !answers.isEmpty else { return 0 }
        let right = Double(answers.filter { $0 == .right }.count)
        let wrong = Double(answers.filter { $0 == .wrong }.count)
        return min(max((right - wrong / 3) / Double(answers.count), 0), 1)
    }

    /// Bands below ``floor``: the ones placement says are known.
    public var knownBands: [CEFRLevel] {
        PlacementEngine.bands.filter { $0 < floor }
    }
}

/// Word counts for one band of one language, the input to ``VocabularyEstimator``.
public struct BandCount: Hashable, Sendable {
    /// Words in the band across the installed packs.
    public var size: Int
    /// Words past the learning steps.
    public var learned: Int
    /// Words marked "我认识", not also learned.
    public var known: Int

    public init(size: Int, learned: Int, known: Int) {
        self.size = size
        self.learned = learned
        self.known = known
    }
}

/// The vocabulary estimate (词汇量估计) — one function, used by every screen that shows it.
///
/// Per band: words learned in the app plus words marked known; and for a band the learner is
/// *not* studying, the rest of the band at the share placement measured. The bands being studied
/// get no placement credit, so the number there grows only with what is learned in the app —
/// which is what makes it move from one set to the next. Words without a band (ones the learner
/// added) count when learned or marked known.
public enum VocabularyEstimator {
    public static func estimate(
        bands: [CEFRLevel: BandCount],
        unbanded: Int,
        shares: [CEFRLevel: Double],
        studied: Set<CEFRLevel>
    ) -> Int {
        var total = Double(max(0, unbanded))
        for (band, count) in bands {
            let size = max(0, count.size)
            let certain = min(size, max(0, count.learned) + max(0, count.known))
            total += Double(certain)
            guard !studied.contains(band) else { continue }
            let share = min(max(shares[band] ?? 0, 0), 1)
            total += Double(size - certain) * share
        }
        return Int(total.rounded())
    }

    /// Share of a band the learner has in hand — learned, marked known, or (below the known
    /// marker) known wholesale. The "B1 已掌握 37%" bar.
    public static func bandShare(_ count: BandCount, isKnownWholesale: Bool) -> Double {
        guard count.size > 0 else { return 0 }
        if isKnownWholesale { return 1 }
        return min(Double(count.learned + count.known) / Double(count.size), 1)
    }
}
