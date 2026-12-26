import AppKit
import CoreImage

/// The 3D stack: layers plus the maths that places them. Holds no window or
/// event code, so it can also be rendered offscreen (see Snapshot).
@MainActor
final class StackScene {
    /// Everything about the look of the stack lives here.
    struct Style {
        var angleY: CGFloat = 34 * .pi / 180
        var angleX: CGFloat = 5 * .pi / 180
        var windowScale: CGFloat = 0.68      // stack size relative to the real window
        var maxWidth: CGFloat = 0.6         // of the screen
        var maxHeight: CGFloat = 0.66
        var front = CGPoint(x: 0.15, y: -0.09)          // front card, from screen centre
        var step = (x: -0.105, y: 0.062, z: -0.15)      // per card: screen widths, heights, widths
        var perspective: CGFloat = 1.15      // camera distance in screen widths
        var dim: Float = 0.38
        var fadeStart: CGFloat = 8           // cards deeper than this fade away
        var introDuration = 0.42
        var outroDuration = 0.30
        var handoffDuration = 0.10           // fade from the flat cards to the real windows
        var departDuration = 0.22            // a closed window dropping away
        // Cycling: a spring chasing an eased goal. The goal takes the jolt out of
        // each Tab and evens out the speed while Tab is held.
        var stiffness: CGFloat = 256
        var goalRate: CGFloat = 18
        var exitShare: CGFloat = 0.7         // of a step spent leaving; the rest is reappearing
    }

    final class Card {
        let info: WindowInfo
        let layer = CALayer()
        let rect: CGRect   // real position, in scene coordinates
        fileprivate let order: Int   // original front-to-back position
        fileprivate var fadeIn: CGFloat = 1
        /// Extra depth that decays to zero, so cards slide up when one leaves.
        fileprivate var shift: CGFloat = 0
        init(info: WindowInfo, rect: CGRect, order: Int) { self.info = info; self.rect = rect; self.order = order }
    }

    private enum Phase { case intro, open, outro }

    let root = CALayer()
    let size: CGSize
    let style: Style
    let scale: CGFloat
    private(set) var cards: [Card] = []
    /// Unbounded, so holding Tab winds the spring in one direction.
    private(set) var target = 0

    private let stack = CALayer()
    private let blurred = CALayer()
    private let dim = CALayer()
    private let caption = CALayer()
    private let captionIcon = CALayer()
    private let captionText = CATextLayer()

    private var offset: CGFloat = 0
    private var goal: CGFloat = 0
    private var velocity: CGFloat = 0
    private var phase = Phase.intro
    private var clock = 0.0
    private var openness: CGFloat = 0
    private var outroFrom: CGFloat = 1
    private var finalRank: [Int] = []
    private var departing: [(card: Card, pose: Pose, age: Double)] = []
    private let reduceMotion: Bool

    init(size: CGSize, scale: CGFloat, items: [(info: WindowInfo, rect: CGRect, image: CGImage)],
         backdrop: CGImage?, style: Style = Style(), reduceMotion: Bool = false) {
        self.size = size
        self.scale = scale
        self.style = style
        self.reduceMotion = reduceMotion

        let bounds = CGRect(origin: .zero, size: size)
        root.frame = bounds
        root.backgroundColor = .black
        root.contents = backdrop
        root.contentsGravity = .resize
        root.masksToBounds = true

        blurred.frame = bounds
        blurred.contents = backdrop.flatMap(Self.blur)
        blurred.contentsGravity = .resize
        dim.frame = bounds
        dim.backgroundColor = .black

        stack.frame = bounds
        var camera = CATransform3DIdentity
        camera.m34 = -1 / (style.perspective * size.width)
        stack.sublayerTransform = camera

        for item in items {
            let card = Card(info: item.info, rect: item.rect, order: cards.count)
            card.layer.bounds = CGRect(origin: .zero, size: item.rect.size)
            card.layer.position = CGPoint(x: size.width / 2, y: size.height / 2)
            card.layer.contents = item.image
            card.layer.contentsGravity = .resize
            card.layer.contentsScale = scale
            card.layer.minificationFilter = .trilinear
            card.layer.allowsEdgeAntialiasing = true
            card.layer.shadowColor = .black
            card.layer.shadowRadius = 26
            card.layer.shadowOffset = CGSize(width: 0, height: -14)
            card.layer.shadowPath = CGPath(roundedRect: card.layer.bounds, cornerWidth: 12, cornerHeight: 12, transform: nil)
            stack.addSublayer(card.layer)
            cards.append(card)
        }
        finalRank = Array(cards.indices)
        buildCaption()
        [blurred, dim, stack, caption].forEach(root.addSublayer)
        updateCaption()
        layout()
    }

