import AppKit
import SwiftUI

@MainActor enum AmountFrames {
    struct Scenario {
        let name: String
        let before: String
        let after: String
        let size: CGFloat
        let rounded: Bool

        func view(_ phase: Double) -> some View {
            ImpactAmount(previous: before, amount: after, tickSecond: 1_800_000_000,
                         size: size, rounded: rounded, previewPhase: phase)
                .fixedSize()
                .background(Color(red: 0.06, green: 0.11, blue: 0.09))
        }
    }

    static let items = [
        Scenario(name: "single", before: "¥107.1214", after: "¥107.1217", size: 30, rounded: true),
        Scenario(name: "pair", before: "¥107.1219", after: "¥107.1221", size: 24, rounded: false),
        Scenario(name: "carry", before: "¥999.9999", after: "¥1,000.0000", size: 24, rounded: true),
        Scenario(name: "multiple", before: "¥108,247.4013", after: "¥108,247.9238", size: 21, rounded: true),
        Scenario(name: "integer", before: "¥9.9999", after: "¥10.0000", size: 24, rounded: false),
        Scenario(name: "zero", before: "¥0.0000", after: "¥0.0001", size: 22, rounded: false),
        Scenario(name: "panel", before: "¥12.9998", after: "¥13.0000", size: 16, rounded: false),
        Scenario(name: "small", before: "¥99,999.9999", after: "¥100,000.0000", size: 14, rounded: false)
    ]

    static func render(to dir: URL) {
        for item in items {
            autoreleasepool {
                let host = NSHostingView(rootView: item.view(0))
                host.appearance = NSAppearance(named: .darkAqua)
                let rect = NSRect(origin: .zero, size: host.fittingSize)
                let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
                window.appearance = host.appearance
                window.contentView = host
                host.frame = rect
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                AmountRuntime.pump(0.08)
                let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                precondition(bitmap.bitsPerPixel == 32 && bitmap.bitsPerSample == 8 && !bitmap.isPlanar)
                let width = bitmap.pixelsWide, height = bitmap.pixelsHigh
                print(item.name, width, height)
                for i in 0...20 {
                    autoreleasepool {
                        host.rootView = item.view(Double(i) / 20)
                        host.layoutSubtreeIfNeeded()
                        host.cacheDisplay(in: host.bounds, to: bitmap)
                        var pixels = Data()
                        for y in 0..<height {
                            pixels.append(bitmap.bitmapData!.advanced(by: y * bitmap.bytesPerRow), count: width * 4)
                        }
                        try! pixels.write(to: dir.appendingPathComponent("\(item.name)-\(i).raw"))
                    }
                }
                window.contentView = nil
            }
        }
    }
}
