import Foundation
import SwiftData
import XCTest
@testable import VocabLoop

/// Fixtures for the 1.1 study-loop suites: words that look like bundled ones (a Chinese
/// translation, example sentences with translations, a level and tags).
@MainActor
enum StudyLoopFixtures {
    /// A word with a Chinese meaning and, by default, one example the headword can be found in.
    @discardableResult
    static func makeWord(
        in context: ModelContext,
        headword: String,
        language: LearningLanguage = .english,
        cefr: CEFRLevel? = .a1,
        rank: Int? = 100,
        pos: PartOfSpeech = .noun,
        meaning: String? = nil,
        examples: [ExampleSentence]? = nil,
        tags: [String] = []
    ) throws -> Entry {
        let entry = Entry(
            stableID: Entry.makeStableID(language: language.rawValue, headword: headword),
            languageCode: language.rawValue,
            headword: headword,
            partsOfSpeech: [pos],
            cefr: cefr,
            frequencyRank: rank,
            tags: tags
        )
        context.insert(entry)
        let sentences = examples ?? [
            ExampleSentence(text: "I saw the \(headword) in the park today.", translations: ["zh": "我今天在公园看到了它。"]),
        ]
        let sense = Sense(
            order: 0, partOfSpeech: pos, definition: "definition of \(headword)",
            translations: ["zh": meaning ?? "\(headword)的意思"], examples: sentences
        )
        context.insert(sense)
        sense.entry = entry
        entry.senses.append(sense)
        try context.save()
        return entry
    }

    /// `count` nouns at `cefr`, named `<prefix><n>`, ranked from `firstRank`.
    @discardableResult
    static func makeWords(
        in context: ModelContext, prefix: String, count: Int, cefr: CEFRLevel? = .a1,
        firstRank: Int = 1, language: LearningLanguage = .english, tags: [String] = []
    ) throws -> [Entry] {
        try (0..<count).map { index in
            try makeWord(
                in: context, headword: "\(prefix)\(index)", language: language, cefr: cefr,
                rank: firstRank + index, tags: tags
            )
        }
    }

    /// The real object graph on an in-memory store, guided style, UTC, no daily goal.
    static func makeDependencies(file: StaticString = #filePath, line: UInt = #line) throws -> AppDependencies {
        let container = try PersistenceController.makeInMemoryContainer()
        let dependencies = AppDependencies(container: container)
        _ = try dependencies.context.activeAccount()
        let preferences = try XCTUnwrap(dependencies.preferences, file: file, line: line)
        preferences.dailyGoal = 0
        preferences.studyStyle = .guided
        preferences.timeZoneIdentifier = "UTC"
        preferences.dayStartHour = 4
        return dependencies
    }
}
