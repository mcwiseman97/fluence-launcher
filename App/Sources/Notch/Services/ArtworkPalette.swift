import AppKit
import ImageIO
import SwiftUI

/// The colors of a piece of album art, for the gradient behind the media module and the tint of its controls.
struct ArtworkPalette: Equatable, Sendable {
    var primary: Color
    var secondary: Color
    /// A bright version of the main color, readable on black, for the progress bar and visualizer.
    var accent: Color

    static let neutral = ArtworkPalette(primary: Color(white: 0.22), secondary: Color(white: 0.1), accent: .white)

    /// Reads the image small, buckets its pixels by hue and brightness, and takes the two most common lively colors.
    nonisolated static func extract(from data: Data) -> ArtworkPalette {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 40,
              ] as CFDictionary) else { return .neutral }
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { return .neutral }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return .neutral }

        struct Bucket { var r = 0.0, g = 0.0, b = 0.0, count = 0.0, saturation = 0.0 }
        var buckets: [Int: Bucket] = [:]
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[index]) / 255, g = Double(pixels[index + 1]) / 255, b = Double(pixels[index + 2]) / 255
            let maxValue = max(r, g, b), minValue = min(r, g, b)
            let delta = maxValue - minValue
            let saturation = maxValue == 0 ? 0 : delta / maxValue
            var hue = 0.0
            if delta > 0 {
                if maxValue == r { hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6) }
                else if maxValue == g { hue = (b - r) / delta + 2 }
                else { hue = (r - g) / delta + 4 }
                hue = (hue * 60 + 360).truncatingRemainder(dividingBy: 360)
            }
            // Grey pixels share a few buckets by brightness; colored ones split into 12 hues × 3 brightness levels.
            let key = saturation < 0.18 ? 1000 + Int(maxValue * 3) : Int(hue / 30) * 10 + min(Int(maxValue * 3), 2)
            var bucket = buckets[key] ?? Bucket()
            bucket.r += r; bucket.g += g; bucket.b += b; bucket.count += 1; bucket.saturation += saturation
            buckets[key] = bucket
        }
        // Lively colors count for more than their share, so a small splash of color beats a large grey area.
        let ranked = buckets.values.sorted {
            ($0.count * (0.35 + $0.saturation / $0.count)) > ($1.count * (0.35 + $1.saturation / $1.count))
        }
        func color(_ bucket: Bucket, brightness: Double = 1) -> (Double, Double, Double) {
            (bucket.r / bucket.count * brightness, bucket.g / bucket.count * brightness, bucket.b / bucket.count * brightness)
        }
        guard let first = ranked.first else { return .neutral }
        let second = ranked.dropFirst().first { abs(($0.r / $0.count) - (first.r / first.count)) + abs(($0.g / $0.count) - (first.g / first.count))
            + abs(($0.b / $0.count) - (first.b / first.count)) > 0.25 } ?? first
        let (r1, g1, b1) = color(first)
        let (r2, g2, b2) = color(second, brightness: 0.55)
        // Lift the accent until it reads on black.
        let lift = max(r1, g1, b1) > 0 ? min(1 / max(r1, g1, b1), 2.2) : 1
        let accent = Color(red: min(r1 * lift + 0.12, 1), green: min(g1 * lift + 0.12, 1), blue: min(b1 * lift + 0.12, 1))
        return ArtworkPalette(primary: Color(red: r1 * 0.85, green: g1 * 0.85, blue: b1 * 0.85),
                              secondary: Color(red: r2, green: g2, blue: b2), accent: accent)
    }
}
