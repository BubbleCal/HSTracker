//
//  RealmHandler.swift
//  HSTracker
//
//  Created by Istvan Fehervari on 22/03/2017.
//  Copyright © 2017 Benjamin Michotte. All rights reserved.
//

import Foundation
import RealmSwift
import HearthMirror

/**
* Handles all database releated actions
*/
struct RealmHelper {
    
    static let dungeonRunDeckId = "DungeonRunDeck"
	
	// MARK: - Lifecycle
	/**
	Initializes the realm database. Calls migration if current database's version differs from the latest one
	*/
	static func initRealm(destination: URL) {
		let fileURL = destination.appendingPathComponent("hstracker.realm")
		backupBeforeMigration(fileURL: fileURL)
		Realm.Configuration.defaultConfiguration = configuration(fileURL: fileURL)
	}

	/// Copies the database before a schema upgrade opens it. A migrated file can no
	/// longer be opened by an older HSTracker (Realm refuses a schema version lower
	/// than the file's), and every build shares the same file, so going back to a
	/// previous release would otherwise leave it without decks or statistics. The
	/// copy, hstracker.schema<old>.backup.realm, can be put back by hand.
	///
	/// A backup is never overwritten, but one for the same old version does not stop
	/// a new copy either: a player who put the first backup back and kept playing on
	/// the older release migrates again later, and only a copy taken now holds the
	/// games from in between. That copy gets a timestamped name instead.
	///
	/// - Returns: the new backup's URL, or nil when the file needs no migration or
	///   could not be copied.
	@discardableResult
	static func backupBeforeMigration(fileURL: URL, now: Date = Date()) -> URL? {
		let fileManager = FileManager.default
		guard fileManager.fileExists(atPath: fileURL.path),
			  let oldVersion = try? schemaVersionAtURL(fileURL),
			  oldVersion < schemaVersion else {
			return nil
		}
		let name = fileURL.deletingPathExtension().lastPathComponent
		let directory = fileURL.deletingLastPathComponent()
		var backupURL = directory.appendingPathComponent("\(name).schema\(oldVersion).backup.realm")
		if fileManager.fileExists(atPath: backupURL.path) {
			let formatter = DateFormatter()
			formatter.locale = Locale(identifier: "en_US_POSIX")
			formatter.dateFormat = "yyyyMMdd-HHmmss"
			let stamp = formatter.string(from: now)
			var suffix = 1
			repeat {
				let unique = suffix == 1 ? stamp : "\(stamp)-\(suffix)"
				backupURL = directory.appendingPathComponent("\(name).schema\(oldVersion).backup-\(unique).realm")
				suffix += 1
			} while fileManager.fileExists(atPath: backupURL.path)
		}
		do {
			try fileManager.copyItem(at: fileURL, to: backupURL)
			logger.info("Backed up the schema \(oldVersion) database to \(backupURL.path) before migrating")
			return backupURL
		} catch {
			// Migrating anyway: without it this build cannot open the database at all.
			logger.error("Could not back up the database before migrating: \(error)")
			return nil
		}
	}

	static let schemaVersion: UInt64 = 10

