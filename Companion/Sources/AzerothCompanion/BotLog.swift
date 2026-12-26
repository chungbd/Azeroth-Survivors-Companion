import Foundation

struct BotLog {
    static let maxBytes = 1_048_576
    static let standard = BotLog(url: FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Logs/AzerothCompanion/bot.log"))

    let url: URL
    var previousURL: URL { url.deletingLastPathComponent().appendingPathComponent("bot.previous.log") }

    func clear() throws {
        for file in [url, previousURL] {
            do { try FileManager.default.removeItem(at: file) }
            catch CocoaError.fileNoSuchFile {}
        }
    }

    func prepare() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            try Data().write(to: url, options: .atomic)
        }
    }

    func append(_ category: String, _ message: String) throws {
        let body = message.split(whereSeparator: \.isNewline).joined(separator: " | ")
        let timestamp = Date().formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let line = Data("\(timestamp) [\(category)] \(body)\n".utf8)
        try prepare()
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
        if size > 0, size + line.count > Self.maxBytes {
            if FileManager.default.fileExists(atPath: previousURL.path) {
                try FileManager.default.removeItem(at: previousURL)
            }
            try FileManager.default.moveItem(at: url, to: previousURL)
            try prepare()
        }
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.seekToEnd()
        try file.write(contentsOf: line)
    }
}
