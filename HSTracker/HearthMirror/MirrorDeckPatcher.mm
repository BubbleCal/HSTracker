//
//  MirrorDeckPatcher.mm
//  HSTracker
//

#import "MirrorDeckPatcher.h"

#include <cstddef>
#include <cstdint>
#include <memory>
#include <string>
#include <unordered_map>
#include <vector>

// Minimal ABI-compatible declarations for the exported C++ Mono-reading API
// inside HearthMirror.framework (verified against HearthMirror.framework.dSYM
// for both arm64 and x86_64).
typedef enum : uint32_t {
    HST_MONO_TYPE_END = 0x00,
    HST_MONO_TYPE_VOID = 0x01,
    HST_MONO_TYPE_BOOLEAN = 0x02,
    HST_MONO_TYPE_CHAR = 0x03,
    HST_MONO_TYPE_I1 = 0x04,
    HST_MONO_TYPE_U1 = 0x05,
    HST_MONO_TYPE_I2 = 0x06,
    HST_MONO_TYPE_U2 = 0x07,
    HST_MONO_TYPE_I4 = 0x08,
    HST_MONO_TYPE_U4 = 0x09,
    HST_MONO_TYPE_I8 = 0x0a,
    HST_MONO_TYPE_U8 = 0x0b,
    HST_MONO_TYPE_R4 = 0x0c,
    HST_MONO_TYPE_R8 = 0x0d,
    HST_MONO_TYPE_STRING = 0x0e,
    HST_MONO_TYPE_PTR = 0x0f,
    HST_MONO_TYPE_BYREF = 0x10,
    HST_MONO_TYPE_VALUETYPE = 0x11,
    HST_MONO_TYPE_CLASS = 0x12,
    HST_MONO_TYPE_VAR = 0x13,
    HST_MONO_TYPE_ARRAY = 0x14,
    HST_MONO_TYPE_GENERICINST = 0x15,
    HST_MONO_TYPE_TYPEDBYREF = 0x16,
    HST_MONO_TYPE_I = 0x18,
    HST_MONO_TYPE_U = 0x19,
    HST_MONO_TYPE_FNPTR = 0x1b,
    HST_MONO_TYPE_OBJECT = 0x1c,
    HST_MONO_TYPE_SZARRAY = 0x1d,
    HST_MONO_TYPE_MVAR = 0x1e,
    HST_MONO_TYPE_CMOD_REQD = 0x1f,
    HST_MONO_TYPE_CMOD_OPT = 0x20,
    HST_MONO_TYPE_INTERNAL = 0x21,
    HST_MONO_TYPE_MODIFIER = 0x40,
    HST_MONO_TYPE_SENTINEL = 0x41,
    HST_MONO_TYPE_PINNED = 0x45,
    HST_MONO_TYPE_ENUM = 0x55
} HSTMonoTypeEnum;

namespace hearthmirror {

class MonoClass {
public:
    std::string getName();
};

class MonoObject;
class MonoStruct;

class MonoImage {
public:
    static MonoImage *instance();
};

struct MonoValue {
    HSTMonoTypeEnum type = HST_MONO_TYPE_END;
    union _value {
        bool b;
        uint8_t u8;
        int8_t i8;
        uint16_t u16;
        int16_t i16;
        uint32_t u32;
        int32_t i32;
        uint64_t u64;
        int64_t i64;
        char c;
        float f;
        double d;
        uint64_t ptr;
    } value{};
    std::u16string str;
    std::shared_ptr<MonoObject> obj;
    std::shared_ptr<MonoStruct> st;
    std::shared_ptr<MonoValue[]> arr;
    uint32_t arrsize = 0;

