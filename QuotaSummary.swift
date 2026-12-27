import SwiftUI

struct QuotaPalette {
    let scheme: ColorScheme
    private var dark: Bool { scheme == .dark }
    var surface: Color { dark ? Color(red: 0.105, green: 0.15, blue: 0.16) : .white }
    var accent: Color { dark ? Color(red: 0.47, green: 0.92, blue: 0.78) : Color(red: 0.015, green: 0.38, blue: 0.35) }
    var marker: Color { dark ? Color(red: 1, green: 0.81, blue: 0.51) : Color(red: 0.54, green: 0.29, blue: 0.06) }
}

struct RemainingScale: View {
    let pace: Pace
    let colors: QuotaPalette
    var compact = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let height: CGFloat = compact ? 6 : 10
        GeometryReader { proxy in
            let width = proxy.size.width
            let amount = width * pace.quotaLeft
            let tick: CGFloat = contrast == .increased ? 4 : 3
            let x = max(0, width - tick) * pace.timeLeft
            let hairline: CGFloat = contrast == .increased ? 3 : 2
            ZStack(alignment: .leading) {
                Capsule().fill(colors.accent.opacity(0.16)).frame(height: height)
                    .overlay {
                        if contrast == .increased {
                            Capsule().strokeBorder(Color.primary.opacity(0.58), lineWidth: 1)
                        }
                    }
                if amount > 0 && amount < hairline {
                    // A subpixel remainder gets a visible end tick, not a rounded-up value.
                    Capsule().fill(colors.accent).frame(width: min(width, hairline), height: height)
                } else {
                    Capsule().fill(colors.accent).frame(width: amount, height: height)
                }
                if x < tick + 2 && amount < tick + 2 {
                    // Keep the time mark outside the track when it would cover the last pixels.
                    VStack(spacing: height) {
                        Capsule().fill(colors.marker).frame(width: tick, height: 4)
                        Capsule().fill(colors.marker).frame(width: tick, height: 4)
                    }.offset(x: x)
                } else {
                    Capsule().fill(colors.marker)
                        .frame(width: tick, height: height + 8)
                        .background(Capsule().fill(colors.surface).padding(-1.5))
                        .offset(x: x)
                }
            }
        }
        .frame(height: height + 8)
        .accessibilityHidden(true)
    }
}
