import CoreGraphics
import XCTest
@testable import AzerothCompanion

final class RewardTests: XCTestCase {
    private let spellReward = Reward(kind: .spell, offers: [
        Offer(id: 1, name: "Ember Shield", rarity: .common, rank: 1, isNewSpell: true),
        Offer(id: 2, name: "Ice Spear", rarity: .rare, rank: 2),
        Offer(id: 3, name: "Lightning Arc", rarity: .rare, rank: 3)
    ], reroll: .charges(2), heading: "Level-Up")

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
        guard case .wait = protected else { return XCTFail(protected.message) }
    }

    func testTreasureRanksFavoriteItemsByRarityThenPriority() {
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
        XCTAssertTrue(decision(priority.filter { $0 != "handofjustice" }).message.hasPrefix("Pick 1"))
        reward.offers[1].rarity = .epic
        XCTAssertTrue(decision().message.hasPrefix("Pick 2"))
    }
}