    MonoValue operator[](const char *field);
};

static_assert(sizeof(MonoValue) == 0x60, "MonoValue size must match HearthMirror.framework");
static_assert(offsetof(MonoValue, value) == 0x08, "MonoValue::value offset mismatch");
static_assert(offsetof(MonoValue, str) == 0x10, "MonoValue::str offset mismatch");
static_assert(offsetof(MonoValue, obj) == 0x28, "MonoValue::obj offset mismatch");
static_assert(offsetof(MonoValue, st) == 0x38, "MonoValue::st offset mismatch");
static_assert(offsetof(MonoValue, arr) == 0x48, "MonoValue::arr offset mismatch");
static_assert(offsetof(MonoValue, arrsize) == 0x58, "MonoValue::arrsize offset mismatch");

class MonoObject {
public:
    std::shared_ptr<MonoClass> getClass();
    MonoValue operator[](const std::string &field);
};

class MonoStruct {
public:
    MonoValue operator[](const std::string &field);
};

bool IsMonoValueEmpty(const MonoValue &val);
bool IsMonoValueArray(const MonoValue &val);
MonoValue getObject(const std::vector<std::string> &path, MonoImage *image);
MonoValue getService(const std::u16string &serviceName, MonoImage *image);

} // namespace hearthmirror

static constexpr int32_t kMaxCountPerVariant = 40;

NSInteger HSTSumDeckSlotCounts(const int32_t *hashCodes, const int32_t *values, NSUInteger count) {
    NSInteger total = 0;
    for (NSUInteger i = 0; i < count; ++i) {
        if (hashCodes[i] < 0) {
            continue;
        }
        int32_t c = values[i];
        if (c <= 0) {
            continue;
        }
        if (c > kMaxCountPerVariant) {
            c = kMaxCountPerVariant;
        }
        total += c;
    }
    return total;
}

NSArray<MirrorCard *> *HSTMergeMirrorCards(NSArray<MirrorCard *> *cards) {
    NSMutableArray<MirrorCard *> *merged = [NSMutableArray arrayWithCapacity:cards.count];
    NSMutableDictionary<NSString *, MirrorCard *> *byId = [NSMutableDictionary dictionaryWithCapacity:cards.count];
    for (MirrorCard *card in cards) {
        NSString *cardId = card.cardId;
        NSInteger count = card.count.integerValue;
        if (cardId.length == 0 || count <= 0) {
            continue;
        }
        MirrorCard *existing = byId[cardId];
        if (existing) {
            existing.count = @(existing.count.integerValue + count);
        } else {
            MirrorCard *copy = [[MirrorCard alloc] init];
            copy.cardId = cardId;
            copy.count = @(count);
            copy.premium = card.premium ?: @0;
            copy.trial = card.trial ?: @0;
            byId[cardId] = copy;
            [merged addObject:copy];
        }
    }
    return merged;
}

static NSString *nsStringFromU16(const std::u16string &s) {
    if (s.empty()) {
        return @"";
    }
    return [[NSString alloc] initWithCharacters:reinterpret_cast<const unichar *>(s.data())
                                         length:s.size()];
}

static BOOL deckHasEmptySideboard(MirrorDeck *deck) {
    for (NSArray<MirrorCard *> *sbCards in deck.sideboards.allValues) {
        if (sbCards.count == 0) {
            return YES;
        }
    }
    return NO;
}

static BOOL deckNeedsPatching(MirrorDeck * _Nullable deck) {
    if (!deck) {
        return NO;
    }
    return deck.cards.count == 0 || deckHasEmptySideboard(deck);
}

static BOOL deckListDataNeedsPatching(MirrorDeckListData * _Nullable data) {
    if (!data || data.cardIds.count == 0) {
        return NO;
    }
    for (MirrorCard *card in data.cardIds) {
        if (card.count.integerValue > 0) {
            return NO;
        }
    }
    return YES;
}