    // MARK: Control

    var selected: Int { cards.isEmpty ? 0 : wrap(target) }
    var isFinished: Bool { phase == .outro && clock >= style.outroDuration + (reduceMotion ? 0 : style.handoffDuration) }

    func advance(by delta: Int) {
        guard phase != .outro, cards.count > 1 else { return }
        target += delta
        updateCaption()
    }

    func select(_ index: Int) {
        advance(by: shortestStep(to: index))
    }

    /// Sends every card home; `raising` ends up on top.
    func close(raising index: Int?) {
        guard phase != .outro else { return }
        if let index {
            target += shortestStep(to: index)
            finalRank = ranks(top: index)
        }
        outroFrom = openness
        phase = .outro
        clock = 0
    }

    /// Takes cards out of the stack; the ones behind slide forward.
    func remove(ids: Set<CGWindowID>) {
        guard phase != .outro, cards.contains(where: { ids.contains($0.info.id) }) else { return }
        let depths = cards.indices.map { depth(of: $0).value }
        let next = (0..<cards.count).map { wrap(target + $0) }.first { !ids.contains(cards[$0].info.id) }
        var kept: [(card: Card, depth: CGFloat)] = []
        var front = 0
        for index in cards.indices {
            let card = cards[index]
            if ids.contains(card.info.id) {
                departing.append((card, pose(of: index), 0))
            } else {
                if index == next { front = kept.count }
                kept.append((card, depths[index]))
            }
        }
        cards = kept.map(\.card)
        finalRank = ranks()
        target = front
        offset = CGFloat(front)
        goal = offset
        velocity = 0
        for (index, item) in kept.enumerated() {
            item.card.shift = reduceMotion ? 0 : item.depth - CGFloat(wrap(index - front))
        }
        updateCaption()
    }

    /// Puts a removed card back, at the far end so the selection doesn't change.
    func restore(_ card: Card) {
        guard phase != .outro, !cards.contains(where: { $0 === card }) else { return }
        departing.removeAll { $0.card === card }
        let front = cards.isEmpty ? 0 : wrap(target)
        let travel = offset - CGFloat(target), lead = goal - CGFloat(target)
        cards.insert(card, at: front)
        finalRank = ranks()
        target = cards.count > 1 ? front + 1 : 0
        offset = CGFloat(target) + travel
        goal = CGFloat(target) + lead
        card.shift = 0
        card.fadeIn = 0
        stack.addSublayer(card.layer)
    }

    /// Stacking order once flat: the original one, with `top` moved to the front.
    private func ranks(top: Int? = nil) -> [Int] {
        func key(_ i: Int) -> Int { i == top ? -1 : cards[i].order }
        var result = [Int](repeating: 0, count: cards.count)
        for (rank, index) in cards.indices.sorted(by: { key($0) < key($1) }).enumerated() { result[index] = rank }
        return result
    }

    func step(_ dt: Double) {
        clock += dt
        for index in departing.indices { departing[index].age += dt }
        departing.removeAll { item in
            guard item.age >= style.departDuration else { return false }
            item.card.layer.removeFromSuperlayer()
            return true
        }
        for card in cards {
            card.shift *= CGFloat(exp(-dt * 13))
            card.fadeIn = min(1, card.fadeIn + CGFloat(dt / 0.2))
        }
        switch phase {
        case .intro:
            openness = Self.ease(pow(min(1, clock / style.introDuration), 0.75))   // quick, but from a standstill
            if clock >= style.introDuration { phase = .open }
        case .open:
            openness = 1
        case .outro:
            openness = outroFrom * (1 - Self.ease(clock / style.outroDuration))
        }
        // Critically damped spring, in small steps so slow frames stay stable.
        var remaining = CGFloat(min(dt, 0.1))
        while remaining > 0 {
            let h = min(remaining, 1 / 240)
            goal += (CGFloat(target) - goal) * (1 - exp(-style.goalRate * h))
            velocity += (style.stiffness * (goal - offset) - 2 * style.stiffness.squareRoot() * velocity) * h
            offset += velocity * h
            remaining -= h
        }
        if reduceMotion { offset = CGFloat(target); goal = offset; velocity = 0 }
        layout()
    }

