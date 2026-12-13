import AppKit
import QuartzCore
import WeftCore

// MARK: - App 主题色提取器（带缓存，零重复开销）

@MainActor
enum AppColorExtractor {
    private static var cache: [String: (primary: NSColor, secondary: NSColor)] = [:]

    /// 精选常用软件的高饱和霓虹主题配色
    private static let curated: [String: (NSColor, NSColor)] = [
        "com.tencent.xinWeChat": (NSColor(srgbRed: 0.12, green: 0.88, blue: 0.46, alpha: 1), NSColor(srgbRed: 0.04, green: 0.68, blue: 0.56, alpha: 1)),
        "com.tencent.WeWorkMac": (NSColor(srgbRed: 0.18, green: 0.60, blue: 1.00, alpha: 1), NSColor(srgbRed: 0.12, green: 0.42, blue: 0.92, alpha: 1)),
        "com.alibaba.DingTalkMac": (NSColor(srgbRed: 0.08, green: 0.66, blue: 1.00, alpha: 1), NSColor(srgbRed: 0.24, green: 0.42, blue: 0.98, alpha: 1)),
        "ru.keepcoder.Telegram": (NSColor(srgbRed: 0.16, green: 0.74, blue: 1.00, alpha: 1), NSColor(srgbRed: 0.34, green: 0.50, blue: 1.00, alpha: 1)),
        "com.microsoft.VSCode": (NSColor(srgbRed: 0.14, green: 0.64, blue: 1.00, alpha: 1), NSColor(srgbRed: 0.52, green: 0.30, blue: 1.00, alpha: 1)),
        "com.mitchellh.ghostty": (NSColor(srgbRed: 0.06, green: 0.90, blue: 0.96, alpha: 1), NSColor(srgbRed: 0.62, green: 0.32, blue: 1.00, alpha: 1)),
        "org.tabby": (NSColor(srgbRed: 0.12, green: 0.86, blue: 0.98, alpha: 1), NSColor(srgbRed: 0.54, green: 0.30, blue: 0.98, alpha: 1)),
        "com.brave.Browser": (NSColor(srgbRed: 1.00, green: 0.44, blue: 0.16, alpha: 1), NSColor(srgbRed: 0.92, green: 0.22, blue: 0.54, alpha: 1)),
        "com.google.Chrome": (NSColor(srgbRed: 0.26, green: 0.64, blue: 1.00, alpha: 1), NSColor(srgbRed: 0.98, green: 0.66, blue: 0.16, alpha: 1)),
        "com.openai.codex": (NSColor(srgbRed: 0.10, green: 0.90, blue: 0.72, alpha: 1), NSColor(srgbRed: 0.54, green: 0.36, blue: 1.00, alpha: 1)),
        "com.deepseek.dsh": (NSColor(srgbRed: 0.24, green: 0.58, blue: 1.00, alpha: 1), NSColor(srgbRed: 0.58, green: 0.28, blue: 1.00, alpha: 1)),
        "com.stablyai.orca": (NSColor(srgbRed: 0.58, green: 0.38, blue: 1.00, alpha: 1), NSColor(srgbRed: 0.12, green: 0.80, blue: 1.00, alpha: 1)),
        "dev.herdr.app": (NSColor(srgbRed: 0.18, green: 0.88, blue: 0.82, alpha: 1), NSColor(srgbRed: 0.48, green: 0.38, blue: 1.00, alpha: 1)),
        "com.yinxiang.Mac": (NSColor(srgbRed: 0.16, green: 0.84, blue: 0.44, alpha: 1), NSColor(srgbRed: 0.08, green: 0.62, blue: 0.46, alpha: 1)),
        "local.haven.desktop": (NSColor(srgbRed: 0.66, green: 0.40, blue: 1.00, alpha: 1), NSColor(srgbRed: 0.20, green: 0.66, blue: 1.00, alpha: 1)),
    ]

    static let fallback: (primary: NSColor, secondary: NSColor) = (
        NSColor(srgbRed: 0.58, green: 0.38, blue: 1.00, alpha: 1),
        NSColor(srgbRed: 0.16, green: 0.72, blue: 1.00, alpha: 1)
    )

    static func colors(for bundleID: String?, pid: Int32? = nil) -> (primary: NSColor, secondary: NSColor) {
        guard let bundleID, !bundleID.isEmpty else { return fallback }
        if let hit = cache[bundleID] { return hit }
        if let preset = curated[bundleID] {
            cache[bundleID] = preset
            return preset
        }
        let icon: NSImage? = pid.flatMap { NSRunningApplication(processIdentifier: $0)?.icon }
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map { NSWorkspace.shared.icon(forFile: $0.path) }
        if let icon, let sampled = extractVibrantColor(from: icon) {
            let secondary = shiftedHue(sampled, by: 0.10)
            let pair = (sampled, secondary)
            cache[bundleID] = pair
            return pair
        }
        cache[bundleID] = fallback
        return fallback
    }

    private static func extractVibrantColor(from image: NSImage) -> NSColor? {
        let size = 16
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: size, height: size), from: .zero, operation: .copy, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()

        var bestScore: CGFloat = 0
        var bestColor: NSColor?
        for y in 2..<(size - 2) {
            for x in 2..<(size - 2) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                guard c.alphaComponent > 0.6 else { continue }
                var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0
                c.getHue(&h, saturation: &s, brightness: &b, alpha: nil)
                guard s > 0.25, b > 0.22, b < 0.96 else { continue }
                let score = s * (1 - abs(b - 0.65))
                if score > bestScore {
                    bestScore = score
                    bestColor = NSColor(hue: h, saturation: min(max(s, 0.72), 0.95), brightness: min(max(b, 0.80), 0.98), alpha: 1)
                }
            }
        }
        return bestColor
    }

    private static func shiftedHue(_ c: NSColor, by delta: CGFloat) -> NSColor {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        (c.usingColorSpace(.sRGB) ?? c).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        let nh = (h + delta).truncatingRemainder(dividingBy: 1.0)
        return NSColor(hue: nh < 0 ? nh + 1 : nh, saturation: max(0.65, s * 0.92), brightness: max(0.75, b), alpha: a)
    }

    /// 根据打字能量把主色平滑推向高燃过载色（青/紫/等离子金）
    static func energized(_ base: NSColor, secondary: NSColor, energy: CGFloat) -> NSColor {
        let e = min(max(energy, 0), 1)
        if e < 0.12 { return base }
        let overdrive = NSColor(srgbRed: 1.0, green: 0.42, blue: 0.86, alpha: 1)
        let plasmaGold = NSColor(srgbRed: 1.0, green: 0.84, blue: 0.34, alpha: 1)
        if e < 0.65 {
            let t = (e - 0.12) / 0.53
            return blend(base, secondary.blended(withFraction: 0.35, of: overdrive) ?? secondary, t: t)
        } else {
            let t = (e - 0.65) / 0.35
            let mid = blend(base, secondary.blended(withFraction: 0.35, of: overdrive) ?? secondary, t: 1)
            return blend(mid, plasmaGold, t: t * 0.72)
        }
    }

    private static func blend(_ a: NSColor, _ b: NSColor, t: CGFloat) -> NSColor {
        let ca = a.usingColorSpace(.sRGB) ?? a
        let cb = b.usingColorSpace(.sRGB) ?? b
        return ca.blended(withFraction: min(max(t, 0), 1), of: cb) ?? ca
    }
}

// MARK: - 预烘焙 GPU 粒子纹理（纯小尺寸轻量纹理，由 WindowServer GPU 合成）