	/// The app's Realm configuration for a given file; tests open a schema-8 file with it
	/// to exercise the real migration.
	static func configuration(fileURL: URL) -> Realm.Configuration {
		return Realm.Configuration(
			fileURL: fileURL,
			schemaVersion: schemaVersion,
			migrationBlock: { migration, oldSchemaVersion in
				// version == 1 : add hearthstoneId in Deck,
				// automatically managed by realm, nothing to do here
				
				if oldSchemaVersion < 2 {
					migration.enumerateObjects(ofType:
					Deck.className()) { oldObject, newObject in
						// version == 2 : hearthstoneId is now hsDeckId,
						if let hearthstoneId = oldObject?["hearthstoneId"] as? Int {
							newObject!["hsDeckId"] = Int64(hearthstoneId)
						}
					}
				}
				
				if oldSchemaVersion < 4 {
					// deck.version changes from string to two ints (major, minor)
					migration.enumerateObjects(ofType:
					Deck.className()) { oldObject, newObject in
						if let versionStr = oldObject?["version"] as? String {
							if let ver = Double(versionStr) {
								let majorVersion = Int(ver)
								let minorVersion = Int((ver - Double(majorVersion)) * 10.0)
								newObject!["deckMajorVersion"] = majorVersion
								newObject!["deckMinorVersion"] = minorVersion
							} else {
								newObject!["deckMajorVersion"] = 1
								newObject!["deckMinorVersion"] = 0
							}
						}
					}
				}
                
                if oldSchemaVersion < 6 {
                    migration.enumerateObjects(ofType: Deck.className()) { _, newObject in
                        newObject!["isDungeon"] = false
                        newObject!["isDuels"] = false
                    }
                }
                if oldSchemaVersion < 7 {
                    migration.enumerateObjects(ofType: Deck.className()) { _, newObject in
                        newObject!["lastEdited"] = Date()
                    }
                }
                // version == 9 : the DefaultDeckStats class (games without a saved
                // deck) and GameStats' coinKnown, recordVersion and rank before/after
                // fields. All additive: Realm adds the columns filled with zero/false
                // and nothing is backfilled. coinKnown=false and recordVersion=0 mark
                // the old rows' coin and duration as unknown, and starLevel=0 their
                // rank. Existing GameStats are never rewritten.
                // version == 10 : GameStats.mulligan, an embedded MulliganRecord with
                // its MulliganOfferedCard and MulliganDrawnCard lists. Additive: old
                // games read a nil mulligan, and nothing is backfilled.
		})
	}
	
	/// Posts game_stats_changed on the main thread after a write made on another
	/// thread. The main thread's cached Realm only catches up once Realm's notifier
	/// signals the run loop, which can come after this block, so observers reading
	/// on main (trackers, Deck Manager, Statistics) would otherwise still see the
	/// database from before the write.
	static func postGameStatsChanged() {
		DispatchQueue.main.async {
			(try? Realm())?.refresh()
			NotificationCenter.default.post(name: Notification.Name(rawValue: Events.game_stats_changed), object: nil)
		}
	}

	// MARK: - Deck operations
	
	static func getDeck(with id: String) -> Deck? {
		guard let realm = try? Realm() else {
			logger.error("Error accessing Realm database")
			return nil
		}
		
		if let deck = realm.objects(Deck.self).filter("deckId = '\(id)'").first {
			RealmHelper.validateCardCounts(deck)
			return deck
		}
		return nil
	}
	
	static func validateCardCounts(_ deck: Deck) {
		// Called for every deck whenever decks are read - building the menu
		// among them, on the main thread - and nearly always with nothing to
		// fix. An unconditional write commits, and fsyncs, once per deck each
		// time, which hung the app for a minute on slow disks (Sentry
		// HSTRACKER-11N), so only open a transaction when a count is wrong.
		guard deck.cards.contains(where: { $0.count > 30 }) else {
			return
		}
		guard let realm = try? Realm() else {
			logger.error("Error accessing Realm database")
			return
		}
		
		do {
			try realm.write {
				for card in deck.cards where card.count > 30 {
                    card.count = 1
				}
			}
		} catch {
			logger.error("Can't update deck")
		}
	}
	
	static func set(hsDeckId: Int64, for deckId: String) {
		guard let realm = try? Realm() else {
			logger.error("Error accessing Realm database")
			return
		}
		
		if let _deck = realm.objects(Deck.self)
			.filter("deckId = '\(deckId)'").first {
			do {
				try realm.write {
					_deck.hsDeckId.value = hsDeckId
				}
			} catch {
				logger.error("Can't update deck")
			}
		}
	}
    
    static func getDecks() -> [Deck]? {
        guard let realm = try? Realm() else {
            logger.error("Error accessing Realm database")
            return nil
        }
		
		let decks = Array(realm.objects(Deck.self))
		
		for deck in decks {
			RealmHelper.validateCardCounts(deck)
		}
		return decks
    }
	
