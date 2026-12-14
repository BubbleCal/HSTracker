//
//  BattlegroundsDbTests.swift
//  HSTracker
//
//  Created by Francisco Moraes on 9/21/26.
//  Copyright © 2026 Benjamin Michotte. All rights reserved.
//

import XCTest
@testable import HSTracker

// Ports HDT's BattlegroundsDbTest: the meta period, not the card data, decides
// which tribes the minion browser offers.
class BattlegroundsDbTests: HSTrackerTests {
    static var database: Database!

    // A tribe that is definitely in the card data, so leaving it out of the
    // meta period below is the only reason it could be missing from Races.
    private static let tribeInCardData = Race.naga

    private static var periodWithoutTheTribe: MetaPeriod {
        MetaPeriod(period_start: 0, mechanics: [], tag_overrides: nil,
                   minion_types: [Race.lookup(.beast), Race.lookup(.murloc)])
    }

    override class func setUp() {
        super.setUp()
        database = Database()
        database.loadDatabase(splashscreen: nil, withLanguages: [.enUS])
    }

    func testSeason15CardsAndResilientAreAvailableInTheDatabase() throws {
        XCTAssertEqual(Cards.any(byId: "BG37_HERO_300")?.enName, "Vanessa the Ringleader")
        XCTAssertEqual(Cards.any(byId: "BG37_HERO_301")?.enName, "Eternus")
        let felhound = try XCTUnwrap(Cards.any(byId: "BG37_005"))
        XCTAssertTrue(felhound.mechanics.contains("KEYWORD_RESILIENT"))
    }

    func testFinalBoardRetainsThePlayedFormAfterSaving() throws {
        let minion = Entity(id: 14)
        minion.cardId = "BG21_014"
        minion[.atk] = 21
        minion[.health] = 34

        let snapshots = ["BG23_015", ""].map { latestCardId in
            minion.info.latestCardId = latestCardId
            return BattlegroundsLastGames.FinalBoardItem(finalBoard: [minion.copy()])
        }
        let encoded = try JSONEncoder().encode(snapshots)
        let restored = try JSONDecoder().decode([BattlegroundsLastGames.FinalBoardItem].self, from: encoded)

        XCTAssertEqual(restored.flatMap { $0.minions.map(\.cardId) }, ["BG23_015", "BG21_014"])
        XCTAssertEqual(restored.flatMap { $0.minions }.compactMap { minion in
            minion.tags.first { $0.tag == GameTag.atk.rawValue }?.value
        }, [21, 21])
    }

    func testTribeMissingFromTheMetaPeriodIsNotInRacesButItsMinionsStayReachable() {
        let db = BattlegroundsDb(Self.periodWithoutTheTribe)

        XCTAssertEqual(db.races, Set<Race>([.beast, .murloc, .invalid, .all]))
        XCTAssertFalse(db.races.contains(Self.tribeInCardData))
        XCTAssertFalse(db.getCardsByRaces([Self.tribeInCardData], false).isEmpty)
    }

    func testRacesFallBackToTheCardDataWithoutAMetaPeriod() {
        let db = BattlegroundsDb(nil)

        XCTAssertTrue(db.races.contains(Self.tribeInCardData))
    }

    func testKeywordSpellsIncludeDuosExclusiveSpellsOnlyInDuos() throws {
        let db = BattlegroundsDb(nil)
        let duosSpell = try XCTUnwrap(Cards.cards.first {
            $0.type == .battleground_spell && $0.isBaconPoolSpell && $0.isBaconDuosExclusive > 0 && !$0.enText.isEmpty
        }, "no Duos-exclusive spell in the card data")
        // HDT matches every pool spell with TagKeyword(TECH_LEVEL, ""); a
        // mention of the spell's own text is the nearest keyword Swift can build
        let keyword = BattlegroundsKeyword(locKey: "", englishName: duosSpell.enText, mechanic: nil)

        XCTAssertTrue(db.getSpells(keyword: keyword, true).contains { $0.dbfId == duosSpell.dbfId })
        XCTAssertFalse(db.getSpells(keyword: keyword, false).contains { $0.dbfId == duosSpell.dbfId })
    }

