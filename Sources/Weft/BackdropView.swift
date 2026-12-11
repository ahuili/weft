import AppKit
import QuartzCore
import WeftCore

// MARK: - App 主题色提取器（带缓存，零重复开销）

@MainActor
enum AppColorExtractor {
    private static var cache: [String: (primary: NSColor, secondary: NSColor)] = [:]

    /// 精选常用软件的主题配色（克制高级、避免过曝）
    private static let curated: [String: (NSColor, NSColor)] = [
        "com.tencent.xinWeChat": (NSColor(srgbRed: 0.13, green: 0.78, blue: 0.42, alpha: 1), NSColor(srgbRed: 0.06, green: 0.56, blue: 0.48, alpha: 1)),
        "com.tencent.WeWorkMac": (NSColor(srgbRed: 0.18, green: 0.54, blue: 0.96, alpha: 1), NSColor(srgbRed: 0.10, green: 0.36, blue: 0.80, alpha: 1)),
        "com.alibaba.DingTalkMac": (NSColor(srgbRed: 0.08, green: 0.58, blue: 0.98, alpha: 1), NSColor(srgbRed: 0.16, green: 0.38, blue: 0.88, alpha: 1)),
        "ru.keepcoder.Telegram": (NSColor(srgbRed: 0.15, green: 0.68, blue: 0.95, alpha: 1), NSColor(srgbRed: 0.25, green: 0.46, blue: 0.92, alpha: 1)),
        "com.microsoft.VSCode": (NSColor(srgbRed: 0.16, green: 0.52, blue: 0.95, alpha: 1), NSColor(srgbRed: 0.40, green: 0.28, blue: 0.92, alpha: 1)),
        "com.mitchellh.ghostty": (NSColor(srgbRed: 0.14, green: 0.78, blue: 0.86, alpha: 1), NSColor(srgbRed: 0.54, green: 0.34, blue: 0.96, alpha: 1)),
        "org.tabby": (NSColor(srgbRed: 0.20, green: 0.74, blue: 0.88, alpha: 1), NSColor(srgbRed: 0.46, green: 0.30, blue: 0.90, alpha: 1)),
        "com.brave.Browser": (NSColor(srgbRed: 0.96, green: 0.42, blue: 0.18, alpha: 1), NSColor(srgbRed: 0.82, green: 0.22, blue: 0.46, alpha: 1)),
        "com.google.Chrome": (NSColor(srgbRed: 0.24, green: 0.58, blue: 0.96, alpha: 1), NSColor(srgbRed: 0.94, green: 0.64, blue: 0.16, alpha: 1)),
        "com.openai.codex": (NSColor(srgbRed: 0.16, green: 0.78, blue: 0.64, alpha: 1), NSColor(srgbRed: 0.48, green: 0.36, blue: 0.94, alpha: 1)),
        "com.stablyai.orca": (NSColor(srgbRed: 0.52, green: 0.38, blue: 0.96, alpha: 1), NSColor(srgbRed: 0.18, green: 0.68, blue: 0.94, alpha: 1)),
        "com.yinxiang.Mac": (NSColor(srgbRed: 0.16, green: 0.74, blue: 0.38, alpha: 1), NSColor(srgbRed: 0.12, green: 0.52, blue: 0.34, alpha: 1)),
        "local.haven.desktop": (NSColor(srgbRed: 0.60, green: 0.38, blue: 0.94, alpha: 1), NSColor(srgbRed: 0.24, green: 0.54, blue: 0.96, alpha: 1)),
    ]

    static let fallback: (primary: NSColor, secondary: NSColor) = (
        NSColor(srgbRed: 0.54, green: 0.36, blue: 0.96, alpha: 1),
        NSColor(srgbRed: 0.20, green: 0.56, blue: 0.95, alpha: 1)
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
            let secondary = shiftedHue(sampled, by: 0.08)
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
                let a = c.alphaComponent
                guard a > 0.6 else { continue }
                var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0
                c.getHue(&h, saturation: &s, brightness: &b, alpha: nil)
                guard s > 0.25, b > 0.22, b < 0.96 else { continue }
                let score = s * (1 - abs(b - 0.65))
                if score > bestScore {
                    bestScore = score
                    bestColor = NSColor(hue: h, saturation: min(max(s, 0.55), 0.85), brightness: min(max(b, 0.68), 0.90), alpha: 1)
                }
            }
        }
        return bestColor
    }

    private static func shiftedHue(_ c: NSColor, by delta: CGFloat) -> NSColor {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        (c.usingColorSpace(.sRGB) ?? c).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        let nh = (h + delta).truncatingRemainder(dividingBy: 1.0)
        return NSColor(hue: nh < 0 ? nh + 1 : nh, saturation: max(0.45, s * 0.85), brightness: max(0.55, b * 0.9), alpha: a)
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
}

