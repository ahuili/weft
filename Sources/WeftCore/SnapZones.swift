import CoreGraphics
import Foundation

// MARK: - 随手排版与拖拽落点（Tangrid / Loop 风格）
//
// 纯几何逻辑，不依赖界面，100% 离线可测：
// 1. 屏幕边缘吸附（拖窗口到左/右/顶边或四角即时出落点预览）
// 2. 按住 ⌃ 拖动网格落点（拖到屏幕任意区域精准选左/中/右/全屏/四角）
// 3. 快捷键循环分屏（⌃⌥←/→ 连按在 50% → 60% → 40% → 33% → 67% 间循环，⌃⌥↩ 在铺满与居中专注间切换）

public enum SnapZone: String, Codable, CaseIterable, Equatable {
    case leftHalf
    case rightHalf
    case full
    case focus
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
    case leftThird
    case centerThird
    case rightThird
    case leftTwoThirds
    case rightTwoThirds
    case leftSixty
    case rightSixty
    case leftForty
    case rightForty

    public var title: String {
        switch self {
        case .leftHalf: return "左半屏"
        case .rightHalf: return "右半屏"
        case .full: return "铺满"
        case .focus: return "居中专注"
        case .topLeft: return "左上四分之一"
        case .topRight: return "右上四分之一"
        case .bottomLeft: return "左下四分之一"
        case .bottomRight: return "右下四分之一"
        case .leftThird: return "左三分之一"
        case .centerThird: return "中三分之一"
        case .rightThird: return "右三分之一"
        case .leftTwoThirds: return "左三分之二"
        case .rightTwoThirds: return "右三分之二"
        case .leftSixty: return "左 60%"
        case .rightSixty: return "右 60%"
        case .leftForty: return "左 40%"
        case .rightForty: return "右 40%"
        }
    }

    public var symbol: String {
        switch self {
        case .leftHalf, .leftThird, .leftTwoThirds, .leftSixty, .leftForty:
            return "rectangle.lefthalf.filled"
        case .rightHalf, .rightThird, .rightTwoThirds, .rightSixty, .rightForty:
            return "rectangle.righthalf.filled"
        case .full:
            return "rectangle.fill"
        case .focus, .centerThird:
            return "rectangle.center.inset.filled"
        case .topLeft:
            return "rectangle.inset.topleft.filled"
        case .topRight:
            return "rectangle.inset.topright.filled"
        case .bottomLeft:
            return "rectangle.inset.bottomleft.filled"
        case .bottomRight:
            return "rectangle.inset.bottomright.filled"
        }
    }

    /// 对应到舞台版式的格子意图（用于与当前工作区顺滑融合）
    public var stageHint: (layout: StageLayout, slot: Int, ratio: Double, mirrored: Bool)? {
        switch self {
        case .full: return (.full, 0, 1.0, false)
        case .focus: return (.focus, 0, 1.0, false)
        case .leftHalf: return (.split, 0, 0.5, false)
        case .rightHalf: return (.split, 1, 0.5, false)
        case .leftSixty: return (.split, 0, 0.6, false)
        case .rightSixty: return (.split, 1, 0.4, false)
        case .leftForty: return (.split, 0, 0.4, false)
        case .rightForty: return (.split, 1, 0.6, false)
        case .leftTwoThirds: return (.split, 0, 0.67, false)
        case .rightTwoThirds: return (.split, 1, 0.33, false)
        case .topLeft: return (.quad, 0, 0.5, false)
        case .topRight: return (.quad, 1, 0.5, false)
        case .bottomLeft: return (.quad, 2, 0.5, false)
        case .bottomRight: return (.quad, 3, 0.5, false)
        case .leftThird: return (.triple, 1, 0.34, false)
        case .centerThird: return (.triple, 0, 0.34, false)
        case .rightThird: return (.triple, 2, 0.34, false)
        }
    }
}

public enum SnapDirection {
    case left
    case right
    case toggleMaximize
    case center
}

