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
        var whiteRun = 0
        for y in 0..<height {
            if pixels[y] >= 236 {
                whiteRun += 1
            } else {
                if whiteRun >= max(4, image.height / 160), pixels[y] < 175 { return y }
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
        if highContrast {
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
            crop = image
        }
        if let executable = Self.tesseract {
            return try Self.readWithTesseract(crop, rect: rect, executable: executable, singleLine: singleLine)
        }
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
    case reward(RewardKind, String), gameplay, unknown(String)
}

enum Recognition {
    static let cardCenters = [958.0, 1680.0, 2402.0]
    static let minimap = CGRect(x: 3045, y: 207, width: 262, height: 262)
    private static let rarityBand = 965.0...1165.0

    static func playerHealthPercent(_ frame: GameFrame) -> Int? {
        // Sample one column per percentage point across the player portrait's health bar.
        guard let strip = frame.crop(CGRect(x: 198, y: 234, width: 250, height: 5)),
              let context = CGContext(data: nil, width: 100, height: 1, bitsPerComponent: 8,
                                      bytesPerRow: 400, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.interpolationQuality = .none
        context.draw(strip, in: CGRect(x: 0, y: 0, width: 100, height: 1))
        var filled = 0
        for column in 0..<100 {
            let pixel = pixels.advanced(by: column * 4)
            let (red, green, blue) = (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
            if green >= 45 && green - red >= 25 && green - blue >= 25 {
                // At smaller window sizes the dark left bevel covers the first few samples.
                guard filled == column || (filled == 0 && column < 3) else { return nil }
                filled = column + 1
            } else if max(red, green, blue) > 95 {
                return nil
            }
        }
        return filled > 0 ? filled : nil
    }

    static func screen(_ frame: GameFrame) throws -> GameScreen {
        let header = try frame.lines(CGRect(x: 1140, y: 342, width: 1065, height: 315))
            .map(\.text).joined(separator: " ")
        let key = nameKey(header)
        if key.contains("chooseaspell") || key.contains("levelup") {
            let badge = try frame.lines(CGRect(x: 1525, y: 245, width: 310, height: 177))
            let level = badge.map { nameKey($0.text) }.first { $0.wholeMatch(of: /level\d+/) != nil } ?? "Level Up"
            return .reward(.spell, level)
        }
        if key.contains("itshoard") || key.contains("lairyieldsjewelry") {
            return .reward(.item, "Guardian hoard")
        }
        if key.contains("choosearing") || key.contains("chooseanamulet") || key.contains("treasure") {
            return .reward(.item, key.contains("battleground") ? "Battleground cache" : "Treasure")
        }
        let result = try gameplay(frame, highContrast: false)
        if case .unknown = result, let retry = try? gameplay(frame, highContrast: true) {
            if case .gameplay = retry { return retry }
        }
        return result
    }

    static func gameplay(_ frame: GameFrame, highContrast: Bool) throws -> GameScreen {
        let play = try frame.lines(CGRect(x: 1510, y: 137, width: 342, height: 143), highContrast: highContrast)
        let bossLines = play.filter { $0.center.y >= 210 }.map(\.text)
        if bossLines.contains(where: hasBossCountdown) { return .gameplay }
        let bossLabelVisible = bossLines.contains { $0.firstMatch(of: /(?i)\b[bd]oss\s*in\b/) != nil }
        let elapsedLines = play.filter { $0.center.y < 215 }.map(\.text)
        if !hasElapsedTime(elapsedLines, bossLabelVisible: bossLabelVisible) {
            if !play.isEmpty {
                let countdown = try frame.lines(CGRect(x: 1460, y: 210, width: 440, height: 76), singleLine: true, highContrast: highContrast)
                if countdown.contains(where: { hasBossCountdown($0.text) }) { return .gameplay }
            }
            let timer = try frame.lines(CGRect(x: 1510, y: 137, width: 342, height: 78), singleLine: true, highContrast: highContrast).map(\.text)
            guard hasElapsedTime(timer, bossLabelVisible: bossLabelVisible) else {
                let hud = play.map(\.text).joined(separator: " | ")
                return .unknown("Elapsed timer unreadable and no boss countdown verified. HUD: \(hud.nonempty ?? "(empty)")")
            }
        }

        let scoreRegion = CGRect(x: 2500, y: 141, width: 490, height: 76)
        let score = try frame.lines(scoreRegion, singleLine: true, highContrast: highContrast).map(\.text).joined(separator: " ")
        if hasGameplayScore(score) { return .gameplay }
        let retry = try frame.lines(scoreRegion, highContrast: highContrast).map(\.text).joined(separator: " ")
        if hasGameplayScore(retry) { return .gameplay }
        return .unknown("Timer visible, but boss countdown and score unreadable. Score: \(retry.nonempty ?? score.nonempty ?? "(empty)")")
    }

    static func hasBossCountdown(_ text: String) -> Bool {
        text.firstMatch(of: /(?i)\b[bd]oss\s*in\s*\d{1,2}\s*:\s*[0-5]\d\b/) != nil
    }

    static func hasElapsedTime(_ lines: [String], bossLabelVisible: Bool = false) -> Bool {
        let clock = /\b\d{1,2}:[0-5]\d\b/
        if lines.contains(where: { $0.firstMatch(of: clock) != nil }) { return true }
        let joined = lines.joined().filter { !$0.isWhitespace && $0 != "|" }
        if joined.firstMatch(of: clock) != nil { return true }
        return bossLabelVisible && lines.contains { $0.firstMatch(of: /\b\d{1,2}:[0-5]\b/) != nil }
    }

    static func hasGameplayScore(_ text: String) -> Bool {
        let score = nameKey(text)
            .replacingOccurrences(of: "killsogold", with: "kills0gold")
            .replacingOccurrences(of: "goldocache", with: "gold0cache")
        // Two readable counters corroborate the timer, even if one counter was misread.
        return score.firstMatch(of: /(?:kills|kilis|ills)\d+gold(?:\d+|[a-z]{0,3}cache\d+)/) != nil ||
            score.firstMatch(of: /gold\d+cache\d+/) != nil
    }

    static func character(_ frame: GameFrame) throws -> HeroClass? {
        let pool = try frame.lines(CGRect(x: 110, y: 1330, width: 945, height: 300))
        guard pool.contains(where: { nameKey($0.text).contains("spellpool") }) else { return nil }
        let heading = try frame.lines(CGRect(x: 125, y: 1150, width: 890, height: 158))
        return HeroClass.allCases.first { hero in heading.contains { nameKey($0.text) == nameKey(hero.rawValue) } }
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
                offer = retry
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
            } else if footer.contains("takesa") && footer.contains("slot") {
                offer.rank = offer.rank ?? 1
                offer.fillsEmptySlot = true
            } else if !footer.contains("upgrades") {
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