static int32_t sumSlotCount(const hearthmirror::MonoValue &countVal) {
    using namespace hearthmirror;
    if (IsMonoValueEmpty(countVal) || !countVal.obj) {
        return 0;
    }

    // Pre-37.2 layout: List<int> with _items[0..3]
    MonoValue items = (*countVal.obj)["_items"];
    if (!IsMonoValueEmpty(items) && items.arr && items.arrsize >= 4) {
        int32_t total = 0;
        for (int i = 0; i < 4; ++i) {
            int32_t c = items.arr[i].value.i32;
            if (c > kMaxCountPerVariant) {
                c = kMaxCountPerVariant;
            }
            if (c > 0) {
                total += c;
            }
        }
        return total;
    }

    // Hearthstone 37.2+ layout: Dictionary<TPremiumVariantCombination, int>
    MonoValue entries = (*countVal.obj)["_entries"];
    if (IsMonoValueEmpty(entries) || !entries.arr || entries.arrsize == 0) {
        return 0;
    }

    MonoValue dictCount = (*countVal.obj)["_count"];
    uint32_t limit = entries.arrsize;
    if (!IsMonoValueEmpty(dictCount) && dictCount.value.i32 >= 0) {
        uint32_t c = static_cast<uint32_t>(dictCount.value.i32);
        if (c < limit) {
            limit = c;
        }
    }

    std::vector<int32_t> hashCodes;
    std::vector<int32_t> values;
    hashCodes.reserve(limit);
    values.reserve(limit);

    for (uint32_t i = 0; i < limit; ++i) {
        MonoValue entry = entries.arr[i];
        MonoValue hashCode = entry["hashCode"];
        MonoValue val = entry["value"];
        if (IsMonoValueEmpty(val)) {
            continue;
        }
        int32_t hc = IsMonoValueEmpty(hashCode) ? 0 : hashCode.value.i32;
        hashCodes.push_back(hc);
        values.push_back(val.value.i32);
    }

    return static_cast<int32_t>(HSTSumDeckSlotCounts(hashCodes.data(), values.data(), hashCodes.size()));
}

static NSArray<MirrorCard *> *readCardsList(hearthmirror::MonoValue slotsVal) {
    using namespace hearthmirror;
    if (IsMonoValueEmpty(slotsVal)) {
        return @[];
    }

    MonoValue items = slotsVal["_items"];
    MonoValue size = slotsVal["_size"];
    if (IsMonoValueEmpty(items) || IsMonoValueEmpty(size) || !items.arr) {
        return @[];
    }

    int32_t nSlots = size.value.i32;
    if (nSlots <= 0) {
        return @[];
    }

    uint32_t limit = static_cast<uint32_t>(nSlots);
    if (limit > items.arrsize) {
        limit = items.arrsize;
    }

    NSMutableArray<MirrorCard *> *rawCards = [NSMutableArray arrayWithCapacity:limit];
    for (uint32_t i = 0; i < limit; ++i) {
        auto slotObj = items.arr[i].obj;
        if (!slotObj) {
            continue;
        }
        MonoValue cardIdVal = (*slotObj)["m_cardId"];
        NSString *cardId = nsStringFromU16(cardIdVal.str);
        if (cardId.length == 0) {
            continue;
        }
        int32_t count = sumSlotCount((*slotObj)["m_count"]);
        if (count <= 0) {
            continue;
        }
        MirrorCard *card = [[MirrorCard alloc] init];
        card.cardId = cardId;
        card.count = @(count);
        card.premium = @0;
        card.trial = @0;
        [rawCards addObject:card];
    }

    return HSTMergeMirrorCards(rawCards);
}