public enum SnapZones {
    /// 计算某个落点区域在屏幕 visible 内的精确像素矩形（CG 坐标）
    public static func frame(for zone: SnapZone, in visible: CGRect, gap g: CGFloat) -> CGRect {
        let r = visible.insetBy(dx: g, dy: g)
        func round(_ f: CGRect) -> CGRect {
            CGRect(x: f.minX.rounded(), y: f.minY.rounded(), width: f.width.rounded(), height: f.height.rounded())
        }
        let halfW = (r.width - g) / 2
        let halfH = (r.height - g) / 2
        let thirdW = (r.width - g * 2) / 3
        let twoThirdW = thirdW * 2 + g

        switch zone {
        case .full:
            return round(r)
        case .focus:
            return StageGeometry.frames(StageSpec(.focus), in: visible, gap: g).first ?? round(r)
        case .leftHalf:
            return round(CGRect(x: r.minX, y: r.minY, width: halfW, height: r.height))
        case .rightHalf:
            return round(CGRect(x: r.minX + halfW + g, y: r.minY, width: halfW, height: r.height))
        case .leftSixty:
            let w = (r.width - g) * 0.6
            return round(CGRect(x: r.minX, y: r.minY, width: w, height: r.height))
        case .rightSixty:
            let w = (r.width - g) * 0.6
            return round(CGRect(x: r.maxX - w, y: r.minY, width: w, height: r.height))
        case .leftForty:
            let w = (r.width - g) * 0.4
            return round(CGRect(x: r.minX, y: r.minY, width: w, height: r.height))
        case .rightForty:
            let w = (r.width - g) * 0.4
            return round(CGRect(x: r.maxX - w, y: r.minY, width: w, height: r.height))
        case .topLeft:
            return round(CGRect(x: r.minX, y: r.minY, width: halfW, height: halfH))
        case .topRight:
            return round(CGRect(x: r.minX + halfW + g, y: r.minY, width: halfW, height: halfH))
        case .bottomLeft:
            return round(CGRect(x: r.minX, y: r.minY + halfH + g, width: halfW, height: halfH))
        case .bottomRight:
            return round(CGRect(x: r.minX + halfW + g, y: r.minY + halfH + g, width: halfW, height: halfH))
        case .leftThird:
            return round(CGRect(x: r.minX, y: r.minY, width: thirdW, height: r.height))
        case .centerThird:
            return round(CGRect(x: r.minX + thirdW + g, y: r.minY, width: thirdW, height: r.height))
        case .rightThird:
            return round(CGRect(x: r.minX + (thirdW + g) * 2, y: r.minY, width: thirdW, height: r.height))
        case .leftTwoThirds:
            return round(CGRect(x: r.minX, y: r.minY, width: twoThirdW, height: r.height))
        case .rightTwoThirds:
            return round(CGRect(x: r.maxX - twoThirdW, y: r.minY, width: twoThirdW, height: r.height))
        }
    }

    /// ⌃ 网格按可见区划分。落在菜单栏或 Dock 预留区时仍可使用物理边角。
    public static func detect(point p: CGPoint, in visible: CGRect, screenFrame: CGRect? = nil,
                              allScreenFrames: [CGRect] = [], grid: Bool = false) -> SnapZone? {
        if grid, let zone = detectGridZone(point: p, in: visible) { return zone }
        return detectEdgeZone(point: p, in: visible, screenFrame: screenFrame, allScreenFrames: allScreenFrames)
    }

