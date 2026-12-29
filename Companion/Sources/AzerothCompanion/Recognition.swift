import AppKit
import ImageIO
import Vision

struct TextLine {
    let text: String
    let center: CGPoint
}

// Coordinates refer to the content in the supplied 3360×2100 reference captures.
struct GameFrame {
    static let scale = CGSize(width: 3360, height: 1974)
    static let chrome = 126.0
    let image: CGImage
    let top: Int

    init(_ image: CGImage) {
        self.image = image
        top = Self.contentTop(image)
    }

    static func load(_ url: URL) throws -> GameFrame {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw CompanionError.message("Could not open the screenshot.")
        }
        return GameFrame(image)
    }

    static func contentTop(_ image: CGImage) -> Int {
        let height = min(image.height, max(1, Int(Double(image.height) * 0.11)))
        guard let strip = image.cropping(to: CGRect(x: image.width / 2, y: 0, width: 1, height: height)),
              let context = CGContext(data: nil, width: 1, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 1, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return 0 }
        context.draw(strip, in: CGRect(x: 0, y: 0, width: 1, height: height))
        // A vertical spell effect inside the game can cross the center column.
        // A light title bar must also span most of the window at the same height.
        var whiteRun = 0
        for y in 0..<height {
            if pixels[y] >= 236 {
                whiteRun += 1
            } else {
                if whiteRun >= max(4, image.height / 160), pixels[y] < 175,
                   let row = image.cropping(to: CGRect(x: 0, y: y - whiteRun / 2, width: image.width, height: 1)),
                   let sample = CGContext(data: nil, width: 9, height: 1, bitsPerComponent: 8, bytesPerRow: 9,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
                   let values = sample.data?.assumingMemoryBound(to: UInt8.self) {
                    sample.draw(row, in: CGRect(x: 0, y: 0, width: 9, height: 1))
                    if (0..<9).filter({ values[$0] > 215 }).count >= 6 { return y }
                }
                whiteRun = 0
            }
        }
        guard let strip = image.cropping(to: CGRect(x: image.width / 6, y: 0, width: image.width * 2 / 3, height: height)),
              let context = CGContext(data: nil, width: 5, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 5, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let samples = context.data?.assumingMemoryBound(to: UInt8.self) else { return 0 }
        context.interpolationQuality = .none
        context.draw(strip, in: CGRect(x: 0, y: 0, width: 5, height: height))
        let initial = Int(samples[2])
        guard initial < 85 else { return 0 }
        let minimum = max(5, image.height / 110)
        for y in 0..<min(height, image.height / 17) {
            let row = (0..<5).map { Int(samples[y * 5 + $0]) }
            if row.contains(where: { abs($0 - initial) > 5 }) {
                return y >= minimum ? y : 0
            }
        }
        return 0
    }

    func pixel(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x / Self.scale.width * CGFloat(image.width),
                y: CGFloat(top) + (point.y - Self.chrome) / Self.scale.height * CGFloat(image.height - top))
    }

    func sourceRect(_ rect: CGRect) -> CGRect {
        let first = pixel(rect.origin)
        let last = pixel(CGPoint(x: rect.maxX, y: rect.maxY))
        return CGRect(x: first.x, y: first.y, width: last.x - first.x, height: last.y - first.y)
            .integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }

    func crop(_ rect: CGRect) -> CGImage? {
        let source = sourceRect(rect)
        guard !source.isEmpty else { return nil }
        return image.cropping(to: source)
    }

    func lines(_ rect: CGRect, fast: Bool = false, singleLine: Bool = false, highContrast: Bool = false) throws -> [TextLine] {
        guard var crop = crop(rect) else { return [] }
        if highContrast { crop = try Self.enhanced(crop) }
        return try Self.lines(in: crop, rect: rect, fast: fast, singleLine: singleLine)
    }

    static func lines(in crop: CGImage, rect: CGRect, fast: Bool = false, singleLine: Bool = false) throws -> [TextLine] {
        if let executable = Self.tesseract {
            return try Self.readWithTesseract(crop, rect: rect, executable: executable, singleLine: singleLine)
        }
        return try visionLines(in: crop, rect: rect, fast: fast)
    }

    static func visionLines(in crop: CGImage, rect: CGRect, fast: Bool) throws -> [TextLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = fast ? .fast : .accurate
        request.recognitionLanguages = ["en-US"]
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: crop).perform([request])
        return (request.results ?? []).compactMap { result in
            guard let text = result.topCandidates(1).first?.string else { return nil }
            return TextLine(text: text, center: CGPoint(
                x: rect.minX + result.boundingBox.midX * rect.width,
                y: rect.minY + (1 - result.boundingBox.midY) * rect.height
            ))
        }.sorted { $0.center.y < $1.center.y }
    }

    static func enhanced(_ crop: CGImage) throws -> CGImage {
        guard let context = CGContext(data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8,
                                      bytesPerRow: crop.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else {
            throw CompanionError.message("Could not enhance the game image for recognition.")
        }
        context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        // Dark text on a light background gives OCR another view of the outlined HUD text.
        for index in 0..<(context.bytesPerRow * context.height) {
            pixels[index] = UInt8(clamping: 382 - 2 * Int(pixels[index]))
        }
        guard let image = context.makeImage() else {
            throw CompanionError.message("Could not enhance the game image for recognition.")
        }
        return image
    }

    private static let tesseract = ["/opt/homebrew/bin/tesseract", "/usr/local/bin/tesseract"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }

    private static func readWithTesseract(_ image: CGImage, rect: CGRect, executable: String, singleLine: Bool) throws -> [TextLine] {
        guard let data = png(image) else { return [] }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = ["stdin", "stdout", "-l", "eng", "--psm", singleLine ? "7" : "11", "tsv"]
        task.environment = ProcessInfo.processInfo.environment.merging(["OMP_THREAD_LIMIT": "1"]) { _, value in value }
        let input = Pipe()
        let output = Pipe()
        task.standardInput = input
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        try task.run()
        try input.fileHandleForWriting.write(contentsOf: data)
        try input.fileHandleForWriting.close()
        let result = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else {
            throw CompanionError.message("Tesseract could not read the game window. Check that its English language data is installed.")
        }
        var lines: [String: [(CGRect, String)]] = [:]
        for row in String(decoding: result, as: UTF8.self).split(separator: "\n").dropFirst() {
            let fields = row.split(separator: "\t", maxSplits: 11, omittingEmptySubsequences: false)
            guard fields.count == 12, fields[0] == "5", !fields[11].isEmpty,
                  let x = Double(fields[6]), let y = Double(fields[7]), let w = Double(fields[8]), let h = Double(fields[9]) else { continue }
            let key = fields[1...4].joined(separator: ".")
            lines[key, default: []].append((CGRect(x: x, y: y, width: w, height: h), String(fields[11])))
        }
        return lines.values.compactMap { words in
            guard let first = words.first else { return nil }
            let bounds = words.dropFirst().reduce(first.0) { $0.union($1.0) }
            return TextLine(text: words.sorted { $0.0.minX < $1.0.minX }.map { $0.1 }.joined(separator: " "),
                            center: CGPoint(x: rect.minX + rect.width * bounds.midX / CGFloat(image.width),
                                            y: rect.minY + rect.height * bounds.midY / CGFloat(image.height)))
        }.sorted { $0.center.y < $1.center.y }
    }

}

