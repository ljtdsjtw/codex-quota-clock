// xcrun swift packaging/MakeIcon.swift /path/to/new/QuotaClock.icns
// Standalone build tool. The artwork is drawn directly in sRGB at each size.
import Foundation
import CoreGraphics
import ImageIO
import Darwin

private let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
let center = CGPoint(x: 512, y: 512)
func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    let channels = [16, 8, 0].map { CGFloat(hex >> $0 & 255) / 255 }
    return CGColor(colorSpace: rgb, components: channels + [alpha])!
}

func bitmap(_ width: Int, _ height: Int) -> CGContext {
    let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
    return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                     bytesPerRow: 4 * width, space: rgb, bitmapInfo: format)!
}

func gradient(_ ctx: CGContext, _ colors: [CGColor], _ start: CGPoint, _ end: CGPoint) {
    let g = CGGradient(colorsSpace: rgb, colors: colors as CFArray, locations: nil)!
    ctx.drawLinearGradient(g, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

func wash(_ ctx: CGContext, _ tint: Int, _ opacity: CGFloat, _ point: CGPoint, _ radius: CGFloat) {
    let colors = [color(tint, opacity), color(tint, 0)]
    let g = CGGradient(colorsSpace: rgb, colors: colors as CFArray, locations: nil)!
    ctx.drawRadialGradient(g, startCenter: point, startRadius: 0, endCenter: point, endRadius: radius, options: [])
}

// Each quadrant has a straight middle section and two cubic shoulders.
func tile(_ ctx: CGContext, _ size: Int, light: Bool = false) {
    let unit = 1024 / CGFloat(size)
    let edge: CGFloat = size == 16 ? unit : (100 / unit).rounded() * unit
    let scale = (512 - edge) / 412
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 512, y: edge))
    for i in 0..<4 {
        let t = CGAffineTransform(translationX: 512, y: 512).rotated(by: CGFloat(i) * .pi / 2)
            .scaledBy(x: scale, y: scale)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y).applying(t) }
        path.addLine(to: point(100, -412))
        path.addCurve(to: point(353, -353), control1: point(229, -412), control2: point(294, -412))
        path.addCurve(to: point(412, -100), control1: point(412, -294), control2: point(412, -229))
        path.addLine(to: point(412, 0))
    }
    path.closeSubpath()
    ctx.saveGState()
    if size >= 32 {
        ctx.setShadow(offset: CGSize(width: 0, height: -ctx.ctm.a * 15), blur: ctx.ctm.a * 26, color: color(0x001F21, 0.31))
    }
    ctx.addPath(path)
    ctx.setFillColor(color(0x063B3A))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let stops = light ? [0xFFFFFF, 0xF6FBF5, 0xD4E8DF] : [0x087972, 0x064749, 0x03262F]
    gradient(ctx, stops.map { color($0) }, CGPoint(x: 330, y: 100), CGPoint(x: 658, y: 923))
    if !light {
        wash(ctx, 0x54FDD4, 0.22, CGPoint(x: 280, y: 100), 537)
        wash(ctx, 0x0A9393, 0.22, CGPoint(x: 815, y: 901), 433)
    }
    if size >= 64 {
        ctx.addPath(path)
        ctx.setLineWidth(9)
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        gradient(ctx, [color(0xFFFFFF, 0.54), color(0xAEFFF3, 0.09), color(0x001119, 0.32)],
                 CGPoint(x: 507, y: 100), CGPoint(x: 534, y: 924))
    }
    ctx.restoreGState()
}

func circle(_ radius: CGFloat) -> CGRect {
    CGRect(x: 512 - radius, y: 512 - radius, width: radius * 2, height: radius * 2)
}

func at(_ degrees: CGFloat, _ radius: CGFloat) -> CGPoint {
    let angle = degrees * .pi / 180
    return CGPoint(x: 512 + sin(angle) * radius, y: 512 - cos(angle) * radius)
}

