import AppKit
import XCTest
@testable import AzerothCompanion

final class CompanionChecksTests: XCTestCase {
    func testCircleTracksMotionAndRecoversFromObstacles() throws {
        try Assertions.checkCircle()
    }

    func testSlowFramesAccumulateSmallStepsBeforeTurning() {
        let side = MapImage.side
        func map(_ shift: Int) -> MapImage {
            MapImage(pixels: (0..<(side * side)).map { index in
                let i = index + shift
                return UInt8(truncatingIfNeeded: (i &* 97) ^ ((i &* i) >> 5))
            })
        }
        var circle = Circle()
        let start = ContinuousClock.now
        for i in 0...2 {
            XCTAssertEqual(circle.steer(on: map(i), at: start + .milliseconds(i * 850)), .circle)
            XCTAssertFalse(circle.stallDetected)
        }
        XCTAssertEqual(circle.steer(on: map(2), at: start + .milliseconds(2550)), .circle)
        XCTAssertEqual(circle.steer(on: map(2), at: start + .milliseconds(3400)), .quarterTurn)
    }

    func testOnePixelInTwoChecksGetsTimeToShowProgress() {
        let side = MapImage.side
        func map(_ dx: Int, _ dy: Int) -> MapImage {
            MapImage(pixels: (0..<(side * side)).map { index in
                let i = index + dx + side * dy
                return UInt8(truncatingIfNeeded: (i &* 97) ^ ((i &* i) >> 5))
            })
        }
        let start = ContinuousClock.now
        for dy in [0, 1] {
            var circle = Circle(normalSteering: .forward, recovery: .turnOnce)
            XCTAssertEqual(circle.steer(on: map(0, 0), at: start), .forward)
            XCTAssertEqual(circle.steer(on: map(1, dy), at: start + .milliseconds(500)), .forward)
            XCTAssertEqual(circle.steer(on: map(1, dy), at: start + .seconds(1)), .forward)
            XCTAssertFalse(circle.stallDetected)
            var blocked = circle
            XCTAssertEqual(circle.steer(on: map(2, dy), at: start + .milliseconds(1500)), .forward)
            XCTAssertFalse(circle.checkingEscape)
            XCTAssertEqual(blocked.steer(on: map(1, dy), at: start + .milliseconds(1500)), .quarterTurn)
            XCTAssertTrue(blocked.stallDetected)
        }
    }

    func testCountdownWithOCRPunctuationStillRequiresAValidTime() {
        XCTAssertTrue(Recognition.hasBossCountdown("next boss, in. 02:42"))
        XCTAssertFalse(Recognition.hasBossCountdown("next boss, in. 02:92"))
        XCTAssertFalse(Recognition.hasBossCountdown("next boss, in."))
        XCTAssertFalse(Recognition.hasBossCountdown("next boss in 02:4"))
        XCTAssertTrue(Recognition.hasBossCountdown("next boss in 02:4", elapsed: ["O1:17"]))
        XCTAssertFalse(Recognition.hasBossCountdown("next boss in 02:4", elapsed: ["01:7"]))
        XCTAssertFalse(Recognition.hasBossCountdown("next boss in 02:99", elapsed: ["01:17"]))
    }

