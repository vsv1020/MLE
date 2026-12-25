import Foundation
import SwiftData

/// Exports everything the user has created, as JSON.
///
/// Not a nicety. Two reasons it ships in v1: GDPR gives users a right to their data in a
/// portable format, and — more practically — the review log is what a future FSRS weight
/// optimiser trains on, so a user must be able to take it with them rather than being locked
/// into our scheduler by their own history.
///
/// Bundled dictionary content is excluded. It is not the user's data, and including it would
/// bury the part that is.
public struct DataExporter {
    private let context: ModelContext

    public init(context: ModelContext) {
        self.context = context
    }

    struct Export: Encodable {
        var formatVersion: Int
        var exportedAt: Date
        var account: AccountExport
        var preferences: PreferencesSyncPayload?
        var cards: [CardSyncPayload]
        var reviews: [ReviewLogSyncPayload]
        var userEntries: [EntrySyncPayload]
        var studyDays: [StudyDayExport]
        var languageProfiles: [LanguageProfileExport]
        var progressSnapshots: [ProgressSnapshotExport]
    }

    struct LanguageProfileExport: Encodable {
        var languageCode: String
        var placedAt: Date?
        var measuredBand: String?
        var bandShares: [String: Double]
        var knownBelowBand: String?
        var knownWords: [String]
        var speedBest: Int
        var firstSetDayKey: String
        var beginnerChoice: Bool?
    }

    struct ProgressSnapshotExport: Encodable {
        var dayKey: String
        var languageCode: String
        var vocabularyEstimate: Int
        var learnedCount: Int
        var formatAnswered: [String: Int]
        var formatCorrect: [String: Int]
        var speedBest: Int
        var setsCompleted: Int
    }

    struct AccountExport: Encodable {
        var displayName: String
        var email: String?
        var provider: String
        var createdAt: Date
    }

    struct StudyDayExport: Encodable {
        var dayKey: String
        var reviewsCompleted: Int
        var newCardsIntroduced: Int
        var correctCount: Int
        var studySeconds: Int
        var goalMet: Bool
        var setsCompleted: Int
    }

    /// Write the export to a temporary file and return its URL, ready for `ShareLink`.
    ///
    /// A file rather than a `String` because a year of review history is megabytes, and
    /// handing that to the share sheet in memory is how you get terminated by the watchdog.
    public func exportJSON() throws -> URL {
        let account = try context.activeAccount()
        let userID = account.userID

        let export = Export(
            formatVersion: 1,
            exportedAt: Date(),
            account: AccountExport(
                displayName: account.displayName,
                email: account.email,
                provider: account.providerRaw,
                createdAt: account.createdAt
            ),
            preferences: account.preferences.map(PreferencesSyncPayload.init(preferences:)),
            cards: try context.fetch(FetchDescriptor<Card>()).map(CardSyncPayload.init(card:)),
            reviews: try context.fetch(
                FetchDescriptor<ReviewLog>(sortBy: [SortDescriptor(\.reviewedAt)])
            ).map(ReviewLogSyncPayload.init(log:)),
            userEntries: try context.fetch(
                FetchDescriptor<Entry>(predicate: #Predicate { $0.isUserCreated })
            ).map(EntrySyncPayload.init(entry:)),
            studyDays: try context.fetch(
                FetchDescriptor<StudyDay>(
                    predicate: #Predicate { $0.userID == userID },
                    sortBy: [SortDescriptor(\.dayStart)]
                )
            ).map {
                StudyDayExport(
                    dayKey: $0.dayKey,
                    reviewsCompleted: $0.reviewsCompleted,
                    newCardsIntroduced: $0.newCardsIntroduced,
                    correctCount: $0.correctCount,
                    studySeconds: $0.studySeconds,
                    goalMet: $0.goalMet,
                    setsCompleted: $0.setsCompleted
                )
            },
            languageProfiles: try context.fetch(
                FetchDescriptor<LanguageProfile>(predicate: #Predicate { $0.userID == userID })
            ).map {
                LanguageProfileExport(
                    languageCode: $0.languageCode,
                    placedAt: $0.placedAt,
                    measuredBand: $0.measuredBandRaw,
                    bandShares: $0.bandSharesRaw,
                    knownBelowBand: $0.knownBelowBandRaw,
                    knownWords: $0.knownEntryStableIDs,
                    speedBest: $0.currentSpeedBest,
                    firstSetDayKey: $0.firstSetDayKey,
                    beginnerChoice: $0.beginnerChoice
                )
            },
            progressSnapshots: try context.fetch(
                FetchDescriptor<ProgressSnapshot>(
                    predicate: #Predicate { $0.userID == userID },
                    sortBy: [SortDescriptor(\.dayStart)]
                )
            ).map {
                ProgressSnapshotExport(
                    dayKey: $0.dayKey,
                    languageCode: $0.languageCode,
                    vocabularyEstimate: $0.vocabularyEstimate,
                    learnedCount: $0.learnedCount,
                    formatAnswered: $0.formatAnswered,
                    formatCorrect: $0.formatCorrect,
                    speedBest: $0.currentSpeedBest,
                    setsCompleted: $0.setsCompleted
                )
            }
        )

        let encoder = JSONEncoder()
        // Pretty-printed and sorted: this file is meant to be read and diffed by a human, or
        // fed to a script someone wrote in an afternoon.
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601

        let stamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        return try Self.writeTemporaryFile(
            try encoder.encode(export), named: "vocabloop-export-\(stamp).json"
        )
    }

    /// Directory for generated exports.
    ///
    /// A dedicated subdirectory rather than the bare temporary directory, so the previous
    /// export can be found and removed without guessing at filenames.
    static let exportDirectory = URL.temporaryDirectory.appending(path: "exports", directoryHint: .isDirectory)

    /// Write an export where the share sheet can reach it, and nowhere else.
    ///
    /// Three things this does that a plain `write(to:)` does not, all because the file holds the
    /// user's email and their entire study history in clear text:
    ///
    /// - Removes earlier exports first. Every export has a timestamped name, so without this
    ///   each tap of "Export my data" leaves another full copy behind for as long as iOS chooses
    ///   to keep the temporary directory — which is not a guarantee, and not the user's choice.
    /// - Sets `.completeFileProtection`, so the file is encrypted at rest whenever the device is
    ///   locked. The default is "until first unlock", which for a file that exists only to be
    ///   handed to a share sheet on an unlocked device is weaker than it needs to be.
    /// - Marks the directory as excluded from backup, so a copy does not travel to iCloud.
    static func writeTemporaryFile(_ data: Data, named name: String) throws -> URL {
        let manager = FileManager.default
        try? manager.removeItem(at: exportDirectory)
        try manager.createDirectory(at: exportDirectory, withIntermediateDirectories: true)

        var directory = exportDirectory
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? directory.setResourceValues(resourceValues)

        let url = exportDirectory.appending(path: name)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }
}