// MARK: - 纯原生 CoreAnimation GPU 幕布视图（低显存、静止时 0% CPU）

@MainActor
final class BackdropNSView: NSView {
    var onDoubleClick: () -> Void = {}

    private let glassView = NSVisualEffectView()
    private let baseTintLayer = CAGradientLayer()
    private let dotGridLayer = CALayer()
    private let spotlightDimLayer = CAShapeLayer()
    private let auraLayer = CAGradientLayer()
    private let windowRimLayer = CAShapeLayer()
    private let badgeLayer = CATextLayer()
    private let hintLayer = CATextLayer()
    private var currentState: BackdropState?

    private static let dotPatternColor: CGColor = {
        let tile: CGFloat = 26
        let img = NSImage(size: NSSize(width: tile, height: tile), flipped: false) { _ in
            NSColor.white.withAlphaComponent(0.16).setFill()
            NSBezierPath(ovalIn: NSRect(x: tile / 2 - 1.1, y: tile / 2 - 1.1, width: 2.2, height: 2.2)).fill()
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

        spotlightDimLayer.fillRule = .evenOdd
        spotlightDimLayer.fillColor = NSColor.black.withAlphaComponent(0.38).cgColor
        spotlightDimLayer.opacity = 0
        root.addSublayer(spotlightDimLayer)

        auraLayer.type = .radial
        auraLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        auraLayer.endPoint = CGPoint(x: 1.0, y: 1.0)
        auraLayer.locations = [0.0, 0.42, 0.78, 1.0]
        auraLayer.opacity = 0
        root.addSublayer(auraLayer)

        windowRimLayer.fillColor = NSColor.clear.cgColor
        windowRimLayer.lineWidth = 1.6
        windowRimLayer.opacity = 0
        root.addSublayer(windowRimLayer)

        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        badgeLayer.contentsScale = scale
        badgeLayer.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        badgeLayer.fontSize = 13
        badgeLayer.foregroundColor = NSColor.white.withAlphaComponent(0.65).cgColor
        badgeLayer.alignmentMode = .left
        badgeLayer.shadowColor = NSColor.black.cgColor
        badgeLayer.shadowOpacity = 0.45
        badgeLayer.shadowRadius = 4
        badgeLayer.shadowOffset = CGSize(width: 0, height: -1)
        root.addSublayer(badgeLayer)

        hintLayer.contentsScale = scale
        hintLayer.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        hintLayer.fontSize = 12
        hintLayer.foregroundColor = NSColor.white.withAlphaComponent(0.45).cgColor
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

    override func layout() {
        super.layout()
        glassView.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        baseTintLayer.frame = bounds
        dotGridLayer.frame = bounds
        spotlightDimLayer.frame = bounds
        windowRimLayer.frame = bounds
        badgeLayer.frame = CGRect(x: 24, y: 24, width: min(bounds.width * 0.45, 420), height: 22)
        hintLayer.frame = CGRect(x: 40, y: 24, width: max(200, bounds.width - 80), height: 20)
        CATransaction.commit()
        if let st = currentState { apply(st, animated: false) }
    }

    func apply(_ state: BackdropState, animated: Bool = true) {
        currentState = state
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        badgeLayer.contentsScale = scale
        hintLayer.contentsScale = scale

        let p = state.primaryColor
        let s = state.secondaryColor
        let b = bounds
        let winRect = state.activeWindowRect

        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? 0.42 : 0)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))

        switch state.look {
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
                NSColor.black.withAlphaComponent(0.18).cgColor,
            ]
            baseTintLayer.opacity = 1
            dotGridLayer.opacity = 0
            spotlightDimLayer.opacity = 0
            auraLayer.opacity = 0
            windowRimLayer.opacity = 0
            badgeLayer.opacity = 0