	static func getActiveDecks() -> [CardClass: [Deck]]? {
		
		guard let realm = try? Realm() else {
			logger.error("Can not fetch decks")
			return nil
		}
		
		var decks: [CardClass: [Deck]] = [:]
		for deck in realm.objects(Deck.self).filter("isActive = true") {
			if decks[deck.playerClass] == nil {
				decks[deck.playerClass] = [Deck]()
			}
			RealmHelper.validateCardCounts(deck)
			decks[deck.playerClass]?.append(deck)
		}
		return decks
	}
    
    static func checkAndUpdateDungeonRunDeck(cards: [Card], reset: Bool = false) -> Deck? {
        guard let realm = try? Realm() else {
            logger.error("Error accessing Realm database")
            return nil
        }
        
        if let deck = realm.objects(Deck.self)
            .filter("deckId = \"\(RealmHelper.dungeonRunDeckId)\"").first {
            // Deck exists, update it
            update(deck: deck, with: cards, resetStats: reset)
            return deck
        }
        
        // Add new deck
        let deck = Deck()
        deck.deckId = RealmHelper.dungeonRunDeckId
        add(deck: deck, with: cards)
        return deck
    }
	
	/**
	* Checks if given deck exists in realm and returns it.
	*/
	static func checkAndUpdateDeck(deckId: Int64, selectedDeck: MirrorDeck?) -> Deck? {
		
		guard let realm = try? Realm() else {
			logger.error("Error accessing Realm database")
			return nil
		}
		
		guard let storedDeck = realm.objects(Deck.self)
			.filter("hsDeckId = \(deckId)").first else {
				logger.error("No realm deck found with \(deckId)")
				return nil
		}
		
		guard let selectedDeck = selectedDeck else { return storedDeck }

		if selectedDeck.cards.isEmpty {
			logger.error("Mirrored deck \(selectedDeck.name) has no cards; skipping update")
			return nil
		}
		
		// deck found, check if data needs to be updated
		let nameDoesNotMatch = storedDeck.name != selectedDeck.name
			|| storedDeck.heroId != selectedDeck.hero
        let cardsDontMatch = storedDeck.diff(newDeck: selectedDeck)
        let sideboardsDontMatch = storedDeck.sideboardDiff(newDeck: selectedDeck)
		
        if nameDoesNotMatch || cardsDontMatch.count > 0 || sideboardsDontMatch.count > 0 {
			if nameDoesNotMatch {
				logger.info("Deck \(selectedDeck.name) exists " +
					"with an old name (\(storedDeck.name)), updating it.")
			} else {
				logger.info("Deck \(selectedDeck.name) exists, updating it.")
			}
			
			do {
                try realm.write {
                    if nameDoesNotMatch {
                        storedDeck.name = selectedDeck.name
                        storedDeck.heroId = selectedDeck.hero
                    }
                    
                    var numDifferentCards: Int = cardsDontMatch.reduce(0, {
                        $0 + $1.count
                    })
                    if numDifferentCards > 0 {
                        storedDeck.cards.removeAll()
                        let cards = selectedDeck.cards
                        for card in cards {
                            guard let c = Cards.by(cardId: card.cardId as String)
                            else {
                                continue
                            }
                            c.count = card.count as? Int ?? 0
                            storedDeck.add(card: c)
                        }
                        
                        // swapping 4 different cards yields to major update
                        if cardsDontMatch.count > 4 {
                            storedDeck.incrementVersion(major: 1)
                        } else {
                            storedDeck.incrementVersion(minor: 1)
                        }
                    }
                    numDifferentCards = sideboardsDontMatch.reduce(0, {
                        $0 + $1.count
                    })
                    if numDifferentCards > 0 {
                        storedDeck.sideboards.removeAll()
                        for sideboard in selectedDeck.sideboards {
                            let owner = sideboard.key
                            let s = RealmSideboard(ownerCardId: owner)
                            //                            realm.add(s)
                            for card in sideboard.value {
                                s.add(card: Card(fromMirrorCard: card))
                            }
                            storedDeck.sideboards.append(s)
                        }
                    }
                }
			} catch {
				logger.error("Can not import deck. Error : \(error)")
			}
			if storedDeck.isValid() {
				return storedDeck
			}
			logger.error("Mirrored deck is not valid")
			return nil
		} else {
			logger.info("Deck \(selectedDeck.name) exists, using it.")
			return storedDeck
		}
	}
	
