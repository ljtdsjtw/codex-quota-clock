// Additional original sketches live only in the visual regression harness.
func levelClock(_ ctx: CGContext, _ size: Int) {
    tile(ctx, size, light: true)
    let small = size <= 32
    let r: CGFloat = size == 16 ? 367 : 336
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -ctx.ctm.a * 7), blur: ctx.ctm.a * 12, color: color(0x044646, 0.29))
    ctx.setFillColor(color(0x03534E))
    ctx.fillEllipse(in: circle(r))
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addEllipse(in: circle(r - (small ? 57 : 40)))
    ctx.clip()
    gradient(ctx, [color(0xD4F2EA), color(0xFFFFFF)], at(0, 295), center)
    let wave = CGMutablePath()
    wave.move(to: CGPoint(x: 110, y: 530))
    wave.addCurve(to: CGPoint(x: 910, y: 528), control1: CGPoint(x: 375, y: 356), control2: CGPoint(x: 660, y: 774))
    wave.addLine(to: CGPoint(x: 900, y: 940))
    wave.addLine(to: CGPoint(x: 110, y: 940))
    wave.closeSubpath()
    ctx.addPath(wave)
    ctx.clip()
    gradient(ctx, [color(0x34E9BB), color(0x048E84), color(0x035955)], at(291, 263), at(153, 333))
    ctx.addPath(wave)
    ctx.setLineWidth(13)
    ctx.setStrokeColor(color(0xB6FFE1, 0.85))
    ctx.strokePath()
    ctx.restoreGState()
    if !small {
        for i in stride(from: 0, to: 360, by: 30) {
            line(ctx, at(CGFloat(i), 260), at(CGFloat(i), 275), 12,
                 color((90...265).contains(i) ? 0xCAFFEF : 0x087363))
        }
    }
    hands(ctx, size, light: true)
}

func sandglass(_ ctx: CGContext, _ size: Int) {
    tile(ctx, size)
    let small = size <= 32
    let glass = CGMutablePath()
    glass.move(to: CGPoint(x: 291, y: 229))
    glass.addCurve(to: CGPoint(x: 464, y: 512), control1: CGPoint(x: 291, y: 444), control2: CGPoint(x: 464, y: 443))
    glass.addCurve(to: CGPoint(x: 291, y: 795), control1: CGPoint(x: 464, y: 581), control2: CGPoint(x: 291, y: 580))
    glass.addLine(to: CGPoint(x: 733, y: 795))
    glass.addCurve(to: CGPoint(x: 560, y: 512), control1: CGPoint(x: 733, y: 580), control2: CGPoint(x: 560, y: 581))
    glass.addCurve(to: CGPoint(x: 733, y: 229), control1: CGPoint(x: 560, y: 443), control2: CGPoint(x: 733, y: 444))
    glass.closeSubpath()
    ctx.saveGState()
    ctx.addPath(glass)
    ctx.clip()
    gradient(ctx, [color(0x91F3DC, 0.4), color(0x70FFE1, 0.07), color(0x033737, 0.3), color(0x91F3DC, 0.38)],
             CGPoint(x: 295, y: 300), CGPoint(x: 736, y: 300))
    let sand = CGMutablePath()
    sand.move(to: CGPoint(x: 220, y: 323))
    sand.addQuadCurve(to: CGPoint(x: 800, y: 323), control: CGPoint(x: 512, y: 361))
    sand.addLine(to: CGPoint(x: 790, y: 543))
    sand.addLine(to: CGPoint(x: 220, y: 543))
    sand.closeSubpath()
    sand.move(to: CGPoint(x: 220, y: 790))
    sand.addCurve(to: CGPoint(x: 800, y: 790), control1: CGPoint(x: 540, y: 603), control2: CGPoint(x: 480, y: 603))
    sand.closeSubpath()
    line(ctx, center, at(180, 217), small ? 48 : 22, color(0xFFCE65))
    ctx.addPath(sand)
    ctx.clip()
    gradient(ctx, [color(0xFFE996), color(0xFFAE33), color(0xFFD263)], at(0, 180), at(180, 250))
    ctx.restoreGState()
    ctx.addPath(glass)
    ctx.setLineWidth(small ? 53 : 30)
    ctx.setStrokeColor(color(0x81F6D2))
    ctx.strokePath()
    for y: CGFloat in [223, 801] {
        line(ctx, CGPoint(x: 256, y: y), CGPoint(x: 768, y: y), small ? 88 : 67, color(0xC9FFF0))
        if !small {
            line(ctx, CGPoint(x: 256, y: y - 12), CGPoint(x: 768, y: y - 12), 20, color(0xFFFFFF, 0.86))
        }
    }
}