func png(_ image: CGImage?) -> Data? {
    guard let image else { return nil }
    let data = NSMutableData()
    guard let writer = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(writer, image, nil)
    return CGImageDestinationFinalize(writer) ? data as Data : nil
}

enum GameScreen {
    case reward(RewardKind, String), gameplay, menu, obscured(String), unknown(String)
}

struct AmuletDialog {
    static let cancelButton = CGRect(x: 1295, y: 1606, width: 370, height: 100)
    static let confirmButton = CGRect(x: 1702, y: 1606, width: 370, height: 100)
    let worn: String
    let replacement: String

    func matches(_ offer: Offer) -> Bool {
        func matchesCard(_ text: String, _ name: String?, _ rank: Int?) -> Bool {
            guard let name, let rank, !nameKey(name).isEmpty else { return false }
            let label = nameKey(text)
            return (rank == 1 && label == nameKey(name)) || label == nameKey(name) + "rank\(rank)"
        }
        return offer.canReplaceAmulet && matchesCard(worn, offer.replaces, offer.replacesRank)
            && matchesCard(replacement, offer.name, offer.rank)
    }
}

enum Recognition {
    static let cardCenters = [958.0, 1680.0, 2402.0]

    static func treasureSlot(at point: CGPoint) -> Int? {
        guard (673...1715).contains(point.y) else { return nil }
        return cardCenters.firstIndex { abs(point.x - $0) <= 316 }.map { $0 + 1 }
    }
    static let rewardHeading = CGRect(x: 1140, y: 342, width: 1065, height: 360)

