import CoreGraphics
import XCTest
@testable import AzerothCompanion

final class RewardTests: XCTestCase {
    private let spellReward = Reward(kind: .spell, offers: [
        Offer(id: 1, name: "Ember Shield", rarity: .common, rank: 1, isNewSpell: true),
        Offer(id: 2, name: "Ice Spear", rarity: .rare, rank: 2),
        Offer(id: 3, name: "Lightning Arc", rarity: .rare, rank: 3)
    ], reroll: .charges(2), heading: "Level-Up")

    func testPrimaryRankAndRarityBoundaries() {
        var hand = spellReward
        func pick(_ primary: String? = "Lightning Arc") -> Decision {
            decide(hand, preferred: ["embershield","icespear","lightningarc"], freeChargesVerified: true,
                   primarySpell: primary, preferNewSpells: true)
        }
        hand.offers[2].rank = 5
        hand.offers[0].rarity = .epic
        XCTAssertTrue(pick().message.hasPrefix("Pick 3"))
        hand.offers[1].rarity = .legendary
        XCTAssertTrue(pick().message.hasPrefix("Pick 2"))
        hand.offers[2].rank = 6
        XCTAssertTrue(pick().message.hasPrefix("Pick 1"))
        hand.offers[2].rank = nil
        guard case .wait = pick() else { return XCTFail("Unknown primary rank") }
        XCTAssertTrue(pick(nil).message.hasPrefix("Pick 1"))
        XCTAssertTrue(pick("Absent").message.hasPrefix("Pick 1"))
    }

    func testSpellCardReadsWrappedNameAndRank() {
        let rarity = TextLine(text: "RARE", center: CGPoint(x: 958, y: 1000))
        let name = [TextLine(text: "Ember", center: CGPoint(x: 958, y: 1050)),
                    TextLine(text: "Shield", center: CGPoint(x: 958, y: 1100))]
        let newLabel = TextLine(text: "New Spell", center: CGPoint(x: 958, y: 1200))
        let newSpell = Recognition.card([rarity] + name + [newLabel], id: 1, kind: .spell)
        XCTAssertEqual(newSpell.name, "Ember Shield")
        XCTAssertEqual(newSpell.rarity, .rare)
        XCTAssertEqual(newSpell.rank, 1)
        XCTAssertTrue(newSpell.isNewSpell)

        let rankLabel = TextLine(text: "Rank 2 → 3", center: CGPoint(x: 958, y: 1200))
        let upgrade = Recognition.card([rarity] + name + [rankLabel], id: 1, kind: .spell)
        XCTAssertEqual(upgrade.rank, 3)
        XCTAssertFalse(upgrade.isNewSpell)
    }

    func testFavoriteSpellRarityThenLowerRankDeterminePick() {
        let decision = decide(spellReward, preferred: ["embershield", "icespear", "lightningarc"],
                              freeChargesVerified: false)
        guard case .choose(let offer) = decision else { return XCTFail(decision.message) }
        XCTAssertEqual(offer.id, 2)
    }

    func testSingleRankLabelAllowsHunterSpellTie() {
        let serpent = Recognition.card([
            TextLine(text: "COMMON", center: CGPoint(x: 2274, y: 1000)),
            TextLine(text: "Serpent Sting", center: CGPoint(x: 2274, y: 1100)),
            TextLine(text: "Rank 2", center: CGPoint(x: 2274, y: 1200))
        ], id: 3, kind: .spell)
        XCTAssertEqual(serpent.rank, 2)
        let reward = Reward(kind: .spell, offers: [
            Offer(id: 1, name: "Concussive Shot", rarity: .common, rank: 2),
            Offer(id: 2, name: "Aimed Shot", rarity: .common, rank: 4),
            serpent
        ], reroll: .unavailable, heading: "Level-Up")
        let decision = decide(reward, preferred: ["concussiveshot", "aimedshot", "serpentsting"],
                              freeChargesVerified: false, chooseTie: { offers in
            XCTAssertEqual(offers.map(\.id), [1, 3])
            return offers.last!
        })
        guard case .choose(let offer) = decision else { return XCTFail(decision.message) }
        XCTAssertEqual(offer.id, 3)
    }