static NSDictionary<NSString *, NSArray<MirrorCard *> *> *readSideboards(
    const std::shared_ptr<hearthmirror::MonoObject> &deckObj) {
    using namespace hearthmirror;
    NSMutableDictionary<NSString *, NSArray<MirrorCard *> *> *result = [NSMutableDictionary dictionary];
    if (!deckObj) {
        return result;
    }

    MonoValue sbMgr = (*deckObj)["m_sideboardManager"];
    if (IsMonoValueEmpty(sbMgr)) {
        return result;
    }
    MonoValue sideboards = sbMgr["m_sideboards"];
    if (IsMonoValueEmpty(sideboards)) {
        return result;
    }
    MonoValue entries = sideboards["_entries"];
    if (IsMonoValueEmpty(entries) || !entries.arr || entries.arrsize == 0) {
        return result;
    }

    MonoValue dictCount = sideboards["_count"];
    uint32_t limit = entries.arrsize;
    if (!IsMonoValueEmpty(dictCount) && dictCount.value.i32 >= 0) {
        uint32_t c = static_cast<uint32_t>(dictCount.value.i32);
        if (c < limit) {
            limit = c;
        }
    }

    for (uint32_t i = 0; i < limit; ++i) {
        MonoValue entry = entries.arr[i];
        MonoValue hashCode = entry["hashCode"];
        if (!IsMonoValueEmpty(hashCode) && hashCode.value.i32 < 0) {
            continue;
        }
        MonoValue keyVal = entry["key"];
        MonoValue val = entry["value"];
        if (IsMonoValueEmpty(val)) {
            continue;
        }
        NSString *ownerCardId = nsStringFromU16(keyVal.str);
        if (ownerCardId.length == 0) {
            continue;
        }
        NSArray<MirrorCard *> *cards = readCardsList(val["m_slots"]);
        result[ownerCardId] = cards;
    }

    return result;
}

static void patchDeckFromMonoObject(MirrorDeck *deck, const std::shared_ptr<hearthmirror::MonoObject> &deckObj) {
    using namespace hearthmirror;
    if (!deck || !deckObj) {
        return;
    }

    if (deck.cards.count == 0) {
        NSArray<MirrorCard *> *cards = readCardsList((*deckObj)["m_slots"]);
        if (cards.count > 0) {
            deck.cards = cards;
        }
    }

    if (deck.sideboards.count == 0 || deckHasEmptySideboard(deck)) {
        NSDictionary<NSString *, NSArray<MirrorCard *> *> *sideboards = readSideboards(deckObj);
        if (sideboards.count > 0) {
            BOOL anyNonEmpty = NO;
            for (NSArray<MirrorCard *> *sbCards in sideboards.allValues) {
                if (sbCards.count > 0) {
                    anyNonEmpty = YES;
                    break;
                }
            }
            if (anyNonEmpty) {
                deck.sideboards = sideboards;
            }
        }
    }
}

void HSTPatchMirrorDecks(NSArray<MirrorDeck *> *decks) {
    if (decks.count == 0) {
        return;
    }

    std::unordered_map<int64_t, MirrorDeck *> pendingById;
    for (MirrorDeck *deck in decks) {
        if (deckNeedsPatching(deck)) {
            pendingById[deck.id.longLongValue] = deck;
        }
    }
    if (pendingById.empty()) {
        return;
    }

    try {
        using namespace hearthmirror;
        MonoImage *img = MonoImage::instance();
        if (!img) {
            return;
        }

        MonoValue valueSlots = getObject({"CollectionManager", "s_instance", "m_decks", "valueSlots"}, img);
        if (IsMonoValueEmpty(valueSlots) || !IsMonoValueArray(valueSlots) || !valueSlots.arr) {
            return;
        }

        for (uint32_t i = 0; i < valueSlots.arrsize; ++i) {
            MonoValue deckVal = valueSlots.arr[i];
            if (IsMonoValueEmpty(deckVal) || !deckVal.obj) {
                continue;
            }
            auto cls = deckVal.obj->getClass();
            if (!cls || cls->getName() != "CollectionDeck") {
                continue;
            }
            int64_t deckId = (*deckVal.obj)["ID"].value.i64;
            auto it = pendingById.find(deckId);
            if (it == pendingById.end()) {
                continue;
            }
            patchDeckFromMonoObject(it->second, deckVal.obj);
        }
    } catch (...) {
        // Leave original decks untouched on any memory-reader exception.
    }
}

void HSTPatchMirrorEditedDeck(MirrorDeck *deck) {
    if (!deckNeedsPatching(deck)) {
        return;
    }

    try {
        using namespace hearthmirror;
        MonoImage *img = MonoImage::instance();
        if (!img) {
            return;
        }

        MonoValue editedDeck = getObject({"CollectionManager", "s_instance", "m_EditedDeck"}, img);
        if (IsMonoValueEmpty(editedDeck) || !editedDeck.obj) {
            return;
        }
        patchDeckFromMonoObject(deck, editedDeck.obj);
    } catch (...) {
    }
}