    func testSingleObstacleAttemptStaysLatchedAcrossUnknownFrames() {
        let side = MapImage.side
        let pixels = (0..<(side * side)).map { i in
            UInt8(truncatingIfNeeded: (i &* 97) ^ ((i &* i) >> 5))
        }
        let still = MapImage(pixels: pixels)
        let moved = MapImage(pixels: (0..<pixels.count).map { i in
            i % side < side - 2 ? pixels[i + 2] : 0
        })
        let start = ContinuousClock.now
        var circle = Circle(recovery: .turnOnce)
        XCTAssertEqual(circle.steer(on: still, at: start), .circle)
        XCTAssertEqual(circle.steer(on: still, at: start + .seconds(1)), .quarterTurn)
        XCTAssertTrue(circle.stallDetected)
        circle.interruption()
        XCTAssertEqual(circle.steer(on: still, at: start + .seconds(2)), .circle)
        XCTAssertEqual(circle.steer(on: still, at: start + .seconds(3)), .circle)
        XCTAssertFalse(circle.stallDetected)
        XCTAssertTrue(circle.escapeFailed)
        XCTAssertEqual(circle.steer(on: moved, at: start + .seconds(4)), .circle)
        XCTAssertFalse(circle.checkingEscape)
        XCTAssertEqual(circle.steer(on: moved, at: start + .seconds(5)), .quarterTurn)
    }

    func testUnreadableHUDStillTimesOutWithWorkingCapture() {
        let start = ContinuousClock.now
        var recovery = ScreenRecovery(started: start)
        recovery.attempts += 1
        XCTAssertFalse(recovery.expired(at: start + .seconds(4)))
        recovery.attempts += 1
        XCTAssertTrue(recovery.expired(at: start + .seconds(5)))
        recovery.verifiedFrames = 1
        XCTAssertFalse(recovery.expired(at: start + .seconds(5)))
        XCTAssertTrue(recovery.expired(at: start + .seconds(7)))
        recovery.verifiedFrames = 0
        XCTAssertTrue(recovery.expired(at: start + .seconds(6)))
    }

    func testCaptureOutageBacksOffAndRestartsHUDVerificationOnRecovery() {
        let start = ContinuousClock.now
        var recovery = ScreenRecovery(started: start)
        recovery.verifiedFrames = 1
        for index in 1...10 {
            recovery.captureFailed()
            XCTAssertEqual(recovery.verifiedFrames, 0)
            XCTAssertFalse(recovery.expired(at: start + .seconds(index)))
            XCTAssertEqual(recovery.retryDelay, .milliseconds([350, 700, 1400, 2800][min(index - 1, 3)]))
        }
        recovery.captured(at: start + .seconds(11))
        XCTAssertEqual(recovery.captureFailures, 0)
        recovery.captured(at: start + .seconds(14))
        XCTAssertFalse(recovery.expired(at: start + .seconds(15)))
        XCTAssertTrue(recovery.expired(at: start + .seconds(16)))
    }

    func testMovementChoicesPersistWithTheCatalog() throws {
        for mode in MovementMode.allCases {
            var library = Library()
            library.mode = mode
            let data = try JSONEncoder().encode(library)
            XCTAssertEqual(try JSONDecoder().decode(Library.self, from: data).mode, mode)
        }
    }

    func testHealthBarRecognitionAroundThreshold() throws {
        try Assertions.checkPlayerHealth()
    }