    static func amuletDialog(_ frame: GameFrame) throws -> AmuletDialog? {
        func text(_ region: CGRect) throws -> String {
            try frame.lines(region).map(\.text).joined(separator: " ")
        }
        let cancel = try text(AmuletDialog.cancelButton)
        guard nameKey(cancel).contains("cancel"),
              nameKey(try text(AmuletDialog.confirmButton)).contains("confirm") else {
            return nil
        }
        // Keep the icon borders above the name out of OCR and include both title lines.
        let worn = try text(CGRect(x: 1010, y: 1165, width: 610, height: 131))
        let replacement = try text(CGRect(x: 1750, y: 1165, width: 610, height: 131))
        return AmuletDialog(worn: worn, replacement: replacement)
    }
    static let hudRegions = [CGRect(x: 1460, y: 137, width: 460, height: 149),
                             CGRect(x: 2500, y: 141, width: 490, height: 76)]
    // The portrait is anchored to the left and scales with the content height.
    // Convert its X coordinates back into the width-relative GameFrame system.
    static func healthRegion(in frame: GameFrame) -> CGRect {
        let scaleX = CGFloat(frame.image.width) / GameFrame.scale.width
        let scaleY = CGFloat(frame.image.height - frame.top) / GameFrame.scale.height
        let ratio = scaleY / scaleX
        return CGRect(x: 198 * ratio, y: 234, width: 250 * ratio, height: 5)
    }
    static let characterHeading = CGRect(x: 125, y: 1150, width: 890, height: 158)
    static let minimap = CGRect(x: 3045, y: 207, width: 262, height: 262)
    private static let rarityBand = 965.0...1165.0

    static func playerHealthPercent(_ frame: GameFrame) -> Int? {
        // Sample one column per percentage point across the player portrait's health bar.
        guard let strip = frame.crop(healthRegion(in: frame)) else { return nil }
        return healthPercent(in: strip)
    }