	static func add(mirrorDeck: MirrorDeck, name: String? = nil, isArena: Bool = false) -> Deck? {
		
		guard let realm = try? Realm() else {
			logger.error("Error accessing Realm database")
			return nil
		}
		
		let cards = mirrorDeck.cards
		guard !cards.isEmpty else {
			logger.error("Mirrored deck \(mirrorDeck.name) has no cards; not adding")
			return nil
		}
		
		guard let hero = Cards.hero(byId: mirrorDeck.hero as String) else {
			logger.error("Mirrored deck has unknown hero id: \(mirrorDeck.hero)")
			return nil
		}
		
		let deck = Deck()
		if let name = name {
			deck.name = name
		} else {
			deck.name = mirrorDeck.name
		}
		deck.playerClass = hero.playerClass
		deck.heroId = mirrorDeck.hero
		guard let hsDeckId = mirrorDeck.id as? Int64 else {
			logger.error("Can not parse hs deck id")
			return nil
		}
		deck.hsDeckId.value = hsDeckId
		deck.isArena = isArena
		
		do {
			try realm.write {
				realm.add(deck)
				for card in cards {
					guard let c = Cards.by(cardId: card.cardId as String) else {
                        logger.error("Unknown card id \(card.cardId as String)")
						continue
					}
					c.count = card.count as? Int ?? 0
					deck.add(card: c)
				}
			}
		} catch {
			logger.error("Can not import deck. Error : \(error)")
			return nil
		}
		
		if deck.isValid() {
			logger.info("Saving and using new deck : \(deck)")
		} else {
			logger.error("Mirrored deck is not valid")
			return nil
		}
		
		NotificationCenter.default
			.post(name: Notification.Name(rawValue: Events.reload_decks),
			      object: deck)
		
		return deck
	}
	
    static func autoImportArena(_ info: MirrorArenaInfo? = nil) -> Deck? {
        guard let realm = try? Realm() else {
            logger.error("Error accessing Realm database")
            return nil
        }

        guard let deck = info ?? DeckImporter.fromArena(), deck.deck.cards.reduce(into: 0, { $0 += $1.count.intValue }) == 30 else {
            return nil
        }
        
        logger.info("Found new complete \(deck.deck.hero) arena deck!")
        
        if let matchingHsId = realm.objects(Deck.self).filter("hsDeckId = \(deck.deck.id)").first, matchingHsId.isArena {
            // update NOOOOOO! cards after expansion release
            logger.info("...but we already know that id. Checking for changes...")

            if matchesMirrorDeck(matchingHsId, deck.deck) {
                logger.info("No changes found")
                return matchingHsId
            }
            
            logger.info("Updating deck with new cards...")
            do {
                try realm.write {
                    matchingHsId.cards.removeAll()
                    let cards: [Card] = deck.deck.cards.compactMap({ x in
                        guard let card = Cards.by(cardId: x.cardId) else {
                            return nil
                        }
                        card.count = x.count.intValue
                        return card
                    })
                    for card in cards {
                        matchingHsId.add(card: card)
                    }
                    matchingHsId.sideboards.removeAll()
                    for sideboard in convertSideboards(deck.deck.sideboards) {
                        matchingHsId.sideboards.append(sideboard)
                    }
                    
//                    DeckList.Instance.ActiveDeck = matchingHsId
                    // setting current deck will happen via caller
                    return matchingHsId
                }
            } catch {
                logger.error("Can not import deck. Error : \(error)")
            }
            return nil
        }
        
        return importArenaDeck(deck.deck)
    }
    