@MainActor
private enum FXSprites {
    /// 20x20 柔和发光粒子（赛博电火花）
    static let spark: CGImage? = makeCGImage(width: 20, height: 20) { ctx, size in
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let colors = [
            NSColor.white.cgColor,
            NSColor.white.withAlphaComponent(0.75).cgColor,
            NSColor.white.withAlphaComponent(0.0).cgColor,
        ] as CFArray
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.35, 1]) {
            ctx.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: size.width / 2, options: [])
        }
    }

    /// 14x14 四角星芒（深空星海）
    static let star: CGImage? = makeCGImage(width: 14, height: 14) { ctx, size in
        let cx = size.width / 2, cy = size.height / 2
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.92).cgColor)
        ctx.fillEllipse(in: CGRect(x: cx - 1.6, y: cy - 1.6, width: 3.2, height: 3.2))
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.45).cgColor)
        ctx.setLineWidth(1.0)
        ctx.move(to: CGPoint(x: cx - 5.5, y: cy)); ctx.addLine(to: CGPoint(x: cx + 5.5, y: cy))
        ctx.move(to: CGPoint(x: cx, y: cy - 5.5)); ctx.addLine(to: CGPoint(x: cx, y: cy + 5.5))
        ctx.strokePath()
    }

    /// 168x116 预旋转明亮斜向流星纹理（左下为璀璨彗头星芒，右上为长拖尾，严格匹配 emissionLongitude = atan2(-88, -136)）
    static let meteorAngle: CGFloat = atan2(-88.0, -136.0)
    static let meteor: CGImage? = makeCGImage(width: 168, height: 116) { ctx, _ in
        let head = CGPoint(x: 16, y: 16)
        let tail = CGPoint(x: 152, y: 104)
        // 外层宽光晕拖尾
        ctx.saveGState()
        let outer = CGMutablePath()
        let dx = tail.x - head.x, dy = tail.y - head.y
        let len = hypot(dx, dy)
        let nx = -dy / len, ny = dx / len
        outer.move(to: CGPoint(x: head.x + nx * 4.2, y: head.y + ny * 4.2))
        outer.addLine(to: tail)
        outer.addLine(to: CGPoint(x: head.x - nx * 4.2, y: head.y - ny * 4.2))
        outer.closeSubpath()
        ctx.addPath(outer)
        ctx.clip()
        let outerColors = [
            NSColor.white.withAlphaComponent(0.98).cgColor,
            NSColor(srgbRed: 0.72, green: 0.93, blue: 1.0, alpha: 0.78).cgColor,
            NSColor(srgbRed: 0.50, green: 0.74, blue: 1.0, alpha: 0.30).cgColor,
            NSColor.clear.cgColor,
        ] as CFArray
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: outerColors, locations: [0, 0.25, 0.65, 1.0]) {
            ctx.drawLinearGradient(grad, start: head, end: tail, options: [])
        }
        ctx.restoreGState()

        // 锐利高亮内核线
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.92).cgColor)
        ctx.setLineWidth(1.5)
        ctx.move(to: head)
        ctx.addLine(to: CGPoint(x: head.x + dx * 0.45, y: head.y + dy * 0.45))
        ctx.strokePath()

        // 彗头璀璨星芒 + 光晕
        let headColors = [
            NSColor.white.cgColor,
            NSColor(srgbRed: 0.80, green: 0.96, blue: 1.0, alpha: 0.88).cgColor,
            NSColor.clear.cgColor,
        ] as CFArray
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: headColors, locations: [0, 0.42, 1.0]) {
            ctx.drawRadialGradient(grad, startCenter: head, startRadius: 0, endCenter: head, endRadius: 12.5, options: [])
        }
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.85).cgColor)
        ctx.setLineWidth(1.1)
        ctx.move(to: CGPoint(x: head.x - 8, y: head.y)); ctx.addLine(to: CGPoint(x: head.x + 8, y: head.y))
        ctx.move(to: CGPoint(x: head.x, y: head.y - 8)); ctx.addLine(to: CGPoint(x: head.x, y: head.y + 8))
        ctx.strokePath()
    }

    /// 24x24 温暖萤火微光圆点
    static let firefly: CGImage? = makeCGImage(width: 24, height: 24) { ctx, size in
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let colors = [
            NSColor.white.cgColor,
            NSColor(srgbRed: 1.0, green: 0.92, blue: 0.56, alpha: 0.85).cgColor,
            NSColor(srgbRed: 0.98, green: 0.80, blue: 0.25, alpha: 0.28).cgColor,
            NSColor.clear.cgColor,
        ] as CFArray
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.28, 0.62, 1.0]) {
            ctx.drawRadialGradient(grad, startCenter: c, startRadius: 0, endCenter: c, endRadius: size.width / 2, options: [])
        }
    }

    /// 18x18 轻盈虚化雪花
    static let snow: CGImage? = makeCGImage(width: 18, height: 18) { ctx, size in
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let colors = [
            NSColor.white.withAlphaComponent(0.95).cgColor,
            NSColor(srgbRed: 0.88, green: 0.95, blue: 1.0, alpha: 0.55).cgColor,
            NSColor.clear.cgColor,
        ] as CFArray
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.45, 1.0]) {
            ctx.drawRadialGradient(grad, startCenter: c, startRadius: 0, endCenter: c, endRadius: size.width / 2, options: [])
        }
    }

    /// 18x72 极细斜落霓虹雨丝（严格匹配 rainAngle = atan2(-62, -12)）
    static let rainAngle: CGFloat = atan2(-62.0, -12.0)
    static let rain: CGImage? = makeCGImage(width: 18, height: 72) { ctx, _ in
        let head = CGPoint(x: 3, y: 4)
        let tail = CGPoint(x: 15, y: 66)
        ctx.saveGState()
        let path = CGMutablePath()
        path.move(to: CGPoint(x: head.x - 0.9, y: head.y))
        path.addLine(to: CGPoint(x: head.x + 0.9, y: head.y))
        path.addLine(to: tail)
        path.closeSubpath()
        ctx.addPath(path)
        ctx.clip()
        let colors = [
            NSColor(srgbRed: 0.80, green: 0.96, blue: 1.0, alpha: 0.85).cgColor,
            NSColor(srgbRed: 0.50, green: 0.84, blue: 1.0, alpha: 0.35).cgColor,
            NSColor.clear.cgColor,
        ] as CFArray
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.45, 1.0]) {
            ctx.drawLinearGradient(grad, start: head, end: tail, options: [])
        }
        ctx.restoreGState()
    }

    /// 22x16 淡粉轻透樱花微瓣
    static let petal: CGImage? = makeCGImage(width: 22, height: 16) { ctx, _ in
        ctx.saveGState()
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 2, y: 8))
        path.addCurve(to: CGPoint(x: 20, y: 8), control1: CGPoint(x: 7, y: 15), control2: CGPoint(x: 15, y: 15))
        path.addCurve(to: CGPoint(x: 2, y: 8), control1: CGPoint(x: 15, y: 1), control2: CGPoint(x: 7, y: 1))
        path.closeSubpath()
        ctx.addPath(path)
        ctx.clip()
        let colors = [
            NSColor(srgbRed: 1.0, green: 0.88, blue: 0.93, alpha: 0.92).cgColor,
            NSColor(srgbRed: 1.0, green: 0.68, blue: 0.80, alpha: 0.72).cgColor,
            NSColor(srgbRed: 0.98, green: 0.56, blue: 0.72, alpha: 0.40).cgColor,
        ] as CFArray
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.55, 1.0]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: 2, y: 14), end: CGPoint(x: 20, y: 2), options: [])
        }
        ctx.restoreGState()
    }

    private static func makeCGImage(width: Int, height: Int, draw: (CGContext, CGSize) -> Void) -> CGImage? {
        guard let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        draw(ctx, CGSize(width: width, height: height))
        return ctx.makeImage()
    }
}

// MARK: - 幕布单屏渲染状态

struct BackdropState: Equatable {
    var look: CurtainLook
    var primaryColor: NSColor
    var secondaryColor: NSColor
    /// 当前活跃窗口在这块屏内部（NS 左下原点）的局部坐标；nil 表示这块屏目前没有聚焦窗口
    var activeWindowRect: CGRect?
    /// 场景名称与专注时长水印（如「💻 代码与终端 · 专注 24m」）
    var sceneBadge: String
    /// 底部轻量提示
    var hint: String
    var reduceMotion: Bool

