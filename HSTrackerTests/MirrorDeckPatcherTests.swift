//
//  MirrorDeckPatcherTests.swift
//  HSTrackerTests
//

import XCTest
import RealmSwift
import HearthMirror
@testable import HSTracker

class MirrorDeckPatcherTests: HSTrackerTests {

    func testSumDeckSlotCountsSumsValidVariantEntriesAndSkipsFreedSlots() {
        // Normal (1) + Golden (1) + freed slot (hashCode == -1, stale count 2) + Signature (1)
        let hashCodes: [Int32] = [101, 202, -1, 303]
        let values: [Int32] = [1, 1, 2, 1]

        let total = hashCodes.withUnsafeBufferPointer { hcPtr in
            values.withUnsafeBufferPointer { valPtr in
                HSTSumDeckSlotCounts(hcPtr.baseAddress!, valPtr.baseAddress!, UInt(hashCodes.count))
            }
        }
        XCTAssertEqual(total, 3)
    }

    func testSumDeckSlotCountsClampsLargeEntriesAndIgnoresNonPositiveValues() {
        let hashCodes: [Int32] = [1, 2, 3, 4]
        let values: [Int32] = [999, 0, -5, 2]

        let total = hashCodes.withUnsafeBufferPointer { hcPtr in
            values.withUnsafeBufferPointer { valPtr in
                HSTSumDeckSlotCounts(hcPtr.baseAddress!, valPtr.baseAddress!, UInt(hashCodes.count))
            }
        }
        XCTAssertEqual(total, 42)
    }

    func testMergeMirrorCardsMergesDuplicatesPreservingOrderAndDropsInvalid() {
        let c1 = MirrorCard()
        c1.cardId = "END_020"
        c1.count = 1

        let c2 = MirrorCard()
        c2.cardId = ""
        c2.count = 2

        let c3 = MirrorCard()
        c3.cardId = "CATA_585"
        c3.count = 2

        let c4 = MirrorCard()
        c4.cardId = "END_020"
        c4.count = 1

        let c5 = MirrorCard()
        c5.cardId = "ZERO_001"
        c5.count = 0

        let merged = HSTMergeMirrorCards([c1, c2, c3, c4, c5])
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].cardId, "END_020")
        XCTAssertEqual(merged[0].count.intValue, 2)
        XCTAssertEqual(merged[1].cardId, "CATA_585")
        XCTAssertEqual(merged[1].count.intValue, 2)
    }

    func testPatchMirrorDecksIsNoOpWhenCardsAlreadyPresent() {
        let card = MirrorCard()
        card.cardId = "CS2_029"
        card.count = 2

        let deck = MirrorDeck()
        deck.id = 42
        deck.name = "Already Populated"
        deck.cards = [card]
        deck.sideboards = [:]

        HSTPatchMirrorDecks([deck])
        XCTAssertEqual(deck.cards.count, 1)
        XCTAssertEqual(deck.cards[0].cardId, "CS2_029")
        XCTAssertEqual(deck.cards[0].count.intValue, 2)
    }

    func testCheckAndUpdateDeckDoesNotWipeStoredDeckWhenMirroredDeckIsEmpty() throws {
        let realm = try Realm()
        let stored = Deck()
        stored.name = "Existing Deck"
        stored.heroId = "HERO_01"
        stored.playerClass = .warrior
        stored.hsDeckId.value = 9578270840
        stored.cards.append(RealmCard(id: "CS2_106", count: 2))

        try realm.write {
            realm.add(stored)
        }

        let emptyMirrorDeck = MirrorDeck()
        emptyMirrorDeck.id = 9578270840
        emptyMirrorDeck.name = "Existing Deck"
        emptyMirrorDeck.hero = "HERO_01"
        emptyMirrorDeck.cards = []
        emptyMirrorDeck.sideboards = [:]

        let result = RealmHelper.checkAndUpdateDeck(deckId: 9578270840, selectedDeck: emptyMirrorDeck)
        XCTAssertNil(result)
        XCTAssertEqual(stored.cards.count, 1, "existing stored deck cards must not be wiped")
        XCTAssertEqual(stored.cards.first?.id, "CS2_106")
        XCTAssertEqual(stored.cards.first?.count, 2)
    }

    func testAddMirrorDeckSkipsEmptyDeckWithoutPersisting() throws {
        let realm = try Realm()
        let beforeCount = realm.objects(Deck.self).count

        let emptyMirrorDeck = MirrorDeck()
        emptyMirrorDeck.id = 123456
        emptyMirrorDeck.name = "Empty Deck"
        emptyMirrorDeck.hero = "HERO_01"
        emptyMirrorDeck.cards = []
        emptyMirrorDeck.sideboards = [:]

        let added = RealmHelper.add(mirrorDeck: emptyMirrorDeck)
        XCTAssertNil(added)
        XCTAssertEqual(realm.objects(Deck.self).count, beforeCount)
    }
}