    static func importArenaDeck(_ deck: MirrorDeck) -> Deck? {
        guard let realm = try? Realm() else {
            logger.error("Error accessing Realm database")
            return nil
        }
        
        let hero = Cards.any(byId: deck.hero)
        let arenaDeck = Deck()
        arenaDeck.playerClass = hero?.playerClass ?? .neutral
        arenaDeck.heroId = deck.hero
        arenaDeck.hsDeckId.value = deck.id.int64Value
        arenaDeck.isArena = true
        arenaDeck.name = Helper.parseDeckNameTemplate(template: Settings.importArenaDeckNameTemplate, deck: arenaDeck)
        
        logger.info("Saving new arena deck: \(arenaDeck.name) (\(arenaDeck.hsDeckId.value ?? -1))")
        
        do {
            try realm.write {
                realm.add(arenaDeck)
                for card in deck.cards.compactMap({ c in
                    if let res = Cards.any(byId: c.cardId) {
                        res.count = c.count.intValue
                        return res
                    }
                    return nil
                }) {
                    arenaDeck.add(card: card)
                }
                for sideboard in convertSideboards(deck.sideboards) {
                    arenaDeck.sideboards.append(sideboard)
                }
            }
            return arenaDeck
        } catch {
            logger.error("Can not import deck. Error : \(error)")
        }
        return nil
    }

    /// Ports HDT's `DeckManager.ConvertSideboards`.
    private static func convertSideboards(_ sideboards: [String: [MirrorCard]]) -> [RealmSideboard] {
        return sideboards.map({ owner, cards in
            let sideboard = RealmSideboard(ownerCardId: owner)
            for card in cards {
                guard let c = Cards.by(cardId: card.cardId) else {
                    continue
                }
                c.count = card.count.intValue
                sideboard.add(card: c)
            }
            return sideboard
        })
    }

    /// Ports HDT's `DeckManager.MatchesMirrorDeck`: whether the stored arena deck
    /// still matches what the mirror reports, sideboards included.
    private static func matchesMirrorDeck(_ deck: Deck, _ mirrorDeck: MirrorDeck) -> Bool {
        if !deck.cards.allSatisfy({ c in
            mirrorDeck.cards.any({ c2 in c.id == c2.cardId && c.count == c2.count.intValue })
        }) {
            return false
        }
        // Missing sideboards from the mirror may just be a partial read - don't treat
        // that as a change, or a transient bad read would wipe saved sideboards.
        if mirrorDeck.sideboards.isEmpty {
            return true
        }
        if deck.sideboards.count != mirrorDeck.sideboards.count {
            return false
        }
        for sideboard in deck.sideboards {
            guard let mirrorCards = mirrorDeck.sideboards[sideboard.ownerCardId] else {
                return false
            }
            if sideboard.cards.reduce(0, { $0 + $1.count }) != mirrorCards.reduce(0, { $0 + $1.count.intValue }) {
                return false
            }
            if !sideboard.cards.allSatisfy({ c in
                mirrorCards.any({ c2 in c.id == c2.cardId && c.count == c2.count.intValue })
            }) {
                return false
            }
        }
        return true
    }
    	
	static func add(deck: Deck, update: Bool = false) {
        
        guard let realm = try? Realm() else {
            logger.error("Error accessing Realm database")
            return
        }
        
        do {
            try realm.write {
                Influx.breadcrumb(eventName: "realm_add_deck", withProperties: ["name": deck.name, "id": deck.deckId])
                if update {
                    realm.add(deck, update: .all)
                } else {
                    realm.add(deck)
                }
            }
        } catch {
            logger.error("Can not add deck : \(error)")
        }
	}
	
