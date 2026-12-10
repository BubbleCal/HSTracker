//
//  MirrorDeckPatcher.h
//  HSTracker
//
//  Workaround for Hearthstone 37.2+, where CollectionDeckSlot.m_count changed
//  from List<int> to Dictionary<TPremiumVariantCombination, int>, causing
//  HearthMirror.framework's Mirror::getCardsList and Arena deck list readers
//  to return zero cards / zero counts.
//

#import <Foundation/Foundation.h>
#import <HearthMirror/HearthMirror.h>

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

/// Populates missing cards and sideboards on decks returned by HearthMirror.getDecks().
/// No-op when every deck already has non-empty cards and sideboards.
void HSTPatchMirrorDecks(NSArray<MirrorDeck *> *decks);

/// Populates missing cards and sideboards on a deck returned by HearthMirror.getEditedDeck().
void HSTPatchMirrorEditedDeck(MirrorDeck *deck);

/// Populates missing cards and sideboards on decks returned by HearthMirror.getArenaDeck().
void HSTPatchMirrorArenaInfo(MirrorArenaInfo *info);

/// Populates zeroed card counts on deck lists returned by HearthMirror.getArenaState(...).
void HSTPatchMirrorArenaState(MirrorArenaState *state);

/// Populates missing cards and sideboards on a deck returned by HearthMirror.getPVPDungeonSeedDeck().
void HSTPatchMirrorPVPDungeonSeedDeck(MirrorDeck *deck);

/// Sums valid (hashCode >= 0) Dictionary entry counts for a single CollectionDeckSlot,
/// clamping each positive entry to 40 (matching HearthMirror's getCardsList).
NSInteger HSTSumDeckSlotCounts(const int32_t *hashCodes, const int32_t *values, NSUInteger count);

/// Merges MirrorCard entries with identical cardIds (preserving first-seen order)
/// and drops entries with empty cardIds or non-positive counts.
NSArray<MirrorCard *> *HSTMergeMirrorCards(NSArray<MirrorCard *> *cards);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
