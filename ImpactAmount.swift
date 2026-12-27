import SwiftUI
import QuartzCore

// Keep the original Text slots, even on a carry. Only moving glyphs are
// replaced by layers, and only until the new amount settles.
struct ImpactAmount: View {
    let previous: String
    let amount: String
    let tickSecond: Int
    let size: CGFloat
    let rounded: Bool
    #if OFFLINE_PREVIEW
    var previewPhase: Double? = nil
    #endif
    @State private var settled: String?
    @Environment(\.displayScale) private var scale

    var body: some View {
        let before = Array(previous.dropFirst())
        let after = Array(amount.dropFirst())
        let schedule = CarrySchedule(before: before, after: after)
        let inserted = max(0, after.count - before.count)
        let phase: Double? = {
            #if OFFLINE_PREVIEW
            return previewPhase
            #else
            return nil
            #endif
        }()
        let moving = phase.map { $0 < 1 } ?? (settled != nil && settled != amount && previous != amount)
        HStack(spacing: 0) {
            slot("¥", at: -1, hidden: moving && inserted > 0)
            ForEach(after.indices, id: \.self) { i in
                slot(after[i], at: i, hidden: moving && (schedule.starts[i] != nil || i < inserted))
            }
        }
        .font(.system(size: size, weight: .semibold, design: rounded ? .rounded : .default))
        .monospacedDigit()
        .foregroundStyle(Color(red: 216/255, green: 1, blue: 228/255))
        .padding(.top, size * 0.27)
        .padding(.bottom, size * 0.07)
        .padding(.trailing, size * 0.32)
        .overlayPreferenceValue(AmountBounds.self) { anchors in
            GeometryReader { proxy in
                GlyphOverlay(value: moving ? GlyphMotion(previous: previous, amount: amount,
                    tick: tickSecond, size: size, rounded: rounded, scale: scale,
                    frames: anchors.mapValues { proxy[$0] }, phase: phase) : nil)
                    .allowsHitTesting(false)
            }
        }
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: amount))
        .task(id: amount) {
            if moving {
                do { try await Task.sleep(for: .seconds(schedule.duration)) }
                catch { return }
            }
            if !Task.isCancelled { settled = amount }
        }
    }

    private func slot(_ glyph: Character, at index: Int, hidden: Bool) -> some View {
        Text(verbatim: String(glyph))
            .opacity(hidden ? 0 : 1)
            .anchorPreference(key: AmountBounds.self, value: .bounds) { [index: $0] }
    }
}