    /// The frontmost card drawn under a point.
    func card(at point: CGPoint) -> Int? {
        cards.indices
            .map { ($0, pose(of: $0)) }
            .filter { $0.1.opacity > 0.3 }
            .sorted { $0.1.z > $1.1.z }
            .first { index, pose in
                let path = CGMutablePath()
                path.addLines(between: corners(of: index, pose))
                path.closeSubpath()
                return path.contains(point)
            }?.0
    }

    // MARK: Placement

    private struct Pose {
        var x, y, z, angleY, angleX, scale, opacity: CGFloat

        func mixed(with other: Pose, _ t: CGFloat) -> Pose {
            func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
            return Pose(x: mix(x, other.x), y: mix(y, other.y), z: mix(z, other.z),
                        angleY: mix(angleY, other.angleY), angleX: mix(angleX, other.angleX),
                        scale: mix(scale, other.scale), opacity: mix(opacity, other.opacity))
        }

        var transform: CATransform3D {
            var t = CATransform3DMakeTranslation(x, y, z)
            t = CATransform3DRotate(t, angleX, 1, 0, 0)
            t = CATransform3DRotate(t, angleY, 0, 1, 0)
            return CATransform3DScale(t, scale, scale, 1)
        }
    }

    private func pose(of index: Int) -> Pose {
        let card = cards[index]
        let flat = Pose(x: card.rect.midX - size.width / 2, y: card.rect.midY - size.height / 2,
                        z: -0.5 * CGFloat(finalRank[index]), angleY: 0, angleX: 0, scale: 1, opacity: 1)
        let stacked = stackedPose(index)
        if reduceMotion {
            var still = stacked
            still.opacity *= openness
            return still
        }
        return flat.mixed(with: stacked, openness)
    }

    private func stackedPose(_ index: Int) -> Pose {
        let (depth, opacity) = depth(of: index)
        let rect = cards[index].rect
        let scale = min(style.windowScale, style.maxWidth * size.width / rect.width,
                        style.maxHeight * size.height / rect.height)
        return Pose(x: (style.front.x + style.step.x * depth) * size.width,
                    y: (style.front.y + style.step.y * depth) * size.height,
                    z: style.step.z * depth * size.width,
                    angleY: style.angleY, angleX: style.angleX, scale: scale, opacity: opacity)
    }

    private func depth(of index: Int) -> (value: CGFloat, opacity: CGFloat) {
        let n = CGFloat(cards.count)
        // Depth runs 0..<n. Past n-1 the card is wrapping around: it first
        // leaves past the viewer, then fades in at the back.
        var depth = (CGFloat(index) - offset).truncatingRemainder(dividingBy: n)
        if depth < 0 { depth += n }
        var opacity: CGFloat = 1
        if n > 1, depth > n - style.exitShare {
            depth -= n
            opacity = 1 - Self.ease(Double(-depth / style.exitShare))
            depth -= 0.9 * depth * depth   // gathers speed, with no jump as it sets off
        } else if n > 1, depth > n - 1 {
            opacity = 1 - Self.ease(Double((depth - (n - 1)) / (1 - style.exitShare)))
        }
        depth += cards[index].shift
        opacity *= cards[index].fadeIn
        if depth > style.fadeStart { opacity *= max(0, 1 - (depth - style.fadeStart) / 2) }
        return (depth, opacity)
    }