    func testUnreadableThirdSpellRetriesWithHigherContrast() throws {
        let name = TextLine(text: "Serpent Sting", center: CGPoint(x: 2402, y: 1100))
        let rank = TextLine(text: "Rank 2", center: CGPoint(x: 2402, y: 1200))
        let rarity = TextLine(text: "COMMON", center: CGPoint(x: 2402, y: 1000))
        for retryLines in [[rarity, name, rank], [name, rank]] {
            var contrastPasses: [Bool] = []
            let offer = try Recognition.readCard(id: 3, kind: .spell) { region, singleLine, highContrast in
                XCTAssertEqual(region.midX, 2402)
                XCTAssertFalse(singleLine)
                contrastPasses.append(highContrast)
                return highContrast ? retryLines : [name, rank]
            }
            XCTAssertEqual(contrastPasses, [false, true])
            XCTAssertEqual(offer.id, 3)
            XCTAssertEqual(offer.name, retryLines.count == 3 ? "Serpent Sting" : nil)
            XCTAssertEqual(offer.rank, retryLines.count == 3 ? 2 : nil)
        }
    }

    func testUnreadableEpicTreasureRetriesWithHigherContrast() throws {
        func line(_ text: String, _ y: CGFloat) -> TextLine {
            TextLine(text: text, center: CGPoint(x: 2402, y: y))
        }
        let body = [line("Hand of Justice", 1202), line("Trinket", 1248), line("Upgrades a trinket you wear", 1670)]
        let offer = try Recognition.readCard(id: 3, kind: .item) { _, singleLine, highContrast in
            if singleLine { return [line("BIPIC", 1145)] }
            if highContrast { return [line("RANK 3", 762), line("EPIC", 1145)] + body }
            return [line("BIPIC", 1145)] + body
        }
        XCTAssertEqual(offer.name, "Hand of Justice")
        XCTAssertEqual(offer.rarity, .epic)
        XCTAssertEqual(offer.rank, 3)
        XCTAssertFalse(offer.replacementUnclear)
    }

    func testTallTreasureReadsBottomLineAfterContrastRetry() throws {
        func line(_ text: String, _ y: CGFloat) -> TextLine {
            TextLine(text: text, center: CGPoint(x: 1680, y: y))
        }
        for (name, type, footer) in [("Band of Accuria", "Ring", "Upgrades a ring you wear"),
                                     ("Charm of the Fated Hour", "Amulet", "Empowers your amulet")] {
            let card = try Recognition.readCard(id: 2, kind: .item) { region, single, contrast in
                if region.minY > 1650 {
                    XCTAssertTrue(single)
                    return [line(footer, 1712)]
                }
                if single { return [line("BIPIC", 1100)] }
                return [line("RANK 3", 750), line(contrast ? "EPIC" : "BIPIC", 1100),
                        line(name, 1160), line(type, 1250), line("ee", 1700)]
            }
            XCTAssertEqual(card.name, name)
            XCTAssertEqual(card.rarity, .epic)
            XCTAssertFalse(card.replacementUnclear)
            XCTAssertFalse(card.fillsEmptySlot)
            XCTAssertEqual(card.rank, 3)
        }
    }