    private static func periodWithTavernPool(_ dbfIds: Int...) -> MetaPeriod {
        MetaPeriod(period_start: 0, mechanics: [], tag_overrides: nil, minion_types: nil,
                   tavern_pool: dbfIds.map { CardInfo(dbf_id: $0) })
    }

    func testTavernPoolOnlyListsItsCardsRegardlessOfGameModeExclusivity() throws {
        let assembled = BattlegroundsDb(nil)
        // Dark Paradox never comes from the tavern pool list (BattlegroundsDb
        // leaves it out on purpose), so it can't be the listed minion.
        let darkParadox = Cards.any(byId: CardIds.NonCollectible.Neutral.DarkParadox)?.dbfId
        let poolMinions = assembled.getCardsByRaces(Array(assembled.races), false)
            .filter { $0.dbfId != darkParadox && $0.baconEvolutionCardId != darkParadox }
        let listedMinion = try XCTUnwrap(poolMinions.first)
        let unlistedMinion = try XCTUnwrap(poolMinions.first { $0.dbfId != listedMinion.dbfId })
        let duosMinion = try XCTUnwrap(Cards.cards.first {
            $0.type == .minion && $0.techLevel > 0 && $0.isBaconPoolMinion == 1 && $0.isBaconDuosExclusive > 0
        }, "no Duos-exclusive minion in the card data")
        let spell = try XCTUnwrap(assembled.getSpells(false).first)

        let db = BattlegroundsDb(Self.periodWithTavernPool(listedMinion.dbfId, duosMinion.dbfId, spell.dbfId))

        let minions = db.getCardsByRaces(Array(db.races), false).map { $0.dbfId }
        XCTAssertEqual(Set(minions), Set([listedMinion.dbfId, duosMinion.dbfId]))
        XCTAssertFalse(minions.contains(unlistedMinion.dbfId))
        XCTAssertEqual(Set(db.getSpells(false).map { $0.dbfId }), [spell.dbfId])
    }

    func testTavernPoolWithoutAKnownMinionFallsBackToTheCardData() throws {
        let assembled = BattlegroundsDb(nil)
        let assembledMinions = Set(assembled.getCardsByRaces(Array(assembled.races), false).map { $0.dbfId })
        let spell = try XCTUnwrap(assembled.getSpells(false).first)

        for period in [Self.periodWithTavernPool(), Self.periodWithTavernPool(spell.dbfId, Int.max)] {
            let db = BattlegroundsDb(period)

            XCTAssertEqual(Set(db.getCardsByRaces(Array(db.races), false).map { $0.dbfId }), assembledMinions)
            XCTAssertEqual(Set(db.getSpells(false).map { $0.dbfId }), Set(assembled.getSpells(false).map { $0.dbfId }))
        }
    }

    func testPatch3722CardUpdatesAndSeason15Keywords() throws {
        let yogg = try XCTUnwrap(Cards.any(byId: "BE_009"))
        XCTAssertEqual(yogg.cost, 10)
        let templeKeeper = try XCTUnwrap(Cards.any(byId: "BG37_312"))
        XCTAssertEqual(templeKeeper.techLevel, 5)
        XCTAssertNotNil(Cards.any(byId: "BG37_230e"))

        let loti = try XCTUnwrap(Cards.any(byId: CardIds.NonCollectible.Neutral.LotiDevilsaurForm))
        XCTAssertTrue(loti.mechanics.contains("BACON_MISSION"))
        let felhound = try XCTUnwrap(Cards.any(byId: "BG37_005"))

        let keywords = BattlegroundsUtils.getAvailableKeywords(availableRaces: nil)
        let resilient = try XCTUnwrap(keywords.first { $0.mechanic == "KEYWORD_RESILIENT" })
        let mission = try XCTUnwrap(keywords.first { $0.mechanic == "BACON_MISSION" })
        XCTAssertTrue(resilient.matches(felhound))
        XCTAssertTrue(mission.matches(loti))
    }