    var effectsEnabled: Bool { look.effectsEnabled(reduceMotion: reduceMotion) }
    var animatedLook: CurtainLook? { effectsEnabled ? look : nil }
    var staticAura: Bool { reduceMotion && look != .wallpaper && look != .glass }
}

private extension CAEmitterLayer {
    /// 切走时立即停发并隐藏已有粒子，避免在新样式上继续飘几秒。
    func setEmission(_ rate: Float) {
        guard birthRate != rate || isHidden != (rate == 0) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        birthRate = rate
        isHidden = rate == 0
        CATransaction.commit()
    }
}

// MARK: - 1. 底层幕布视图（贴在所有窗口下面，纯原生 CoreAnimation GPU 渲染）

@MainActor
final class BackdropNSView: NSView {
    var onDoubleClick: () -> Void = {}

    private let glassView = NSVisualEffectView()
    private let baseTintLayer = CAGradientLayer()
    private let dotGridLayer = CALayer()
    private let scanlineLayer = CAGradientLayer()
    private let starEmitter = CAEmitterLayer()
    private let meteorEmitter = CAEmitterLayer()
    private let spotlightDimLayer = CAShapeLayer()
    private let auraLayer = CAGradientLayer()
    private let orbLayer = CAGradientLayer()
    private let windowRimLayer = CAShapeLayer()
    private let badgeLayer = CATextLayer()
    private let hintLayer = CATextLayer()

    private var currentState: BackdropState?
    private var renderedBounds: CGRect = .null
    private var typingEnergy: CGFloat = 0

    private static let dotPatternColor: CGColor = {
        let tile: CGFloat = 24
        let img = NSImage(size: NSSize(width: tile, height: tile), flipped: false) { _ in
            NSColor.white.withAlphaComponent(0.24).setFill()
            NSBezierPath(ovalIn: NSRect(x: tile / 2 - 1.2, y: tile / 2 - 1.2, width: 2.4, height: 2.4)).fill()
            return true
        }
        return NSColor(patternImage: img).cgColor
    }()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        guard let root = layer else { return }
        root.backgroundColor = NSColor.clear.cgColor
        root.masksToBounds = true

        glassView.material = .underWindowBackground
        glassView.blendingMode = .behindWindow
        glassView.state = .active
        glassView.autoresizingMask = [.width, .height]
        glassView.frame = bounds
        addSubview(glassView)

        baseTintLayer.startPoint = CGPoint(x: 0, y: 1)
        baseTintLayer.endPoint = CGPoint(x: 1, y: 0)
        root.addSublayer(baseTintLayer)

        dotGridLayer.backgroundColor = Self.dotPatternColor
        dotGridLayer.opacity = 0
        root.addSublayer(dotGridLayer)

        // 赛博扫光带（GPU 自动循环平移）
        scanlineLayer.startPoint = CGPoint(x: 0.5, y: 0)
        scanlineLayer.endPoint = CGPoint(x: 0.5, y: 1)
        scanlineLayer.locations = [0.0, 0.5, 1.0]
        scanlineLayer.opacity = 0
        root.addSublayer(scanlineLayer)

        // 深空微闪星海
        starEmitter.emitterShape = .rectangle
        starEmitter.renderMode = .additive
        starEmitter.birthRate = 0
        let starCell = CAEmitterCell()
        starCell.contents = FXSprites.star
        starCell.birthRate = 6.0
        starCell.lifetime = 5.5
        starCell.lifetimeRange = 2.5
        starCell.scale = 0.42
        starCell.scaleRange = 0.35
        starCell.alphaSpeed = -0.16
        starCell.color = NSColor(srgbRed: 0.85, green: 0.92, blue: 1.0, alpha: 0.72).cgColor
        starEmitter.emitterCells = [starCell]
        root.addSublayer(starEmitter)

        // 底层大流星雨（在留白桌面/双屏/小窗口后清晰可见）
        meteorEmitter.emitterShape = .rectangle
        meteorEmitter.renderMode = .additive
        meteorEmitter.birthRate = 0
        let meteorCell = CAEmitterCell()
        meteorCell.contents = FXSprites.meteor
        meteorCell.birthRate = 1.4
        meteorCell.lifetime = 1.9
        meteorCell.lifetimeRange = 0.6
        meteorCell.velocity = 620
        meteorCell.velocityRange = 260
        meteorCell.emissionLongitude = FXSprites.meteorAngle
        meteorCell.emissionRange = 0.04
        meteorCell.scale = 0.95
        meteorCell.scaleRange = 0.45
        meteorCell.alphaSpeed = -0.42
        meteorCell.color = NSColor(srgbRed: 0.86, green: 0.95, blue: 1.0, alpha: 0.95).cgColor
        meteorEmitter.emitterCells = [meteorCell]
        root.addSublayer(meteorEmitter)

        spotlightDimLayer.fillRule = .evenOdd
        spotlightDimLayer.fillColor = NSColor.black.withAlphaComponent(0.56).cgColor
        spotlightDimLayer.opacity = 0
        root.addSublayer(spotlightDimLayer)

        auraLayer.type = .radial
        auraLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        auraLayer.endPoint = CGPoint(x: 1.0, y: 1.0)
        auraLayer.locations = [0.0, 0.38, 0.74, 1.0]
        auraLayer.opacity = 0
        root.addSublayer(auraLayer)

        orbLayer.type = .radial
        orbLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        orbLayer.endPoint = CGPoint(x: 1.0, y: 1.0)
        orbLayer.locations = [0.0, 0.48, 1.0]
        orbLayer.opacity = 0
        root.addSublayer(orbLayer)

        windowRimLayer.fillColor = NSColor.clear.cgColor
        windowRimLayer.lineWidth = 6.0
        windowRimLayer.opacity = 0
        root.addSublayer(windowRimLayer)

        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        badgeLayer.contentsScale = scale
        badgeLayer.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        badgeLayer.fontSize = 13
        badgeLayer.foregroundColor = NSColor.white.withAlphaComponent(0.75).cgColor
        badgeLayer.alignmentMode = .left
        badgeLayer.shadowColor = NSColor.black.cgColor
        badgeLayer.shadowOpacity = 0.55
        badgeLayer.shadowRadius = 4
        badgeLayer.shadowOffset = CGSize(width: 0, height: -1)
        root.addSublayer(badgeLayer)

        hintLayer.contentsScale = scale
        hintLayer.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        hintLayer.fontSize = 12
        hintLayer.foregroundColor = NSColor.white.withAlphaComponent(0.48).cgColor
        hintLayer.alignmentMode = .center
        hintLayer.shadowColor = NSColor.black.cgColor
        hintLayer.shadowOpacity = 0.5
        hintLayer.shadowRadius = 3
        hintLayer.shadowOffset = CGSize(width: 0, height: -1)
        root.addSublayer(hintLayer)

        let dbl = NSClickGestureRecognizer(target: self, action: #selector(handleDoubleClick))
        dbl.numberOfClicksRequired = 2
        addGestureRecognizer(dbl)
    }

    @objc private func handleDoubleClick() { onDoubleClick() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateTextScale()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateTextScale()
    }

    private func updateTextScale() {
        guard let scale = window?.backingScaleFactor else { return }
        badgeLayer.contentsScale = scale
        hintLayer.contentsScale = scale
    }