    func testUnknownSlotOnlyBlocksAnEmptySlotPickIfItCouldWin() {
        var hand = Reward(kind: .item, offers: [
            Offer(id: 1, name: "Gem", rarity: .rare, fillsEmptySlot: true),
            Offer(id: 2, name: "Ring", rarity: .common, replacementUnclear: true),
            Offer(id: 3, name: "Charm", rarity: .epic, rank: 3)
        ], reroll: .paid, heading: "Treasure")
        func pick() -> Decision {
            decide(hand, itemPriority: ["ring", "gem", "charm"], freeChargesVerified: false, preferNewItems: true)
        }
        guard case .choose(let card) = pick() else { return XCTFail("Verified Gem outranks Ring") }
        XCTAssertEqual(card.id, 1)
        hand.offers[1].rarity = .rare
        guard case .wait = pick() else { return XCTFail("An empty Ring would win by priority") }
        hand.offers[0].fillsEmptySlot = false
        guard case .wait = pick() else { return XCTFail("An empty Ring could beat both upgrades") }
    }

    func testSplitCodexAmuletTitleMatchesEmptySlotOffer() throws {
        let amulet = CatalogEntry(id: "Amulets/3", name: "Pristine Enchanted South Seas", group: "Amulets",
                                  details: ["&", "Kelp", "Common amulet"])
        let reward = Reward(kind: .item, offers: [
            Offer(id: 1, name: "Hand of Justice", rarity: .rare, rank: 3),
            Offer(id: 2, name: "Pristine Enchanted South Seas Kelp", rarity: .common, fillsEmptySlot: true, isAmulet: true),
            Offer(id: 3, name: "Blooddrinker's Band", rarity: .common, rank: 2)
        ], reroll: .unavailable, heading: "Treasure")
        let priority = ["handofjustice", try XCTUnwrap(amulet.itemName.map(nameKey))]
        let decision = decide(reward, itemPriority: priority, freeChargesVerified: false, preferNewItems: true)
        XCTAssertTrue(decision.message.hasPrefix("Pick 2"))
    }

    func testNewSpellPreferenceAppliesOnlyToFavorites() {
        let withNewFavorite = decide(spellReward, preferred: ["embershield", "icespear"],
                                     freeChargesVerified: false, preferNewSpells: true)
        let withoutNewFavorite = decide(spellReward, preferred: ["icespear"],
                                        freeChargesVerified: false, preferNewSpells: true)
        guard case .choose(let newSpell) = withNewFavorite else { return XCTFail(withNewFavorite.message) }
        guard case .choose(let upgrade) = withoutNewFavorite else { return XCTFail(withoutNewFavorite.message) }
        XCTAssertEqual(newSpell.id, 1)
        XCTAssertEqual(upgrade.id, 2)
    }

    func testExactSpellTieOnlyIncludesEligibleOffers() {
        var reward = spellReward
        reward.offers[2].rank = 2
        let decision = decide(reward, preferred: ["embershield", "icespear", "lightningarc"],
                              freeChargesVerified: false, chooseTie: { offers in
            XCTAssertEqual(offers.map(\.id), [2, 3])
            return offers.last ?? spellReward.offers[0]
        })
        guard case .choose(let offer) = decision else { return XCTFail(decision.message) }
        XCTAssertEqual(offer.id, 3)
    }

    func testRerollRequiresVerifiedPositiveFreeCharges() {
        let verified = decide(spellReward, preferred: ["missing"], freeChargesVerified: true)
        guard case .reroll = verified else { return XCTFail(verified.message) }

        let unverified = decide(spellReward, preferred: ["missing"], freeChargesVerified: false)
        guard case .wait = unverified else { return XCTFail(unverified.message) }

        for reroll in [Reroll.charges(0), .paid, .unknown, .unavailable] {
            var reward = spellReward
            reward.reroll = reroll
            let decision = decide(reward, preferred: ["missing"], freeChargesVerified: true)
            guard case .wait = decision else { return XCTFail("\(reroll): \(decision.message)") }
        }
    }

    func testUnreadableOfferWaitsEvenWithVerifiedRerolls() {
        var reward = spellReward
        reward.offers[0].name = nil
        let decision = decide(reward, preferred: ["icespear"], freeChargesVerified: true)
        guard case .wait = decision else { return XCTFail(decision.message) }
    }

