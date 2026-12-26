import CoreGraphics
import Foundation

// Draw into a fixed RGB grid so Retina and scaled captures use the same thresholds.
private struct Raster {
    var pixels: [UInt8]
    let width: Int, height: Int

    init?(_ image: CGImage?, _ width: Int, _ height: Int) {
        guard let image, let context = CGContext(data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
            let ptr = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        pixels = Array(UnsafeBufferPointer(start: ptr, count: width * height * 4))
        self.width = width
        self.height = height
    }

    subscript(x: Int, y: Int) -> (Int, Int, Int) {
        let i = (y * width + x) * 4
        return (Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2]))
    }
}

extension Surroundings {
    var summary: String {
        let marker = flags.isEmpty ? "No flag" : "\(flags.count) flag(s)"
        let facing = heading == nil ? "Heading unclear" : "Heading visible"
        let encounter = bossBar ? "Encounter bar" : "No encounter bar"
        let scene = pressure.map { "Clearer side \($0.rawValue)" }
            ?? pickup.map { "Possible XP \($0.rawValue)" }
            ?? (crowded ? "Crowded or obscured" : "No scene turn")
        return [marker, facing, encounter, scene].joined(separator: " · ")
    }

    // The game's top-right HUD is anchored to the right edge and scaled by height.
    static func mapRect(_ frame: GameFrame) -> CGRect {
        let ratio = CGFloat(frame.image.height - frame.top) * GameFrame.scale.width /
                    (CGFloat(frame.image.width) * GameFrame.scale.height)
        return CGRect(x: GameFrame.scale.width - 342 * ratio, y: 175, width: 300 * ratio, height: 300)
    }

    static func inspect(_ frame: GameFrame, includeScene: Bool) -> Self {
        var result = Self()
        if let map = frame.crop(mapRect(frame)) { result.readMap(map) }
        // Sample the unobstructed left half of the encounter bar. The damage
        // meter can cover its right half. Never use the bar as proof of a kill.
        if let strip = Raster(frame.crop(CGRect(x: 1130, y: 343, width: 520, height: 32)), 96, 8) {
            result.bossBar = (0..<8).filter { y in
                var run = 0
                for x in 0..<96 {
                    let (r,g,b) = strip[x,y]
                    run = r > 105 && g < 48 && b < 48 && r > 4 * g ? run + 1 : 0
                    if run >= 12 { return true }
                }
                return false
            }.count >= 3
        }
        if includeScene, let scene = Raster(frame.crop(CGRect(x: 210, y: 515, width: 2940, height: 1110)), 360, 136) {
            result.readScene(scene)
        }
        return result
    }

    mutating func readMap(_ image: CGImage) {
        guard let map = Raster(image, 280, 280) else { return }
        // On a north-up map the bright tip points away from the dark blue hub.
        var vx = 0.0, vy = 0.0, total = 0.0
        var hubX = 0.0, hubY = 0.0, blue = 0.0
        for y in 123...157 {
            for x in 123...157 {
                let (r,g,b) = map[x,y]
                let dx = Double(x - 140), dy = Double(y - 140)
                let d = hypot(dx,dy)
                if d < 16 && b > r + 20 && b > 50 {
                    hubX += dx
                    hubY += dy
                    blue += 1
                }
                guard d < 17, min(r,g,b) >= 143, max(r,g,b) - min(r,g,b) < 56 else { continue }
                let w = Double(min(r,g,b) - 140)
                total += w
                vx += dx * w
                vy += dy * w
            }
        }
        if total > 180 && blue >= 6 {
            let x = vx / total - hubX / blue, y = vy / total - hubY / blue
            if hypot(x,y) > 3 { heading = atan2(y,x) }
        }

        // Require the yellow mark inside a red field, away from rim buttons.
        for y in 12..<268 {
            for x in 12..<268 {
                let dx = x - 140, dy = y - 140
                guard dx * dx + dy * dy < 126 * 126 else { continue }
                let (r,g,b) = map[x,y]
                guard r > 160, g > 94, b < 65, r > g,
                      !flags.contains(where: { abs($0.x - Double(dx)) < 15 && abs($0.y - Double(dy)) < 18 }) else { continue }
                var redLeft = 0, redRight = 0, gold = 0
                for j in (y-7)...(y+7) {
                    for i in (x-10)...(x+10) {
                        let (rr,gg,bb) = map[i,j]
                        if rr > 135 && gg < 47 && bb < 47 {
                            if i < x { redLeft += 1 } else { redRight += 1 }
                        } else if rr > 160 && gg > 94 && bb < 65 { gold += 1 }
                    }
                }
                guard min(redLeft,redRight) >= 15, gold >= 8 else { continue }
                flags.append(MapTarget(x: Double(dx), y: Double(dy)))
            }
        }
    }

    // Score side lanes outside the player, chat, action bar and damage meter.
    // Reject large flashes. Small isolated cool glows are potential pickups.
    private mutating func readScene(_ image: Raster) {
        var danger = [0,0,0], glow = [0,0,0], bright = 0
        for y in 4..<(image.height-4) {
            var redRun = 0
            for x in 4..<(image.width-4) {
                if (139...221).contains(x) && y > 44 { redRun = 0; continue }
                let (r,g,b) = image[x,y]
                let lane = x < 130 ? 0 : x < 230 ? 1 : 2
                if max(r,g,b) > 215 { bright += 1 }
                if r > 145 && g < 60 && b < 60 {
                    redRun += 1
                    if redRun == 7 { danger[lane] += 18 }
                } else { redRun = 0 }
                // Nearby silhouettes and armor have dense, high-contrast
                // edges. Require a pronounced imbalance before turning.
                if y > 24 && max(r,g,b) < 64 {
                    let (a,c,d) = image[x+2,y]
                    let (e,f,h) = image[x,y+2]
                    if min(a+c+d,e+f+h) > 320 { danger[lane] += 1 }
                }
                if y > 20 && b > 180 && g > 120 && b - r > 75 && b > g {
                    let neighbors = [image[x-4,y],image[x+4,y],image[x,y-4],image[x,y+4]]
                    if neighbors.allSatisfy({ $0.2 < 130 }) { glow[lane] += 1 }
                }
            }
        }
        guard bright < image.width * image.height / 7 else { crowded = true; return }
        crowded = danger.max()! >= 16
        if crowded && abs(danger[0] - danger[2]) >= 12 {
            pressure = danger[0] < danger[2] ? .left : .right
        } else if !crowded && glow[1] == 0 {
            if (3...32).contains(glow[0]) && glow[2] == 0 { pickup = .left }
            if (3...32).contains(glow[2]) && glow[0] == 0 { pickup = .right }
        }
    }
}
