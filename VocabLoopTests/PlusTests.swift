import XCTest
import SwiftData
@testable import VocabLoop

@MainActor
final class PlusTests: XCTestCase {
    private func fixture() throws -> (ModelContext, UserAccount, StudyPreferences, Entry, Entry) {
        let context = try TestStore.makeContext()
        let account = try context.activeAccount()
        let preferences = try XCTUnwrap(account.preferences)
        preferences.newWordsPerDay = 10

        let free = Deck(slug: "en_core_a1_a2", name: "A1–A2", languageCode: "en", isBuiltIn: true)
        let premium = Deck(slug: "en_core_b1_b2", name: "B1–B2", languageCode: "en", isBuiltIn: true)
        context.insert(free)
        context.insert(premium)

        let freeWord = try TestStore.makeEntry(in: context, headword: "house", frequencyRank: 1)
        let premiumWord = try TestStore.makeEntry(in: context, headword: "negotiate", cefr: .b1, frequencyRank: 2)
        freeWord.decks.append(free)
        premiumWord.decks.append(premium)
        try context.save()
        return (context, account, preferences, freeWord, premiumWord)
    }

    /// Since 1.1 every pack is free: placement puts many learners at B1 or above, and a paywall
    /// there would leave them nothing to learn.
    func testEveryPackOffersNewWordsWithoutPlus() throws {
        let (context, account, preferences, freeWord, premiumWord) = try fixture()
        let service = DailyWordService(context: context, entitlements: Entitlements(defaults: nil))

        let next = try service.nextEntriesToIntroduce(for: account, preferences: preferences, limit: 10)
        XCTAssertTrue(next.contains { $0.stableID == freeWord.stableID })
        XCTAssertTrue(next.contains { $0.stableID == premiumWord.stableID }, "B1–B2 is no longer behind Plus")
    }

    func testPlusChangesNothingAboutWhichWordsAreOffered() throws {
        let (context, account, preferences, _, _) = try fixture()
        let free = Entitlements(defaults: nil)
        let plus = Entitlements(defaults: nil)
        plus.setPlus(true)
        let withoutPlus = try DailyWordService(context: context, entitlements: free)
            .nextEntriesToIntroduce(for: account, preferences: preferences, limit: 10).map(\.stableID)
        let withPlus = try DailyWordService(context: context, entitlements: plus)
            .nextEntriesToIntroduce(for: account, preferences: preferences, limit: 10).map(\.stableID)
        XCTAssertEqual(withoutPlus, withPlus)
    }

    func testEveryFeatureComesWithPlusAndNoneWithout() {
        let entitlements = Entitlements(defaults: nil)
        for feature in PlusFeature.allCases {
            XCTAssertFalse(entitlements.has(feature), feature.rawValue)
        }
        entitlements.setPlus(true)
        for feature in PlusFeature.allCases {
            XCTAssertTrue(entitlements.has(feature), "an existing purchaser keeps everything: \(feature.rawValue)")
        }
    }

    func testUnlockIsRememberedAcrossLaunches() throws {
        let suite = "PlusTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        Entitlements(defaults: defaults).setPlus(true)
        XCTAssertTrue(Entitlements(defaults: defaults).isPlus, "a cold start offline must not lock a paying user out")
    }
}