    func testRetryKeepsOriginalTiedSpellOnlyWhileStillEligible() {
        var reward = Reward(kind: .spell, offers: [
            Offer(id: 1, name: "Exorcism", rarity: .common, rank: 1, isNewSpell: true),
            Offer(id: 2, name: "Holy Wrath", rarity: .common, rank: 3),
            Offer(id: 3, name: "Redemption", rarity: .common, rank: 3)
        ], reroll: .charges(3), heading: "Level 8")
        func choice() -> Int? {
            let result = decide(reward, preferred: ["holywrath", "redemption"], freeChargesVerified: false,
                                retrySlot: 3, chooseTie: { $0[0] })
            guard case .choose(let card) = result else { return nil }
            return card.id
        }
        XCTAssertEqual(choice(), 3)
        reward.offers[1].rarity = .rare
        XCTAssertEqual(choice(), 2)
    }

    func testTreasureSkipsProtectedPendantAndRanksOnlyKnownFavorites() {
        let charm = "Charm of the Fated Hour: Redemption"
        var reward = Reward(kind: .item, offers: [
            Offer(id: 1, name: "Earthstrike", rarity: .common, rank: 2),
            Offer(id: 2, name: "Quick Strike Ring", rarity: .epic, rank: 2),
            Offer(id: 3, name: "Malice Stone Pendant", rarity: .epic, isAmulet: true, replaces: charm)
        ], reroll: .charges(3), heading: "Guardian hoard")
        func pick() -> Decision {
            decide(reward, itemPriority: [nameKey(charm), "malicestonependant", "quickstrikering",
                                          "talismanofephemeralpower"], freeChargesVerified: true, preferNewItems: true)
        }
        guard case .choose(let ring) = pick() else { return XCTFail("Expected safe ring upgrade") }
        XCTAssertEqual(ring.id, 2)
        reward.offers[0].name = "Talisman of Ephemeral Power"
        reward.offers[1].name = "Earthstrike"
        guard case .choose(let trinket) = pick() else { return XCTFail("Expected safe trinket upgrade") }
        XCTAssertEqual(trinket.id, 1)
        reward.offers[0].replacementUnclear = true
        guard case .wait = pick() else { return XCTFail("Unverified replacement must wait") }
        reward.offers[0].name = "Unknown"
        guard case .wait = pick() else { return XCTFail("Do not reroll a protected hand") }
    }

    func testBlockedLegendarySwapPausesBeforeFallbackPicks() {
        let inferno = "Amulet of the Inferno: Consecration"
        let kelp = "Pristine Enchanted South Seas Kelp"
        let gear = ["Talisman of Ephemeral Power", "Band of Accuria", "Hand of Justice", "Quick Strike Ring"]
        // Paladin offers 67 and 69 both offered the same downgrade in different slots.
        let hands = [
            [Offer(id: 1, name: inferno, rarity: .legendary, rank: 1, isAmulet: true, replaces: kelp, replacesRank: 2),
             Offer(id: 2, name: gear[3], rarity: .common, rank: 4),
             Offer(id: 3, name: gear[1], rarity: .uncommon, rank: 7)],
            [Offer(id: 1, name: gear[0], rarity: .common, rank: 7),
             Offer(id: 2, name: gear[2], rarity: .common, rank: 7),
             Offer(id: 3, name: inferno, rarity: .legendary, rank: 1, isAmulet: true, replaces: kelp, replacesRank: 2)]
        ]
        for cards in hands {
            var reward = Reward(kind: .item, offers: cards, reroll: .charges(2), heading: "Guardian hoard")
            let index = cards.firstIndex(where: \.isAmulet)!
            func pick(_ order: [String]) -> Decision {
                decide(reward, itemPriority: (gear + order).map(nameKey), freeChargesVerified: true,
                       autoReplaceLegendaryAmulets: true, unlistedAmuletMinimumRarity: .legendary)
            }
            guard case .wait = pick([kelp, inferno]), case .wait = pick([inferno, kelp]) else {
                return XCTFail("A rank downgrade requires manual review even if the Legendary ranks first")
            }
            reward.offers[index].replacesRank = nil
            guard case .wait = pick([inferno, kelp]) else { return XCTFail("Unknown worn rank") }
            reward.offers[index].replacesRank = 1
            guard case .wait = pick([kelp, inferno]) else { return XCTFail("Worn priority alone must pause") }
            guard case .choose(let winner) = pick([inferno, kelp]) else { return XCTFail("Safe swap") }
            XCTAssertEqual(winner.name, inferno)
        }
    }