    override func layout() {
        super.layout()
        glassView.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        baseTintLayer.frame = bounds
        dotGridLayer.frame = bounds
        scanlineLayer.frame = CGRect(x: 0, y: bounds.height * 0.5, width: bounds.width, height: 140)
        starEmitter.frame = bounds
        starEmitter.emitterPosition = CGPoint(x: bounds.midX, y: bounds.midY)
        starEmitter.emitterSize = bounds.size
        meteorEmitter.frame = bounds
        meteorEmitter.emitterPosition = CGPoint(x: bounds.width * 0.68, y: bounds.height * 0.92)
        meteorEmitter.emitterSize = CGSize(width: bounds.width * 1.15, height: bounds.height * 0.35)
        spotlightDimLayer.frame = bounds
        windowRimLayer.frame = bounds
        badgeLayer.frame = CGRect(x: 24, y: 24, width: min(bounds.width * 0.45, 420), height: 22)
        hintLayer.frame = CGRect(x: 40, y: 24, width: max(200, bounds.width - 80), height: 20)
        CATransaction.commit()
        if let st = currentState { apply(st, animated: false) }
    }

    func pause() {
        currentState = nil  // 隐藏时 layout() 也不能重启动画
        typingEnergy = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stopScanline()
        stopOrbDrift()
        stopAuroraDrift()
        starEmitter.setEmission(0)
        meteorEmitter.setEmission(0)
        CATransaction.commit()
    }