void HSTPatchMirrorArenaInfo(MirrorArenaInfo *info) {
    if (!info) {
        return;
    }
    BOOL patchMain = deckNeedsPatching(info.deck);
    BOOL patchRedraft = deckNeedsPatching(info.redraftDeck);
    if (!patchMain && !patchRedraft) {
        return;
    }

    try {
        using namespace hearthmirror;
        MonoImage *img = MonoImage::instance();
        if (!img) {
            return;
        }

        MonoValue draftMgr = getService(u"DraftManager", img);
        if (IsMonoValueEmpty(draftMgr)) {
            return;
        }

        const char *mainField = info.isUnderground ? "m_undergroundDraftDeck" : "m_draftDeck";
        const char *redraftField = info.isUnderground ? "m_undergroundRedraftDeck" : "m_redraftDeck";

        if (patchMain) {
            MonoValue mainDeck = draftMgr[mainField];
            if (!IsMonoValueEmpty(mainDeck) && mainDeck.obj) {
                patchDeckFromMonoObject(info.deck, mainDeck.obj);
            }
        }
        if (patchRedraft) {
            MonoValue redraftDeck = draftMgr[redraftField];
            if (!IsMonoValueEmpty(redraftDeck) && redraftDeck.obj) {
                patchDeckFromMonoObject(info.redraftDeck, redraftDeck.obj);
            }
        }
    } catch (...) {
    }
}

void HSTPatchMirrorArenaState(MirrorArenaState *state) {
    if (!state) {
        return;
    }
    BOOL patchMain = deckListDataNeedsPatching(state.deckListData);
    BOOL patchRedraft = deckListDataNeedsPatching(state.redraftDeckListData);
    if (!patchMain && !patchRedraft) {
        return;
    }

    try {
        using namespace hearthmirror;
        MonoImage *img = MonoImage::instance();
        if (!img) {
            return;
        }

        MonoValue draftMgr = getService(u"DraftManager", img);
        if (IsMonoValueEmpty(draftMgr)) {
            return;
        }

        const char *mainField = state.isUnderground ? "m_undergroundDraftDeck" : "m_draftDeck";
        const char *redraftField = state.isUnderground ? "m_undergroundRedraftDeck" : "m_redraftDeck";

        if (patchMain) {
            MonoValue mainDeck = draftMgr[mainField];
            if (!IsMonoValueEmpty(mainDeck) && mainDeck.obj) {
                NSArray<MirrorCard *> *cards = readCardsList((*mainDeck.obj)["m_slots"]);
                if (cards.count > 0) {
                    state.deckListData.cardIds = cards;
                }
            }
        }
        if (patchRedraft) {
            MonoValue redraftDeck = draftMgr[redraftField];
            if (!IsMonoValueEmpty(redraftDeck) && redraftDeck.obj) {
                NSArray<MirrorCard *> *cards = readCardsList((*redraftDeck.obj)["m_slots"]);
                if (cards.count > 0) {
                    state.redraftDeckListData.cardIds = cards;
                }
            }
        }
    } catch (...) {
    }
}

void HSTPatchMirrorPVPDungeonSeedDeck(MirrorDeck *deck) {
    if (!deckNeedsPatching(deck)) {
        return;
    }

    try {
        using namespace hearthmirror;
        MonoImage *img = MonoImage::instance();
        if (!img) {
            return;
        }

        MonoValue seedDeck = getObject({"AdventureDungeonCrawlDisplay", "m_instance", "m_realDuelSeedDeck"}, img);
        if (IsMonoValueEmpty(seedDeck) || !seedDeck.obj) {
            return;
        }
        patchDeckFromMonoObject(deck, seedDeck.obj);
    } catch (...) {
    }
}