func line(_ ctx: CGContext, _ a: CGPoint, _ b: CGPoint, _ width: CGFloat, _ ink: CGColor) {
    ctx.setStrokeColor(ink)
    ctx.setLineCap(.round)
    ctx.setLineWidth(width)
    ctx.move(to: a)
    ctx.addLine(to: b)
    ctx.strokePath()
}

func hands(_ ctx: CGContext, _ size: Int, light: Bool = false) {
    let small = size <= 32
    ctx.saveGState()
    if !small {
        ctx.setShadow(offset: CGSize(width: 0, height: -ctx.ctm.a * 8), blur: ctx.ctm.a * 10, color: color(0x001517, 0.48))
    }
    let hour = light ? color(0x073F42) : color(0xF2FFFA)
    let minute = color(small ? 0xFFCC54 : 0xFFCB62)
    line(ctx, center, at(light ? -57 : -87, small ? 171 : 157), small ? 85 : 56, hour)
    line(ctx, center, at(light ? 52 : 36, small ? 260 : 247), small ? 78 : 47, minute)
    ctx.restoreGState()
    if size >= 64 {
        line(ctx, CGPoint(x: 512, y: 504), at(light ? 51 : 35, 246), 12, color(0xFFF3BD, 0.56))
        ctx.setFillColor(color(0xFFB942))
        ctx.fillEllipse(in: circle(45))
        ctx.setFillColor(color(0xFFDA81))
        ctx.fillEllipse(in: circle(42).offsetBy(dx: 0, dy: -2))
        ctx.setFillColor(color(0x68401F))
        ctx.fillEllipse(in: circle(16))
    }
    ctx.setFillColor(small ? minute : color(0x093D3E))
    ctx.fillEllipse(in: circle(small ? 43 : 13))
}

func drawClock(_ ctx: CGContext, _ size: Int) {
    tile(ctx, size)
    let small = size <= 32
    let radius: CGFloat = size == 16 ? 319 : 293
    let width: CGFloat = size == 16 ? 105 : small ? 91 : 76
    ctx.saveGState()
    if !small {
        ctx.setShadow(offset: CGSize(width: 0, height: -ctx.ctm.a * 5), blur: ctx.ctm.a * 9, color: color(0x001217, 0.44))
    }
    ctx.setStrokeColor(color(0x00282E, 0.83))
    ctx.setLineWidth(width + (small ? 0 : 7))
    ctx.strokeEllipse(in: circle(radius))
    ctx.restoreGState()
    ctx.setLineWidth(width)
    ctx.setStrokeColor(color(0x548683, 0.67))
    ctx.strokeEllipse(in: circle(radius))

    if size >= 64 {
        for angle: CGFloat in [0, 90, 180, 270] {
            line(ctx, at(angle, 207), at(angle, 221), 15, color(0xBEF9E9, 0.76))
        }
    }
    // The missing sector frames the longer, gold hand.
    let arc = CGMutablePath()
    arc.addArc(center: center, radius: radius, startAngle: 16 * .pi / 180,
               endAngle: 268 * .pi / 180, clockwise: false)
    let track = arc.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1)
    ctx.saveGState()
    ctx.addPath(track)
    ctx.clip()
    gradient(ctx, [color(0xC0FFDF), color(0x61F7C6), color(0x14C5A6)],
             CGPoint(x: 353, y: 175), CGPoint(x: 671, y: 842))
    if size >= 64 {
        ctx.addPath(track)
        ctx.setStrokeColor(color(0xDAFFF4, 0.5))
        ctx.setLineWidth(6)
        ctx.strokePath()
        wash(ctx, 0xD3FFBF, 0.5, at(106, radius), 146)
    }
    ctx.restoreGState()
    hands(ctx, size)
}