    func apply(_ state: BackdropState, animated: Bool = true) {
        guard currentState != state || renderedBounds != bounds else { return }
        let old = currentState?.animatedLook, next = state.animatedLook
        currentState = state

        let p = state.primaryColor
        let s = state.secondaryColor
        let b = bounds
        let winRect = state.activeWindowRect

        CATransaction.begin()
        CATransaction.setDisableActions(!animated || state.reduceMotion)
        CATransaction.setAnimationDuration(0.38)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))

        // 扫光只依赖高度，光球轨迹依赖宽高，极光使用归一化坐标。焦点或水印变化保留循环相位。
        if old == .cyber && (next != .cyber || renderedBounds.height != b.height) { stopScanline() }
        if (old == .aura || old == .auto) && (old != next || renderedBounds.size != b.size) { stopOrbDrift() }
        if old == .stage && next != .stage { stopAuroraDrift() }
        renderedBounds = b
        if !state.effectsEnabled { typingEnergy = 0 }
        starEmitter.setEmission(next == .meteor ? 1 : 0)
        if next != .meteor { meteorEmitter.setEmission(0) }

        switch state.staticAura ? .aura : state.look {
        case .glass:
            glassView.isHidden = false
            baseTintLayer.colors = [
                NSColor.black.withAlphaComponent(0.28).cgColor,
                NSColor.purple.withAlphaComponent(0.10).cgColor,
                NSColor.black.withAlphaComponent(0.36).cgColor,
            ]
            baseTintLayer.opacity = 1
            dotGridLayer.opacity = 0
            spotlightDimLayer.opacity = 0
            auraLayer.opacity = 0
            windowRimLayer.opacity = 0
            badgeLayer.opacity = state.sceneBadge.isEmpty ? 0 : 0.6

        case .wallpaper:
            glassView.isHidden = true
            baseTintLayer.colors = [
                NSColor.clear.cgColor,
                NSColor.clear.cgColor,
                NSColor.black.withAlphaComponent(0.16).cgColor,
            ]
            baseTintLayer.opacity = 1
            dotGridLayer.opacity = 0
            spotlightDimLayer.opacity = 0
            auraLayer.opacity = 0
            windowRimLayer.opacity = 0
            badgeLayer.opacity = 0

        case .cyber:
            glassView.isHidden = true
            baseTintLayer.colors = [
                NSColor(srgbRed: 0.03, green: 0.05, blue: 0.09, alpha: 0.96).cgColor,
                p.withAlphaComponent(0.24).cgColor,
                NSColor(srgbRed: 0.05, green: 0.03, blue: 0.12, alpha: 0.96).cgColor,
            ]
            baseTintLayer.opacity = 1
            dotGridLayer.opacity = 0.95
            spotlightDimLayer.opacity = 0
            updateAura(around: winRect, in: b, primary: p, secondary: s, alpha: 0.82, spread: 260)
            updateRim(around: winRect, color: p, alpha: 0.92, lineWidth: 7.0)
            startScanline(color: p)
            badgeLayer.opacity = state.sceneBadge.isEmpty ? 0 : 0.88

        case .meteor:
            glassView.isHidden = true
            baseTintLayer.colors = [
                NSColor(srgbRed: 0.02, green: 0.04, blue: 0.11, alpha: 0.95).cgColor,
                NSColor(srgbRed: 0.06, green: 0.06, blue: 0.19, alpha: 0.92).cgColor,
                p.withAlphaComponent(0.32).cgColor,
            ]
            baseTintLayer.opacity = 1
            dotGridLayer.opacity = 0
            spotlightDimLayer.opacity = 0
            updateAura(around: winRect, in: b, primary: p, secondary: s, alpha: 0.58, spread: 240)
            updateRim(around: winRect, color: p, alpha: 0.60, lineWidth: 4.5)
            badgeLayer.opacity = state.sceneBadge.isEmpty ? 0 : 0.85

        case .firefly:
            glassView.isHidden = true
            baseTintLayer.colors = [
                NSColor(srgbRed: 0.03, green: 0.07, blue: 0.06, alpha: 0.94).cgColor,
                NSColor(srgbRed: 0.06, green: 0.10, blue: 0.08, alpha: 0.90).cgColor,
                NSColor(srgbRed: 0.12, green: 0.11, blue: 0.05, alpha: 0.88).cgColor,
            ]
            baseTintLayer.opacity = 1
            dotGridLayer.opacity = 0
            spotlightDimLayer.opacity = 0
            updateAura(around: winRect, in: b, primary: NSColor(srgbRed: 0.96, green: 0.82, blue: 0.34, alpha: 1), secondary: p, alpha: 0.42, spread: 240)
            updateRim(around: winRect, color: NSColor(srgbRed: 0.95, green: 0.84, blue: 0.42, alpha: 1), alpha: 0.48, lineWidth: 4.0)
            badgeLayer.opacity = state.sceneBadge.isEmpty ? 0 : 0.85

        case .snow:
            glassView.isHidden = true
            baseTintLayer.colors = [
                NSColor(srgbRed: 0.05, green: 0.08, blue: 0.15, alpha: 0.93).cgColor,
                NSColor(srgbRed: 0.08, green: 0.12, blue: 0.21, alpha: 0.90).cgColor,
                p.withAlphaComponent(0.24).cgColor,
            ]
            baseTintLayer.opacity = 1
            dotGridLayer.opacity = 0
            spotlightDimLayer.opacity = 0
            updateAura(around: winRect, in: b, primary: NSColor(srgbRed: 0.78, green: 0.90, blue: 1.0, alpha: 1), secondary: p, alpha: 0.42, spread: 230)
            updateRim(around: winRect, color: NSColor(srgbRed: 0.80, green: 0.92, blue: 1.0, alpha: 1), alpha: 0.48, lineWidth: 4.0)
            badgeLayer.opacity = state.sceneBadge.isEmpty ? 0 : 0.85

        case .rain:
            glassView.isHidden = true
            baseTintLayer.colors = [
                NSColor(srgbRed: 0.03, green: 0.05, blue: 0.10, alpha: 0.95).cgColor,
                NSColor(srgbRed: 0.05, green: 0.08, blue: 0.15, alpha: 0.93).cgColor,
                p.withAlphaComponent(0.26).cgColor,
            ]
            baseTintLayer.opacity = 1
            dotGridLayer.opacity = 0
            spotlightDimLayer.opacity = 0
            updateAura(around: winRect, in: b, primary: p, secondary: NSColor(srgbRed: 0.24, green: 0.72, blue: 1.0, alpha: 1), alpha: 0.50, spread: 240)
            updateRim(around: winRect, color: p, alpha: 0.55, lineWidth: 4.5)
            badgeLayer.opacity = state.sceneBadge.isEmpty ? 0 : 0.85

        case .petals:
            glassView.isHidden = true
            baseTintLayer.colors = [
                NSColor(srgbRed: 0.11, green: 0.06, blue: 0.10, alpha: 0.92).cgColor,
                NSColor(srgbRed: 0.15, green: 0.08, blue: 0.14, alpha: 0.88).cgColor,
                NSColor(srgbRed: 0.26, green: 0.12, blue: 0.20, alpha: 0.84).cgColor,
            ]
            baseTintLayer.opacity = 1
            dotGridLayer.opacity = 0
            spotlightDimLayer.opacity = 0
            updateAura(around: winRect, in: b, primary: NSColor(srgbRed: 1.0, green: 0.68, blue: 0.82, alpha: 1), secondary: p, alpha: 0.44, spread: 240)
            updateRim(around: winRect, color: NSColor(srgbRed: 1.0, green: 0.72, blue: 0.84, alpha: 1), alpha: 0.48, lineWidth: 4.0)
            badgeLayer.opacity = state.sceneBadge.isEmpty ? 0 : 0.85

        case .aura, .auto:
            glassView.isHidden = true
            baseTintLayer.colors = [
                p.withAlphaComponent(0.22).cgColor,
                NSColor(srgbRed: 0.04, green: 0.05, blue: 0.10, alpha: 0.72).cgColor,
                s.withAlphaComponent(0.26).cgColor,
            ]
            baseTintLayer.opacity = 1
            dotGridLayer.opacity = 0
            spotlightDimLayer.opacity = 0
            updateAura(around: winRect, in: b, primary: p, secondary: s, alpha: state.staticAura ? 0.38 : 0.86, spread: 280)
            if state.effectsEnabled { startOrbDrift(in: b, color: s) }
            updateRim(around: winRect, color: p, alpha: state.staticAura ? 0.35 : 0.85, lineWidth: state.staticAura ? 3 : 6.5)
            badgeLayer.opacity = state.sceneBadge.isEmpty ? 0 : 0.82

        case .spotlight:
            glassView.isHidden = true
            baseTintLayer.opacity = 0
            dotGridLayer.opacity = 0
            updateSpotlight(around: winRect, in: b)
            updateAura(around: winRect, in: b, primary: p, secondary: s, alpha: 0.65, spread: 200)
            updateRim(around: winRect, color: p, alpha: 0.90, lineWidth: 6.0)
            badgeLayer.opacity = state.sceneBadge.isEmpty ? 0 : 0.78

        case .grid:
            glassView.isHidden = false
            baseTintLayer.colors = [
                NSColor(srgbRed: 0.04, green: 0.06, blue: 0.10, alpha: 0.90).cgColor,
                NSColor(srgbRed: 0.06, green: 0.07, blue: 0.14, alpha: 0.92).cgColor,
            ]
            baseTintLayer.opacity = 1
            dotGridLayer.opacity = 1.0
            spotlightDimLayer.opacity = 0
            updateAura(around: winRect, in: b, primary: p, secondary: s, alpha: 0.72, spread: 240)
            updateRim(around: winRect, color: p, alpha: 0.85, lineWidth: 5.5)
            badgeLayer.opacity = state.sceneBadge.isEmpty ? 0 : 0.86

        case .stage:
            glassView.isHidden = true
            baseTintLayer.colors = [
                p.withAlphaComponent(0.46).cgColor,
                NSColor(srgbRed: 0.05, green: 0.06, blue: 0.13, alpha: 0.86).cgColor,
                s.withAlphaComponent(0.50).cgColor,
            ]
            baseTintLayer.opacity = 1
            dotGridLayer.opacity = 0
            spotlightDimLayer.opacity = 0
            startAuroraDrift()
            updateAura(around: winRect, in: b, primary: p, secondary: s, alpha: 0.76, spread: 280)
            updateRim(around: winRect, color: p, alpha: 0.75, lineWidth: 5.5)
            badgeLayer.opacity = state.sceneBadge.isEmpty ? 0 : 0.92
        }

        badgeLayer.string = state.sceneBadge
        hintLayer.string = state.hint
        CATransaction.commit()
        setTypingEnergy(typingEnergy)
    }

    func setTypingEnergy(_ energy: CGFloat) {
        guard let st = currentState, st.effectsEnabled else { return }
        typingEnergy = min(max(energy, 0), 1)
        let hot = AppColorExtractor.energized(st.primaryColor, secondary: st.secondaryColor, energy: typingEnergy)

        CATransaction.begin()
        CATransaction.setAnimationDuration(0.10)
        if st.look == .meteor {
            meteorEmitter.setEmission(Float(1.0 + typingEnergy * 3.5))
        }
        if st.look == .cyber || st.look == .aura || st.look == .grid || st.look == .stage || st.look == .spotlight {
            windowRimLayer.strokeColor = hot.withAlphaComponent(min(1.0, 0.75 + typingEnergy * 0.25)).cgColor
            windowRimLayer.shadowColor = hot.cgColor
            windowRimLayer.shadowRadius = 18 + typingEnergy * 24
            if st.look == .cyber {
                scanlineLayer.opacity = Float(0.22 + typingEnergy * 0.45)
            }
        }
        CATransaction.commit()
    }

    private func updateAura(around rect: CGRect?, in b: CGRect, primary p: NSColor, secondary s: NSColor, alpha: CGFloat, spread: CGFloat) {
        let target: CGRect
        if let rect {
            target = rect.insetBy(dx: -spread, dy: -spread)
        } else {
            let w = b.width * 0.78, h = b.height * 0.78
            target = CGRect(x: b.midX - w / 2, y: b.midY - h / 2, width: w, height: h)
        }
        auraLayer.frame = target
        auraLayer.colors = [
            p.withAlphaComponent(alpha).cgColor,
            s.withAlphaComponent(alpha * 0.65).cgColor,
            p.withAlphaComponent(alpha * 0.24).cgColor,
            NSColor.clear.cgColor,
        ]
        auraLayer.opacity = 1
    }

    private func updateRim(around rect: CGRect?, color: NSColor, alpha: CGFloat, lineWidth: CGFloat) {
        guard let rect else {
            windowRimLayer.opacity = 0
            return
        }
        let expanded = rect.insetBy(dx: -4, dy: -4)
        windowRimLayer.lineWidth = lineWidth
        windowRimLayer.path = CGPath(roundedRect: expanded, cornerWidth: 14, cornerHeight: 14, transform: nil)
        windowRimLayer.strokeColor = color.withAlphaComponent(alpha).cgColor
        windowRimLayer.shadowColor = color.cgColor
        windowRimLayer.shadowRadius = 22
        windowRimLayer.shadowOpacity = Float(min(1.0, alpha))
        windowRimLayer.shadowOffset = .zero
        windowRimLayer.opacity = 1
    }

    private func updateSpotlight(around rect: CGRect?, in b: CGRect) {
        let path = CGMutablePath()
        path.addRect(b)
        if let rect {
            let hole = rect.insetBy(dx: -14, dy: -14)
            path.addPath(CGPath(roundedRect: hole, cornerWidth: 16, cornerHeight: 16, transform: nil))
        }
        spotlightDimLayer.path = path
        spotlightDimLayer.opacity = 1
    }

    private func startScanline(color: NSColor) {
        scanlineLayer.colors = [
            NSColor.clear.cgColor,
            color.withAlphaComponent(0.55).cgColor,
            NSColor.clear.cgColor,
        ]
        scanlineLayer.opacity = 0.24
        if scanlineLayer.animation(forKey: "scanSweep") == nil {
            let anim = CABasicAnimation(keyPath: "position.y")
            anim.fromValue = bounds.height + 90
            anim.toValue = -90
            anim.duration = 4.6
            anim.repeatCount = .infinity
            anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            scanlineLayer.add(anim, forKey: "scanSweep")
        }
    }

    private func stopScanline() {
        scanlineLayer.removeAnimation(forKey: "scanSweep")
        scanlineLayer.opacity = 0
    }

    private func startOrbDrift(in b: CGRect, color: NSColor) {
        let sz = max(b.width, b.height) * 0.65
        orbLayer.frame = CGRect(x: b.midX - sz / 2, y: b.midY - sz / 2, width: sz, height: sz)
        orbLayer.colors = [
            color.withAlphaComponent(0.65).cgColor,
            color.withAlphaComponent(0.24).cgColor,
            NSColor.clear.cgColor,
        ]
        orbLayer.opacity = 0.90
        if orbLayer.animation(forKey: "orbDrift") == nil {
            let anim = CABasicAnimation(keyPath: "position")
            anim.fromValue = CGPoint(x: b.width * 0.25, y: b.height * 0.72)
            anim.toValue = CGPoint(x: b.width * 0.78, y: b.height * 0.28)
            anim.duration = 7.5
            anim.autoreverses = true
            anim.repeatCount = .infinity
            anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            orbLayer.add(anim, forKey: "orbDrift")
        }
    }

    private func stopOrbDrift() {
        orbLayer.removeAnimation(forKey: "orbDrift")
        orbLayer.opacity = 0
    }

    private func startAuroraDrift() {
        if baseTintLayer.animation(forKey: "auroraStart") == nil {
            let a1 = CABasicAnimation(keyPath: "startPoint")
            a1.fromValue = CGPoint(x: 0.0, y: 1.0)
            a1.toValue = CGPoint(x: 0.45, y: 0.95)
            a1.duration = 6.5
            a1.autoreverses = true
            a1.repeatCount = .infinity
            a1.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            baseTintLayer.add(a1, forKey: "auroraStart")

            let a2 = CABasicAnimation(keyPath: "endPoint")
            a2.fromValue = CGPoint(x: 1.0, y: 0.0)
            a2.toValue = CGPoint(x: 0.55, y: 0.05)
            a2.duration = 8.0
            a2.autoreverses = true
            a2.repeatCount = .infinity
            a2.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            baseTintLayer.add(a2, forKey: "auroraEnd")
        }
    }

    private func stopAuroraDrift() {
        baseTintLayer.removeAnimation(forKey: "auroraStart")
        baseTintLayer.removeAnimation(forKey: "auroraEnd")
    }
}