    private func layout() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for index in cards.indices {
            let pose = pose(of: index)
            let layer = cards[index].layer
            layer.transform = pose.transform
            layer.opacity = Float(pose.opacity)
            layer.shadowOpacity = 0.45
        }
        for item in departing {
            let t = CGFloat(min(1, item.age / style.departDuration))
            var pose = item.pose
            pose.z += 4   // keep clear of the card moving into its place
            if !reduceMotion {
                pose.y -= size.height * 0.12 * t * t
                pose.scale *= 1 - 0.15 * t
            }
            item.card.layer.transform = pose.transform
            item.card.layer.opacity = Float(pose.opacity * (1 - t))
        }
        let o = Float(openness)
        blurred.opacity = o
        dim.opacity = style.dim * o
        caption.opacity = max(0, o * 2 - 1)
        if reduceMotion {
            root.opacity = o
        } else if phase == .outro, clock > style.outroDuration {
            // The cards now sit exactly over the real windows; dissolve so any
            // difference in shadow or title bar doesn't pop.
            root.opacity = Float(1 - Self.ease((clock - style.outroDuration) / style.handoffDuration))
        }
        CATransaction.commit()
    }

    private func corners(of index: Int, _ pose: Pose) -> [CGPoint] {
        let half = CGSize(width: cards[index].rect.width / 2, height: cards[index].rect.height / 2)
        let t = pose.transform
        let camera = style.perspective * size.width
        return [(-1, -1), (1, -1), (1, 1), (-1, 1)].map { sx, sy in
            let x = CGFloat(sx) * half.width, y = CGFloat(sy) * half.height
            let w = camera / (camera - (x * t.m13 + y * t.m23 + t.m43))
            return CGPoint(x: size.width / 2 + (x * t.m11 + y * t.m21 + t.m41) * w,
                           y: size.height / 2 + (x * t.m12 + y * t.m22 + t.m42) * w)
        }
    }

    private func wrap(_ i: Int) -> Int { ((i % cards.count) + cards.count) % cards.count }

    private func shortestStep(to index: Int) -> Int {
        let forward = wrap(index - target)
        return forward > cards.count / 2 ? forward - cards.count : forward
    }

    // MARK: Caption

    private func buildCaption() {
        caption.backgroundColor = CGColor(gray: 0.08, alpha: 0.72)
        caption.cornerRadius = 22
        caption.borderWidth = 1
        caption.borderColor = CGColor(gray: 1, alpha: 0.14)
        captionText.fontSize = 15
        captionText.font = NSFont.systemFont(ofSize: 15, weight: .medium)
        captionText.foregroundColor = .white
        captionText.truncationMode = .end
        captionText.contentsScale = scale
        captionIcon.contentsGravity = .resizeAspect
        captionIcon.contentsScale = scale
        caption.addSublayer(captionIcon)
        caption.addSublayer(captionText)
    }

    /// Replaces the caption until the selection next changes.
    func showNotice(_ text: String) { updateCaption(notice: text) }

    private func updateCaption(notice: String? = nil) {
        guard !cards.isEmpty else { caption.isHidden = true; return }
        let info = cards[selected].info
        let text = notice ?? (info.title.isEmpty || info.title == info.appName ? info.appName : "\(info.appName) — \(info.title)")
        let font = NSFont.systemFont(ofSize: 15, weight: .medium)
        let textWidth = min(ceil((text as NSString).size(withAttributes: [.font: font]).width) + 2, size.width * 0.5)
        let width = textWidth + 68
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        caption.frame = CGRect(x: ((size.width - width) / 2).rounded(), y: (size.height * 0.065).rounded(), width: width, height: 44)
        captionIcon.frame = CGRect(x: 14, y: 8, width: 28, height: 28)
        captionIcon.contents = info.icon?.layerContents(forContentsScale: scale)
        captionText.frame = CGRect(x: 50, y: 12, width: textWidth, height: 20)
        captionText.string = text
        CATransaction.commit()
    }

    // MARK: Helpers

    /// Starts and ends with no speed and no jolt.
    private static func ease(_ t: Double) -> CGFloat {
        let t = min(1, max(0, t))
        return CGFloat(t * t * t * (t * (t * 6 - 15) + 10))
    }

    private static let ciContext = CIContext()
    private static func blur(_ image: CGImage) -> CGImage? {
        let shrink = 480 / CGFloat(image.width)
        let small = CIImage(cgImage: image).transformed(by: CGAffineTransform(scaleX: shrink, y: shrink))
        let extent = small.extent.integral
        return ciContext.createCGImage(small.clampedToExtent().applyingGaussianBlur(sigma: 5), from: extent)
    }
}
