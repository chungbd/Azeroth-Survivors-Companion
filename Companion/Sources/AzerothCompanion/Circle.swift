import CoreGraphics
import Foundation

struct MapImage {
    static let side = 72
    let pixels: [UInt8]

    init?(_ image: CGImage?) {
        guard let image,
              let context = CGContext(data: nil, width: Self.side, height: Self.side,
                                      bitsPerComponent: 8, bytesPerRow: Self.side,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: Self.side, height: Self.side))
        pixels = Array(UnsafeBufferPointer(start: data, count: Self.side * Self.side))
    }

    init(pixels: [UInt8]) { self.pixels = pixels }

    func motion(from previous: MapImage) -> SIMD2<Double>? {
        let side = Self.side
        let center = side / 2
        let radius = 25
        let samples = stride(from: 13, to: 59, by: 2).flatMap { y in
            stride(from: 13, to: 59, by: 2).compactMap { x -> (Int, Int)? in
                let distance = (x - center) * (x - center) + (y - center) * (y - center)
                return distance > 144 && distance < radius * radius ? (x, y) : nil
            }
        }
        let values = samples.map { Double(previous.pixels[$0.1 * side + $0.0]) }
        let mean = values.reduce(0, +) / Double(values.count)
        let deviation = sqrt(values.reduce(0) { $0 + pow($1 - mean, 2) } / Double(values.count))
        guard deviation >= 6 else { return nil }

        var results: [(Int, Int, Int)] = []
        for dy in -8...8 {
            for dx in -8...8 {
                var difference = 0
                for (x, y) in samples {
                    let old = Int(previous.pixels[y * side + x])
                    let new = Int(pixels[(y + dy) * side + x + dx])
                    difference += min(abs(old - new), 34)
                }
                results.append((difference, dx, dy))
            }
        }
        results.sort { $0.0 < $1.0 }
        guard let best = results.first, abs(best.1) < 8, abs(best.2) < 8,
              let alternative = results.first(where: { abs($0.1 - best.1) + abs($0.2 - best.2) > 2 }),
              best.0 < samples.count * 17,
              alternative.0 - best.0 > samples.count / 2 else { return nil }
        return SIMD2(-Double(best.1), -Double(best.2))
    }
}

enum CircleDirection: String, CaseIterable, Identifiable {
    case left = "Left", right = "Right"
    var id: Self { self }

    var turnKey: CircleKey { self == .left ? .turnLeft : .turnRight }
}

enum ObstacleRecovery: String, CaseIterable, Identifiable {
    case off = "Off", turnOnce = "Turn once", untilClear = "Turn until clear"
    var id: Self { self }
}

// Circle movement holds W and steers with A/D.
enum CircleKey: UInt16 {
    case turnLeft = 0, turnRight = 2, forward = 13, jump = 49
}

struct Circle {
    enum Steering {
        case circle, quarterTurn, forward
    }

    static let defaultTurnMilliseconds = 250
    static let turnRange = 100...5_000
    // The default keyboard turn rate is π radians per second.
    static let quarterTurnDuration: Duration = .milliseconds(500)

    let normalSteering: Steering
    let recovery: ObstacleRecovery
    private var previous: MapImage?
    private var windowStart: ContinuousClock.Instant?
    private var displacement: SIMD2<Double> = .zero
    private var comparisons = 0
    private var missedReading = false
    private(set) var checkingEscape = false
    private(set) var measurementFailed = false
    private(set) var measurement: [String: LogValue] = [:]
    private(set) var stallDetected = false
    private(set) var escapeFailed = false
    private var stalled = false
    private var reportedFailure = false

    init(normalSteering: Steering = .circle, recovery: ObstacleRecovery = .untilClear) {
        self.normalSteering = normalSteering
        self.recovery = recovery
    }

    mutating func steer(on current: MapImage?, at time: ContinuousClock.Instant) -> Steering {
        measurementFailed = false
        measurement = [:]
        stallDetected = false
        escapeFailed = false
        let continuing: Steering = checkingEscape && recovery == .untilClear ? .forward : normalSteering
        guard let previous, let windowStart else {
            resetMeasurement(to: current, at: time)
            return continuing
        }
        guard let current, let shift = current.motion(from: previous) else {
            measurementFailed = true
            if missedReading {
                resetMeasurement(to: current, at: time)
            } else {
                missedReading = true
            }
            return continuing
        }

        self.previous = current
        missedReading = false
        displacement += shift
        comparisons += 1
        let elapsed = windowStart.duration(to: time)
        measurement = ["displacementX": .number(displacement.x), "displacementY": .number(displacement.y),
                       "windowMs": .number(elapsedMilliseconds(elapsed)),
                       "comparisons": .integer(comparisons)]
        // Ignore one-pixel jitter on the 72×72 minimap. Measure net progress across frames.
        if displacement.x * displacement.x + displacement.y * displacement.y >= 4 {
            checkingEscape = false
            stalled = false
            reportedFailure = false
            resetMeasurement(to: current, at: time)
            return normalSteering
        }
        // At normal capture speed a moving player can advance only one pixel
        // in two comparisons. Give that step another frame to reach two pixels.
        guard elapsed >= .milliseconds(750),
              comparisons >= 2 || (displacement == .zero && elapsed >= .seconds(1)) else { return continuing }
        if displacement != .zero && comparisons < 3 && elapsed < .milliseconds(1500) {
            return continuing
        }
        stallDetected = !stalled
        stalled = true
        guard recovery != .off else { return continuing }
        if checkingEscape && !reportedFailure {
            escapeFailed = true
            reportedFailure = true
        }
        if checkingEscape && recovery == .turnOnce { return continuing }
        checkingEscape = true
        resetMeasurement()
        return .quarterTurn
    }

    mutating func interruption() {
        resetMeasurement()
    }

    private mutating func resetMeasurement(to map: MapImage? = nil, at time: ContinuousClock.Instant? = nil) {
        previous = map
        windowStart = time
        displacement = .zero
        comparisons = 0
        missedReading = false
    }
}