    static func update(deck: Deck, with cards: [Card], resetStats: Bool = false) {
		guard let realm = try? Realm() else {
			logger.error("Error accessing Realm database")
			return
		}
		
		do {
			try realm.write {
                Influx.breadcrumb(eventName: "realm_update_deck", withProperties: ["name": deck.name, "id": deck.deckId])
				deck.cards.removeAll()
				for card in cards {
					deck.add(card: card)
				}
                if resetStats {
                    deck.gameStats.removeAll()
                }
                deck.lastEdited = Date()
			}
		} catch {
			logger.error("Can not add deck : \(error)")
		}
	}
	
    static func add(deck: Deck, with cards: [Card], sideboards: [Int: [Int: Int]] = [:]) {
		
		guard let realm = try? Realm() else {
			logger.error("Error accessing Realm database")
			return
		}
		
		do {
			try realm.write {
                Influx.breadcrumb(eventName: "realm_add_deck_with_cards", withProperties: ["name": deck.name, "id": deck.deckId])
				realm.add(deck)
				for card in cards {
					deck.add(card: card)
				}
                for sideboard in sideboards {
                    if let owner = Cards.by(dbfId: sideboard.key) {
                        let s = RealmSideboard(ownerCardId: owner.id)
                        //                            realm.add(s)
                        for card in sideboard.value {
                            if let c = Cards.by(dbfId: card.0, collectible: false) {
                                c.count = card.1
                                s.add(card: c)
                            }
                        }
                        deck.sideboards.append(s)
                    }
                }
			}
		} catch {
			logger.error("Can not add deck : \(error)")
		}
	}
	
	/// Deletes a deck. With `keepStats` its games move into the class's
	/// DefaultDeckStats bucket first, in the same write, like HDT does when
	/// Config.KeepStatsWhenDeletingDeck is on (its default).
	static func delete(deck: Deck, keepStats: Bool = Settings.keepStatsWhenDeletingDeck) {
		guard let realm = try? Realm() else {
			logger.error("Error accessing Realm database")
			return
		}
		
		do {
			try realm.write {
                Influx.breadcrumb(eventName: "realm_delete_deck", withProperties: ["name": deck.name, "id": deck.deckId])
				if keepStats && !deck.gameStats.isEmpty {
					let bucket = defaultDeckStats(for: deck.playerClass, in: realm)
					for stat in deck.gameStats {
						bucket.gameStats.append(stat.detachedCopy())
					}
					logger.info("Kept \(deck.gameStats.count) games of deleted deck \(deck.name) in the \(deck.playerClass) bucket")
				}
				realm.delete(deck)
			}
		} catch {
			logger.error("Can not delete deck : \(error)")
		}
	}
	
	// MARK: - Deck properties
	
	static func set(deck: Deck, active: Bool) {
		guard let realm = try? Realm() else {
			logger.error("Error accessing Realm database")
			return
		}
		
		do {
			try realm.write {
				deck.isActive = active
			}
		} catch {
			logger.error("Can't set deck as active : \(error)")
		}
	}
    
    static func rename(deck: Deck, to name: String) {
        guard let realm = try? Realm() else {
            logger.error("Error accessing Realm database")
            return
        }
        
        do {
            try realm.write {
                Influx.breadcrumb(eventName: "realm_rename_deck", withProperties: ["name": deck.name, "id": deck.deckId, "newName": name])
                deck.name = name
            }
        } catch {
            logger.error("Can not rename deck. \(error)")
        }
    }
	
	// MARK: - Statistics
	
	static func getValidStatistics() -> [GameStats]? {
        guard let realm = try? Realm() else {
            logger.error("Error accessing Realm database")
            return nil
        }
        var results = [GameStats]()
        for deck in realm.objects(Deck.self) {
            for stat in deck.gameStats where stat.hsReplayId != nil {
                results.append(stat)
            }
        }
        return results.sorted(by: { $0.startTime > $1.startTime })
	}
	
	static func addStatistics(to deck: Deck, stats: GameStats) {
		guard let realm = try? Realm() else {
			logger.error("Error accessing Realm database")
			return
		}
		
		do {
			try realm.write {
				deck.gameStats.append(stats)
			}
		} catch {
			logger.error("Can't save statistic : \(error)")
		}
	}
    