// MARK: - 2. 前景穿透灯效层（鼠标穿透，平铺满屏时也能看到边缘灯效）

@MainActor
final class AmbientOverlayNSView: NSView {
    private let topEdge = CAGradientLayer()
    private let bottomEdge = CAGradientLayer()
    private let leftEdge = CAGradientLayer()
    private let rightEdge = CAGradientLayer()

    /// 聚焦窗口外圈霓虹发光描边（空心，绝不挡窗口内任何文字）
    private let focusRimLayer = CAShapeLayer()
    /// 科技点阵专用的四角 HUD 发光准星
    private let bracketLayer = CAShapeLayer()
    /// 敲字爆发电火花（赛博模式：沿聚焦窗口底边/侧边升起细碎火花）
    private let sparkEmitter = CAEmitterLayer()
    /// 明亮半透明斜掠流星雨（流星雨模式：100% 穿透不挡视线和点击）
    private let meteorOverlayEmitter = CAEmitterLayer()
    /// 萤火微尘（温暖漂浮呼吸光点）
    private let fireflyEmitter = CAEmitterLayer()
    /// 静谧飘雪（轻盈虚化微雪随微风缓落）
    private let snowEmitter = CAEmitterLayer()
    /// 赛博细雨（极细半透明霓虹雨丝斜落）
    private let rainEmitter = CAEmitterLayer()
    /// 樱花微瓣（淡粉轻透花瓣旋转缓飘）
    private let petalEmitter = CAEmitterLayer()

    private var currentState: BackdropState?
    private var renderedBounds: CGRect = .null
    private var typingEnergy: CGFloat = 0
    private var dragging = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        guard let root = layer else { return }
        root.backgroundColor = NSColor.clear.cgColor
        root.masksToBounds = true

        // 四边流光 Ambilight（像飞利浦流光溢彩一样贴着屏幕四周边缘泛光）
        topEdge.startPoint = CGPoint(x: 0.5, y: 1); topEdge.endPoint = CGPoint(x: 0.5, y: 0)
        bottomEdge.startPoint = CGPoint(x: 0.5, y: 0); bottomEdge.endPoint = CGPoint(x: 0.5, y: 1)
        leftEdge.startPoint = CGPoint(x: 0, y: 0.5); leftEdge.endPoint = CGPoint(x: 1, y: 0.5)
        rightEdge.startPoint = CGPoint(x: 1, y: 0.5); rightEdge.endPoint = CGPoint(x: 0, y: 0.5)
        for edge in [topEdge, bottomEdge, leftEdge, rightEdge] {
            edge.opacity = 0
            root.addSublayer(edge)
        }

        focusRimLayer.fillColor = NSColor.clear.cgColor
        focusRimLayer.lineWidth = 2.4
        focusRimLayer.lineJoin = .round
        focusRimLayer.opacity = 0
        root.addSublayer(focusRimLayer)

        bracketLayer.fillColor = NSColor.clear.cgColor
        bracketLayer.lineWidth = 3.0
        bracketLayer.lineCap = .round
        bracketLayer.lineJoin = .round
        bracketLayer.opacity = 0
        root.addSublayer(bracketLayer)

        // 赛博敲字电火花（默认 0，打字时才迸发）
        sparkEmitter.emitterShape = .line
        sparkEmitter.renderMode = .additive
        sparkEmitter.birthRate = 0
        let sparkCell = CAEmitterCell()
        sparkCell.name = "spark"
        sparkCell.contents = FXSprites.spark
        sparkCell.birthRate = 26
        sparkCell.lifetime = 0.85
        sparkCell.lifetimeRange = 0.35
        sparkCell.velocity = 95
        sparkCell.velocityRange = 65
        sparkCell.emissionLongitude = .pi / 2
        sparkCell.emissionRange = .pi * 0.45
        sparkCell.yAcceleration = -40
        sparkCell.scale = 0.34
        sparkCell.scaleRange = 0.22
        sparkCell.scaleSpeed = -0.25
        sparkCell.alphaSpeed = -1.1
        sparkCell.color = NSColor(srgbRed: 0.20, green: 0.94, blue: 1.0, alpha: 0.95).cgColor
        sparkEmitter.emitterCells = [sparkCell]
        root.addSublayer(sparkEmitter)

        // 明亮前景流星雨（双层流星：银蓝主流星 + 暖金长尾彗星，100% 穿透不挡点击）
        meteorOverlayEmitter.emitterShape = .rectangle
        meteorOverlayEmitter.renderMode = .additive
        meteorOverlayEmitter.birthRate = 0
        let mCell = CAEmitterCell()
        mCell.contents = FXSprites.meteor
        mCell.birthRate = 1.25
        mCell.lifetime = 1.60
        mCell.lifetimeRange = 0.45
        mCell.velocity = 820
        mCell.velocityRange = 260
        mCell.emissionLongitude = FXSprites.meteorAngle
        mCell.emissionRange = 0.03
        mCell.scale = 0.96
        mCell.scaleRange = 0.34
        mCell.alphaSpeed = -0.38
        mCell.color = NSColor(srgbRed: 0.88, green: 0.96, blue: 1.0, alpha: 0.88).cgColor

        let mGold = CAEmitterCell()
        mGold.contents = FXSprites.meteor
        mGold.birthRate = 0.42
        mGold.lifetime = 1.85
        mGold.lifetimeRange = 0.40
        mGold.velocity = 660
        mGold.velocityRange = 180
        mGold.emissionLongitude = FXSprites.meteorAngle
        mGold.emissionRange = 0.025
        mGold.scale = 1.12
        mGold.scaleRange = 0.28
        mGold.alphaSpeed = -0.34
        mGold.color = NSColor(srgbRed: 1.0, green: 0.90, blue: 0.72, alpha: 0.82).cgColor
        meteorOverlayEmitter.emitterCells = [mCell, mGold]
        root.addSublayer(meteorOverlayEmitter)

