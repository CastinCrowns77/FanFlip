import AppKit
import Metal
import QuartzCore

/// `FanFlip --snapshot <dir>`: renders moments of the animation offscreen, using
/// sample windows. CALayer.render(in:) ignores 3D transforms, hence CARenderer.
@MainActor
enum Snapshot {
    static func run(outputDirectory: String) {
        let size = CGSize(width: 1440, height: 932)
        let scene = StackScene(size: size, scale: 1, items: Demo.items(in: size, scale: 1), backdrop: Demo.backdrop(size))
        var time = 0.0
        func run(until end: Double) { while time < end { scene.step(1 / 60); time += 1 / 60 } }

        removalFrames(outputDirectory)
        write(scene, "\(outputDirectory)/1-start.png")
        run(until: 0.08); write(scene, "\(outputDirectory)/2-intro.png")
        run(until: 1.0); write(scene, "\(outputDirectory)/3-open.png")
        // Hit testing must agree with what is drawn at the front.
        let front = scene.card(at: CGPoint(x: size.width * 0.65, y: size.height * 0.4))
        print("hit test at front card: \(front.map(String.init) ?? "none"), selected: \(scene.selected)")
        scene.advance(by: 1)
        run(until: 1.07); write(scene, "\(outputDirectory)/4-cycling.png")
        run(until: 2.0); write(scene, "\(outputDirectory)/5-next.png")
        scene.advance(by: -2)
        run(until: 3.0)
        print("after -1 net: selected \(scene.selected) (expect \(scene.cards.count - 1))")
        checkRemoval()
        scene.close(raising: scene.selected)
        run(until: 3.12); write(scene, "\(outputDirectory)/6-outro.png")
        run(until: 3.5); write(scene, "\(outputDirectory)/7-end.png")
        print("finished: \(scene.isFinished)")
    }

    /// Closing cards must keep the selection sensible all the way down to none.
    private static func checkRemoval() {
        let size = CGSize(width: 1440, height: 932)
        func make() -> StackScene {
            let scene = StackScene(size: size, scale: 1, items: Demo.items(in: size, scale: 1), backdrop: Demo.backdrop(size))
            for _ in 0..<60 { scene.step(1 / 60) }
            return scene
        }
        func name(_ s: StackScene) -> String { s.cards.isEmpty ? "-" : s.cards[s.selected].info.appName }
        func check(_ label: String, _ ok: Bool) { print("\(ok ? "ok  " : "FAIL") \(label)") }

        let a = make()
        a.advance(by: 1)
        a.remove(ids: [1]); check("closing the front card selects the next", name(a) == "Terminal" && a.cards.count == 5)
        a.remove(ids: [0]); check("closing another keeps the selection", name(a) == "Terminal")
        a.advance(by: -1); check("cycling back wraps", name(a) == "Photos")
        a.remove(ids: [5]); check("closing the last wraps to the first", name(a) == "Terminal")
        let terminal = a.cards[a.selected]
        a.remove(ids: [2]); check("the card leaves at once", name(a) == "Music")
        a.restore(terminal); check("a window that stays open returns at the back", name(a) == "Music" && a.cards.count == 3)
        a.advance(by: -1); check("the returned card can be selected", name(a) == "Terminal")
        a.restore(terminal); check("restoring twice does nothing", a.cards.count == 3)
        a.remove(ids: [2, 3]); check("closing several at once", name(a) == "Mail" && a.cards.count == 1)
        a.advance(by: 1); check("one card stays put", name(a) == "Mail")
        a.remove(ids: [4]); check("empty stack", a.cards.isEmpty && a.card(at: .zero) == nil)
        a.close(raising: nil)
        for _ in 0..<30 { a.step(1 / 60) }
        check("empty stack still closes", a.isFinished)
    }

    static func removalFrames(_ dir: String) {
        let size = CGSize(width: 1440, height: 932)
        let scene = StackScene(size: size, scale: 1, items: Demo.items(in: size, scale: 1), backdrop: Demo.backdrop(size))
        for _ in 0..<60 { scene.step(1 / 60) }
        scene.remove(ids: [0])
        for _ in 0..<5 { scene.step(1 / 60) }
        write(scene, "\(dir)/8-closing.png")
        for _ in 0..<60 { scene.step(1 / 60) }
        write(scene, "\(dir)/9-closed.png")
        scene.showNotice("Browser is still open. It may be asking to save.")
        write(scene, "\(dir)/10-notice.png")
    }

    private static func write(_ scene: StackScene, _ path: String) {
        CATransaction.flush()
        let width = Int(scene.size.width), height = Int(scene.size.height)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let texture = device.makeTexture(descriptor: descriptor) else { return print("no Metal device") }
        let renderer = CARenderer(mtlTexture: texture, options: [kCARendererMetalCommandQueue: queue])
        renderer.layer = scene.root
        renderer.bounds = scene.root.bounds
        CATransaction.flush()
        renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        renderer.addUpdate(renderer.bounds)
        renderer.render()
        renderer.endFrame()
        renderer.layer = nil
        if let fence = queue.makeCommandBuffer() { fence.commit(); fence.waitUntilCompleted() }

        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        // CARenderer's rows come back bottom-up.
        let rowBytes = width * 4
        bytes = (0..<height).reversed().flatMap { bytes[($0 * rowBytes)..<(($0 + 1) * rowBytes)] }
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: info),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
        try? png.write(to: URL(fileURLWithPath: path))
    }
}