    func testDimScreenCannotBeConfirmedByLiveLog() throws {
        let image = try XCTUnwrap(CGContext(data: nil, width: 1680, height: 1050, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage())
        let start = ContinuousClock.now
        let time = start + .milliseconds(125)
        var combat = CombatDetection()
        combat.receiveGameTime(40, at: start)
        combat.receiveGameTime(40.125, at: time)
        let frame = Recognition.combatFrame(GameFrame(image), at: time)
        XCTAssertEqual(frame.blocker, "hud_dimmed")
        combat.observe(frame)
        XCTAssertNil(combat.evidence(at: time))
    }

    func testLogProgressTakesPriorityAndFallsBackToOCRWhenItExpires() {
        let start = ContinuousClock.now
        var combat = CombatDetection()
        combat.logCombat(true, at: start)
        let fresh = start + .milliseconds(125)
        combat.observe(CombatFrame(time: fresh, blocker: nil, health: 80, elapsed: 40, score: true))
        XCTAssertEqual(combat.evidence(at: fresh)?.source, .gameLog)
        XCTAssertEqual(combat.evidence(at: start + .milliseconds(250))?.source, .hud)
        XCTAssertNil(combat.evidence(at: fresh + .milliseconds(250)))
    }

    func testArenaMotionCorroboratesOnlyALiveCombatPhase() {
        let still = CombatScene(pixels: (0..<512).map { UInt8($0 % 128) })
        let brighter = CombatScene(pixels: still.pixels.map { $0 + 12 })
        let moved = CombatScene(pixels: still.pixels.map { 127 - $0 })
        let start = ContinuousClock.now
        let first = start + .milliseconds(125)
        let second = start + .milliseconds(250)
        let third = start + .milliseconds(375)
        var combat = CombatDetection()
        combat.logCombat(true, at: start)
        combat.observe(CombatFrame(time: first, blocker: nil, health: 100, scene: still))
        combat.observe(CombatFrame(time: second, blocker: nil, health: 100, scene: brighter))
        XCTAssertNil(combat.evidence(at: second))
        combat.observe(CombatFrame(time: third, blocker: nil, health: 100, scene: moved))
        XCTAssertEqual(combat.evidence(at: third)?.source, .gameLog)
        combat.logCombat(false, at: third)
        XCTAssertNil(combat.evidence(at: third))
    }

    func testPartialHUDNeedsAdvancingClockOrScoreWithMapMotion() {
        let side = MapImage.side
        func map(_ shift: Int) -> MapImage {
            MapImage(pixels: (0..<(side * side)).map { index in
                let i = index + shift
                return UInt8(truncatingIfNeeded: (i &* 97) ^ ((i &* i) >> 5))
            })
        }
        let start = ContinuousClock.now
        let next = start + .milliseconds(125)
        var combat = CombatDetection()
        combat.observe(CombatFrame(time: start, blocker: nil, health: 80, score: true, map: map(0)))
        XCTAssertNil(combat.evidence(at: start))
        combat.observe(CombatFrame(time: next, blocker: nil, health: 80, score: true, map: map(0)))
        XCTAssertNil(combat.evidence(at: next))
        let third = next + .milliseconds(125)
        combat.observe(CombatFrame(time: third, blocker: nil, health: 80, map: map(2)))
        XCTAssertEqual(combat.evidence(at: third)?.source, .minimap)
        let scoreExpired = next + .milliseconds(500)
        combat.observe(CombatFrame(time: scoreExpired, blocker: nil, health: 80, map: map(4)))
        XCTAssertNil(combat.evidence(at: scoreExpired))

        combat = CombatDetection()
        combat.logCombat(true, at: start)
        combat.observe(CombatFrame(time: next, blocker: nil, health: 80, map: map(0)))
        combat.observe(CombatFrame(time: third, blocker: nil, health: 80, map: map(2)))
        XCTAssertEqual(combat.evidence(at: third)?.source, .gameLog)
        let fourth = third + .milliseconds(125)
        combat.observe(CombatFrame(time: fourth, blocker: "game_paused", health: 80, map: map(4)))
        XCTAssertNil(combat.evidence(at: fourth))

        combat = CombatDetection()
        combat.observe(CombatFrame(time: start, blocker: nil, health: 80, elapsed: 40))
        XCTAssertNil(combat.evidence(at: start))
        combat.observe(CombatFrame(time: next, blocker: nil, health: 80))
        combat.observe(CombatFrame(time: third, blocker: nil, health: 80, elapsed: 41))
        XCTAssertEqual(combat.evidence(at: third)?.source, .clock)
        let expiry = third + .milliseconds(1500)
        combat.observe(CombatFrame(time: expiry, blocker: nil, health: 80, elapsed: 41))
        XCTAssertNil(combat.evidence(at: expiry))
    }

    func testVisibleHealthWithBrightEffectsBehindEmptyBar() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 100, height: 5, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        func health(_ brightness: CGFloat) throws -> Int? {
            context.setFillColor(gray: brightness, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 5))
            context.setFillColor(red: 0, green: 0.7, blue: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 30, height: 5))
            return Recognition.healthPercent(in: try XCTUnwrap(context.makeImage()))
        }
        XCTAssertEqual(try health(0.5), 30)
        XCTAssertNil(try health(0.9))
    }

    func testHealthLabelAndOutlineAcrossPauseThreshold() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 100, height: 5, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        func paint(_ x: Int, _ width: Int, green: Bool = false, gray: CGFloat = 0) {
            if green { context.setFillColor(red: 0.2, green: 0.7, blue: 0.1, alpha: 1) }
            else { context.setFillColor(gray: gray, alpha: 1) }
            context.fill(CGRect(x: x, y: 0, width: width, height: 5))
        }
        for percent in [0, 5, 29, 30, 31, 44, 98, 100] {
            paint(0, 100, gray: 0.12)
            paint(0, percent, green: true)
            for x in [12, 17, 23, 36, 51, 70, 84] {
                paint(x - 1, 4)
                paint(x, 2, gray: 1)
            }
            XCTAssertEqual(Recognition.healthPercent(in: try XCTUnwrap(context.makeImage())),
                           percent == 0 ? nil : percent)
        }
        // A separate green effect after a long empty region is not health.
        paint(31, 30)
        XCTAssertNil(Recognition.healthPercent(in: try XCTUnwrap(context.makeImage())))
        paint(0, 100, green: true)
        paint(20, 2)
        XCTAssertNil(Recognition.healthPercent(in: try XCTUnwrap(context.makeImage())))
    }

    func testBrightVerticalEffectIsNotAWindowTitleBar() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 1000, height: 600, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 0.45, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1000, height: 600))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 450, y: 548, width: 100, height: 40))
        XCTAssertEqual(GameFrame.contentTop(try XCTUnwrap(context.makeImage())), 0)
    }

    func testColoredHUDSeparatesCombatFromMenusAndDimmedFrames() throws {
        func crop(_ region: CGRect, text: String, dim: Bool = false) throws -> CGImage {
            let context = try XCTUnwrap(CGContext(data: nil, width: Int(region.width), height: Int(region.height),
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(gray: dim ? 0.05 : 0.65, alpha: 1)
            context.fill(CGRect(origin: .zero, size: region.size))
            if !dim {
                context.setFillColor(gray: 1, alpha: 1)
                context.fill(CGRect(x: 145, y: 0, width: 80, height: region.height))
            }
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            let gold = NSColor(deviceRed: 248.0 / 255, green: 210.0 / 255, blue: 108.0 / 255, alpha: 1)
            (text as NSString).draw(at: CGPoint(x: 20, y: region.height - 55),
                                   withAttributes: [.font: NSFont.systemFont(ofSize: 32), .foregroundColor: gold])
            return try XCTUnwrap(context.makeImage())
        }
        let timer = Recognition.hudRegions[0]
        let score = Recognition.hudRegions[1]
        let clock = try crop(timer, text: "02:56")
        let blank = try crop(score, text: "", dim: true)
        XCTAssertNil(try Recognition.coloredHUD(timer: clock, score: blank))
        guard case .gameplay? = try Recognition.coloredHUD(timer: clock, score: crop(score, text: "Gold 101 cache 86")) else {
            return XCTFail("Read the clock and two counters over a bright effect")
        }
        let dark = try crop(timer, text: "", dim: true)
        guard case .obscured? = try Recognition.coloredHUD(timer: dark, score: blank),
              case .menu? = try Recognition.coloredHUD(timer: dark, score: crop(score, text: "Check for Updates")),
              case .menu? = try Recognition.coloredHUD(timer: crop(timer, text: "Collection Drop Tables"), score: blank)
        else { return XCTFail("Distinguish a dimmed HUD from the game menus") }
        XCTAssertTrue(Recognition.hasGameplayScore("Kills 415 : Sees cache 86"))
    }

    func testGameplayHUDTextWithOCRArtifacts() throws {
        try Assertions.checkGameplayText()
    }

    private func frame(_ labels: [(String, CGPoint)]) throws -> GameFrame {
        let height = Int(GameFrame.scale.height)
        let context = try XCTUnwrap(CGContext(data: nil, width: Int(GameFrame.scale.width), height: height,
                                             bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 0.05, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: height))
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: height - 1, width: context.width, height: 1))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for (text, point) in labels {
            (text as NSString).draw(at: CGPoint(x: point.x, y: CGFloat(height) - (point.y - GameFrame.chrome) - 48),
                                   withAttributes: [.font: NSFont.systemFont(ofSize: 40), .foregroundColor: NSColor.white])
        }
        return GameFrame(try XCTUnwrap(context.makeImage()))
    }

    func testAmuletDialogReadsBothWrappedNamesWithoutIconText() throws {
        let image = try frame([
            ("Icon", CGPoint(x: 1270, y: 1115)), ("Icon", CGPoint(x: 1990, y: 1115)),
            ("Pristine Enchanted South", CGPoint(x: 1060, y: 1170)),
            ("Seas Kelp", CGPoint(x: 1200, y: 1225)),
            ("Charm of the Fated Hour", CGPoint(x: 1790, y: 1170)),
            ("Redemption", CGPoint(x: 1900, y: 1225)),
            ("Cancel", CGPoint(x: 1380, y: 1620)), ("Confirm", CGPoint(x: 1800, y: 1620))
        ])
        let dialog = try XCTUnwrap(Recognition.amuletDialog(image))
        let pick = Offer(id: 2, name: "Charm of the Fated Hour: Redemption", rarity: .legendary, rank: 1,
                         isAmulet: true, replaces: "Pristine Enchanted South Seas Kelp", replacesRank: 1)
        XCTAssertTrue(dialog.matches(pick), "Read \(dialog.worn) and \(dialog.replacement)")
    }

    func testHighContrastHUDRequiresGameplayEvidenceAndKeepsRewardPriority() throws {
        let timer = ("02:58", CGPoint(x: 1580, y: 145))
        let score = ("Kills 456 Gold 190 cache 45", CGPoint(x: 2500, y: 145))
        let boss = ("boss in 00:12", CGPoint(x: 1515, y: 215))
        for labels in [[], [timer]] as [[(String, CGPoint)]] {
            guard case .unknown = try Recognition.gameplay(frame(labels), highContrast: true) else {
                return XCTFail("A blank screen or timer alone must not enable movement")
            }
        }
        guard case .gameplay = try Recognition.gameplay(frame([boss]), highContrast: true) else {
            return XCTFail("The contrast retry should read a complete boss countdown")
        }
        guard case .gameplay = try Recognition.screen(frame([boss])) else {
            return XCTFail("A white countdown should fall back to ordinary OCR")
        }
        let banner = ("Its lair yields treasure and its strength", CGPoint(x: 1200, y: 600))
        guard case .gameplay = try Recognition.screen(frame([boss, banner])) else {
            return XCTFail("Guardian notifications must not open a Treasure dialog")
        }
        let gameplay = try frame([timer, score])
        guard case .gameplay = try Recognition.gameplay(gameplay, highContrast: true) else {
            return XCTFail("The contrast retry should corroborate the timer with the score")
        }
        let reward = try frame([timer, boss, ("Level Up", CGPoint(x: 1450, y: 410))])
        guard case .reward(.spell, _) = try Recognition.screen(reward) else {
            return XCTFail("A reward must take precedence over its background HUD")
        }
    }

    func testItemLoadoutMigrationAndPersistence() throws {
        try Assertions.checkItemLoadouts()
    }

    func testIndependentSetsMigratePersistAndSurviveClearingScans() throws {
        let original = Data("""
        {"hero":"Mage","mode":"\(MovementMode.standing.rawValue)","spells":[],"items":[],
         "favorites":{"Mage":["Mage/frostbolt"],"Warrior":["Warrior/charge"]},
         "rankedItems":{"Mage":["Rings/2","Rings/1"]}}
        """.utf8)
        var library = try JSONDecoder().decode(Library.self, from: original)
        let frostbolt = CatalogEntry(id: "Mage/frostbolt", name: "Frostbolt", group: "Mage", details: [])
        let ring = CatalogEntry(id: "Rings/1", name: "Ring One", group: "Rings", details: [])
        let backup = CatalogEntry(id: "Rings/2", name: "Ring Two", group: "Rings", details: [])
        library.spells = [frostbolt]
        library.items = [ring, backup]
        XCTAssertEqual(library.activeSkillSet, .one)
        XCTAssertEqual(library.activeItemSet, .one)
        XCTAssertEqual(library.spellNames(for: .mage), ["frostbolt"])
        XCTAssertEqual(library.favoriteItems(for: .mage).map(\.id), [backup.id, ring.id])

        library.activeSkillSet = .two
        XCTAssertTrue(library.selectedSpells(for: .mage).isEmpty)
        library.setSpells([frostbolt.id], for: .mage)
        XCTAssertEqual(library.activeItemSet, .one)
        library.activeItemSet = .three
        XCTAssertTrue(library.favoriteItems(for: .mage).isEmpty)
        library.toggleItem(ring, for: .mage)
        library.hero = .warrior
        XCTAssertEqual(library.activeSkillSet, .one)
        library.activeItemSet = .two

        library.clearScannedData()
        let saved = try JSONEncoder().encode(library)
        library = try JSONDecoder().decode(Library.self, from: saved)
        XCTAssertTrue(library.spells.isEmpty)
        XCTAssertTrue(library.items.isEmpty)
        XCTAssertEqual(library.activeItemSet, .two)
        library.hero = .mage
        XCTAssertEqual(library.activeSkillSet, .two)
        XCTAssertEqual(library.activeItemSet, .three)
        XCTAssertTrue(library.spellNames(for: .mage).isEmpty)
        library.spells = [frostbolt]
        library.reconcileSpells(in: ["Mage"])
        library.items = [ring, backup]
        XCTAssertEqual(library.spellNames(for: .mage), ["frostbolt"])
        XCTAssertEqual(library.favoriteItems(for: .mage).map(\.id), [ring.id])
        library.activeItemSet = .one
        XCTAssertEqual(library.favoriteItems(for: .mage).map(\.id), [backup.id, ring.id])
        XCTAssertEqual(library.selectedSpells(for: .warrior), ["Warrior/charge"])
    }

    func testGameplayTimeoutUsesElapsedTimeAndResetsAfterRecognition() {
        var timeout = GameplayTimeout()
        let start = ContinuousClock.now
        XCTAssertFalse(timeout.expired(at: start, after: .seconds(15)))
        for milliseconds in [160, 800, 5_000, 14_999] {
            XCTAssertFalse(timeout.expired(at: start + .milliseconds(milliseconds), after: .seconds(15)))
        }
        XCTAssertTrue(timeout.expired(at: start + .seconds(15), after: .seconds(15)))
        timeout = GameplayTimeout()
        XCTAssertFalse(timeout.expired(at: start + .seconds(20), after: .seconds(15)))
        XCTAssertFalse(timeout.expired(at: start + .seconds(34), after: .seconds(15)))
        XCTAssertTrue(timeout.expired(at: start + .seconds(35), after: .seconds(15)))
    }

    func testEmptyItemSlotPreference() throws {
        try Assertions.checkNewItemPriority()
    }

    func testLegendaryAmuletReplacementRules() throws {
        try Assertions.checkLegendaryAmulets()
    }

    func testLogAppendAndRotation() throws {
        try Assertions.checkLog()
    }
}