    static func healthPercent(in strip: CGImage) -> Int? {
        guard let context = CGContext(data: nil, width: 100, height: 5, bitsPerComponent: 8,
                                      bytesPerRow: 400, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.interpolationQuality = .none
        context.draw(strip, in: CGRect(x: 0, y: 0, width: 100, height: 5))
        // The white Health label and its black outline can cover the bar.
        // Sample five rows so strokes that cover only part of a column leave
        // evidence of the underlying fill.
        enum Sample { case green, text, gray, dark }
        var samples: [Sample] = []
        for column in 0..<100 {
            var greens = 0
            var background = Sample.dark
            for row in 0..<5 {
                let pixel = pixels.advanced(by: row * 400 + column * 4)
                let (r, g, b) = (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
                if g >= 32 && g - max(r, b) >= 25 {
                    greens += 1
                } else if max(r, g, b) > 135 {
                    guard max(r, g, b) - min(r, g, b) <= 30 else { return nil }
                    background = .text
                } else if background == .dark, min(r, g, b) >= 80, max(r, g, b) - min(r, g, b) <= 8 {
                    background = .gray
                }
            }
            samples.append(greens >= 2 ? .green : background)
        }
        // Allow the left bevel. Never credit hidden columns beyond visible fill.
        guard let first = samples.firstIndex(of: .green), first < 3,
              let last = samples.lastIndex(of: .green) else { return nil }
        let fill = samples[first...last]
        let strokes = samples.split { $0 != .text }
        if strokes.isEmpty {
            guard fill.allSatisfy({ $0 == .green }) else { return nil }
        } else {
            // Require separated lettering inside the bar to reject flashes.
            guard strokes.count >= 4, strokes.allSatisfy({
                $0.startIndex >= 4 && $0.endIndex <= 96 && $0.count <= 12
            }) else { return nil }
            // Outlined letters can hide seven columns. Thin strokes can
            // appear gray after downsampling, including at the gap edges.
            for gap in fill.split(whereSeparator: { $0 == .green || $0 == .text }) {
                let nearby = max(0, gap.startIndex - 2)..<min(samples.count, gap.endIndex + 2)
                guard gap.count <= 7, samples[nearby].contains(where: { $0 == .text || $0 == .gray })
                else { return nil }
            }
        }
        return last + 1
    }

    static func screen(_ frame: GameFrame) throws -> GameScreen {
        try screenWithDiagnostics(frame).screen
    }

    static func screenWithDiagnostics(_ frame: GameFrame, countdown: (Int) -> Void = { _ in }) throws -> (screen: GameScreen, retried: Bool) {
        let lines = try frame.lines(rewardHeading).map { nameKey($0.text) }
        if let reward = rewardScreen(lines) {
            if case .reward(.spell, _) = reward {
                let badge = try frame.lines(CGRect(x: 1525, y: 245, width: 310, height: 177))
                let level = badge.map { nameKey($0.text) }.first { $0.wholeMatch(of: /level\d+/) != nil } ?? "Level Up"
                return (.reward(.spell, level), false)
            }
            return (reward, false)
        }
        if let timer = frame.crop(hudRegions[0]), let score = frame.crop(hudRegions[1]),
           let screen = try coloredHUD(timer: timer, score: score, countdown: countdown) {
            return (screen, false)
        }
        let result = try gameplay(frame, highContrast: false, countdown: countdown)
        if case .unknown = result {
            if let retry = try? gameplay(frame, highContrast: true, countdown: countdown), case .gameplay = retry { return (retry, true) }
            return (result, true)
        }
        return (result, false)
    }

    private static func rewardScreen(_ lines: [String]) -> GameScreen? {
        let key = lines.joined()
        if key.contains("chooseaspell") || key.contains("levelup") { return .reward(.spell, "Level Up") }
        if key.contains("itshoard") || key.contains("lairyieldsjewelry") { return .reward(.item, "Guardian hoard") }
        // Guardian notifications during gameplay also say "its lair yields treasure".
        if key.contains("choosearing") || key.contains("chooseanamulet") || lines.contains("treasure") ||
            key.contains("aringatrinketoranamulet") {
            return .reward(.item, key.contains("battleground") ? "Battleground cache" : "Treasure")
        }
        return nil
    }

    static func combatFrame(_ frame: GameFrame, at time: ContinuousClock.Instant, retryHUD: Bool = true) -> CombatFrame {
        let health = playerHealthPercent(frame)
        guard let header = frame.crop(rewardHeading), let timer = frame.crop(hudRegions[0]),
              let score = frame.crop(hudRegions[1]) else { return CombatFrame(time: time) }
        do {
            let clock = try hudText(timer, in: hudRegions[0], fast: true)
            let counters = try hudText(score, in: hudRegions[1], fast: true)
            if clock.dim && counters.dim { return CombatFrame(time: time, blocker: "hud_dimmed") }
            let headings = try GameFrame.visionLines(in: header, rect: rewardHeading, fast: true).map { nameKey($0.text) }
            let title = headings.joined()
            let center = nameKey(clock.lines.map(\.text).joined())
            let labels = counters.lines.sorted { $0.center.x < $1.center.x }.map(\.text).joined(separator: " ")
            let blocker: String?
            if rewardScreen(headings) != nil { blocker = "reward_visible" }
            else if title.contains("gamepaused") || headings.contains("paused") { blocker = "game_paused" }
            else if headings.contains("defeat") || headings.contains("victory") { blocker = "end_screen" }
            else if center.contains("collection") && center.contains("droptables") ||
                nameKey(labels).contains("checkforupdates") { blocker = "game_menu" }
            else { blocker = nil }
            guard blocker == nil else { return CombatFrame(time: time, blocker: blocker) }
            var elapsed = clock.lines.filter { $0.center.y < 215 }.map(\.text)
            var bossLines = clock.lines.filter { $0.center.y >= 210 }.map(\.text)
            // The mask can drop thin timer strokes over bright terrain. Read the
            // narrow original crop before treating the timer as missing.
            if retryHUD, elapsedSeconds(elapsed) == nil && !bossLines.contains(where: { bossSeconds($0) != nil }),
               let original = frame.crop(CGRect(x: 1510, y: 137, width: 342, height: 78)) {
                elapsed += try GameFrame.visionLines(in: original, rect: hudRegions[0], fast: true).map(\.text)
            }
            if retryHUD, !bossLines.contains(where: { hasBossCountdown($0, elapsed: elapsed) }),
               health != nil || !bossLines.isEmpty || elapsedSeconds(elapsed) != nil {
                let region = CGRect(x: 1460, y: 210, width: 440, height: 76)
                if let original = frame.crop(region) {
                    bossLines += try GameFrame.visionLines(in: original, rect: region, fast: true).map(\.text)
                }
            }
            let countdown = bossLines.contains { hasBossCountdown($0, elapsed: elapsed) }
            var scoreVisible = hasGameplayScore(labels)
            if retryHUD, !countdown, !scoreVisible {
                let region = CGRect(x: 2628, y: 141, width: 362, height: 76)
                if let original = frame.crop(region) {
                    let alternate = try GameFrame.visionLines(in: original, rect: region, fast: true)
                    scoreVisible = hasGameplayScore(alternate.map(\.text).joined(separator: " "))
                }
            }
            let seconds = elapsedSeconds(elapsed)
            return CombatFrame(time: time, blocker: blocker, health: health, elapsed: seconds,
                               score: scoreVisible, countdown: countdown,
                               map: MapImage(frame.crop(minimap)), scene: CombatScene.read(frame))
        } catch {
            return CombatFrame(time: time)
        }
    }

    // Isolate the game's gold digits and beige labels from terrain, shadows and spell effects.
    // Fall back to the ordinary OCR passes when the palette or layout is different.
    private static func hudText(_ image: CGImage, in rect: CGRect, fast: Bool = false) throws -> (lines: [TextLine], dim: Bool) {
        let width = image.width, height = image.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return ([], false) }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var ink = 0
        var peak = 0
        var brightCountdownPixels = 0
        // A level badge can cover the countdown and a damage meter can overlap Kills.
        // Check the elapsed clock and the right side of the score for dimming.
        let timer = rect == hudRegions[0]
        let count = width * height
        for index in 0..<count {
            let p = pixels.advanced(by: index * 4)
            let r = Int(p[0]), g = Int(p[1]), b = Int(p[2])
            if timer ? index < count / 2 : index % width >= width / 3 {
                peak = max(peak, r, g, b)
            } else if timer, max(r, g, b) >= 120 {
                brightCountdownPixels += 1
            }
            // Include the sRGB text cores (#f1d37a, #b6aa86) as well as the older palette.
            let gold = abs(r - 244) < 15 && abs(g - 210) < 14 && abs(b - 115) < 17
            // Thin countdown strokes blend into green scenery at the edges.
            let beige = abs(r - 182) <= 16 && abs(g - 170) <= 12 && abs(b - 134) <= 16 && g - b >= 22
            if gold || beige { ink += 1 }
            let value: UInt8 = gold || beige ? 0 : 255
            p[0] = value
            p[1] = value
            p[2] = value
        }
        guard ink > count / 500, let mask = context.makeImage() else {
            // A bright countdown in another palette still needs ordinary OCR.
            let dim = peak < 120 && brightCountdownPixels < count / 1000
            if fast && !dim { return (try GameFrame.visionLines(in: image, rect: rect, fast: true), false) }
            return ([], dim)
        }
        if fast {
            let lines = try GameFrame.visionLines(in: mask, rect: rect, fast: true)
            return (lines, peak < 120 && brightCountdownPixels < count / 1000)
        }
        return (try GameFrame.lines(in: mask, rect: rect), peak < 120)
    }

    static func coloredHUD(timer: CGImage, score: CGImage, countdown: (Int) -> Void = { _ in }) throws -> GameScreen? {
        let center = try hudText(timer, in: hudRegions[0])
        let text = nameKey(center.lines.map(\.text).joined())
        if text.contains("collection") && text.contains("droptables") { return .menu }
        let elapsed = center.lines.filter { $0.center.y < 215 }.map(\.text)
        if let seconds = center.lines.filter({ $0.center.y >= 210 }).compactMap({ bossSeconds($0.text) }).first {
            countdown(seconds)
            return .gameplay
        }
        if center.lines.contains(where: { $0.center.y >= 210 && hasBossCountdown($0.text, elapsed: elapsed) }) {
            return .gameplay
        }
        let counters = try hudText(score, in: hudRegions[1])
        let labels = counters.lines.sorted { $0.center.x < $1.center.x }.map(\.text).joined(separator: " ")
        if nameKey(labels).contains("checkforupdates") { return .menu }
        if counters.dim && center.dim {
            return .obscured("The gameplay HUD is dimmed.")
        }
        if hasElapsedTime(elapsed), hasGameplayScore(labels) { return .gameplay }
        return nil
    }

    static func gameplay(_ frame: GameFrame, highContrast: Bool, countdown onTimer: (Int) -> Void = { _ in }) throws -> GameScreen {
        let play = try frame.lines(CGRect(x: 1510, y: 137, width: 342, height: 143), highContrast: highContrast)
        let bossLines = play.filter { $0.center.y >= 210 }.map(\.text)
        let elapsedLines = play.filter { $0.center.y < 215 }.map(\.text)
        if let seconds = bossLines.compactMap(bossSeconds).first { onTimer(seconds); return .gameplay }
        if bossLines.contains(where: { hasBossCountdown($0, elapsed: elapsedLines) }) { return .gameplay }
        let bossLabelVisible = bossLines.contains { $0.firstMatch(of: /(?i)\b(?:next\s*)?[bd]oss\s*in\b/) != nil }
        if !hasElapsedTime(elapsedLines, bossLabelVisible: bossLabelVisible) {
            if !play.isEmpty {
                let countdown = try frame.lines(CGRect(x: 1460, y: 210, width: 440, height: 76), singleLine: true, highContrast: highContrast)
                if let seconds = countdown.compactMap({ bossSeconds($0.text) }).first { onTimer(seconds); return .gameplay }
                if countdown.contains(where: { hasBossCountdown($0.text) }) { return .gameplay }
            }
            let timer = try frame.lines(CGRect(x: 1510, y: 137, width: 342, height: 78), singleLine: true, highContrast: highContrast).map(\.text)
            guard hasElapsedTime(timer, bossLabelVisible: bossLabelVisible) else {
                let hud = play.map(\.text).joined(separator: " | ")
                return .unknown("Elapsed timer unreadable and no boss countdown verified. HUD: \(hud.nonempty ?? "(empty)")")
            }
        }

        // The damage meter can cover Kills and add a second row of unrelated text.
        // Read Gold and Cache alone first, then retry with all three counters.
        let scoreRegion = hudRegions[1]
        let goldAndCache = CGRect(x: 2628, y: 141, width: 362, height: 76)
        let score = try frame.lines(goldAndCache, singleLine: true, highContrast: highContrast).map(\.text).joined(separator: " ")
        if hasGameplayScore(score) { return .gameplay }
        let retry = try frame.lines(scoreRegion, highContrast: highContrast).map(\.text).joined(separator: " ")
        if hasGameplayScore(retry) { return .gameplay }
        return .unknown("Timer visible, but boss countdown and score unreadable. Score: \(retry.nonempty ?? score.nonempty ?? "(empty)")")
    }

    // Cropped digits can identify gameplay but must never authorize a new hunt.
    static func bossSeconds(_ text: String) -> Int? {
        guard let match = text.firstMatch(of: /(?i)\b(?:next\s*)?[bd]oss[,.]?\s*in[,.]?\s*(\d{1,2})\s*:\s*([0-5]\d)\b/),
              let minutes = Int(match.1), let seconds = Int(match.2) else { return nil }
        return minutes * 60 + seconds
    }

    static func hasBossCountdown(_ text: String, elapsed: [String] = []) -> Bool {
        if bossSeconds(text) != nil {
            return true
        }
        // A cropped final digit needs a second, complete clock above the countdown.
        guard text.firstMatch(of: /(?i)\bnext\s*boss[,.]?\s*in[,.]?\s*\d{1,2}\s*:\s*[0-5]\b/) != nil else {
            return false
        }
        return hasElapsedTime(elapsed.map { $0.replacingOccurrences(of: "O", with: "0") })
    }

    static func hasElapsedTime(_ lines: [String], bossLabelVisible: Bool = false) -> Bool {
        if elapsedSeconds(lines) != nil { return true }
        return bossLabelVisible && lines.contains { $0.firstMatch(of: /\b\d{1,2}:[0-5]\b/) != nil }
    }

    private static func elapsedSeconds(_ lines: [String]) -> Int? {
        let joined = lines.joined().filter { !$0.isWhitespace && $0 != "|" }
        for line in lines + [joined] {
            if let match = line.firstMatch(of: /\b(\d{1,2}):([0-5]\d)\b/),
               let minutes = Int(match.1), let seconds = Int(match.2) { return minutes * 60 + seconds }
        }
        return nil
    }

    static func hasGameplayScore(_ text: String) -> Bool {
        let score = nameKey(text)
            .replacingOccurrences(of: "killsogold", with: "kills0gold")
            .replacingOccurrences(of: "goldocache", with: "gold0cache")
        // Two readable counters corroborate the timer, even if one counter was misread.
        return score.firstMatch(of: /(?:kills|kilis|ills)\d+gold(?:\d+|[a-z]{0,3}cache\d+)/) != nil ||
            score.firstMatch(of: /gold\d+ca[ct]he\d+/) != nil ||
            score.firstMatch(of: /(?:kills|kilis)\d+[a-z]{0,12}cache\d+/) != nil
    }

    static func character(_ frame: GameFrame) throws -> HeroClass? {
        try characterWithDiagnostics(frame).hero
    }

    static func characterWithDiagnostics(_ frame: GameFrame) throws -> (visible: Bool, hero: HeroClass?) {
        let pool = try frame.lines(CGRect(x: 110, y: 1330, width: 945, height: 300))
        guard pool.contains(where: { nameKey($0.text).contains("spellpool") }) else { return (false, nil) }
        let heading = try frame.lines(characterHeading)
        return (true, HeroClass.allCases.first { hero in heading.contains { nameKey($0.text) == nameKey(hero.rawValue) } })
    }

    static func spellTooltip(_ frame: GameFrame, at icon: CGPoint) throws -> [String] {
        // The character menu opens spell tooltips up and to the right of the hovered icon.
        let search = CGRect(x: icon.x + 8, y: icon.y - 560, width: 78, height: 580)
        guard let pixels = frame.crop(search),
              let context = CGContext(data: nil, width: pixels.width, height: pixels.height, bitsPerComponent: 8,
                                      bytesPerRow: pixels.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return [] }
        context.draw(pixels, in: CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height))

        let yScale = search.height / CGFloat(pixels.height)
        var longest = 0
        var edge: CGRect?
        for x in 0..<pixels.width {
            var start = 0
            for y in 0..<pixels.height {
                let index = (y * pixels.width + x) * 4
                let red = Int(data[index])
                let green = Int(data[index + 1])
                let blue = Int(data[index + 2])
                let low = min(red, green, blue)
                let high = max(red, green, blue)
                if y < pixels.height - 1, low >= 55, high - low <= 25 { continue }

                let length = y - start
                let bottom = search.minY + CGFloat(y) * yScale
                if length > longest, CGFloat(length) * yScale >= 62, abs(bottom - icon.y) < 64 {
                    longest = length
                    edge = CGRect(x: search.minX + CGFloat(x) * search.width / CGFloat(pixels.width) + 13,
                                  y: search.minY + CGFloat(start) * yScale + 8,
                                  width: 612, height: CGFloat(length) * yScale - 14)
                }
                start = y + 1
            }
        }
        guard let edge else { return [] }
        return try frame.lines(edge).map(\.text)
    }