        // 萤火微尘：温暖金绿微光在屏幕自由漂浮呼吸，治愈完全不挡字
        fireflyEmitter.emitterShape = .rectangle
        fireflyEmitter.renderMode = .additive
        fireflyEmitter.birthRate = 0
        let ffWarm = CAEmitterCell()
        ffWarm.contents = FXSprites.firefly
        ffWarm.birthRate = 2.6
        ffWarm.lifetime = 6.5
        ffWarm.lifetimeRange = 2.5
        ffWarm.velocity = 18
        ffWarm.velocityRange = 14
        ffWarm.emissionRange = .pi * 2
        ffWarm.yAcceleration = 3
        ffWarm.scale = 0.52
        ffWarm.scaleRange = 0.30
        ffWarm.alphaRange = 0.30
        ffWarm.alphaSpeed = -0.14
        ffWarm.color = NSColor(srgbRed: 1.0, green: 0.88, blue: 0.45, alpha: 0.68).cgColor

        let ffMint = CAEmitterCell()
        ffMint.contents = FXSprites.firefly
        ffMint.birthRate = 1.4
        ffMint.lifetime = 7.0
        ffMint.lifetimeRange = 2.5
        ffMint.velocity = 14
        ffMint.velocityRange = 10
        ffMint.emissionRange = .pi * 2
        ffMint.scale = 0.42
        ffMint.scaleRange = 0.24
        ffMint.alphaSpeed = -0.13
        ffMint.color = NSColor(srgbRed: 0.56, green: 0.98, blue: 0.74, alpha: 0.58).cgColor
        fireflyEmitter.emitterCells = [ffWarm, ffMint]
        root.addSublayer(fireflyEmitter)

        // 静谧飘雪：极轻盈虚化雪花随微风缓缓飘落
        snowEmitter.emitterShape = .line
        snowEmitter.renderMode = .unordered
        snowEmitter.birthRate = 0
        let snowNear = CAEmitterCell()
        snowNear.contents = FXSprites.snow
        snowNear.birthRate = 5.5
        snowNear.lifetime = 16.0
        snowNear.lifetimeRange = 4.0
        snowNear.velocity = 44
        snowNear.velocityRange = 22
        snowNear.emissionLongitude = -.pi / 2
        snowNear.emissionRange = 0.28
        snowNear.xAcceleration = 10
        snowNear.scale = 0.48
        snowNear.scaleRange = 0.30
        snowNear.alphaRange = 0.25
        snowNear.alphaSpeed = -0.04
        snowNear.color = NSColor(srgbRed: 0.92, green: 0.96, blue: 1.0, alpha: 0.52).cgColor
        snowEmitter.emitterCells = [snowNear]
        root.addSublayer(snowEmitter)

        // 赛博细雨：深夜 Lo-Fi 极细斜雨丝
        rainEmitter.emitterShape = .line
        rainEmitter.renderMode = .additive
        rainEmitter.birthRate = 0
        let rainCell = CAEmitterCell()
        rainCell.contents = FXSprites.rain
        rainCell.birthRate = 18.0
        rainCell.lifetime = 1.8
        rainCell.lifetimeRange = 0.5
        rainCell.velocity = 920
        rainCell.velocityRange = 240
        rainCell.emissionLongitude = FXSprites.rainAngle
        rainCell.emissionRange = 0.02
        rainCell.scale = 0.85
        rainCell.scaleRange = 0.35
        rainCell.alphaSpeed = -0.25
        rainCell.color = NSColor(srgbRed: 0.68, green: 0.90, blue: 1.0, alpha: 0.36).cgColor
        rainEmitter.emitterCells = [rainCell]
        root.addSublayer(rainEmitter)