    func testBattlegroundsMinionsShowsTier7WhenLotiIsInThePool() throws {
        let loti = try XCTUnwrap(Cards.any(byId: CardIds.NonCollectible.Neutral.LotiDevilsaurForm))
        let previousAlwaysShow = Settings.alwaysShowTier7
        Settings.alwaysShowTier7 = false
        defer {
            Settings.alwaysShowTier7 = previousAlwaysShow
        }

        let dbWithLoti = BattlegroundsDb(Self.periodWithTavernPool(loti.dbfId))
        XCTAssertTrue(dbWithLoti.getCardsByRaces(Array(dbWithLoti.races), false).contains {
            $0.id == CardIds.NonCollectible.Neutral.LotiDevilsaurForm
        })

        let viewModel = BattlegroundsMinionsViewModel()
        viewModel.enterPreLobby(isDuos: false)
        viewModel.updateTavernTier7Visibility()
        XCTAssertTrue(viewModel.shouldShowTier7)
    }

    func testBattlegroundsInspirationDecodesVenomousBothSpellings() throws {
        let spelledRight = #"{"minion_dbf_id": 123, "zone_position": 1, "attack": 4, "health": 5, "venomous": true}"#
        let legacySpelling = #"{"minion_dbf_id": 123, "zone_position": 1, "attack": 4, "health": 5, "venemous": true}"#

        let decodedRight = try JSONDecoder().decode(BattlegroundsInspiration.Minion.self, from: Data(spelledRight.utf8))
        let decodedLegacy = try JSONDecoder().decode(BattlegroundsInspiration.Minion.self, from: Data(legacySpelling.utf8))

        XCTAssertTrue(decodedRight.venemous)
        XCTAssertTrue(decodedLegacy.venemous)
    }

    func testBobsBuddyOpponentSecretDbfIdsPreservesUnrevealedAndDeduplicatesRevealed() throws {
        let unrevealed1 = Entity(id: 100)
        unrevealed1[.secret] = 1
        let unrevealed2 = Entity(id: 101)
        unrevealed2[.secret] = 1
        let revealedCard = try XCTUnwrap(Cards.any(byId: "TB_Bacon_Secrets_15"))
        let revealed1 = Entity(id: 102)
        revealed1.cardId = revealedCard.id
        revealed1[.secret] = 1
        let revealedDuplicate = Entity(id: 103)
        revealedDuplicate.cardId = revealedCard.id
        revealedDuplicate[.secret] = 1

        let result = BobsBuddyInvoker.opponentSecretDbfIds(from: [unrevealed1, revealed1, unrevealed2, revealedDuplicate])
        XCTAssertEqual(result, [0, revealedCard.dbfId, 0])
    }

    func testBobsBuddyMonoMagnetizeCounterAndOpponentSecrets() throws {
        ReflectionHelper.initialize()
        if !MonoHelper.isReady {
            MonoHelper.start()
        }
        try XCTSkipUnless(MonoHelper.isReady && MonoHelper._monoInstance != nil,
                          "Mono runtime is not available in this test host")

        let revealedCard = try XCTUnwrap(Cards.any(byId: "TB_Bacon_Secrets_15"))
        MonoHelper.withMonoThread {
            let input = InputProxy()
            input.player.magnetizeCounter = 7
            XCTAssertEqual(input.player.magnetizeCounter, 7)

            let oppSecrets = input.opponent.secrets
            MonoHelper.listClear(obj: oppSecrets)
            input.addSecretFromDbfid(id: nil, target: oppSecrets)
            input.addSecretFromDbfid(id: revealedCard.dbfId, target: oppSecrets)
            XCTAssertEqual(MonoList<MonoHandle>(oppSecrets).count, 2)
        }
    }
}