    static func isCodex(_ frame: GameFrame) throws -> Bool {
        let keys = try frame.lines(CGRect(x: 85, y: 410, width: 1400, height: 100)).map { nameKey($0.text) }
        guard keys.contains(where: { $0.contains("legendaryamulets") }) else { return false }
        let shared = try frame.lines(CGRect(x: 95, y: 1425, width: 580, height: 60))
        return shared.contains { nameKey($0.text).contains("offeredtoeveryhero") }
    }

    static func reward(_ frame: GameFrame, kind: RewardKind, heading: String) throws -> Reward {
        let offers = try cardCenters.indices.map { index in
            try readCard(id: index + 1, kind: kind) { region, singleLine, highContrast in
                try frame.lines(region, singleLine: singleLine, highContrast: highContrast)
            }
        }
        // Banish adds a row below spell cards, moving the reward controls down.
        let controlRegion = CGRect(x: 2020, y: 1735, width: 535, height: kind == .spell ? 265 : 149)
        var controls = try frame.lines(controlRegion)
        if kind == .item && !controls.contains(where: { $0.text.lowercased().contains("reroll") }) {
            controls += try frame.lines(controlRegion, singleLine: true)
        }
        let label = controls.map(\.text).joined(separator: " ").lowercased()
        var reroll = Reroll.unknown
        if label.contains("reroll") {
            if label.contains("gold") {
                reroll = .paid
            } else if let match = label.firstMatch(of: /reroll\s+(\d+)\b/), let count = Int(match.1) {
                reroll = .charges(count)
            } else if label.contains("free") {
                reroll = .charges(1)
            }
        } else if !label.isEmpty && !label.contains("roll") {
            reroll = .unavailable
        }
        return Reward(kind: kind, offers: offers, reroll: reroll, heading: heading)
    }