    /// 普通拖窗靠边缘/角落触发落点（Rectangle / Tangrid 风格）：
    /// - 四角（距离角落 <= corner）：四分之一
    /// - 左/右边（距离边 <= edge）：左/右半屏
    /// - 顶边铺满，底边居中专注。命中用物理边界，落位仍由 frame(for:in:gap:) 使用可见区。
    public static func detectEdgeZone(point p: CGPoint, in visible: CGRect, screenFrame: CGRect? = nil,
                                      allScreenFrames: [CGRect] = [], edge: CGFloat = 24,
                                      corner: CGFloat = 68, topEdge: CGFloat = 18) -> SnapZone? {
        let screen = screenFrame ?? visible
        guard !screen.isEmpty else { return nil }
        if screenFrame != nil {
            guard (screen.minX...screen.maxX).contains(p.x), (screen.minY...screen.maxY).contains(p.y) else { return nil }
        } else if !visible.insetBy(dx: -40, dy: -40).contains(p) { return nil }
        let dLeft = p.x - screen.minX
        let dRight = screen.maxX - p.x
        let dTop = p.y - screen.minY
        let dBottom = screen.maxY - p.y

        // 只避让与另一块屏实际重叠的那段接缝。宽屏伸出来的两侧仍保留外角落点。
        var sharedLeft = false, sharedRight = false, sharedTop = false, sharedBottom = false
        for other in allScreenFrames where other != screen {
            if p.x >= other.minX && p.x < other.maxX {
                if abs(other.maxY - screen.minY) < 0.5 { sharedTop = true }
                if abs(other.minY - screen.maxY) < 0.5 { sharedBottom = true }
            }
            if p.y >= other.minY && p.y < other.maxY {
                if abs(other.maxX - screen.minX) < 0.5 { sharedLeft = true }
                if abs(other.minX - screen.maxX) < 0.5 { sharedRight = true }
            }
        }
        if (sharedTop && dTop <= topEdge) || (sharedBottom && dBottom <= topEdge)
            || (sharedLeft && dLeft <= edge) || (sharedRight && dRight <= edge) { return nil }

        // 先判四角
        if !sharedLeft && !sharedTop && dLeft <= corner && dTop <= corner { return .topLeft }
        if !sharedRight && !sharedTop && dRight <= corner && dTop <= corner { return .topRight }
        if !sharedLeft && !sharedBottom && dLeft <= corner && dBottom <= corner { return .bottomLeft }
        if !sharedRight && !sharedBottom && dRight <= corner && dBottom <= corner { return .bottomRight }

        // 再判外边
        if dLeft <= edge { return .leftHalf }
        if dRight <= edge { return .rightHalf }
        if dTop <= topEdge { return .full }
        if screenFrame != nil && dBottom <= topEdge { return .focus }
        return nil
    }

    /// 按住 ⌃ 拖动时的全屏自由网格落点（Tangrid 风格：不用非得贴到最边上，屏幕任意位置精准落点）
    /// - 顶部条带（前 14% 高度）→ 铺满
    /// - 中部区域按 3×2 划分：左上/左下/右上/右下（偏上下）、左半/居中专注/右半（中间带）
    /// - 宽屏（>= 2000pt）中部 3 栏额外支持左/中/右三分之一
    public static func detectGridZone(point p: CGPoint, in visible: CGRect) -> SnapZone? {
        guard visible.contains(p), visible.width > 0, visible.height > 0 else { return nil }
        let rx = (p.x - visible.minX) / visible.width
        let ry = (p.y - visible.minY) / visible.height

        if ry < 0.14 { return .full }
        let wide = visible.width >= 2000
        // 中间横向带（0.30..0.70）：最常用的左右半屏 / 居中专注 / 宽屏三栏
        if ry >= 0.30 && ry <= 0.70 {
            if rx < 0.33 { return wide && rx < 0.22 ? .leftThird : .leftHalf }
            if rx > 0.67 { return wide && rx > 0.78 ? .rightThird : .rightHalf }
            return wide ? .centerThird : .focus
        }
        // 上半带（0.14..0.30）或下半带（0.70..1.0）：四角四分之一，中间仍给专注/铺满
        if rx < 0.38 { return ry < 0.5 ? .topLeft : .bottomLeft }
        if rx > 0.62 { return ry < 0.5 ? .topRight : .bottomRight }
        return ry < 0.5 ? .full : .focus
    }

    /// Loop / Rectangle 风格：连按同一方向快捷键循环切换比例（50% → 60% → 40% → 33% → 67%）
    public static func nextCycle(direction: SnapDirection, currentFrame: CGRect, in visible: CGRect, gap: CGFloat) -> SnapZone {
        let chain: [SnapZone]
        switch direction {
        case .left:
            chain = [.leftHalf, .leftSixty, .leftForty, .leftThird, .leftTwoThirds]
        case .right:
            chain = [.rightHalf, .rightSixty, .rightForty, .rightThird, .rightTwoThirds]
        case .toggleMaximize:
            chain = [.full, .focus]
        case .center:
            chain = [.focus, .centerThird]
        }
        for (i, z) in chain.enumerated() {
            let target = frame(for: z, in: visible, gap: gap)
            if abs(currentFrame.minX - target.minX) <= 14 &&
               abs(currentFrame.minY - target.minY) <= 14 &&
               abs(currentFrame.width - target.width) <= 18 &&
               abs(currentFrame.height - target.height) <= 18 {
                return chain[(i + 1) % chain.count]
            }
        }
        return chain[0]
    }
}