        case .aura, .auto:
            glassView.isHidden = true
            baseTintLayer.colors = [
                NSColor.black.withAlphaComponent(0.10).cgColor,
                NSColor.black.withAlphaComponent(0.20).cgColor,
            ]
            baseTintLayer.opacity = 1
            dotGridLayer.opacity = 0
            spotlightDimLayer.opacity = 0
            updateAura(around: winRect, in: b, primary: p, secondary: s, alpha: 0.56, spread: 190)
            updateRim(around: winRect, color: p, alpha: 0.45)
            badgeLayer.opacity = state.sceneBadge.isEmpty ? 0 : 0.72

        case .spotlight:
            glassView.isHidden = true
            baseTintLayer.opacity = 0
            dotGridLayer.opacity = 0
            updateSpotlight(around: winRect, in: b)
            updateAura(around: winRect, in: b, primary: p, secondary: s, alpha: 0.34, spread: 150)
            updateRim(around: winRect, color: p, alpha: 0.65)
            badgeLayer.opacity = state.sceneBadge.isEmpty ? 0 : 0.70

        case .grid:
            glassView.isHidden = false
            baseTintLayer.colors = [
                NSColor(srgbRed: 0.05, green: 0.06, blue: 0.09, alpha: 0.86).cgColor,
                NSColor(srgbRed: 0.07, green: 0.07, blue: 0.12, alpha: 0.90).cgColor,
            ]
            baseTintLayer.opacity = 1
            dotGridLayer.opacity = 0.95
            spotlightDimLayer.opacity = 0
            updateAura(around: winRect, in: b, primary: p, secondary: s, alpha: 0.42, spread: 210)
            updateRim(around: winRect, color: p, alpha: 0.60)
            badgeLayer.opacity = state.sceneBadge.isEmpty ? 0 : 0.80

        case .stage:
            glassView.isHidden = false
            baseTintLayer.colors = [
                p.withAlphaComponent(0.24).cgColor,
                NSColor(srgbRed: 0.07, green: 0.07, blue: 0.11, alpha: 0.64).cgColor,
                s.withAlphaComponent(0.26).cgColor,
            ]
            baseTintLayer.opacity = 1
            dotGridLayer.opacity = 0
            spotlightDimLayer.opacity = 0
            updateAura(around: winRect, in: b, primary: p, secondary: s, alpha: 0.45, spread: 230)
            updateRim(around: winRect, color: p, alpha: 0.40)
            badgeLayer.opacity = state.sceneBadge.isEmpty ? 0 : 0.88
        }

        badgeLayer.string = state.sceneBadge
        hintLayer.string = state.hint
        CATransaction.commit()
    }

    private func updateAura(around rect: CGRect?, in b: CGRect, primary p: NSColor, secondary s: NSColor, alpha: CGFloat, spread: CGFloat) {
        let target: CGRect
        if let rect {
            target = rect.insetBy(dx: -spread, dy: -spread)
        } else {
            let w = b.width * 0.72, h = b.height * 0.72
            target = CGRect(x: b.midX - w / 2, y: b.midY - h / 2, width: w, height: h)
        }
        auraLayer.frame = target
        auraLayer.colors = [
            p.withAlphaComponent(alpha).cgColor,
            s.withAlphaComponent(alpha * 0.55).cgColor,
            p.withAlphaComponent(alpha * 0.16).cgColor,
            NSColor.clear.cgColor,
        ]
        auraLayer.opacity = 1
    }

    private func updateRim(around rect: CGRect?, color: NSColor, alpha: CGFloat) {
        guard let rect else {
            windowRimLayer.opacity = 0
            return
        }
        let expanded = rect.insetBy(dx: -2.5, dy: -2.5)
        windowRimLayer.path = CGPath(roundedRect: expanded, cornerWidth: 13, cornerHeight: 13, transform: nil)
        windowRimLayer.strokeColor = color.withAlphaComponent(alpha).cgColor
        windowRimLayer.shadowColor = color.cgColor
        windowRimLayer.shadowRadius = 14
        windowRimLayer.shadowOpacity = Float(alpha * 0.85)
        windowRimLayer.shadowOffset = .zero
        windowRimLayer.opacity = 1
    }

    private func updateSpotlight(around rect: CGRect?, in b: CGRect) {
        let path = CGMutablePath()
        path.addRect(b)
        if let rect {
            let hole = rect.insetBy(dx: -12, dy: -12)
            path.addPath(CGPath(roundedRect: hole, cornerWidth: 16, cornerHeight: 16, transform: nil))
        }
        spotlightDimLayer.path = path
        spotlightDimLayer.opacity = 1
    }
}