    static func readCard(id: Int, kind: RewardKind, read: (CGRect, Bool, Bool) throws -> [TextLine]) throws -> Offer {
        let center = cardCenters[id - 1]
        let region = CGRect(x: center - 316, y: 673, width: 632, height: 1042)
        var lines = try read(region, false, false)
        var offer = card(lines, id: id, kind: kind)
        if offer.rarity == nil, let labelIndex = lines.firstIndex(where: {
            rarityBand.contains($0.center.y) && abs($0.center.x - center) < 80 &&
                $0.text == $0.text.uppercased() && (3...9).contains(nameKey($0.text).count)
        }) {
            let label = lines[labelIndex]
            let labelRegion = CGRect(x: center - 180, y: label.center.y - 21, width: 360, height: 42)
            let text = try read(labelRegion, true, false).map(\.text).joined(separator: " ")
            lines[labelIndex] = TextLine(text: text, center: label.center)
            offer = card(lines, id: id, kind: kind)
        }
        if offer.name == nil, let retryLines = try? read(region, false, true) {
            let retry = card(retryLines, id: id, kind: kind)
            if retry.name != nil, offer.rarity == nil || offer.rarity == retry.rarity {
                lines = retryLines
                offer = retry
            }
        }
        // A long description stretches all three cards below the normal crop.
        // Read the bottom line alone, without the Banish control on shorter cards.
        if kind == .item, offer.name != nil, offer.replacementUnclear,
           !nameKey(offer.lines.suffix(3).joined()).contains("replaces") {
            let bottom = CGRect(x: center - 294, y: 1681, width: 588, height: 68)
            let extra = try read(bottom, true, false)
            let footer = nameKey(extra.map(\.text).joined())
            if footer.contains("upgradesaringyouwear") || footer.contains("upgradesatrinketyouwear") ||
                footer.contains("empowersyouramulet") || footer.contains("takesaringslot") ||
                footer.contains("takesatrinketslot") || footer.contains("takestheamuletslot") {
                offer = card(lines + extra, id: id, kind: kind)
            }
        }
        if offer.rank == nil, offer.name != nil {
            let badge = try read(CGRect(x: center + 132, y: 682, width: 185, height: 120), true, false)
            let key = nameKey(badge.map(\.text).joined(separator: " "))
            if key.hasPrefix("rank") { offer.rank = Int(key.dropFirst(4)) }
        }
        return offer
    }

