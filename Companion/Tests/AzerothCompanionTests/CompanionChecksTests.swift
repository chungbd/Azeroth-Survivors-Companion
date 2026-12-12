import AppKit
import XCTest
@testable import AzerothCompanion

final class CompanionChecksTests: XCTestCase {
    func testCircleTracksMotionAndRecoversFromObstacles() throws {
        try Assertions.checkCircle()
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

    func testGameplayHUDTextWithOCRArtifacts() throws {
        try Assertions.checkGameplayText()
    }

    func testHighContrastHUDRequiresGameplayEvidenceAndKeepsRewardPriority() throws {
        let height = Int(GameFrame.scale.height)
        let context = try XCTUnwrap(CGContext(data: nil, width: Int(GameFrame.scale.width), height: height,
                                             bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        func frame(_ labels: [(String, CGPoint)]) throws -> GameFrame {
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