        // 樱花微瓣：轻透樱瓣旋转斜飘
        petalEmitter.emitterShape = .line
        petalEmitter.renderMode = .unordered
        petalEmitter.birthRate = 0
        let petalCell = CAEmitterCell()
        petalCell.contents = FXSprites.petal
        petalCell.birthRate = 2.6
        petalCell.lifetime = 14.0
        petalCell.lifetimeRange = 4.0
        petalCell.velocity = 62
        petalCell.velocityRange = 26
        petalCell.emissionLongitude = -.pi * 0.68
        petalCell.emissionRange = 0.25
        petalCell.xAcceleration = -12
        petalCell.yAcceleration = -6
        petalCell.spin = 0.9
        petalCell.spinRange = 1.2
        petalCell.scale = 0.62
        petalCell.scaleRange = 0.28
        petalCell.alphaSpeed = -0.04
        petalCell.color = NSColor(srgbRed: 1.0, green: 0.86, blue: 0.92, alpha: 0.56).cgColor
        petalEmitter.emitterCells = [petalCell]
        root.addSublayer(petalEmitter)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        focusRimLayer.frame = bounds
        bracketLayer.frame = bounds
        sparkEmitter.frame = bounds
        meteorOverlayEmitter.frame = bounds
        meteorOverlayEmitter.emitterPosition = CGPoint(x: bounds.width * 0.68, y: bounds.height * 0.94)
        meteorOverlayEmitter.emitterSize = CGSize(width: bounds.width * 1.20, height: bounds.height * 0.34)
        fireflyEmitter.frame = bounds
        fireflyEmitter.emitterPosition = CGPoint(x: bounds.midX, y: bounds.midY)
        fireflyEmitter.emitterSize = bounds.size
        snowEmitter.frame = bounds
        snowEmitter.emitterPosition = CGPoint(x: bounds.midX - bounds.width * 0.1, y: bounds.height + 12)
        snowEmitter.emitterSize = CGSize(width: bounds.width * 1.25, height: 1)
        rainEmitter.frame = bounds
        rainEmitter.emitterPosition = CGPoint(x: bounds.midX + bounds.width * 0.12, y: bounds.height + 24)
        rainEmitter.emitterSize = CGSize(width: bounds.width * 1.30, height: 1)
        petalEmitter.frame = bounds
        petalEmitter.emitterPosition = CGPoint(x: bounds.midX + bounds.width * 0.25, y: bounds.height + 16)
        petalEmitter.emitterSize = CGSize(width: bounds.width * 1.25, height: 1)
        CATransaction.commit()
        if let st = currentState { apply(st, animated: false) }
    }

    private func layoutEdges(thickness t: CGFloat) {
        let w = bounds.width, h = bounds.height
        topEdge.frame = CGRect(x: 0, y: h - t, width: w, height: t)
        bottomEdge.frame = CGRect(x: 0, y: 0, width: w, height: t)
        leftEdge.frame = CGRect(x: 0, y: 0, width: t, height: h)
        rightEdge.frame = CGRect(x: w - t, y: 0, width: t, height: h)
    }

    func setDragging(_ isDragging: Bool) {
        guard dragging != isDragging else { return }
        dragging = isDragging
        // 松手由 Curtain 取最新几何后统一 apply，不在这里回放拖动前的旧光框。
        guard dragging else { currentState = nil; return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        focusRimLayer.opacity = 0
        bracketLayer.opacity = 0
        sparkEmitter.setEmission(0)
        stopPulseBreath()
        CATransaction.commit()
    }

    func pause() {
        currentState = nil
        typingEnergy = 0
        sparkEmitter.setEmission(0)
        meteorOverlayEmitter.setEmission(0)
        fireflyEmitter.setEmission(0)
        snowEmitter.setEmission(0)
        rainEmitter.setEmission(0)
        petalEmitter.setEmission(0)
        stopPulseBreath()
    }

    func apply(_ state: BackdropState, animated: Bool = true) {
        guard currentState != state || renderedBounds != bounds else { return }
        currentState = state
        renderedBounds = bounds
        let winRect = state.activeWindowRect

        CATransaction.begin()
        CATransaction.setDisableActions(!animated || state.reduceMotion)
        CATransaction.setAnimationDuration(0.30)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))

        if !state.effectsEnabled {
            typingEnergy = 0
            if state.staticAura {
                layoutEdges(thickness: 9)
                setEdgeColors(primary: state.primaryColor, secondary: state.secondaryColor, alpha: 0.10)
            } else {
                for edge in [topEdge, bottomEdge, leftEdge, rightEdge] { edge.opacity = 0 }
            }
            focusRimLayer.opacity = 0
            bracketLayer.opacity = 0
            sparkEmitter.setEmission(0)
            meteorOverlayEmitter.setEmission(0)
            fireflyEmitter.setEmission(0)
            snowEmitter.setEmission(0)
            rainEmitter.setEmission(0)
            petalEmitter.setEmission(0)
            stopPulseBreath()
            CATransaction.commit()
            return
        }

        // 更新主窗口聚焦框几何（小弹窗已在 StageUI 层过滤，这里只给真正的主工作窗画细腻边框）
        if let rect = winRect, !dragging {
            let r = rect.insetBy(dx: -1.5, dy: -1.5)
            focusRimLayer.path = CGPath(roundedRect: r, cornerWidth: 11, cornerHeight: 11, transform: nil)
            bracketLayer.path = makeCornerBrackets(around: r, arm: 24)
            sparkEmitter.emitterPosition = CGPoint(x: r.midX, y: max(6, r.minY + 2))
            sparkEmitter.emitterSize = CGSize(width: max(80, r.width * 0.85), height: 4)
            switch state.look {
            case .cyber:
                focusRimLayer.opacity = 0.78
                bracketLayer.opacity = 0.78
                startPulseBreath(minOpacity: 0.50, maxOpacity: 0.82, duration: 2.2)
            case .aura, .auto:
                focusRimLayer.opacity = 0.70
                bracketLayer.opacity = 0
                startPulseBreath(minOpacity: 0.42, maxOpacity: 0.75, duration: 3.0)
            case .stage:
                focusRimLayer.opacity = 0.58
                bracketLayer.opacity = 0
                startPulseBreath(minOpacity: 0.36, maxOpacity: 0.68, duration: 3.6)
            case .meteor, .firefly, .snow, .rain, .petals:
                focusRimLayer.opacity = 0.44
                bracketLayer.opacity = 0
                stopPulseBreath()
            case .grid, .spotlight:
                focusRimLayer.opacity = state.look == .grid ? 0.48 : 0.76
                bracketLayer.opacity = state.look == .grid ? 0.82 : 0
                stopPulseBreath()
            case .wallpaper, .glass: break
            }
        } else {
            focusRimLayer.opacity = 0
            bracketLayer.opacity = 0
            stopPulseBreath()
        }

        CATransaction.commit()
        setTypingEnergy(typingEnergy)
    }

    /// 实时响应打字能量（0.0 = 静止，1.0 = 疾风骤雨敲代码）
    func setTypingEnergy(_ energy: CGFloat) {
        guard let st = currentState, st.effectsEnabled else { return }
        typingEnergy = min(max(energy, 0), 1)

        let hot = AppColorExtractor.energized(st.primaryColor, secondary: st.secondaryColor, energy: typingEnergy)
        let e = typingEnergy

        CATransaction.begin()
        CATransaction.setAnimationDuration(0.08)

        // 1. 聚焦主窗口细腻外框：打字越快越亮、色温越燃（非主窗已被过滤，绝不留残影线）
        let hasWin = st.activeWindowRect != nil && !dragging
        if hasWin {
            focusRimLayer.strokeColor = hot.withAlphaComponent(min(0.95, 0.56 + e * 0.35)).cgColor
            focusRimLayer.lineWidth = (st.look == .cyber ? 1.9 : 1.5) + e * (st.look == .cyber ? 1.8 : 1.1)
            focusRimLayer.shadowColor = hot.cgColor
            focusRimLayer.shadowRadius = 7 + e * 14
            focusRimLayer.shadowOpacity = Float(min(0.90, 0.55 + e * 0.32))
            focusRimLayer.shadowOffset = .zero

            if st.look == .cyber || st.look == .grid {
                let cornerColor = e > 0.55 ? NSColor.white.blended(withFraction: 0.45, of: hot) ?? hot : hot
                bracketLayer.strokeColor = cornerColor.cgColor
                bracketLayer.shadowColor = hot.cgColor
                bracketLayer.shadowRadius = 6 + e * 12
                bracketLayer.shadowOpacity = 0.85
                bracketLayer.shadowOffset = .zero
            }
        }

        // 2. 屏幕四边氛围灯（调柔和克制，不抢工作视线，打字时轻柔脉动）
        let baseThickness: CGFloat = st.look == .aura ? 13 : (st.look == .cyber ? 11 : 9)
        layoutEdges(thickness: baseThickness + e * 10)
        let baseEdgeAlpha: CGFloat = switch st.look {
        case .cyber: 0.19
        case .aura, .auto: 0.21
        case .stage: 0.18
        case .meteor, .firefly, .snow, .rain, .petals: 0.13
        default: 0.15
        }
        setEdgeColors(primary: hot, secondary: st.secondaryColor, alpha: min(0.46, baseEdgeAlpha + e * 0.24))

        // 3. 粒子特效联动（100% GPU，互不冲突，切走立刻停发）
        if st.look == .cyber && hasWin {
            sparkEmitter.setEmission(e > 0.08 ? Float(e * 1.40) : 0)
            sparkEmitter.setValue(hot.withAlphaComponent(0.95).cgColor, forKeyPath: "emitterCells.spark.color")
        } else {
            sparkEmitter.setEmission(0)
        }
        meteorOverlayEmitter.setEmission(st.look == .meteor ? Float(1.15 + e * 2.6) : 0)
        fireflyEmitter.setEmission(st.look == .firefly ? Float(1.0 + e * 1.3) : 0)
        snowEmitter.setEmission(st.look == .snow ? Float(1.0 + e * 0.5) : 0)
        rainEmitter.setEmission(st.look == .rain ? Float(1.0 + e * 0.8) : 0)
        petalEmitter.setEmission(st.look == .petals ? Float(1.0 + e * 0.7) : 0)

        CATransaction.commit()
    }

    private func setEdgeColors(primary p: NSColor, secondary s: NSColor, alpha: CGFloat) {
        let c1 = [p.withAlphaComponent(alpha).cgColor, NSColor.clear.cgColor]
        let c2 = [s.withAlphaComponent(alpha).cgColor, NSColor.clear.cgColor]
        topEdge.colors = c1; topEdge.opacity = 1
        bottomEdge.colors = c2; bottomEdge.opacity = 1
        leftEdge.colors = c1; leftEdge.opacity = 1
        rightEdge.colors = c2; rightEdge.opacity = 1
    }

    private func startPulseBreath(minOpacity: Float, maxOpacity: Float, duration: CFTimeInterval) {
        if let old = focusRimLayer.animation(forKey: "rimBreath") as? CABasicAnimation,
           old.duration == duration, old.fromValue as? Float == minOpacity, old.toValue as? Float == maxOpacity { return }
        let anim = CABasicAnimation(keyPath: "shadowOpacity")
        anim.fromValue = minOpacity
        anim.toValue = maxOpacity
        anim.duration = duration
        anim.autoreverses = true
        anim.repeatCount = .infinity
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        focusRimLayer.add(anim, forKey: "rimBreath")
    }

    private func stopPulseBreath() {
        guard focusRimLayer.animation(forKey: "rimBreath") != nil else { return }
        focusRimLayer.removeAnimation(forKey: "rimBreath")
    }

    private func makeCornerBrackets(around r: CGRect, arm: CGFloat) -> CGPath {
        let a = min(arm, r.width * 0.25, r.height * 0.25)
        let p = CGMutablePath()
        // 左下
        p.move(to: CGPoint(x: r.minX, y: r.minY + a))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + a, y: r.minY))
        // 右下
        p.move(to: CGPoint(x: r.maxX - a, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + a))
        // 左上
        p.move(to: CGPoint(x: r.minX, y: r.maxY - a))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + a, y: r.maxY))
        // 右上
        p.move(to: CGPoint(x: r.maxX - a, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - a))
        return p
    }
}