func rgba(_ image: CGImage) -> [UInt8] {
    let ctx = bitmap(image.width, image.height)
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self),
                                     count: image.width * image.height * 4))
}

func inspect(_ icon: CGImage, _ size: Int) {
    let data = rgba(icon)
    var x0 = size, y0 = size, x1 = 0, y1 = 0, mint = 0, gold = 0, white = 0, solid = 0
    for y in 0..<size {
        for x in 0..<size {
            let p = (y * size + x) * 4
            let (r,g,b,a) = (Int(data[p]), Int(data[p+1]), Int(data[p+2]), Int(data[p+3]))
            if min(x, size - 1 - x) <= size / 32 && min(y, size - 1 - y) <= size / 32 {
                precondition(a == 0, "nontransparent corner at \(size)")
            }
            guard a >= 160 else { continue }
            x0 = min(x, x0); x1 = max(x, x1)
            y0 = min(y, y0); y1 = max(y, y1)
            solid += 1
            if g > 140 && r + 35 < g && b + 12 < g { mint += 1 }
            if r > 190 && g > 120 && r > b + 65 { gold += 1 }
            if g > 195 && r > 170 && b > 175 { white += 1 }
        }
    }
    let margins = [x0, y0, size - x1 - 1, size - y1 - 1]
    let area = Double(solid) / Double(size * size)
    print(size, "inset", margins, "alpha coverage", String(format: "%.2f%%", area * 100),
          "mint, gold, light", mint, gold, white)
    precondition(Set(margins).count == 1)
    precondition(margins.allSatisfy { $0 >= max(1, size / 16) && $0 <= size / 8 })
    precondition((0.56...0.78).contains(area) && mint > 0 && gold > 0 && white > 0)
}

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let icons = URL(fileURLWithPath: CommandLine.arguments[2])
var decoded = [Int: CGImage]()
for points in [16, 32, 128, 256, 512] {
    for factor in 1...2 {
        let name = "icon_\(points)x\(points)" + (factor == 2 ? "@2x.png" : ".png")
        let size = points * factor
        let reader = CGImageSourceCreateWithURL(icons.appendingPathComponent(name) as CFURL, nil)!
        let image = CGImageSourceCreateImageAtIndex(reader, 0, nil)!
        precondition(image.width == size && image.height == size)
        let reference = render(size)
        let pixels = rgba(image)
        let delta = zip(pixels, rgba(reference)).map { abs(Int($0) - Int($1)) }.max()!
        precondition(delta <= 2, "\(name) channel difference \(delta)")
        if decoded[size] == nil {
            inspect(image, size)
            try savePNG(image, output.appendingPathComponent("A-\(size).png"))
        }
        decoded[size] = image
    }
}

let candidates = [drawClock, levelClock, sandglass]
let board = bitmap(900, 440)
for (i, ink) in [0xF2F4F6, 0x24272B].enumerated() {
    let y = i == 0 ? 104 : 0
    board.setFillColor(color(ink))
    board.fill(CGRect(x: 0, y: y, width: 900, height: i == 0 ? 336 : 104))
}
for (i, draw) in candidates.enumerated() {
    let x = 150 + 300 * i
    if i > 0 {
        try savePNG(render(512, draw: draw), output.appendingPathComponent(i == 1 ? "B-512.png" : "C-512.png"))
    }
    func stamp(_ size: Int, _ dx: Int, _ y: Int) {
        let image = i == 0 ? decoded[size]! : render(size, draw: draw)
        board.draw(image, in: CGRect(x: x + dx - size / 2, y: y - size / 2, width: size, height: size))
    }
    stamp(256, 0, 313)
    for y in [146, 52] {
        stamp(16, -75, y)
        stamp(32, -15, y)
        stamp(64, 58, y)
    }
}
try savePNG(board.makeImage()!, output.appendingPathComponent("comparison.png"))