func render(_ size: Int, draw: (CGContext, Int) -> Void = drawClock) -> CGImage {
    // Oversample the hand tips and curved edges before the final pixel grid.
    let pixels = max(256, size * (size <= 512 ? 2 : 1))
    let ctx = bitmap(pixels, pixels)
    ctx.translateBy(x: 0, y: CGFloat(pixels))
    ctx.scaleBy(x: CGFloat(pixels) / 1024, y: -CGFloat(pixels) / 1024)
    draw(ctx, size)
    if size == pixels { return ctx.makeImage()! }
    let target = bitmap(size, size)
    // Average exact blocks in premultiplied RGBA. This keeps 1 px straight
    // edges sharp and avoids dark fringes at the transparent corners.
    let block = pixels / size
    let samples = block * block
    defer { withExtendedLifetime(ctx) {} }
    let src = ctx.data!.assumingMemoryBound(to: UInt8.self)
    let dst = target.data!.assumingMemoryBound(to: UInt8.self)
    for y in 0..<size {
        for x in 0..<size {
            for c in 0..<4 {
                var sum = 0
                for j in 0..<block {
                    let base = ((y * block + j) * pixels + x * block) * 4 + c
                    for i in 0..<block { sum += Int(src[base + i * 4]) }
                }
                dst[(y * size + x) * 4 + c] = UInt8((sum + samples / 2) / samples)
            }
        }
    }
    return target.makeImage()!
}

enum IconError: String, Error { case output, temporaryDirectory, png, conversion, publish }

func savePNG(_ image: CGImage, _ url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
    else { throw IconError.png }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { throw IconError.png }
}

func makeIcon(_ url: URL) throws {
    var info = stat()
    guard url.pathExtension == "icns", lstat(url.path, &info) != 0, errno == ENOENT else { throw IconError.output }
    // Keep intermediate images on the same volume as the exclusive rename.
    var template = url.deletingLastPathComponent().appendingPathComponent(".quota-icon.XXXXXX").path.utf8CString
    guard let work = template.withUnsafeMutableBufferPointer({ ptr in
        mkdtemp(ptr.baseAddress!).map { URL(fileURLWithPath: String(cString: $0), isDirectory: true) }
    }) else { throw IconError.temporaryDirectory }
    defer { try? FileManager.default.removeItem(at: work) }
    let output = work.appendingPathComponent("QuotaClock.icns")
    // The legacy 16 px and 32 px representations from iconutil can alter
    // premultiplied channels. Encode all sizes directly from sRGB rasters.
    var images = [(CGImage, Int)]()
    for points in [16, 32, 128, 256, 512] {
        for factor in 1...2 { images.append((render(points * factor), factor)) }
    }
    func complete(_ file: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              CGImageSourceGetCount(source) == images.count else { return false }
        let widths = images.indices.compactMap { index -> Int? in
            guard let image = CGImageSourceCreateImageAtIndex(source, index, nil),
                  image.width == image.height else { return nil }
            return image.width
        }
        return widths.sorted() == images.map { $0.0.width }.sorted()
    }
    guard let dest = CGImageDestinationCreateWithURL(output as CFURL, "com.apple.icns" as CFString,
                                                    images.count, nil) else { throw IconError.conversion }
    for (image, factor) in images {
        let dpi = 72 * factor
        let props = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
    }
    guard CGImageDestinationFinalize(dest), complete(output) else { throw IconError.conversion }
    guard renamex_np(output.path, url.path, UInt32(RENAME_EXCL)) == 0 else { throw IconError.publish }
}

#if !ICON_PREVIEW
guard CommandLine.arguments.count == 2 else {
    fputs("Usage: xcrun swift packaging/MakeIcon.swift output.icns\n", stderr)
    exit(2)
}
do {
    try makeIcon(URL(fileURLWithPath: CommandLine.arguments[1]))
} catch {
    fputs("Cannot create new .icns file (\(error)).\n", stderr)
    exit(1)
}
#endif