    static func card(_ lines: [TextLine], id: Int, kind: RewardKind) -> Offer {
        var offer = Offer(id: id, lines: lines.map(\.text))
        guard let rarityIndex = lines.firstIndex(where: { line in
            rarityBand.contains(line.center.y) && Rarity.allCases.contains { nameKey(line.text) == nameKey($0.title) }
        }) else { return offer }
        offer.rarity = Rarity.allCases.first { nameKey($0.title) == nameKey(lines[rarityIndex].text) }

        let lowerLines = lines.dropFirst(rarityIndex + 1)
        let tag = lines.first { $0.center.y < 815 && nameKey($0.text).hasPrefix("rank") }
        if let tag, let match = tag.text.lowercased().firstMatch(of: /rank\s*(\d+)/) {
            offer.rank = Int(match.1)
        }
        if kind == .spell {
            let status = lowerLines.firstIndex {
                let key = nameKey($0.text)
                return key.hasPrefix("rank") || key == "newspell"
            }
            if let status {
                offer.name = lowerLines.prefix(upTo: status).map(\.text).joined(separator: " ").nonempty
                let rankLabel = lowerLines[status].text
                if nameKey(rankLabel) == "newspell" {
                    offer.isNewSpell = true
                    offer.rank = 1
                } else if offer.rank == nil {
                    let numbers = rankLabel.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
                    if (1...2).contains(numbers.count) { offer.rank = numbers.last }
                }
            }
        } else {
            let types = ["ring", "trinket", "amulet"]
            let status = lowerLines.lastIndex {
                $0.center.y < 1340 && types.contains(nameKey($0.text))
            }
            if let status {
                offer.name = lowerLines.prefix(upTo: status).map(\.text).joined(separator: " ").nonempty
                offer.isAmulet = nameKey(lowerLines[status].text) == "amulet"
            }
            let footer = nameKey(lowerLines.suffix(3).map(\.text).joined(separator: " "))
            let compares = lowerLines.firstIndex { nameKey($0.text).contains("lostifyoutakethisone") }
            let worn = lowerLines.firstIndex { nameKey($0.text) == "wornnow" }
            if compares != nil || worn != nil || footer.contains("replaces") {
                if let worn, let next = lowerLines.dropFirst(worn - lowerLines.startIndex + 1).first,
                   let text = next.text.nonempty, !nameKey(text).contains("lostifyou"), !text.contains("%") {
                    offer.replaces = text
                } else {
                    offer.replacementUnclear = true
                }
                if offer.rank == nil { offer.rank = 1 }
            } else if (footer.contains("takesa") && footer.contains("slot")) || footer.contains("takestheamuletslot") {
                offer.rank = offer.rank ?? 1
                offer.fillsEmptySlot = true
            } else if !footer.contains("upgrades") && !footer.contains("empowersyouramulet") {
                offer.replacementUnclear = true
            }
        }
        return offer
    }
}

extension String {
    var nonempty: String? {
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