    func testUnlistedAmuletPausesAtOrAboveSelectedRarity() {
        var reward = Reward(kind: .item, offers: [
            Offer(id: 1, name: "Legendary Charm", rarity: .legendary, rank: 1, isAmulet: true,
                  replaces: "Old Amulet", replacesRank: 1),
            Offer(id: 2, name: "Silver Ring", rarity: .epic, rank: 1),
            Offer(id: 3, name: "Iron Ring", rarity: .common, rank: 2)
        ], reroll: .charges(3), heading: "Treasure")
        func pick(list: [String], minimum: Rarity? = .legendary) -> Decision {
            decide(reward, itemPriority: list, freeChargesVerified: true,
                   autoReplaceLegendaryAmulets: true, unlistedAmuletMinimumRarity: minimum)
        }
        guard case .wait = pick(list: ["silverring"]),
              case .wait = pick(list: ["otherfavorite"]),
              case .choose(let listed) = pick(list: ["legendarycharm", "silverring"]),
              case .wait = pick(list: ["silverring"], minimum: .epic),
              case .choose(let disabled) = pick(list: ["silverring"], minimum: nil)
        else { return XCTFail("Wait only for amulets outside the list that meet the enabled minimum") }
        XCTAssertEqual(listed.id, 1)
        XCTAssertEqual(disabled.id, 2)
        reward.offers[0].rarity = .epic
        guard case .wait = pick(list: ["silverring"], minimum: .epic),
              case .choose(let belowMinimum) = pick(list: ["silverring"]) else {
            return XCTFail("An Epic amulet should pause at Epic and leave preferences in effect at Legendary")
        }
        XCTAssertEqual(belowMinimum.id, 2)
        reward.offers[0].rarity = nil
        guard case .choose = pick(list: ["silverring"], minimum: .common) else {
            return XCTFail("The amulet must have a known rarity to meet the minimum")
        }
    }

    func testTreasureProtectsWornFavoritesEvenWhenTheOfferIsRarer() {
        let reward = Reward(kind: .item, offers: [
            Offer(id: 1, name: "Silver Ring", rarity: .epic, rank: 1, replaces: "Gold Ring"),
            Offer(id: 2, name: "Jade Trinket", rarity: .common, rank: 1, fillsEmptySlot: true),
            Offer(id: 3, name: "Iron Ring", rarity: .rare, rank: 1, fillsEmptySlot: true)
        ], reroll: .unavailable, heading: "Treasure")
        let allowed = decide(reward, itemPriority: ["silverring", "jadetrinket", "goldring"],
                             freeChargesVerified: false)
        guard case .choose(let offer) = allowed else { return XCTFail(allowed.message) }
        XCTAssertEqual(offer.id, 1)

        let protected = decide(reward, itemPriority: ["goldring", "silverring", "jadetrinket"],
                               freeChargesVerified: false)
        guard case .choose(let fallback) = protected else { return XCTFail(protected.message) }
        XCTAssertEqual(fallback.id, 2)
        let blocked = decide(reward, itemPriority: ["goldring", "silverring"], freeChargesVerified: true)
        guard case .wait = blocked else { return XCTFail(blocked.message) }
    }