private struct AmountBounds: PreferenceKey {
    static let defaultValue: [Int: Anchor<CGRect>] = [:]
    static func reduce(value: inout [Int: Anchor<CGRect>], nextValue: () -> [Int: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

// Finish the whole carry before the next one-second clock tick. Each falling
// digit reaches the baseline before the next one departs; exits may overlap.
struct CarrySchedule {
    static let settle = 0.285
    let duration: Double
    let starts: [Double?]
    let weights: [Double]
    let fall: Double

    // A new digit needs one column and, on some carries, a separator. Move
    // the symbol by that exact measured width as the new digit arrives.
    func symbolOffset(at elapsed: Double) -> Double {
        guard let first = starts.first, let start = first else { return 0 }
        let t = min(1, max(0, (elapsed - start) / fall))
        return 1 - t * t * (3 - 2 * t)
    }

    // Reserve the new separator's width throughout the carry, exposing its
    // ink only once the digit to its left reaches the baseline.
    func showSeparator(at index: Int, elapsed: Double) -> Bool {
        guard index > 0, starts.indices.contains(index), let start = starts[index-1] else { return true }
        return elapsed >= start + fall
    }

    init(before: [Character], after: [Character]) {
        let places = after.indices.reversed().filter { after[$0].isNumber }
        let changed = places.filter { i in
            let prior = i + before.count - after.count
            return !before.indices.contains(prior) || before[prior] != after[i]
        }
        let slot = min(0.100, 0.65 / Double(max(1, changed.count)))
        fall = slot * 0.86
        // Preserve the position at every elapsed time, and return the final
        // glyph as soon as the last moving column has settled.
        duration = changed.isEmpty ? 0.001 :
            min(0.95, Double(changed.count - 1) * slot + fall + Self.settle + 0.00001)
        var starts = [Double?](repeating: nil, count: after.count)
        var weights = [Double](repeating: 0, count: after.count)
        for (order, i) in changed.enumerated() { starts[i] = Double(order) * slot }
        for (place, i) in places.enumerated() { weights[i] = 1 - pow(0.73, Double(place)) }
        self.starts = starts
        self.weights = weights
    }
}

struct ExitFlight {
    let horizontal: Double
    let vertical: Double
    let spin: Double

    static func columns(for digits: [Character], tick: Int) -> [ExitFlight] {
        var vertical = 0.0
        let stationary = ExitFlight(horizontal: 0, vertical: 0, spin: 0)
        var flights = Array(repeating: stationary, count: digits.count)
        for (rank, i) in digits.indices.reversed().filter({ digits[$0].isNumber }).enumerated() {
            var hasher = Hasher()
            hasher.combine(tick)
            hasher.combine(rank)
            let bits = UInt(bitPattern: hasher.finalize())
            let power = Double((bits >> 16) & 0xffff) / 65535
            let direction = Double(bits & 0xffff) / 65535 * 2 - 1
            let angle = direction * .pi / 6
            vertical = rank == 0 ? 160 + 150 * power : vertical + (505 - vertical) * (0.10 + 0.30 * power)
            flights[i] = ExitFlight(horizontal: vertical * tan(angle), vertical: vertical,
                                    spin: (angle < 0 ? -1 : 1) * (1.2 + abs(sin(angle)) * 2.5))
        }
        return flights
    }
}

// A slot uses a bottom anchor for the arriving digit and a centered
// anchor for the outgoing one. Units are points, with positive y upward.
struct GlyphPose {
    var dx: Double = 0
    var dy: Double = 0
    var sx: Double = 1
    var sy: Double = 1
    var angle: Double = 0
    var opacity: Double = 1
    var tint: Double = 0

    var transform: CATransform3D {
        let p = CATransform3DMakeTranslation(dx, dy, 0)
        return CATransform3DScale(CATransform3DRotate(p, -angle, 0, 0, 1), sx, sy, 1)
    }

    private static func mix(_ lift: Double) -> Double {
        let t = lift / (lift + 14)
        return t * t * (3 - 2 * t)
    }

    static func incoming(_ elapsed: Double, fall: Double, weight: Double, unit: Double) -> Self {
        if elapsed < fall {
            let u = max(0, elapsed / fall)
            let lift = (62 + 112 * weight) * (1 - pow(u, 1.6 + weight))
            return Self(dy: lift * unit, sy: 1 + 0.15 * pow(sin(.pi * u), 2),
                        opacity: min(1, u * 3), tint: mix(lift))
        }
        let u = (elapsed - fall) / CarrySchedule.settle
        if u >= 0.61 { return Self() }
        let squash = sin(.pi * min(1, u / 0.23)) * (0.08 + 0.19 * weight)
        let bounce = (3 + 3 * weight) * pow(sin(.pi * min(1, max(0, (u - 0.23) / 0.38))), 2)
        return Self(dy: bounce * unit, sx: 1 + 0.8 * squash, sy: 1 - squash, tint: mix(bounce))
    }

    static func outgoing(_ elapsed: Double, fall: Double, unit: Double, flight: ExitFlight) -> Self {
        if elapsed <= fall { return Self() }
        let u = min(0.91, (elapsed - fall) / CarrySchedule.settle)
        let lift = flight.vertical * u * (1 - u)
        return Self(dx: flight.horizontal * u * unit, dy: lift * unit, sx: 1 - 0.35 * u,
                    sy: 1 - 0.35 * u, angle: flight.spin * (0.25 * u + 0.75 * u * u),
                    opacity: min(1, (0.91 - u) / 0.38), tint: mix(lift))
    }
}

struct GlyphMotion: Equatable {
    let previous: String
    let amount: String
    let tick: Int
    let size: CGFloat
    let rounded: Bool
    let scale: CGFloat
    let frames: [Int: CGRect]
    let phase: Double?
}

private struct GlyphOverlay: NSViewRepresentable {
    let value: GlyphMotion?
    func makeNSView(context: Context) -> GlyphView { GlyphView() }
    func updateNSView(_ view: GlyphView, context: Context) { view.show(value) }
    static func dismantleNSView(_ view: GlyphView, coordinator: ()) { view.show(nil) }
}

@MainActor final class GlyphView: NSView {
    private struct Face: Equatable {
        var size: CGFloat
        var rounded: Bool
        var scale: CGFloat
    }
    private let stage = CALayer()
    private var face: Face?
    private var masks: [Character: CGImage] = [:]
    private var motion: GlyphMotion?
    private var began: CFTimeInterval = 0
    private var lastSize: CGSize = .zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layer = stage
        wantsLayer = true
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func mask(_ glyph: Character, face: Face) -> CGImage? {
        if let existing = masks[glyph] { return existing }
        let render = ImageRenderer(content: Text(verbatim: String(glyph))
            .font(.system(size: face.size, weight: .semibold, design: face.rounded ? .rounded : .default))
            .monospacedDigit().foregroundStyle(.white).fixedSize()
            .environment(\.displayScale, face.scale))
        render.scale = face.scale
        let image = render.cgImage
        masks[glyph] = image
        return image
    }

    override func layout() {
        super.layout()
        if lastSize != bounds.size, let motion { show(motion) }
    }

    func show(_ next: GlyphMotion?) {
        guard motion != next || lastSize != bounds.size else { return }
        // A carry may change the width twice during layout. Use the same
        // layer clock on subsequent passes, including a display scale change.
        if motion?.tick != next?.tick || motion?.amount != next?.amount {
            began = stage.convertTime(CACurrentMediaTime(), from: nil)
        }
        motion = next
        lastSize = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        stage.sublayers = nil
        guard let v = next, bounds.width > 0, bounds.height > 0 else { return }
        let font = Face(size: v.size, rounded: v.rounded, scale: max(1, v.scale))
        stage.contentsScale = font.scale
        if font != face { masks.removeAll(); face = font }
        let before = Array(v.previous.dropFirst()), after = Array(v.amount.dropFirst())
        let inserted = max(0, after.count - before.count)
        let schedule = CarrySchedule(before: before, after: after)
        let flights = ExitFlight.columns(for: after, tick: v.tick)
        let duration = schedule.duration
        let fall = schedule.fall
        let unit = v.size / 100
        if inserted > 0, let symbol = v.frames[-1], let first = v.frames[0], let last = v.frames[inserted - 1],
           let start = schedule.starts[0] {
            place("¥", at: symbol, face: font, start: start, end: start + fall,
                  duration: duration, phase: v.phase) { t in
                GlyphPose(dx: (last.maxX - first.minX) * schedule.symbolOffset(at: t))
            }
        }
        for i in after.indices {
            guard let frame = v.frames[i] else { continue }
            let prior = i + before.count - after.count
            if let start = schedule.starts[i] {
                let stop = start + fall + CarrySchedule.settle
                place(after[i], at: frame, face: font, start: start, end: stop,
                      duration: duration, phase: v.phase, impact: start + fall) { t in
                    GlyphPose.incoming(t - start, fall: fall, weight: schedule.weights[i], unit: unit)
                }
                if before.indices.contains(prior) {
                    place(before[prior], at: frame, face: font, start: start + fall, end: stop,
                          duration: duration, phase: v.phase, outgoing: true) { t in
                        GlyphPose.outgoing(t - start, fall: fall, unit: unit, flight: flights[i])
                    }
                }
            } else if after[i] == ",", prior < 0, i > 0, let previous = schedule.starts[i-1] {
                let mark = previous + fall
                place(",", at: frame, face: font, start: mark, end: mark,
                      duration: duration, phase: v.phase, discrete: true) { t in
                    GlyphPose(opacity: t >= mark ? 1 : 0)
                }
            }
        }
    }

    private func place(_ glyph: Character, at rect: CGRect, face: Face, start: Double, end: Double,
                       duration: Double, phase: Double?, outgoing: Bool = false, discrete: Bool = false,
                       impact: Double? = nil, pose: (Double) -> GlyphPose) {
        guard let glyphImage = mask(glyph, face: face) else { return }
        let x = (rect.minX * face.scale).rounded() / face.scale
        let y = (rect.minY * face.scale).rounded() / face.scale
        let rect = CGRect(x: x, y: y, width: CGFloat(glyphImage.width) / face.scale,
                          height: CGFloat(glyphImage.height) / face.scale)
        let piece = CALayer()
        piece.contentsScale = face.scale
        piece.bounds = CGRect(origin: .zero, size: rect.size)
        piece.anchorPoint = CGPoint(x: 0.5, y: outgoing ? 0.5 : 0)
        piece.position = CGPoint(x: rect.midX, y: bounds.height - (outgoing ? rect.midY : rect.maxY))
        let stencil = CALayer()
        stencil.frame = piece.bounds
        stencil.contentsScale = face.scale
        stencil.contents = glyphImage
        piece.mask = stencil
        let ink = CGColor(srgbRed: 216/255, green: 1, blue: 228/255, alpha: 1)
        piece.backgroundColor = ink
        let overlay = CAGradientLayer()
        func tint(_ depth: CGFloat) -> CGColor {
            func mix(_ value: CGFloat, _ new: CGFloat) -> CGFloat {
                (value + (new - value) * depth) / 255
            }
            return CGColor(srgbRed: mix(216, outgoing ? 255 : 136), green: mix(255, outgoing ? 132 : 255),
                           blue: mix(228, outgoing ? 107 : 207), alpha: 1)
        }
        overlay.colors = [tint(0.62), tint(1)]
        overlay.startPoint = CGPoint(x: 0.5, y: 1)
        overlay.endPoint = CGPoint(x: 0.5, y: 0)
        overlay.contentsScale = face.scale
        overlay.frame = piece.bounds
        piece.addSublayer(overlay)
        stage.addSublayer(piece)
        let final = pose((phase ?? 1) * duration)
        piece.transform = final.transform
        piece.opacity = Float(final.opacity)
        overlay.opacity = Float(final.tint)
        // The arriving digit falls in front of the previous value. The
        // departing digit takes the foreground exactly when the two meet.
        if let impact, let phase, phase * duration < impact { piece.zPosition = 1 }
        guard phase == nil else { return }
        if let impact {
            let front = CAKeyframeAnimation(keyPath: "zPosition")
            front.values = [1, 0, 0]
            front.keyTimes = [0, NSNumber(value: impact / end), 1]
            front.calculationMode = .discrete
            front.beginTime = began
            front.duration = end
            piece.add(front, forKey: "zPosition")
        }

        // Sample the original curves once. Add exact contact, compression,
        // bounce and fade boundaries so short carries keep their timing.

        let count = max(1, Int(ceil((end - start) * 120)))
        var times: Set<Double> = [0, start, end]
        for index in 1..<count {
            times.insert(start + (end - start) * Double(index) / Double(count))
        }
        if let impact {
            times.insert(impact)
            times.insert(start + (impact - start) / 3)
            for u in [0.115, 0.23, 0.42, 0.61] { times.insert(impact + u * CarrySchedule.settle) }
        } else if outgoing {
            for u in [0.53, 0.91] { times.insert(start + u * CarrySchedule.settle) }
        }
        let stamps = times.sorted()
        let positions = stamps.map(pose)
        let keyTimes = stamps.map { NSNumber(value: $0 / end) }
        func animate(_ layer: CALayer, _ name: String, _ values: [Any]) {
            let track = CAKeyframeAnimation(keyPath: name)
            track.values = values
            track.keyTimes = keyTimes
            track.beginTime = began
            track.duration = end
            track.calculationMode = discrete ? .discrete : .linear
            layer.add(track, forKey: name)
        }
        if !discrete {
            animate(piece, "transform", positions.map { NSValue(caTransform3D: $0.transform) })
            animate(overlay, "opacity", positions.map(\.tint))
        }
        animate(piece, "opacity", positions.map(\.opacity))
    }
}
