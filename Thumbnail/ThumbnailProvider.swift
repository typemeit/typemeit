import AppKit
import QuickLookThumbnailing

// Finder's icon for a .tmi file: a page with the app icon on it, over a dot
// screen seeded by the file's name, so meetings side by side in a folder each
// get their own. Without this, Finder draws the file's Markdown as a text
// thumbnail, because the type conforms to public.plain-text.
final class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(
        for request: QLFileThumbnailRequest,
        _ handler: @escaping (QLThumbnailReply?, Error?) -> Void
    ) {
        let side = min(request.maximumSize.width, request.maximumSize.height)
        // A sheet of A4 paper, scaled to fit the square Finder asks for.
        let pageSize = CGSize(width: side / 2.0.squareRoot(), height: side)
        let icon = Bundle(for: ThumbnailProvider.self).image(forResource: "AppIcon")
        let seed = fnv1a(request.fileURL.lastPathComponent)
        handler(QLThumbnailReply(contextSize: pageSize) { () -> Bool in
            drawPage(size: pageSize, icon: icon, seed: seed)
            return true
        }, nil)
    }
}

private func drawPage(size: CGSize, icon: NSImage?, seed: UInt64) {
    let fold = size.width * 0.25
    let page = NSBezierPath()
    page.move(to: .zero)
    page.line(to: CGPoint(x: size.width, y: 0))
    page.line(to: CGPoint(x: size.width, y: size.height - fold))
    page.line(to: CGPoint(x: size.width - fold, y: size.height))
    page.line(to: CGPoint(x: 0, y: size.height))
    page.close()
    NSColor.white.setFill()
    page.fill()
    NSGraphicsContext.saveGraphicsState()
    page.addClip()
    drawDots(size: size, seed: seed)
    NSGraphicsContext.restoreGraphicsState()
    NSColor(white: 0, alpha: 0.15).setStroke()
    page.lineWidth = max(1, size.width / 128)
    page.stroke()

    let corner = NSBezierPath()
    corner.move(to: CGPoint(x: size.width - fold, y: size.height))
    corner.line(to: CGPoint(x: size.width - fold, y: size.height - fold))
    corner.line(to: CGPoint(x: size.width, y: size.height - fold))
    corner.close()
    NSColor(white: 0.9, alpha: 1).setFill()
    corner.fill()
    corner.lineWidth = page.lineWidth
    corner.stroke()

    guard let icon else { return }
    let iconSide = size.width * 0.7
    icon.draw(in: CGRect(
        x: (size.width - iconSide) / 2,
        y: (size.height - iconSide) / 2,
        width: iconSide,
        height: iconSide
    ))
}

/// A dot screen over the page: one dot per cell, its area following a field
/// of value noise picked by `seed`, thinning out towards the top so the fold
/// stays clean. The app and the website draw theirs with the puff's shader;
/// a thumbnail extension draws on the CPU, so this is its own small noise,
/// the same look at 22 dots across.
private func drawDots(size: CGSize, seed: UInt64) {
    let pitch = size.width / 22
    let columns = Int(ceil(size.width / pitch)), rows = Int(ceil(size.height / pitch))
    let ox = Double(seed & 0xFFFF) / 977, oy = Double((seed >> 16) & 0xFFFF) / 977
    NSColor(white: 0.04, alpha: 0.55).setFill()
    for row in 0..<rows {
        for column in 0..<columns {
            let x = (Double(column) + 0.5) * pitch, y = (Double(row) + 0.5) * pitch
            // In page widths, so the field's scale doesn't change with the size Finder asks for.
            let u = x / size.width, v = y / size.width
            var n = 0.0, amp = 0.5, freq = 1.6, norm = 0.0
            for octave in 0..<4 {
                n += amp * valueNoise(u * freq + ox + Double(octave) * 13.1, v * freq + oy, seed: seed)
                norm += amp; amp *= 0.5; freq *= 2.1
            }
            n /= norm
            // y runs up from the bottom; dots fade out above the lower half of the page.
            let rise = 1 - smoothstep(0.2, 0.6, y / size.height)
            let t = smoothstep(0.3, 0.75, n) * rise
            let r = 0.56 * pitch * (t * t).squareRoot()
            guard r > 0.2 else { continue }
            NSBezierPath(ovalIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)).fill()
        }
    }
}

private func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
    let t = min(max((x - a) / (b - a), 0), 1)
    return t * t * (3 - 2 * t)
}

/// Smoothly interpolated noise from hashed lattice values, 0...1.
private func valueNoise(_ x: Double, _ y: Double, seed: UInt64) -> Double {
    let xi = floor(x), yi = floor(y)
    let fx = x - xi, fy = y - yi
    let sx = fx * fx * (3 - 2 * fx), sy = fy * fy * (3 - 2 * fy)
    func lattice(_ i: Double, _ j: Double) -> Double {
        var h = seed ^ (UInt64(bitPattern: Int64(i)) &* 0x9E37_79B9_7F4A_7C15) ^ (UInt64(bitPattern: Int64(j)) &* 0xC2B2_AE3D_27D4_EB4F)
        h ^= h >> 33; h = h &* 0xFF51_AFD7_ED55_8CCD; h ^= h >> 33
        return Double(h >> 11) / Double(1 << 53)
    }
    let a = lattice(xi, yi), b = lattice(xi + 1, yi), c = lattice(xi, yi + 1), d = lattice(xi + 1, yi + 1)
    return (a + (b - a) * sx) + ((c + (d - c) * sx) - (a + (b - a) * sx)) * sy
}

/// A stable hash of a file name; Swift's own `hashValue` changes every launch.
private func fnv1a(_ text: String) -> UInt64 {
    var h: UInt64 = 0xCBF2_9CE4_8422_2325
    for byte in text.utf8 { h = (h ^ UInt64(byte)) &* 0x0000_0100_0000_01B3 }
    return h
}
