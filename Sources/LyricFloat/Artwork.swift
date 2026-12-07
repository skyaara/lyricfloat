import AppKit
import CoreImage

struct ArtworkBundle {
    let image: NSImage
    let blurred: NSImage
    let accent: NSColor
    let brightness: Double   // 0...1 average luminance, used to darken light covers
}

enum Artwork {
    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    static func load(_ urlString: String) async -> ArtworkBundle? {
        guard let url = URL(string: urlString),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let image = NSImage(data: data),
              let ci = CIImage(data: data) else { return nil }
        return await Task.detached(priority: .userInitiated) { process(image: image, ci: ci) }.value
    }

    private static func process(image: NSImage, ci: CIImage) -> ArtworkBundle? {
        let scale = 180 / max(ci.extent.width, 1)
        let small = ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let extent = small.extent

        // Pre-blur once so the animated background only moves a bitmap around.
        let blurred = small.clampedToExtent()
            .applyingGaussianBlur(sigma: 16)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.55, kCIInputBrightnessKey: -0.04])
            .cropped(to: extent)
        guard let cg = context.createCGImage(blurred, from: extent) else { return nil }
        let blurredImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))

        return ArtworkBundle(image: image, blurred: blurredImage, accent: accentColor(of: small), brightness: luminance(of: small))
    }

    private static func luminance(of image: CIImage) -> Double {
        let avg = image.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: image.extent)])
        var px = [UInt8](repeating: 0, count: 4)
        context.render(avg, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return (0.2126 * Double(px[0]) + 0.7152 * Double(px[1]) + 0.0722 * Double(px[2])) / 255
    }

    /// Picks the most vivid colour from an 8x8 sample rather than a muddy average.
    private static func accentColor(of image: CIImage) -> NSColor {
        let n = 8
        let sx = CGFloat(n) / image.extent.width, sy = CGFloat(n) / image.extent.height
        let tiny = image.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        var px = [UInt8](repeating: 0, count: n * n * 4)
        context.render(tiny, toBitmap: &px, rowBytes: n * 4,
                       bounds: CGRect(x: tiny.extent.minX, y: tiny.extent.minY, width: CGFloat(n), height: CGFloat(n)),
                       format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))

        var best = NSColor(srgbRed: 0.55, green: 0.45, blue: 0.95, alpha: 1)
        var bestScore: CGFloat = -1
        for i in stride(from: 0, to: px.count, by: 4) {
            let c = NSColor(srgbRed: CGFloat(px[i]) / 255, green: CGFloat(px[i + 1]) / 255,
                            blue: CGFloat(px[i + 2]) / 255, alpha: 1)
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            let score = s * 0.7 + b * 0.3 - (b < 0.2 ? 1 : 0)
            if score > bestScore { bestScore = score; best = c }
        }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        best.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return NSColor(hue: h, saturation: min(1, max(s, 0.35) * 1.1), brightness: max(b, 0.85), alpha: 1)
    }
}
