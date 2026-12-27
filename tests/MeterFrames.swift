import SwiftUI

@main @MainActor enum MeterFrames {
    static var level = ColorSchemeContrast.standard

    static func capture(_ content: some View, dark: Bool = false, high: Bool = false) -> NSBitmapImageRep {
        let host = NSHostingView(rootView: content
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.locale, Locale(identifier: "zh_CN")))
        let style: NSAppearance.Name = high ? (dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua)
                                            : (dark ? .darkAqua : .aqua)
        host.appearance = NSAppearance(named: style)
        let rect = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        host.frame = rect
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        host.layoutSubtreeIfNeeded()
        precondition(!window.isVisible)
        let image = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: image)
        window.contentView = nil
        return image
    }

    static func card(_ model: Model, price: Double = 690) -> DesktopFeeContent {
        DesktopFeeContent(clock: model.snapshot?.week?.feeClock(monthly: price), pace: model.visibleWeek,
                          status: model.status, stale: model.stale, onAC: true, now: model.now)
    }

    static func sample(_ left: Double, _ time: Double, age: Double = 0) -> Model {
        let model = Model()
        model.read(left, time, age)
        return model
    }

    static func examples(_ models: [Model]) -> some View {
        HStack(spacing: 16) {
            ForEach(models.indices, id: \.self) { i in
                VStack(spacing: 15) {
                    HStack(spacing: 4) { MenuReadout(model: models[i], display: .standard) }
                        .font(Font(NSFont.menuBarFont(ofSize: 0))).fixedSize()
                    card(models[i])
                }
            }
        }
        .padding(20)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    static func save(_ bitmap: NSBitmapImageRep, name: String) throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        try bitmap.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name + ".png"))
    }

    #if !LEGACY
    static func testPositions() {
        for invalid in [
            Pace(duration: 18000, remaining: 90, used: 0.5),
            Pace(duration: 604800, remaining: 0, used: 0.5),
            Pace(duration: 604800, remaining: .infinity, used: 0.5),
            Pace(duration: 604800, remaining: 604801, used: 0.5),
            Pace(duration: 604800, remaining: 1, used: .nan)
        ] {
            precondition(WeekMeter(invalid, stale: false) == nil)
        }
        var checks = 0
        for span in [WeekSymbol.columns, 182, 364] {
            for tick in 1...1000 {
                let t = Double(tick) / 1000
                var previous = -1
                for level in 0...1000 {
                    let pace = Pace(duration: 604800, remaining: 604800 * t, used: Double(1000 - level) / 1000)
                    let meter = WeekMeter(pace, stale: false)!
                    let (fill, mark) = meter.positions(columns: span)
                    precondition(fill >= previous && (1...span).contains(mark))
                    precondition((fill == 0) == (level == 0) && (fill == span) == (level == 1000))
                    precondition(level >= tick || fill <= mark)
                    precondition(level <= tick || fill >= mark)
                    precondition(abs(Double(fill) - Double(span) * meter.balance) <= 1)
                    precondition(abs(Double(mark) - Double(span) * meter.time) <= 1)
                    previous = fill
                    checks += 1
                }
            }
        }
        print("PASS", checks, "meter positions, endpoints, order and bounded quantization")
    }

    static func raster(_ image: NSImage, scale: Int) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 18 * scale, pixelsHigh: 14 * scale,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let context = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        image.draw(in: NSRect(origin: .zero, size: image.size))
        context.flushGraphics()
        return rep
    }

    static func testIcons() {
        var checks = 0
        for scale in [1, 2] {
            for k in 0...WeekSymbol.columns {
                let portion = Double(k) / Double(WeekSymbol.columns)
                let pace = Pace(duration: 604800, remaining: max(1, 604800 * portion), used: 1 - portion)
                let symbol = WeekSymbol(WeekMeter(pace, stale: false)!)
                let icon = symbol.image
                precondition(icon.isTemplate && icon === symbol.image)
                let bitmap = raster(icon, scale: scale)
                func alpha(_ x: Int, _ y: Int) -> Double { bitmap.colorAt(x: x, y: y)!.alphaComponent }
                let center = (2 * scale)..<(16 * scale)
                let total = center.map { alpha($0, 5 * scale) }.reduce(0, +)
                let target = (0.46 * 14 + 0.54 * portion * 14) * Double(scale)
                precondition(abs(total - target) < 0.3, "Ink does not match balance")
                let all = 0..<bitmap.pixelsWide
                let weights = all.map { x in
                    ((9 * scale)..<(14 * scale)).reduce(0.0) { $0 + alpha(x, $1) }
                }
                let ink = weights.reduce(0, +)
                let x = all.reduce(0.0) { $0 + (Double($1) + 0.5) * weights[$1] } / ink
                precondition(ink > 0 && abs(x / Double(scale) - (2 + Double(symbol.mark) / 2)) < 0.35)
                precondition(all.allSatisfy { alpha($0, 8 * scale) == 0 }, "Time mark touches balance")
                checks += 1
            }
        }
        print("PASS", checks, "template rasters at 1x and 2x")
    }

    static func contrast(dark: Bool, high: Bool) {
        level = high ? .increased : .standard
        let rail = DesktopWeekRail(meter: card(sample(78, 0.5)).weekMeter!)
            .frame(width: 188).padding(4).background(Color(red: 0.055, green: 0.18, blue: 0.18))
        let bitmap = capture(rail, dark: dark, high: high)
        // cacheDisplay follows the active screen profile. Convert the whole
        // tagged image to sRGB before applying the luminance transfer curve.
        let w = bitmap.pixelsWide, h = bitmap.pixelsHigh
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                bytesPerRow: w * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(bitmap.cgImage!, in: CGRect(x: 0, y: 0, width: w, height: h))
        let scale = w / 196
        func luma(_ x: Int, _ y: Int) -> Double {
            let rgb = context.data!.assumingMemoryBound(to: UInt8.self) + ((y * w + x) * scale * 4)
            precondition(rgb[3] == 255)
            func linear(_ v: UInt8) -> Double {
                let value = Double(v) / 255
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(rgb[0]) + 0.7152 * linear(rgb[1]) + 0.0722 * linear(rgb[2])
        }
        func ratio(_ a: Double, _ b: Double) -> Double { (max(a,b) + 0.05) / (min(a,b) + 0.05) }
        let base = luma(1, 1), track = luma(175, 6)
        let ratios = [ratio(track, base), ratio(luma(25, 6), track), ratio(luma(98, 12), base)]
        print(dark ? "dark" : "light", high ? "high" : "normal",
              "track/background fill/track pointer/background", ratios.map { String(format: "%.2f", $0) })
        precondition(ratios.allSatisfy { $0 >= 3 })
        precondition((luma(25, 6) > 0.96) == high)
    }
    #endif

    static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let ahead = sample(78, 0.5), behind = sample(24, 0.5)
        let old = sample(0.01, 0.5, age: 1800)
        let boundary = [sample(0, 0.5), sample(0.01, 0.01), sample(99.99, 0.99), old, sample(25, 0), Model()]
        for model in [ahead, behind] + boundary {
            let view = card(model, price: model === old ? 1_000_000 : 690)
            let host = NSHostingView(rootView: view)
            precondition(host.fittingSize == NSSize(width: 218, height: 116))
            #if !LEGACY
            let fresh = model.status == .available && !model.stale
            precondition((view.weekMeter != nil) == fresh)
            precondition(view.spoken.contains("本周时间剩余") == fresh)
            precondition(!view.spoken.contains("<") && !view.spoken.contains(">"))
            #endif
        }
        print("PASS 8 desktop layouts at 218 x 116 pt")
        for dark in [false, true] {
            let pair = capture(examples([ahead, behind]), dark: dark)
            try save(pair, name: dark ? "week-meter-dark" : "week-meter")
        }
        let sheet = Grid(horizontalSpacing: 12, verticalSpacing: 12) {
            ForEach(0..<3, id: \.self) { i in
                GridRow {
                    card(boundary[i * 2])
                    card(boundary[i * 2 + 1], price: i == 1 ? 1_000_000 : 690)
                }
            }
        }.padding(16).background(Color(nsColor: .windowBackgroundColor))
        try save(capture(sheet, dark: true), name: "edges")
        #if !LEGACY
        testPositions()
        testIcons()
        for dark in [false, true] {
            for high in [false, true] { contrast(dark: dark, high: high) }
        }
        print("PASS 4 desktop color and contrast combinations")
        #endif
    }
}