    func testWornLegendaryAmuletYieldsToFavoriteAtMinimumRarity() {
        var hand = Reward(kind: .item, offers: [
            Offer(id: 1, name: "Charm", rarity: .legendary, rank: 9, isAmulet: true),
            Offer(id: 2, name: "Band of Accuria", rarity: .epic, rank: 3),
            Offer(id: 3, name: "Ring", rarity: .uncommon, rank: 3)
        ], reroll: .paid, heading: "Treasure")
        func pick(_ threshold: Rarity?, _ priority: [String] = ["charm", "bandofaccuria", "ring"]) -> Int? {
            let result = decide(hand, itemPriority: priority, freeChargesVerified: false,
                                preferNewItems: true, preferOverAmuletUpgrade: threshold, askBeforeAmuletUpgrade: false)
            guard case .choose(let winner) = result else { return nil }
            return winner.id
        }
        XCTAssertEqual(pick(.epic), 2)
        XCTAssertEqual(pick(.legendary), 1)
        XCTAssertEqual(pick(nil), 1)
        XCTAssertEqual(pick(.epic, ["charm", "ring"]), 1)
        XCTAssertEqual(pick(.uncommon, ["charm", "ring"]), 3)
        hand.offers[2].rarity = .epic
        XCTAssertEqual(pick(.epic, ["charm", "ring", "bandofaccuria"]), 3)
        hand.offers[2].rarity = .legendary
        XCTAssertEqual(pick(.epic), 2, "Both rings meet the minimum and differ by only one tier")
        hand.offers[2].rarity = .common
        hand.offers[0].fillsEmptySlot = true
        hand.offers[0].rank = 1
        XCTAssertEqual(pick(.epic), 1)
        hand.offers[0].fillsEmptySlot = false
        hand.offers[0].replaces = "Old amulet"
        XCTAssertNil(pick(.epic))
        hand.offers[0].replaces = nil
        hand.offers[0].replacementUnclear = true
        XCTAssertNil(pick(.epic))
    }

    func testAmuletPreferenceStillProtectsHigherPriorityWornGear() {
        let hand = Reward(kind: .item, offers: [
            Offer(id: 1, name: "Charm", rarity: .legendary, rank: 9, isAmulet: true),
            Offer(id: 2, name: "Band", rarity: .epic, rank: 1, replaces: "Better Ring"),
            Offer(id: 3, name: "Gem", rarity: .rare, rank: 3)
        ], reroll: .paid, heading: "Treasure")
        let action = decide(hand, itemPriority: ["betterring", "band", "charm", "gem"],
                            freeChargesVerified: false, preferOverAmuletUpgrade: .epic)
        guard case .choose(let fallback) = action else { return XCTFail(action.message) }
        XCTAssertEqual(fallback.id, 1, "Protect the ring and keep the eligible amulet upgrade")
    }

    func testTreasureRanksFavoritesWithinOneTierOfBest() {
        var reward = Reward(kind: .item, offers: [
            Offer(id: 1, name: "Talisman of Ephemeral Power", rarity: .rare, rank: 2),
            Offer(id: 2, name: "Master Dragonslayer's Ring", rarity: .uncommon),
            Offer(id: 3, name: "Hand of Justice", rarity: .epic, rank: 3)
        ], reroll: .unavailable, heading: "Treasure")
        let priority = ["masterdragonslayersring", "handofjustice", "talismanofephemeralpower"]
        func decision(_ priorities: [String] = priority) -> Decision {
            decide(reward, itemPriority: priorities, freeChargesVerified: false)
        }

        XCTAssertTrue(decision().message.hasPrefix("Pick 3"))
        XCTAssertTrue(decision(priority.filter { $0 != "handofjustice" }).message.hasPrefix("Pick 2"))
        reward.offers[1].rarity = .epic
        XCTAssertTrue(decision().message.hasPrefix("Pick 2"))
    }
}