    /// Files a game played without a saved deck under its class, like HDT's
    /// DefaultDeckStats.Instance.GetDeckStats(class).Games.Add.
    static func addStatistics(toDefaultDeckFor playerClass: CardClass, stats: GameStats) {
        guard let realm = try? Realm() else {
            logger.error("Error accessing Realm database")
            return
        }

        do {
            try realm.write {
                defaultDeckStats(for: playerClass, in: realm).gameStats.append(stats)
            }
        } catch {
            logger.error("Can't save statistic : \(error)")
        }
    }

    /// Gets or creates the bucket for a class. Must be called inside a write.
    private static func defaultDeckStats(for playerClass: CardClass, in realm: Realm) -> DefaultDeckStats {
        if let existing = realm.object(ofType: DefaultDeckStats.self, forPrimaryKey: playerClass.rawValue) {
            return existing
        }
        let bucket = DefaultDeckStats()
        bucket.playerClassRaw = playerClass.rawValue
        realm.add(bucket)
        return bucket
    }

    static func getDefaultDeckStats() -> [DefaultDeckStats] {
        guard let realm = try? Realm() else {
            logger.error("Error accessing Realm database")
            return []
        }
        return Array(realm.objects(DefaultDeckStats.self))
    }

    /// Deletes one game, wherever it is stored (a deck or a No-deck bucket).
    /// Removing an embedded object from its list deletes it.
    @discardableResult
    static func deleteGameStat(statId: String) -> Bool {
        guard let realm = try? Realm() else {
            logger.error("Error accessing Realm database")
            return false
        }

        let lists: [List<GameStats>] = realm.objects(Deck.self).map { $0.gameStats }
            + realm.objects(DefaultDeckStats.self).map { $0.gameStats }
        for list in lists {
            guard let index = list.firstIndex(where: { $0.statId == statId }) else {
                continue
            }
            do {
                try realm.write {
                    list.remove(at: index)
                }
                return true
            } catch {
                logger.error("Can't delete statistic : \(error)")
                return false
            }
        }
        return false
    }

    /// Stores a post-game ladder position read after the game was saved, for when
    /// Hearthstone had not updated its MedalInfo yet at the end of the game.
    static func updateRankAfter(statId: String, after: RankSnapshot) {
        guard let realm = try? Realm() else {
            logger.error("Error accessing Realm database")
            return
        }
        // Called from a background queue, whose cached Realm does not auto-refresh
        // and may predate the game being saved.
        realm.refresh()

        let lists: [List<GameStats>] = realm.objects(Deck.self).map { $0.gameStats }
            + realm.objects(DefaultDeckStats.self).map { $0.gameStats }
        guard let stat = lists.lazy.compactMap({ list in list.first(where: { $0.statId == statId }) }).first else {
            return
        }
        do {
            try realm.write {
                stat.starLevelAfter = after.starLevel
                stat.starsAfter = after.stars
                stat.legendRankAfter = after.legendRank
            }
        } catch {
            logger.error("Can't update statistic : \(error)")
        }
    }

    static func removeAllGameStats(from deck: Deck) {
        guard let realm = try? Realm() else {
            logger.error("Error accessing Realm database")
            return
        }
        
        do {
            try realm.write {
                deck.gameStats.removeAll()
            }
        } catch {
            logger.error("Can't save statistic : \(error)")
        }
    }
    
    static func getGameStat(deckId: Int64, with statId: String) -> GameStats? {
        guard let realm = try? Realm() else {
            logger.error("Error accessing Realm database")
            return nil
        }
        
        return realm.objects(Deck.self)
            .filter("hsDeckId = \(deckId)").first?.gameStats.first { x in x.statId == statId }
    }
    
    static func update(stat: GameStats, hsReplayId: String) {
        guard let realm = try? Realm() else {
            logger.error("Error accessing Realm database")
            return
        }
        
        do {
            try realm.write {
                stat.hsReplayId = hsReplayId
            }
        } catch {
            logger.error("Can not update statistic")
        }
        
    }
}
