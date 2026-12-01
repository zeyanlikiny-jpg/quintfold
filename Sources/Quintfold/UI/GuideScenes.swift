import AppKit
import SwiftUI

// MARK: - Timeline toolkit

/// Keyframe helpers for the looping guide animations. Every scene is a pure function of the loop
/// time `t` (seconds): each frame simply answers "where is everything at t".
enum Tween {
    /// Linear progress of `t` through [a, b], clamped to 0...1.
    static func lin(_ t: Double, _ a: Double, _ b: Double) -> Double {
        guard b > a else { return t >= b ? 1 : 0 }
        return min(max((t - a) / (b - a), 0), 1)
    }

    /// Smoothstep ease-in-out through [a, b].
    static func ease(_ t: Double, _ a: Double, _ b: Double) -> Double {
        let x = lin(t, a, b)
        return x * x * (3 - 2 * x)
    }

    /// Ease-out with a slight overshoot ("pop in").
    static func pop(_ t: Double, _ a: Double, _ b: Double) -> Double {
        let x = lin(t, a, b) - 1
        let c1 = 1.70158
        return 1 + (c1 + 1) * x * x * x + c1 * x * x
    }

    /// 0 before `a`, fades in, holds, fades back to 0 by `b`.
    static func visible(_ t: Double, _ a: Double, _ b: Double, fade: Double = 0.18) -> Double {
        min(ease(t, a, a + fade), 1 - ease(t, b - fade, b))
    }

    /// Press depth of a click at `at` (0 → 1 → 0).
    static func press(_ t: Double, at: Double, length: Double = 0.22) -> Double {
        let x = lin(t, at, at + length)
        return (x <= 0 || x >= 1) ? 0 : sin(x * .pi)
    }

    static func mix(_ a: CGFloat, _ b: CGFloat, _ k: Double) -> CGFloat {
        a + (b - a) * CGFloat(k)
    }

    static func mix(_ a: CGPoint, _ b: CGPoint, _ k: Double) -> CGPoint {
        CGPoint(x: mix(a.x, b.x, k), y: mix(a.y, b.y, k))
    }

    /// Eased path through (time, point) keys; holds before the first and after the last key.
    static func track(_ t: Double, _ keys: [(Double, CGPoint)]) -> CGPoint {
        guard let first = keys.first else { return .zero }
        if t <= first.0 { return first.1 }
        for index in keys.indices.dropFirst() {
            let (t0, p0) = keys[index - 1]
            let (t1, p1) = keys[index]
            if t <= t1 {
                return mix(p0, p1, ease(t, t0, t1))
            }
        }
        return keys[keys.count - 1].1
    }

    /// Text of the last caption that has started by `t`.
    static func caption(_ t: Double, _ steps: [(Double, String)]) -> String {
        steps.last(where: { $0.0 <= t })?.1 ?? steps.first?.1 ?? ""
    }
}

extension CGPoint {
    func moved(_ dx: CGFloat, _ dy: CGFloat) -> CGPoint {
        CGPoint(x: x + dx, y: y + dy)
    }
}

extension View {
    /// Absolute placement (top-left corner at x, y) inside a fixed-size ZStack. The guide scenes are
    /// laid out this way so the demo pointer lands exactly on the control it demonstrates.
    func place(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, alignment: Alignment = .center) -> some View {
        frame(width: w, height: h, alignment: alignment)
            .position(x: x + w / 2, y: y + h / 2)
    }
}

enum GuideMetrics {
    /// Scene coordinate space (all scenes are laid out in these points).
    static let stage = CGSize(width: 480, height: 270)
    /// On-screen magnification of the scenes (their mock UI uses small type).
    static let scale: CGFloat = 1.2
    static let display = CGSize(width: stage.width * scale, height: stage.height * scale)
}

// MARK: - Stage

/// Looping animation stage. Restarts from 0 whenever the view is recreated (e.g. via `.id`).
struct GuideStage<Content: View>: View {
    private let duration: Double
    private let scene: (Double) -> Content
    @State private var start = Date()

    init(duration: Double, @ViewBuilder scene: @escaping (Double) -> Content) {
        self.duration = duration
        self.scene = scene
    }

    var body: some View {
        TimelineView(.animation) { context in
            let t = max(0, context.date.timeIntervalSince(start)).truncatingRemainder(dividingBy: duration)
            scene(t)
                .frame(width: GuideMetrics.stage.width, height: GuideMetrics.stage.height)
                .opacity(min(Tween.lin(t, 0, 0.3), 1 - Tween.lin(t, duration - 0.35, duration)))
                .scaleEffect(GuideMetrics.scale, anchor: .topLeading)
                .frame(width: GuideMetrics.display.width, height: GuideMetrics.display.height, alignment: .topLeading)
        }
        .frame(width: GuideMetrics.display.width, height: GuideMetrics.display.height)
        .background(GuideStageBackdrop())
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6)
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Soft "desktop wallpaper" behind every scene.
struct GuideStageBackdrop: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let colors: [Color] = scheme == .dark
            ? [Color(red: 0.14, green: 0.17, blue: 0.28), Color(red: 0.22, green: 0.15, blue: 0.30)]
            : [Color(red: 0.78, green: 0.86, blue: 0.99), Color(red: 0.95, green: 0.86, blue: 0.95)]
        LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

// MARK: - Building blocks

struct DemoApp {
    let name: String
    let symbol: String
    let color: Color

    // Computed, not stored: the names follow the language switch
    static var chat: DemoApp { DemoApp(name: L("微信", "WeChat"), symbol: "message.fill", color: Color(red: 0.15, green: 0.72, blue: 0.35)) }
    static let browser = DemoApp(name: "Safari", symbol: "safari.fill", color: Color(red: 0.12, green: 0.50, blue: 0.96))
    static var code: DemoApp { DemoApp(name: L("编辑器", "Editor"), symbol: "chevron.left.forwardslash.chevron.right", color: Color(red: 0.36, green: 0.36, blue: 0.88)) }
    static var terminal: DemoApp { DemoApp(name: L("终端", "Terminal"), symbol: "terminal.fill", color: Color(white: 0.22)) }
    static var mail: DemoApp { DemoApp(name: L("邮件", "Mail"), symbol: "envelope.fill", color: Color(red: 0.20, green: 0.62, blue: 0.98)) }
    static var notes: DemoApp { DemoApp(name: L("备忘录", "Notes"), symbol: "note.text", color: Color(red: 0.96, green: 0.74, blue: 0.16)) }
    static var music: DemoApp { DemoApp(name: L("音乐", "Music"), symbol: "music.note", color: Color(red: 0.98, green: 0.27, blue: 0.40)) }
    static var photos: DemoApp { DemoApp(name: L("照片", "Photos"), symbol: "photo.fill", color: Color(red: 0.96, green: 0.55, blue: 0.20)) }
    static var design: DemoApp { DemoApp(name: L("设计", "Design"), symbol: "paintbrush.pointed.fill", color: Color(red: 0.64, green: 0.33, blue: 0.92)) }
    static var finder: DemoApp { DemoApp(name: L("访达", "Finder"), symbol: "face.smiling", color: Color(red: 0.30, green: 0.62, blue: 0.98)) }
    static var calendar: DemoApp { DemoApp(name: L("日历", "Calendar"), symbol: "calendar", color: Color(red: 0.94, green: 0.30, blue: 0.28)) }
    static var video: DemoApp { DemoApp(name: L("会议", "Meetings"), symbol: "video.fill", color: Color(red: 0.18, green: 0.56, blue: 0.86)) }

    static var grid: [DemoApp] { [chat, browser, code, terminal, mail, notes, music, photos, design, finder, calendar, video] }
}

struct GuideAppIcon: View {
    let app: DemoApp
    var size: CGFloat = 32
    var running = false
    var badge: Int? = nil
    var pinned = false

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
            .fill(LinearGradient(colors: [app.color.opacity(0.88), app.color], startPoint: .top, endPoint: .bottom))
            .overlay(
                Image(systemName: app.symbol)
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(Color.white)
            )
            .frame(width: size, height: size)
            .shadow(color: Color.black.opacity(0.16), radius: 2.5, y: 1.2)
            .overlay(alignment: .topTrailing) {
                if let badge {
                    Text("\(badge)")
                        .font(.system(size: max(8, size * 0.27), weight: .bold, design: .rounded))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 3.5)
                        .frame(minWidth: size * 0.42, minHeight: size * 0.42)
                        .background(Capsule().fill(Color(red: 0.20, green: 0.50, blue: 0.98)))
                        .offset(x: size * 0.18, y: -size * 0.16)
                }
            }
            .overlay(alignment: .topLeading) {
                if pinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: size * 0.2, weight: .bold))
                        .foregroundStyle(Color.white)
                        .frame(width: size * 0.42, height: size * 0.42)
                        .background(Circle().fill(Color.orange))
                        .offset(x: -size * 0.16, y: -size * 0.16)
                }
            }
            .overlay(alignment: .bottom) {
                if running {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 4.5, height: 4.5)
                        .offset(y: size * 0.22)
                }
            }
    }
}

/// The real Quintfold icon (from the running bundle).
struct GuideQuintfoldIcon: View {
    var size: CGFloat = 18

    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
    }
}

struct GuideTrafficLights: View {
    var size: CGFloat = 7

    var body: some View {
        HStack(spacing: size * 0.55) {
            Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: size, height: size)
            Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: size, height: size)
            Circle().fill(Color(red: 0.16, green: 0.79, blue: 0.25)).frame(width: size, height: size)
        }
    }
}

/// Faint windows so the stage reads as "your desktop".
struct GuideDesktopWindows: View {
    var body: some View {
        ZStack {
            ghost.place(24, 52, 168, 112)
            ghost.place(300, 86, 156, 118)
        }
    }

    private var ghost: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color(nsColor: .windowBackgroundColor).opacity(0.42))
            .overlay(alignment: .topLeading) {
                GuideTrafficLights(size: 6).padding(7).opacity(0.55)
            }
    }
}

struct ArrowCursorShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 14
        let sy = rect.height / 21
        let raw: [CGPoint] = [
            CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 17), CGPoint(x: 4.1, y: 13.3), CGPoint(x: 6.8, y: 19.6),
            CGPoint(x: 9.5, y: 18.5), CGPoint(x: 6.9, y: 12.4), CGPoint(x: 12.2, y: 12.4)
        ]
        var path = Path()
        path.addLines(raw.map { CGPoint(x: rect.minX + $0.x * sx, y: rect.minY + $0.y * sy) })
        path.closeSubpath()
        return path
    }
}

/// Demo mouse pointer; the tip sits exactly at `position`. Left clicks ripple blue, right clicks orange.
struct GuidePointer: View {
    let position: CGPoint
    var t: Double = 0
    var clicks: [Double] = []
    var rightClicks: [Double] = []
    var grabbing: Double = 0

    var body: some View {
        ZStack {
            ForEach(clicks.indices, id: \.self) { index in
                ripple(at: clicks[index], tint: Color.accentColor)
            }
            ForEach(rightClicks.indices, id: \.self) { index in
                ripple(at: rightClicks[index], tint: Color.orange)
            }
            ArrowCursorShape()
                .fill(Color.black)
                .overlay(ArrowCursorShape().stroke(Color.white, style: StrokeStyle(lineWidth: 1.2, lineJoin: .round)))
                .frame(width: 14, height: 21)
                .shadow(color: Color.black.opacity(0.35), radius: 1.5, y: 1)
                .scaleEffect(pointerScale, anchor: .topLeading)
                .position(x: position.x + 7, y: position.y + 10.5)
        }
    }

    private var pointerScale: CGFloat {
        let press = (clicks + rightClicks).map { Tween.press(t, at: $0) }.max() ?? 0
        return CGFloat(1 - 0.14 * press - 0.08 * grabbing)
    }

    private func ripple(at time: Double, tint: Color) -> some View {
        let k = Tween.lin(t, time, time + 0.5)
        let alive = k > 0 && k < 1
        let diameter = CGFloat(10 + 36 * k)
        return Circle()
            .stroke(tint.opacity(alive ? 0.9 * (1 - k) : 0), lineWidth: 2)
            .frame(width: diameter, height: diameter)
            .position(position)
    }
}

struct GuideTrackpad: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 11, style: .continuous)
            .fill(Color(nsColor: .windowBackgroundColor).opacity(0.55))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.18), lineWidth: 1)
            )
            .overlay(alignment: .bottom) {
                Text(L("触控板", "Trackpad"))
                    .font(.system(size: 8, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.35))
                    .padding(.bottom, 4)
            }
    }
}

/// Finger dots on the trackpad. `spread` 1 = apart, ~0.3 = pinched together.
struct GuideFingers: View {
    let center: CGPoint
    var spread: CGFloat = 1
    var count = 5

    private static let five: [CGPoint] = [
        CGPoint(x: -44, y: 8), CGPoint(x: -23, y: -11), CGPoint(x: -1, y: -17), CGPoint(x: 21, y: -12), CGPoint(x: 41, y: 2)
    ]
    private static let two: [CGPoint] = [CGPoint(x: -9, y: 1), CGPoint(x: 9, y: -2)]

    var body: some View {
        let offsets = count == 2 ? Self.two : Self.five
        ZStack {
            ForEach(offsets.indices, id: \.self) { index in
                Circle()
                    .fill(Color.primary.opacity(0.5))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.85), lineWidth: 1.5))
                    .frame(width: 15, height: 15)
                    .shadow(color: Color.black.opacity(0.2), radius: 2, y: 1)
                    .position(x: center.x + offsets[index].x * spread, y: center.y + offsets[index].y * spread)
            }
        }
    }
}

struct GuideKeycap: View {
    let label: String
    var sub: String? = nil
    var press: Double = 0

    var body: some View {
        VStack(spacing: 1) {
            Text(label).font(.system(size: sub == nil ? 13 : 15, weight: .semibold))
            if let sub {
                Text(sub).font(.system(size: 8))
            }
        }
        .foregroundStyle(Color.primary.opacity(0.8))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .shadow(color: Color.black.opacity(0.25 * (1 - press)), radius: 0, x: 0, y: CGFloat(2 * (1 - press)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.8)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.accentColor.opacity(0.28 * press))
        )
        .offset(y: CGFloat(2 * press))
    }
}

/// Step caption pill at the top of a stage; captions starting with ✓ turn green.
struct GuideCaption: View {
    let text: String

    var body: some View {
        let done = text.hasPrefix("✓")
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color.white)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Capsule().fill(done ? Color.green.opacity(0.92) : Color.black.opacity(0.66)))
            .fixedSize()
    }
}

struct GuideHubSurface: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(Color(nsColor: .windowBackgroundColor).opacity(0.9))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.6)
            )
            .shadow(color: Color.black.opacity(0.22), radius: 14, y: 6)
    }
}

struct GuideSearchBar: View {
    var text: String = ""
    var caret = false

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            if text.isEmpty {
                if caret { caretView }
                Text(L("搜索应用、窗口、标签页", "Search apps, windows, tabs"))
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            } else {
                Text(text).font(.system(size: 12, weight: .medium))
                if caret { caretView }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.06)))
    }

    private var caretView: some View {
        Rectangle().fill(Color.accentColor).frame(width: 1.3, height: 12)
    }
}

/// 全部 / 常用 / 运行中 / 窗口 / 应用 chips; `selected` may be fractional while sliding.
struct GuideChips: View {
    var selected: Double = 0
    var chipWidth: CGFloat = 44
    var spacing: CGFloat = 5
    var height: CGFloat = 15
    var fontSize: CGFloat = 8
    var pinnedIndex: Int? = nil

    static var titles: [String] { HubFilter.allCases.map(\.title) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Capsule()
                .fill(Color.primary.opacity(0.85))
                .frame(width: chipWidth, height: height)
                .offset(x: CGFloat(selected) * (chipWidth + spacing))
            HStack(spacing: spacing) {
                ForEach(Self.titles.indices, id: \.self) { index in
                    chip(index)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func chip(_ index: Int) -> some View {
        let active = abs(Double(index) - selected) < 0.5
        return HStack(spacing: 2) {
            if pinnedIndex == index {
                Image(systemName: "pin.fill").font(.system(size: fontSize * 0.75, weight: .bold))
            }
            Text(Self.titles[index]).font(.system(size: fontSize, weight: active ? .semibold : .regular))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .foregroundStyle(active ? Color(nsColor: .windowBackgroundColor) : Color.primary.opacity(0.7))
        .frame(width: chipWidth, height: height)
        .background(Capsule().fill(Color.primary.opacity(active ? 0 : 0.07)))
    }
}

/// Hub panel mock: search bar, chips and a grid of app icons at fixed spots (panel-local coordinates).
struct GuideHubMock: View {
    var size: CGSize
    var apps: [DemoApp]
    var columns: Int
    var firstIcon: CGPoint
    var step: CGSize
    var iconSize: CGFloat = 30
    var showChips = true
    var chipWidth: CGFloat = 44
    var chipSelection: Double = 0
    var chipPinned: Int? = nil
    var running: Set<Int> = []
    var badges: [Int: Int] = [:]
    var pinned: Set<Int> = []
    var pressedIndex: Int? = nil
    var press: Double = 0

    func center(_ index: Int) -> CGPoint {
        CGPoint(
            x: firstIcon.x + CGFloat(index % columns) * step.width,
            y: firstIcon.y + CGFloat(index / columns) * step.height
        )
    }

    var body: some View {
        ZStack {
            GuideHubSurface()
            GuideSearchBar().place(14, 12, size.width - 28, 24)
            if showChips {
                GuideChips(selected: chipSelection, chipWidth: chipWidth, pinnedIndex: chipPinned)
                    .place(14, 44, size.width - 28, 15)
            }
            ForEach(apps.indices, id: \.self) { index in
                GuideAppIcon(
                    app: apps[index],
                    size: iconSize,
                    running: running.contains(index),
                    badge: badges[index],
                    pinned: pinned.contains(index)
                )
                .scaleEffect(scale(for: index))
                .position(center(index))
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func scale(for index: Int) -> CGFloat {
        pressedIndex == index ? CGFloat(1 - 0.12 * press) : 1
    }
}

struct GuideAppWindow: View {
    let app: DemoApp
    let title: String
    var dark = false
    var lines: [String] = []

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                GuideTrafficLights()
                Spacer(minLength: 4)
                Image(systemName: app.symbol)
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(dark ? Color.white.opacity(0.8) : app.color)
                Text(title)
                    .font(.system(size: 9.5, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Color.clear.frame(width: 28, height: 1)
            }
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Color.primary.opacity(dark ? 0 : 0.05))

            Group {
                if lines.isEmpty {
                    placeholderBody
                } else {
                    terminalBody
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .foregroundStyle(dark ? Color.white : Color.primary)
        .background(dark ? Color(white: 0.12) : Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.6)
        )
        .shadow(color: Color.black.opacity(0.22), radius: 12, y: 6)
    }

    private var placeholderBody: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Circle().fill(app.color.opacity(0.85)).frame(width: 16, height: 16)
                bar(80, 0.22)
            }
            bar(150, 0.12)
            bar(110, 0.12)
            HStack {
                Spacer(minLength: 0)
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(app.color.opacity(0.75))
                    .frame(width: 90, height: 18)
            }
            bar(170, 0.12)
            bar(120, 0.12)
        }
    }

    private var terminalBody: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(lines.indices, id: \.self) { index in
                Text(lines[index])
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(lines[index].hasPrefix("✓") ? Color.green : Color.white.opacity(0.85))
            }
        }
    }

    private func bar(_ width: CGFloat, _ opacity: Double) -> some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(Color.primary.opacity(opacity))
            .frame(width: width, height: 6)
    }
}

struct GuideMenu: View {
    let items: [String]
    var highlighted: Int? = nil
    var disabled: Set<Int> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items.indices, id: \.self) { index in
                Text(items[index])
                    .font(.system(size: 9.5))
                    .minimumScaleFactor(0.75)
                    .foregroundStyle(index == highlighted ? Color.white : (disabled.contains(index) ? Color.secondary : Color.primary))
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 20)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(index == highlighted ? Color.accentColor : Color.clear)
                    )
            }
        }
        .padding(5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
                .shadow(color: Color.black.opacity(0.25), radius: 8, y: 3)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.6)
        )
    }
}

struct GuideToggle: View {
    let on: Double

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(Color.primary.opacity(0.16))
            Capsule().fill(Color.accentColor).opacity(on)
            Circle()
                .fill(Color.white)
                .shadow(color: Color.black.opacity(0.25), radius: 0.8, y: 0.5)
                .frame(width: 13, height: 13)
                .offset(x: 1 + 11 * CGFloat(on))
        }
        .frame(width: 26, height: 15)
    }
}

struct GuideAlertButton: View {
    let title: String
    var primary = false
    var press: Double = 0

    var body: some View {
        Text(title)
            .font(.system(size: 8.5, weight: .semibold))
            .foregroundStyle(primary ? Color.white : Color.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(primary ? Color.accentColor : Color.primary.opacity(0.08))
            )
            .brightness(-0.15 * press)
            .scaleEffect(CGFloat(1 - 0.04 * press))
    }
}

struct GuideFileIcon: View {
    var folder = false
    var size: CGFloat = 32
    var play = false

    var body: some View {
        ZStack {
            if folder {
                Image(systemName: "folder.fill")
                    .font(.system(size: size * 0.85))
                    .foregroundStyle(Color(red: 0.36, green: 0.66, blue: 0.98))
            } else {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color(white: 0.97))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(Color.black.opacity(0.15), lineWidth: 0.8)
                    )
                    .frame(width: size * 0.78, height: size)
                    .overlay(
                        Image(systemName: "terminal.fill")
                            .font(.system(size: size * 0.32, weight: .semibold))
                            .foregroundStyle(Color(white: 0.2))
                    )
            }
        }
        .frame(width: size, height: size)
        .overlay(alignment: .bottomTrailing) {
            if play {
                Image(systemName: "play.fill")
                    .font(.system(size: size * 0.2, weight: .bold))
                    .foregroundStyle(Color.white)
                    .frame(width: size * 0.42, height: size * 0.42)
                    .background(Circle().fill(Color.green))
                    .offset(x: 3, y: 3)
            }
        }
    }
}

/// Floating list of windows / tabs, as shown when hovering an icon in the hub.
struct GuideRowsPopover: View {
    let width: CGFloat
    let header: String
    let headerSymbol: String
    let headerTint: Color
    let rows: [(String, Color)]
    let t: Double
    let appearAt: Double
    let highlighted: Int?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
                .shadow(color: Color.black.opacity(0.26), radius: 12, y: 5)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.6)
                )
            HStack(spacing: 5) {
                Image(systemName: headerSymbol)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(headerTint)
                Text(header)
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .place(12, 7, width - 24, 16)
            ForEach(rows.indices, id: \.self) { index in
                row(index).place(6, 28 + CGFloat(index) * 26, width - 12, 24)
            }
        }
    }

    private func row(_ index: Int) -> some View {
        let appear = Tween.lin(t, appearAt + 0.1 * Double(index), appearAt + 0.15 + 0.1 * Double(index))
        let isHighlighted = highlighted == index
        return HStack(spacing: 6) {
            Circle().fill(rows[index].1).frame(width: 9, height: 9)
            Text(rows[index].0)
                .font(.system(size: 9, weight: isHighlighted ? .semibold : .regular))
                .foregroundStyle(isHighlighted ? Color.white : Color.primary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "xmark")
                .font(.system(size: 7, weight: .bold))
                .foregroundStyle(isHighlighted ? Color.white.opacity(0.7) : Color.primary.opacity(0.25))
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isHighlighted ? Color.accentColor : Color.clear)
        )
        .opacity(appear)
        .offset(x: CGFloat(10 * (1 - appear)))
    }
}

// MARK: - Welcome: pinch → panel → click → window

struct WelcomeDemo: View {
    var body: some View {
        GuideStage(duration: 6.2) { t in WelcomeScene(t: t) }
    }
}

private struct WelcomeScene: View {
    let t: Double
    private let panel = CGRect(x: 100, y: 40, width: 280, height: 150)
    private let firstIcon = CGPoint(x: 36, y: 84)

    var body: some View {
        ZStack {
            GuideDesktopWindows()
            GuideTrackpad().place(175, 196, 130, 62)
            GuideFingers(center: CGPoint(x: 240, y: 229), spread: CGFloat(1 - 0.68 * Tween.ease(t, 0.35, 1.05)))
                .opacity(Tween.visible(t, 0.12, 1.3))
            GuideHubMock(
                size: panel.size, apps: DemoApp.grid, columns: 6, firstIcon: firstIcon,
                step: CGSize(width: 42, height: 42), running: [0, 1, 2, 3], badges: [0: 3],
                pressedIndex: 0, press: Tween.press(t, at: 2.5)
            )
            .scaleEffect(CGFloat(0.9 + 0.1 * Tween.pop(t, 1.05, 1.4)))
            .opacity(Tween.lin(t, 1.05, 1.2) * (1 - Tween.ease(t, 2.7, 2.9)))
            .place(panel.minX, panel.minY, panel.width, panel.height)
            GuideAppWindow(app: .chat, title: L("微信 · 文件传输助手", "WeChat · File Transfer"))
                .scaleEffect(CGFloat(0.9 + 0.1 * Tween.pop(t, 2.8, 3.2)))
                .opacity(Tween.lin(t, 2.8, 2.95))
                .place(118, 40, 244, 156)
            GuidePointer(position: pointer, t: t, clicks: [2.5])
                .opacity(Tween.visible(t, 1.35, 5.7))
            GuideCaption(text: Tween.caption(t, [
                (0, L("① 五指在触控板上向内捏合", "① Pinch in with five fingers")),
                (1.2, L("② Quintfold 面板出现", "② The Quintfold panel appears")),
                (1.9, L("③ 点一下想用的应用", "③ Click the app you want")),
                (2.85, L("✓ 直接切到它的窗口", "✓ Straight to its window"))
            ]))
            .position(x: 240, y: 18)
        }
    }

    private var pointer: CGPoint {
        let start = CGPoint(x: 430, y: 255)
        let target = CGPoint(x: panel.minX + firstIcon.x, y: panel.minY + firstIcon.y)
        return Tween.track(t, [(0, start), (1.5, start), (2.35, target), (3.3, target), (4.3, CGPoint(x: 410, y: 236))])
    }
}

// MARK: - Permissions: System Settings → toggle → Touch ID (→ quit & reopen)

enum GuidePermissionKind {
    case accessibility
    case screenRecording
}

struct PermissionDemo: View {
    let kind: GuidePermissionKind

    var body: some View {
        GuideStage(duration: kind == .accessibility ? 6.4 : 8.2) { t in
            PermissionScene(kind: kind, t: t)
        }
    }
}

private struct PermissionScene: View {
    let kind: GuidePermissionKind
    let t: Double

    private let window = CGRect(x: 70, y: 38, width: 340, height: 212)

    var body: some View {
        ZStack {
            SettingsWindowMock(kind: kind, t: t)
                .place(window.minX, window.minY, window.width, window.height)
            GuidePointer(position: pointer, t: t, clicks: kind == .screenRecording ? [1.75, 4.85] : [1.75])
            GuideCaption(text: caption).position(x: 240, y: 18)
        }
    }

    private var pointer: CGPoint {
        // Quintfold row's switch and the alert's "退出并重新打开" button, in stage coordinates
        let toggle = CGPoint(x: window.minX + 305, y: window.minY + 114)
        let relaunch = CGPoint(x: window.minX + 208, y: window.minY + 140)
        let start = CGPoint(x: 440, y: 258)
        let rest = CGPoint(x: 420, y: 200)
        var keys: [(Double, CGPoint)] = [(0, start), (0.5, start), (1.55, toggle), (2.0, toggle), (2.6, rest)]
        if kind == .screenRecording {
            keys += [(3.9, rest), (4.7, relaunch), (5.3, relaunch), (6.0, rest)]
        }
        return Tween.track(t, keys)
    }

    private var caption: String {
        var steps: [(Double, String)] = [
            (0, L("① 在列表里找到「Quintfold」", "① Find “Quintfold” in the list")),
            (1.6, L("② 打开它右边的开关", "② Turn on its switch")),
            (2.2, L("③ 按指纹或输入开机密码", "③ Use Touch ID or your login password"))
        ]
        if kind == .screenRecording {
            steps += [
                (3.75, L("④ 弹出提示时，点「退出并重新打开」", "④ When asked, click “Quit & Reopen”")),
                (5.15, L("✓ 完成！Quintfold 会自动回到引导", "✓ Done! Quintfold comes back to the guide"))
            ]
        } else {
            steps += [(3.6, L("✓ 完成！回到 Quintfold 点「下一步」", "✓ Done! Back in Quintfold, click “Next”"))]
        }
        return Tween.caption(t, steps)
    }
}

private struct SettingsWindowMock: View {
    let kind: GuidePermissionKind
    let t: Double

    private var toggleOn: Double { Tween.ease(t, 1.82, 2.08) }
    private var sheetAmount: Double { Tween.visible(t, 2.2, 3.55) }
    private var alertAmount: Double { kind == .screenRecording ? Tween.visible(t, 3.8, 5.05) : 0 }
    private var grantedAmount: Double { Tween.ease(t, 3.45, 3.75) }

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            sidebar
            content
            rowHighlights
            Color.black.opacity(0.16 * max(sheetAmount, alertAmount))
            touchSheet
                .scaleEffect(CGFloat(0.94 + 0.06 * sheetAmount))
                .opacity(sheetAmount)
                .place(90, 40, 160, 122)
            if kind == .screenRecording {
                relaunchAlert
                    .scaleEffect(CGFloat(0.94 + 0.06 * alertAmount))
                    .opacity(alertAmount)
                    .place(70, 50, 200, 112)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.6)
        )
        .shadow(color: Color.black.opacity(0.22), radius: 14, y: 6)
    }

    private var sidebar: some View {
        ZStack {
            Rectangle().fill(Color.primary.opacity(0.045)).place(0, 0, 108, 212)
            GuideTrafficLights().place(12, 10, 40, 8, alignment: .leading)
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass").font(.system(size: 7, weight: .semibold))
                Text(L("搜索", "Search")).font(.system(size: 8))
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.07)))
            .place(10, 28, 88, 16)
            sidebarRow("gearshape.fill", L("通用", "General"), Color.gray, selected: false).place(8, 52, 92, 18)
            sidebarRow("circle.lefthalf.filled", L("外观", "Appearance"), Color(white: 0.3), selected: false).place(8, 72, 92, 18)
            sidebarRow("hand.raised.fill", L("隐私与安全性", "Privacy & Security"), Color.blue, selected: true).place(8, 92, 92, 18)
            sidebarRow("bell.badge.fill", L("通知", "Notifications"), Color.red, selected: false).place(8, 112, 92, 18)
            sidebarRow("hourglass", L("屏幕使用时间", "Screen Time"), Color.purple, selected: false).place(8, 132, 92, 18)
        }
    }

    private func sidebarRow(_ symbol: String, _ title: String, _ tint: Color, selected: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 6.5, weight: .bold))
                .foregroundStyle(Color.white)
                .frame(width: 12, height: 12)
                .background(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(tint))
            Text(title)
                .font(.system(size: 8.5, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.white : Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(selected ? Color.accentColor : Color.clear)
        )
    }

    private var content: some View {
        ZStack {
            HStack(spacing: 5) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(kind == .accessibility
                     ? L("辅助功能", "Accessibility")
                     : L("屏幕与系统音频录制", "Screen & System Audio Recording"))
                    .font(.system(size: 12, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .place(120, 10, 210, 20, alignment: .leading)
            Text(kind == .accessibility
                 ? L("允许下面的应用控制你的电脑。", "Allow the apps below to control your computer.")
                 : L("允许下面的应用录制屏幕和系统音频内容。", "Allow the apps below to record your screen and system audio."))
                .font(.system(size: 8.5))
                .foregroundStyle(.secondary)
                .place(120, 36, 208, 22, alignment: .topLeading)
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6)
                )
                .place(120, 66, 208, 96)
            settingsRow(GuideAppIcon(app: .terminal, size: 18), DemoApp.terminal.name, on: 1).place(120, 66, 208, 32)
            Rectangle().fill(Color.primary.opacity(0.08)).place(148, 97.5, 172, 0.6)
            settingsRow(GuideQuintfoldIcon(size: 18), "Quintfold", on: toggleOn, bold: true).place(120, 98, 208, 32)
            Rectangle().fill(Color.primary.opacity(0.08)).place(148, 129.5, 172, 0.6)
            settingsRow(
                GuideAppIcon(app: kind == .accessibility ? .code : .video, size: 18),
                kind == .accessibility ? DemoApp.code.name : L("会议软件", "Meetings"),
                on: 0
            )
            .place(120, 130, 208, 32)
            HStack(spacing: 10) {
                Image(systemName: "plus")
                Image(systemName: "minus")
            }
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.secondary)
            .place(124, 168, 40, 14, alignment: .leading)
        }
    }

    private func settingsRow<Icon: View>(_ icon: Icon, _ name: String, on: Double, bold: Bool = false) -> some View {
        HStack(spacing: 8) {
            icon
            Text(name).font(.system(size: 9.5, weight: bold ? .semibold : .regular))
            Spacer(minLength: 4)
            GuideToggle(on: on)
        }
        .padding(.horizontal, 10)
    }

    private var rowHighlights: some View {
        let pulse = Tween.visible(t, 0.25, 1.9) * (0.55 + 0.45 * sin(t * 7))
        return ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.accentColor, lineWidth: 2)
                .opacity(pulse)
                .place(122, 100, 204, 28)
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.green.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.green, lineWidth: 1.8)
                )
                .opacity(grantedAmount)
                .place(122, 100, 204, 28)
        }
    }

    private var touchSheet: some View {
        VStack(spacing: 5) {
            Image(systemName: "touchid")
                .font(.system(size: 26))
                .foregroundStyle(t > 3.05 ? Color.green : Color(red: 1.0, green: 0.30, blue: 0.45))
                .scaleEffect(CGFloat(1 + 0.06 * sin(t * 9)))
            Text(L("“系统设置”正在尝试修改设置", "System Settings wants to make changes."))
                .font(.system(size: 8.5, weight: .bold))
                .multilineTextAlignment(.center)
            Text(L("使用触控 ID 或输入密码以允许", "Use Touch ID or enter your password to allow this."))
                .font(.system(size: 7.5))
                .foregroundStyle(.secondary)
            Text(L("使用密码…", "Use Password…"))
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(Color.accentColor)
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
                .shadow(color: Color.black.opacity(0.28), radius: 10, y: 4)
        )
    }

    private var relaunchAlert: some View {
        let press = Tween.press(t, at: 4.85)
        return ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
                .shadow(color: Color.black.opacity(0.28), radius: 10, y: 4)
            GuideQuintfoldIcon(size: 26).place(87, 9, 26, 26)
            Text(L("“Quintfold”可能需要退出后\n才能录制屏幕内容", "“Quintfold” may need to quit\nbefore it can record your screen"))
                .font(.system(size: 9, weight: .bold))
                .multilineTextAlignment(.center)
                .place(10, 38, 180, 30)
            GuideAlertButton(title: L("稍后", "Later")).place(12, 79, 66, 22)
            GuideAlertButton(title: L("退出并重新打开", "Quit & Reopen"), primary: true, press: press).place(86, 79, 104, 22)
        }
    }
}

// MARK: - Browsers: Automation consent → every tab listed

struct AutomationDemo: View {
    var body: some View {
        GuideStage(duration: 6.4) { t in AutomationScene(t: t) }
    }
}

private struct AutomationScene: View {
    let t: Double
    private let alert = CGRect(x: 140, y: 56, width: 200, height: 150)
    private let list = CGRect(x: 150, y: 66, width: 190, height: 136)
    private let tabs: [(String, Color)] = [
        ("GitHub · Pull requests", Color(white: 0.25)),
        (L("Google 翻译", "Google Translate"), Color.blue),
        (L("YouTube · 视频", "YouTube · Videos"), Color.red),
        (L("新建标签页", "New Tab"), Color.gray)
    ]

    var body: some View {
        let alertAlpha = Tween.lin(t, 0.3, 0.45) * (1 - Tween.ease(t, 1.95, 2.15))
        ZStack {
            GuideBrowserWindow(activeTab: t > 4.05 ? 1 : 0).place(36, 40, 408, 214)
            Color.black.opacity(0.12 * alertAlpha)
            consentAlert
                .scaleEffect(CGFloat(0.9 + 0.1 * Tween.pop(t, 0.3, 0.65)))
                .opacity(alertAlpha)
                .place(alert.minX, alert.minY, alert.width, alert.height)
            GuideRowsPopover(
                width: list.width, header: L("Chrome · 4 个标签页", "Chrome · 4 tabs"), headerSymbol: "globe",
                headerTint: Color.blue, rows: tabs, t: t, appearAt: 2.3,
                highlighted: (t > 3.2 && t < 4.05) ? 1 : nil
            )
            .opacity(Tween.lin(t, 2.2, 2.35) * (1 - Tween.ease(t, 4.0, 4.2)))
            .place(list.minX, list.minY, list.width, list.height)
            GuidePointer(position: pointer, t: t, clicks: [1.85, 3.9])
            GuideCaption(text: Tween.caption(t, [
                (0, L("第一次读取浏览器时，会弹出这个窗口", "The first time, macOS asks like this")),
                (1.55, L("点「允许」", "Click “Allow”")),
                (2.2, L("✓ 每个标签页都列出来了", "✓ Every tab is listed")),
                (3.85, L("点一下，直接切到那个标签页", "Click one to jump straight to that tab"))
            ]))
            .position(x: 240, y: 18)
        }
    }

    private var pointer: CGPoint {
        let start = CGPoint(x: 450, y: 262)
        let allow = CGPoint(x: alert.minX + 146, y: alert.minY + 127)
        let row = CGPoint(x: list.minX + 95, y: list.minY + 66)
        return Tween.track(t, [(0, start), (0.7, start), (1.65, allow), (2.1, allow), (3.1, row), (4.3, row), (5.3, CGPoint(x: 430, y: 240))])
    }

    private var consentAlert: some View {
        let press = Tween.press(t, at: 1.85)
        return ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
                .shadow(color: Color.black.opacity(0.3), radius: 12, y: 5)
            GuideQuintfoldIcon(size: 30).place(85, 11, 30, 30)
            Text(L("“Quintfold”想要控制\n“Google Chrome”。", "“Quintfold” wants to control\n“Google Chrome”."))
                .font(.system(size: 10, weight: .bold))
                .multilineTextAlignment(.center)
                .place(10, 46, 180, 30)
            Text(L("允许后可以读取标签页标题与网址，\n并在你点选时切换过去。", "Allowing lets it read tab titles and URLs\nand switch to the tab you pick."))
                .font(.system(size: 7.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .place(10, 80, 180, 26)
            GuideAlertButton(title: L("不允许", "Don’t Allow")).place(12, 116, 84, 22)
            GuideAlertButton(title: L("允许", "Allow"), primary: true, press: press).place(104, 116, 84, 22)
        }
    }
}

private struct GuideBrowserWindow: View {
    let activeTab: Int
    private let tabs = ["GitHub", L("Google 翻译", "Google Translate"), "YouTube", L("新建标签页", "New Tab")]
    private let tints: [Color] = [Color(white: 0.25), Color.blue, Color.red, Color.gray]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                GuideTrafficLights().padding(.trailing, 6)
                ForEach(tabs.indices, id: \.self) { index in
                    Text(tabs[index])
                        .font(.system(size: 8.5, weight: index == activeTab ? .semibold : .regular))
                        .lineLimit(1)
                        .padding(.horizontal, 9)
                        .frame(height: 18)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(index == activeTab ? Color(nsColor: .windowBackgroundColor) : Color.clear)
                        )
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(Color.primary.opacity(0.07))

            VStack(alignment: .leading, spacing: 8) {
                RoundedRectangle(cornerRadius: 4).fill(tints[activeTab].opacity(0.7)).frame(height: 26)
                RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.12)).frame(width: 220, height: 7)
                RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.10)).frame(width: 300, height: 7)
                RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.10)).frame(width: 180, height: 7)
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.92))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.6)
        )
        .shadow(color: Color.black.opacity(0.16), radius: 10, y: 4)
    }
}

// MARK: - Summon: pinch in / spread out, ⌥Tab / Esc

struct SummonDemo: View {
    var body: some View {
        GuideStage(duration: 8.2) { t in SummonScene(t: t) }
    }
}

private struct SummonScene: View {
    let t: Double
    private let panel = CGRect(x: 110, y: 38, width: 260, height: 140)
    private let pad = CGPoint(x: 240, y: 226)

    var body: some View {
        ZStack {
            GuideDesktopWindows()
            GuideTrackpad().opacity(padAmount).place(175, 194, 130, 62)
            GuideFingers(center: pad, spread: CGFloat(1 - 0.68 * Tween.ease(t, 0.4, 1.1)))
                .opacity(Tween.visible(t, 0.15, 1.45) * padAmount)
            GuideFingers(center: pad, spread: CGFloat(0.32 + 0.68 * Tween.ease(t, 2.45, 3.15)))
                .opacity(Tween.visible(t, 2.15, 3.4) * padAmount)
            keys
            GuideHubMock(
                size: panel.size, apps: DemoApp.grid, columns: 6, firstIcon: CGPoint(x: 34, y: 80),
                step: CGSize(width: 38.5, height: 40), iconSize: 28, chipWidth: 40, running: [0, 1, 2]
            )
            .scaleEffect(panelScale)
            .opacity(panelAlpha)
            .place(panel.minX, panel.minY, panel.width, panel.height)
            GuideCaption(text: Tween.caption(t, [
                (0, L("五指在触控板上向内捏合 → 呼出", "Pinch in with five fingers → open")),
                (2.05, L("五指向外张开 → 收起", "Spread five fingers out → close")),
                (3.7, L("也可以按键盘 ⌥ Option + Tab", "Or press ⌥ Option + Tab")),
                (5.5, L("按 Esc 或点面板外的空白处 → 收起", "Esc or click outside the panel → close"))
            ]))
            .position(x: 240, y: 18)
        }
    }

    private var keys: some View {
        let show = Tween.visible(t, 3.85, 7.7, fade: 0.25)
        let esc = Tween.visible(t, 5.6, 7.7, fade: 0.25)
        let hotkey = Tween.press(t, at: 4.4, length: 0.32)
        let escPress = Tween.press(t, at: 6.45, length: 0.3)
        return ZStack {
            GuideKeycap(label: "⌥", sub: "option", press: hotkey).opacity(show).place(146, 202, 58, 42)
            Text("+")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.secondary)
                .opacity(show)
                .place(204, 202, 20, 42)
            GuideKeycap(label: "tab", press: hotkey).opacity(show).place(224, 202, 64, 42)
            GuideKeycap(label: "esc", press: escPress).opacity(esc).place(316, 202, 54, 42)
        }
    }

    private var padAmount: Double {
        max(1 - Tween.ease(t, 3.55, 3.85), Tween.ease(t, 7.75, 8.1))
    }

    private var panelAlpha: Double {
        max(
            Tween.lin(t, 1.05, 1.2) * (1 - Tween.ease(t, 3.05, 3.25)),
            Tween.lin(t, 4.6, 4.75) * (1 - Tween.ease(t, 6.6, 6.8))
        )
    }

    private var panelScale: CGFloat {
        if t < 4 {
            return CGFloat(0.9 + 0.1 * Tween.pop(t, 1.05, 1.4) - 0.06 * Tween.ease(t, 3.05, 3.25))
        }
        return CGFloat(0.9 + 0.1 * Tween.pop(t, 4.6, 4.95) - 0.06 * Tween.ease(t, 6.6, 6.8))
    }
}

// MARK: - Tip 1: click an icon

struct ClickTipDemo: View {
    var body: some View {
        GuideStage(duration: 5.4) { t in ClickTipScene(t: t) }
    }
}

private struct ClickTipScene: View {
    let t: Double
    private let panel = CGRect(x: 90, y: 36, width: 300, height: 164)
    private let firstIcon = CGPoint(x: 38, y: 90)

    var body: some View {
        let out = Tween.ease(t, 1.6, 1.8)
        ZStack {
            GuideDesktopWindows()
            GuideHubMock(
                size: panel.size, apps: DemoApp.grid, columns: 6, firstIcon: firstIcon,
                step: CGSize(width: 45, height: 48), iconSize: 32, chipWidth: 50,
                running: [0, 1, 2, 3], badges: [0: 3, 1: 2], pressedIndex: 0, press: Tween.press(t, at: 1.45)
            )
            .scaleEffect(CGFloat(1 - 0.04 * out))
            .opacity(1 - out)
            .place(panel.minX, panel.minY, panel.width, panel.height)
            GuideAppWindow(app: .chat, title: L("微信 · 文件传输助手", "WeChat · File Transfer"))
                .scaleEffect(CGFloat(0.9 + 0.1 * Tween.pop(t, 1.7, 2.1)))
                .opacity(Tween.lin(t, 1.7, 1.85))
                .place(110, 42, 260, 168)
            GuidePointer(position: pointer, t: t, clicks: [1.45])
            GuideCaption(text: Tween.caption(t, [
                (0, L("绿点 = 正在运行 · 右上角数字 = 窗口数", "Green dot = running · number = open windows")),
                (0.9, L("左键单击图标", "Left-click the icon")),
                (1.65, L("✓ 切到它最近用过的那个窗口", "✓ Switched to its most recent window"))
            ]))
            .position(x: 240, y: 18)
        }
    }

    private var pointer: CGPoint {
        let start = CGPoint(x: 440, y: 258)
        let target = CGPoint(x: panel.minX + firstIcon.x, y: panel.minY + firstIcon.y)
        return Tween.track(t, [(0, start), (0.5, start), (1.3, target), (2.2, target), (3.0, CGPoint(x: 420, y: 236))])
    }
}

// MARK: - Tip 2: hover → window list → preview → click

struct HoverTipDemo: View {
    var body: some View {
        GuideStage(duration: 6.6) { t in HoverTipScene(t: t) }
    }
}

private struct HoverTipScene: View {
    let t: Double
    private let panel = CGRect(x: 22, y: 40, width: 232, height: 170)
    private let firstIcon = CGPoint(x: 38, y: 92)
    private let list = CGRect(x: 150, y: 76, width: 168, height: 112)
    private let preview = CGRect(x: 328, y: 52, width: 140, height: 124)
    private let windows: [(String, Color)] = [
        (L("GitHub · 项目主页", "GitHub · Project Home"), Color(white: 0.25)),
        (L("Figma · 首页改版", "Figma · Homepage Redesign"), Color.purple),
        (L("周报 · Google 文档", "Weekly Report · Google Docs"), Color.blue)
    ]

    var body: some View {
        let fadeOut = 1 - Tween.ease(t, 3.65, 3.85)
        ZStack {
            GuideDesktopWindows()
            GuideHubMock(
                size: panel.size, apps: Array(DemoApp.grid.prefix(8)), columns: 4, firstIcon: firstIcon,
                step: CGSize(width: 50, height: 50), iconSize: 32, chipWidth: 36,
                running: [0, 1, 2], badges: [1: 3]
            )
            .opacity(fadeOut)
            .place(panel.minX, panel.minY, panel.width, panel.height)
            hoverRing
            GuideRowsPopover(
                width: list.width, header: L("Safari · 3 个窗口", "Safari · 3 windows"), headerSymbol: "safari.fill",
                headerTint: DemoApp.browser.color, rows: windows, t: t, appearAt: 1.45,
                highlighted: (t > 2.3 && t < 3.7) ? 1 : nil
            )
            .scaleEffect(CGFloat(0.92 + 0.08 * Tween.pop(t, 1.38, 1.7)), anchor: .topLeading)
            .opacity(Tween.lin(t, 1.38, 1.5) * fadeOut)
            .place(list.minX, list.minY, list.width, list.height)
            GuidePreviewCard()
                .scaleEffect(CGFloat(0.9 + 0.1 * Tween.pop(t, 2.55, 2.85)), anchor: .leading)
                .opacity(Tween.lin(t, 2.55, 2.7) * fadeOut)
                .place(preview.minX, preview.minY, preview.width, preview.height)
            GuideAppWindow(app: .browser, title: L("Figma · 首页改版", "Figma · Homepage Redesign"))
                .scaleEffect(CGFloat(0.9 + 0.1 * Tween.pop(t, 3.8, 4.2)))
                .opacity(Tween.lin(t, 3.8, 3.95))
                .place(100, 44, 280, 178)
            GuidePointer(position: pointer, t: t, clicks: [3.5])
            GuideCaption(text: Tween.caption(t, [
                (0, L("鼠标停在图标上 0.3 秒", "Rest the pointer on an icon for 0.3 s")),
                (1.4, L("展开这个应用的所有窗口 / 标签页", "Every window / tab of the app unfolds")),
                (2.4, L("移到某一行，旁边出现画面预览", "Move onto a row to see a live preview")),
                (3.5, L("✓ 点一下，直达那个窗口", "✓ Click to go straight to that window"))
            ]))
            .position(x: 240, y: 18)
        }
    }

    private var iconPoint: CGPoint {
        CGPoint(x: panel.minX + firstIcon.x + 50, y: panel.minY + firstIcon.y)
    }

    private var hoverRing: some View {
        let k = Tween.lin(t, 1.0, 1.35)
        return Circle()
            .trim(from: 0, to: CGFloat(k))
            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            .rotationEffect(.degrees(-90))
            .frame(width: 46, height: 46)
            .opacity(k > 0 && t < 1.65 ? 1 : 0)
            .position(iconPoint)
    }

    private var pointer: CGPoint {
        let start = CGPoint(x: 300, y: 252)
        let onIcon = iconPoint.moved(4, 6)
        let row = CGPoint(x: list.minX + 92, y: list.minY + 66)
        return Tween.track(t, [(0, start), (0.3, start), (1.0, onIcon), (1.75, onIcon), (2.35, row), (4.4, row), (5.3, CGPoint(x: 420, y: 238))])
    }
}

private struct GuidePreviewCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(white: 0.97))
                VStack(alignment: .leading, spacing: 5) {
                    RoundedRectangle(cornerRadius: 3).fill(Color.purple.opacity(0.75)).frame(height: 14)
                    HStack(alignment: .top, spacing: 5) {
                        RoundedRectangle(cornerRadius: 3).fill(Color.orange.opacity(0.7)).frame(width: 38, height: 30)
                        VStack(alignment: .leading, spacing: 4) {
                            RoundedRectangle(cornerRadius: 2).fill(Color.black.opacity(0.14)).frame(width: 60, height: 5)
                            RoundedRectangle(cornerRadius: 2).fill(Color.black.opacity(0.10)).frame(width: 48, height: 5)
                            RoundedRectangle(cornerRadius: 2).fill(Color.black.opacity(0.10)).frame(width: 56, height: 5)
                        }
                    }
                    RoundedRectangle(cornerRadius: 2).fill(Color.black.opacity(0.10)).frame(width: 90, height: 5)
                }
                .padding(6)
            }
            .frame(height: 78)
            Text(L("Figma · 首页改版", "Figma · Homepage Redesign"))
                .font(.system(size: 9, weight: .semibold))
                .lineLimit(1)
            HStack(spacing: 4) {
                Circle().fill(Color.green).frame(width: 5, height: 5)
                Text(L("实时画面", "Live")).font(.system(size: 7.5)).foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
                .shadow(color: Color.black.opacity(0.26), radius: 12, y: 5)
        )
    }
}

// MARK: - Tip 3: drag to 常用 and back

struct DragTipDemo: View {
    var body: some View {
        GuideStage(duration: 6.4) { t in DragTipScene(t: t) }
    }
}

private struct DragTipScene: View {
    let t: Double
    private let panel = CGRect(x: 50, y: 26, width: 380, height: 218)
    private let pinnedApps: [DemoApp] = [.chat, .browser, .code]
    /// Index 2 (音乐) is the one being dragged.
    private let runningApps: [DemoApp] = [.terminal, .mail, .music, .photos, .design]

    var body: some View {
        ZStack {
            GuideHubSurface().place(panel.minX, panel.minY, panel.width, panel.height)
            sectionLabels
            dropZones
            staticIcons
            draggedIcon
            GuidePointer(position: pointer, t: t, grabbing: lift)
            GuideCaption(text: Tween.caption(t, [
                (0, L("按住「正在运行」里的图标", "Hold an icon in “Running”")),
                (1.2, L("拖到上面的「常用」区", "Drag it up to “Pinned”")),
                (2.45, L("✓ 已置顶，固定在最前面", "✓ Pinned and kept up front")),
                (3.3, L("想取消？拖回下方", "To unpin, drag it back down")),
                (4.7, L("✓ 已取消置顶", "✓ Unpinned"))
            ]))
            .position(x: 240, y: 13)
        }
    }

    private func pinnedPoint(_ column: Int) -> CGPoint {
        CGPoint(x: panel.minX + 38 + 50 * CGFloat(column), y: panel.minY + 52)
    }

    private func runningPoint(_ column: Double) -> CGPoint {
        CGPoint(x: panel.minX + 38 + 50 * CGFloat(column), y: panel.minY + 140)
    }

    /// 1 while the dragged icon sits in 常用 (the running row closes the gap).
    private var gap: Double { Tween.ease(t, 2.4, 2.7) - Tween.ease(t, 4.15, 4.45) }
    private var lift: Double { Tween.visible(t, 1.1, 2.45, fade: 0.12) + Tween.visible(t, 3.5, 4.7, fade: 0.12) }

    private var iconPosition: CGPoint {
        Tween.track(t, [(1.2, runningPoint(2)), (2.3, pinnedPoint(3)), (3.6, pinnedPoint(3)), (4.6, runningPoint(2))])
    }

    private var pointer: CGPoint {
        let start = CGPoint(x: 440, y: 262)
        let run = runningPoint(2).moved(6, 8)
        let pin = pinnedPoint(3).moved(6, 8)
        return Tween.track(t, [
            (0, start), (0.35, start), (1.05, run), (1.2, run), (2.3, pin),
            (2.75, pin.moved(34, 30)), (3.25, pin), (3.6, pin), (4.6, run), (5.4, start)
        ])
    }

    private var sectionLabels: some View {
        let pinHint = t > 1.6 && t < 2.45
        let runHint = t > 4.0 && t < 4.7
        return ZStack {
            HStack(spacing: 6) {
                Text(L("常用", "Pinned")).font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.primary.opacity(0.65))
                Text(pinHint ? L("松手即可置顶", "Drop to pin") : L("拖进来 = 置顶", "Drag here = pin"))
                    .font(.system(size: 9, weight: pinHint ? .semibold : .regular))
                    .foregroundStyle(pinHint ? Color.accentColor : Color.primary.opacity(0.35))
            }
            .place(panel.minX + 16, panel.minY + 12, 220, 14, alignment: .leading)
            Rectangle().fill(Color.primary.opacity(0.08)).place(panel.minX + 16, panel.minY + 90, 348, 0.6)
            HStack(spacing: 6) {
                Text(L("正在运行", "Running")).font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.primary.opacity(0.65))
                Text(runHint ? L("松手即取消置顶", "Drop to unpin") : "")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .place(panel.minX + 16, panel.minY + 100, 220, 14, alignment: .leading)
        }
    }

    private var dropZones: some View {
        let pinZone = Tween.visible(t, 1.6, 2.45, fade: 0.15)
        let runZone = Tween.visible(t, 4.0, 4.7, fade: 0.15)
        return ZStack {
            zone.opacity(pinZone).place(panel.minX + 10, panel.minY + 30, 360, 46)
            slot.opacity(Tween.visible(t, 1.7, 2.4, fade: 0.12)).position(pinnedPoint(3))
            zone.opacity(runZone).place(panel.minX + 10, panel.minY + 117, 360, 46)
            slot.opacity(Tween.visible(t, 4.2, 4.65, fade: 0.12)).position(runningPoint(2))
        }
    }

    private var zone: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.accentColor.opacity(0.08))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.5), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
            )
    }

    private var slot: some View {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
            .frame(width: 40, height: 40)
    }

    private var staticIcons: some View {
        ZStack {
            ForEach(pinnedApps.indices, id: \.self) { index in
                GuideAppIcon(app: pinnedApps[index], size: 34, running: true).position(pinnedPoint(index))
            }
            GuideAppIcon(app: runningApps[0], size: 34, running: true).position(runningPoint(0))
            GuideAppIcon(app: runningApps[1], size: 34, running: true).position(runningPoint(1))
            GuideAppIcon(app: runningApps[3], size: 34, running: true).position(runningPoint(3 - gap))
            GuideAppIcon(app: runningApps[4], size: 34, running: true).position(runningPoint(4 - gap))
        }
    }

    private var draggedIcon: some View {
        GuideAppIcon(app: runningApps[2], size: 34, running: true, pinned: t > 2.45 && t < 3.55)
            .scaleEffect(CGFloat(1 + 0.12 * lift))
            .shadow(color: Color.black.opacity(0.25 * lift), radius: 8, y: 4)
            .position(iconPosition)
    }
}

// MARK: - Tip 4: type to search

struct SearchTipDemo: View {
    var body: some View {
        GuideStage(duration: 6.2) { t in SearchTipScene(t: t) }
    }
}

private struct SearchTipScene: View {
    let t: Double
    private let panel = CGRect(x: 80, y: 32, width: 320, height: 206)

    var body: some View {
        let out = Tween.ease(t, 2.65, 2.85)
        ZStack {
            GuideDesktopWindows()
            panelView
                .scaleEffect(CGFloat(1 - 0.04 * out))
                .opacity(1 - out)
                .place(panel.minX, panel.minY, panel.width, panel.height)
            GuideKeycap(label: "return", sub: "↩︎", press: Tween.press(t, at: 2.45, length: 0.3))
                .opacity(Tween.visible(t, 1.75, 3.0, fade: 0.2))
                .place(410, 206, 60, 42)
            GuideAppWindow(app: .chat, title: DemoApp.chat.name)
                .scaleEffect(CGFloat(0.9 + 0.1 * Tween.pop(t, 2.8, 3.2)))
                .opacity(Tween.lin(t, 2.8, 2.95))
                .place(110, 44, 260, 170)
            GuideCaption(text: Tween.caption(t, [
                (0, L("呼出面板后直接打字，不用先点搜索框", "Once the panel is up, just type")),
                (0.95, L("支持拼音首字母：wx → 微信", "Any part of a name: we → WeChat")),
                (1.8, L("按回车，直达第一个结果", "Press Return for the first result")),
                (2.85, L("✓ 已切到微信", "✓ Switched to WeChat"))
            ]))
            .position(x: 240, y: 16)
        }
    }

    private var typed: String {
        t < 0.9 ? "" : (t < 1.3 ? "w" : L("wx", "we"))
    }

    private var panelView: some View {
        let results = Tween.lin(t, 0.95, 1.15)
        return ZStack {
            GuideHubSurface()
            GuideSearchBar(text: typed, caret: sin(t * 8) > -0.3).place(14, 12, 292, 26)
            ForEach(0..<12, id: \.self) { index in
                GuideAppIcon(app: DemoApp.grid[index], size: 30)
                    .position(x: 38 + CGFloat(index % 6) * 49, y: 80 + CGFloat(index / 6) * 50)
            }
            .opacity(1 - results)
            Group {
                Text(L("应用", "Apps"))
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .place(18, 48, 100, 12, alignment: .leading)
                GuideResultRow(app: .chat, title: DemoApp.chat.name, subtitle: L("拼音首字母 wx", "Name match “we”"), highlighted: true)
                    .place(10, 62, 300, 34)
                Text(L("窗口", "Windows"))
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .place(18, 104, 100, 12, alignment: .leading)
                GuideResultRow(app: .chat, title: L("文件传输助手", "File Transfer"), subtitle: L("微信 · 窗口", "WeChat · Window"))
                    .place(10, 118, 300, 30)
                GuideResultRow(app: .chat, title: L("工作群", "Work Group"), subtitle: L("微信 · 窗口", "WeChat · Window"))
                    .place(10, 150, 300, 30)
            }
            .opacity(results)
        }
    }
}

private struct GuideResultRow: View {
    let app: DemoApp
    let title: String
    let subtitle: String
    var highlighted = false

    var body: some View {
        HStack(spacing: 8) {
            GuideAppIcon(app: app, size: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 10.5, weight: .semibold))
                Text(subtitle).font(.system(size: 8)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if highlighted {
                Text(L("↩︎ 回车", "↩︎ Return"))
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(highlighted ? Color.accentColor.opacity(0.14) : Color.clear)
        )
    }
}

// MARK: - Tip 5: two-finger swipe between chips

struct SwipeTipDemo: View {
    var body: some View {
        GuideStage(duration: 6.6) { t in SwipeTipScene(t: t) }
    }
}

private struct SwipeTipScene: View {
    let t: Double
    private let panel = CGRect(x: 60, y: 32, width: 360, height: 150)
    private let pages: [[DemoApp]] = [
        [.chat, .browser, .code, .terminal, .mail, .notes],
        [.chat, .browser, .code],
        [.terminal, .mail, .music, .photos, .design]
    ]
    private static let swipes: [(start: Double, end: Double, direction: CGFloat)] = [
        (0.7, 1.4, -1), (2.2, 2.9, -1), (3.8, 4.5, 1), (5.2, 5.9, 1)
    ]

    private var selection: Double {
        Tween.ease(t, 1.15, 1.45) + Tween.ease(t, 2.65, 2.95) - Tween.ease(t, 4.25, 4.55) - Tween.ease(t, 5.65, 5.95)
    }

    var body: some View {
        ZStack {
            GuideDesktopWindows()
            ZStack {
                GuideHubSurface()
                GuideSearchBar().place(14, 12, 332, 22)
                GuideChips(selected: selection, chipWidth: 60, spacing: 6, height: 19, fontSize: 9.5)
                    .place(14, 42, 332, 19)
                ForEach(pages.indices, id: \.self) { index in
                    page(index)
                }
            }
            .place(panel.minX, panel.minY, panel.width, panel.height)
            GuideTrackpad().place(180, 196, 120, 62)
            GuideFingers(center: fingerPoint, count: 2).opacity(fingerAlpha)
            GuideCaption(text: Tween.caption(t, [
                (0, L("双指在触控板上向左滑 → 下一个分类", "Two fingers left → next category")),
                (3.6, L("双指向右滑 → 回到上一个分类", "Two fingers right → previous category"))
            ]))
            .position(x: 240, y: 16)
        }
    }

    private func page(_ index: Int) -> some View {
        let distance = Double(index) - selection
        let apps = pages[index]
        return ZStack {
            ForEach(apps.indices, id: \.self) { item in
                GuideAppIcon(app: apps[item], size: 32, running: index == 2)
                    .position(x: 40 + CGFloat(item) * 50, y: 108)
            }
        }
        .offset(x: CGFloat(distance) * 60)
        .opacity(max(0, 1 - abs(distance)))
    }

    private var fingerPoint: CGPoint {
        for swipe in Self.swipes where t < swipe.end + 0.2 {
            let k = Tween.ease(t, swipe.start, swipe.end)
            return CGPoint(x: 240 + swipe.direction * CGFloat(-28 + 56 * k), y: 226)
        }
        return CGPoint(x: 240, y: 226)
    }

    private var fingerAlpha: Double {
        Self.swipes.map { Tween.visible(t, $0.start - 0.15, $0.end + 0.15, fade: 0.12) }.max() ?? 0
    }
}

// MARK: - Tip 6: drag a script from Finder into 常用

struct FinderTipDemo: View {
    var body: some View {
        GuideStage(duration: 7.0) { t in FinderTipScene(t: t) }
    }
}

private struct FinderTipScene: View {
    let t: Double
    private let finder = CGRect(x: 16, y: 58, width: 180, height: 156)
    private let panel = CGRect(x: 214, y: 34, width: 252, height: 196)
    private let waiting = CGPoint(x: 168, y: 150)
    private static let pinnedApps: [DemoApp] = [.chat, .browser, .code]
    private static let runningApps: [DemoApp] = [.terminal, .mail, .music, .photos]

    private var script: CGPoint { CGPoint(x: finder.minX + 46, y: finder.minY + 71) }
    private var slot: CGPoint { CGPoint(x: panel.minX + 170, y: panel.minY + 52) }

    var body: some View {
        ZStack {
            GuideFinderWindow(scriptLifted: t > 0.95 && t < 2.55)
                .place(finder.minX, finder.minY, finder.width, finder.height)
            hubPanel
                .scaleEffect(CGFloat(0.92 + 0.08 * Tween.pop(t, 1.45, 1.8)))
                .opacity(Tween.lin(t, 1.45, 1.6) * (1 - Tween.ease(t, 3.65, 3.85)))
                .place(panel.minX, panel.minY, panel.width, panel.height)
            hotkeyHint
            GuideFileIcon(size: 32)
                .scaleEffect(1.1)
                .opacity(Tween.visible(t, 0.95, 2.6, fade: 0.1) * 0.9)
                .position(ghost)
            GuideAppWindow(app: .terminal, title: L("终端 — 部署.command", "Terminal — deploy.command"), dark: true, lines: terminalLines)
                .scaleEffect(CGFloat(0.9 + 0.1 * Tween.pop(t, 3.75, 4.15)))
                .opacity(Tween.lin(t, 3.75, 3.9))
                .place(130, 48, 250, 156)
            GuidePointer(position: pointer, t: t, clicks: [3.5], grabbing: Tween.visible(t, 0.9, 2.6, fade: 0.1))
            GuideCaption(text: Tween.caption(t, [
                (0, L("① 在访达里按住脚本或文件夹", "① In Finder, hold a script or folder")),
                (1.0, L("② 拖着别松手，按 ⌥Tab 呼出面板", "② Keep holding and press ⌥Tab")),
                (1.75, L("③ 拖到「常用」里松手", "③ Drop it on “Pinned”")),
                (2.6, L("✓ 加入常用，脚本图标带 ▶", "✓ Pinned — scripts get a ▶ badge")),
                (3.3, L("④ 点一下：脚本直接运行", "④ One click runs the script"))
            ]))
            .position(x: 240, y: 16)
        }
    }

    private var ghost: CGPoint {
        Tween.track(t, [(1.0, script), (1.35, waiting), (1.75, waiting), (2.45, slot)])
    }

    private var pointer: CGPoint {
        let start = CGPoint(x: 300, y: 252)
        return Tween.track(t, [
            (0, start), (0.3, start), (0.85, script.moved(6, 8)), (1.0, script.moved(6, 8)),
            (1.35, waiting.moved(6, 8)), (1.75, waiting.moved(6, 8)), (2.45, slot.moved(6, 8)),
            (2.7, slot.moved(6, 8)), (3.05, slot.moved(30, 30)), (3.3, slot.moved(4, 6)),
            (3.9, slot.moved(4, 6)), (4.7, CGPoint(x: 430, y: 240))
        ])
    }

    private var terminalLines: [String] {
        var lines = [L("$ ./部署.command", "$ ./deploy.command")]
        if t > 4.25 { lines.append(L("正在构建…", "Building…")) }
        if t > 4.8 { lines.append(L("✓ 部署完成", "✓ Deployed")) }
        return lines
    }

    private var hotkeyHint: some View {
        let show = Tween.visible(t, 1.0, 1.95, fade: 0.15)
        let press = Tween.press(t, at: 1.3, length: 0.3)
        return HStack(spacing: 4) {
            GuideKeycap(label: "⌥", press: press).frame(width: 38, height: 30)
            Text("+").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            GuideKeycap(label: "tab", press: press).frame(width: 46, height: 30)
        }
        .opacity(show)
        .place(190, 234, 110, 32)
    }

    private var hubPanel: some View {
        let slotHint = Tween.visible(t, 1.9, 2.5, fade: 0.12)
        return ZStack {
            GuideHubSurface()
            Text(L("常用", "Pinned"))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.65))
                .place(16, 12, 100, 14, alignment: .leading)
            ForEach(Self.pinnedApps.indices, id: \.self) { column in
                GuideAppIcon(app: Self.pinnedApps[column], size: 32, running: true)
                    .position(x: 32 + 46 * CGFloat(column), y: 52)
            }
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                .frame(width: 38, height: 38)
                .opacity(slotHint)
                .position(x: 170, y: 52)
            GuideFileIcon(size: 32, play: true)
                .scaleEffect(CGFloat(Tween.pop(t, 2.5, 2.8) * (1 - 0.12 * Tween.press(t, at: 3.5))))
                .opacity(Tween.lin(t, 2.5, 2.6))
                .position(x: 170, y: 52)
            Rectangle().fill(Color.primary.opacity(0.08)).place(16, 88, 220, 0.6)
            Text(L("正在运行", "Running"))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.65))
                .place(16, 98, 100, 14, alignment: .leading)
            ForEach(Self.runningApps.indices, id: \.self) { column in
                GuideAppIcon(app: Self.runningApps[column], size: 32, running: true)
                    .position(x: 32 + 46 * CGFloat(column), y: 136)
            }
        }
    }
}

private struct GuideFinderWindow: View {
    let scriptLifted: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.6)
                )
                .shadow(color: Color.black.opacity(0.18), radius: 10, y: 4)
            HStack(spacing: 6) {
                GuideTrafficLights()
                Image(systemName: "chevron.left")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(L("下载", "Downloads")).font(.system(size: 9.5, weight: .semibold))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .place(0, 0, 180, 24)
            Rectangle().fill(Color.primary.opacity(0.08)).place(0, 24, 180, 0.6)
            VStack(spacing: 4) {
                GuideFileIcon(size: 34).opacity(scriptLifted ? 0.4 : 1)
                Text(L("部署.command", "deploy.command")).font(.system(size: 8))
            }
            .position(x: 46, y: 78)
            VStack(spacing: 4) {
                GuideFileIcon(folder: true, size: 34)
                Text(L("项目资料", "Project Files")).font(.system(size: 8))
            }
            .position(x: 126, y: 78)
        }
    }
}

// MARK: - Tip 7: right-click menus

struct RightClickTipDemo: View {
    var body: some View {
        GuideStage(duration: 6.8) { t in RightClickTipScene(t: t) }
    }
}

private struct RightClickTipScene: View {
    let t: Double
    private let panel = CGRect(x: 60, y: 30, width: 360, height: 196)
    private let firstIcon = CGPoint(x: 40, y: 94)

    var body: some View {
        ZStack {
            GuideDesktopWindows()
            GuideHubMock(
                size: panel.size, apps: DemoApp.grid, columns: 6, firstIcon: firstIcon,
                step: CGSize(width: 50, height: 52), iconSize: 32, chipWidth: 60,
                chipSelection: Tween.ease(t, 4.75, 5.0), chipPinned: t > 4.75 ? 1 : nil,
                running: [0, 1, 2, 3], pinned: t > 2.5 ? [2] : []
            )
            .place(panel.minX, panel.minY, panel.width, panel.height)
            GuideMenu(
                items: [
                    L("📌 置顶到常用区", "📌 Add to Pinned"),
                    L("退出 编辑器", "Quit Editor"),
                    L("强制退出 编辑器", "Force Quit Editor")
                ],
                highlighted: (t > 1.85 && t < 2.45) ? 0 : nil
            )
                .scaleEffect(CGFloat(0.94 + 0.06 * Tween.pop(t, 1.25, 1.45)), anchor: .topLeading)
                .opacity(Tween.lin(t, 1.25, 1.35) * (1 - Tween.ease(t, 2.4, 2.55)))
                .place(206, 128, 150, 70)
            GuideMenu(
                items: [
                    L("📌 设为默认（每次打开显示「常用」）", "📌 Set as Default (Open on “Pinned”)"),
                    L("当前：自动记住上次所选分类", "Now: remembers your last category")
                ],
                highlighted: (t > 4.3 && t < 4.75) ? 0 : nil,
                disabled: [1]
            )
            .scaleEffect(CGFloat(0.94 + 0.06 * Tween.pop(t, 3.75, 3.95)), anchor: .topLeading)
            .opacity(Tween.lin(t, 3.75, 3.85) * (1 - Tween.ease(t, 4.7, 4.85)))
            .place(176, 88, 214, 50)
            GuidePointer(position: pointer, t: t, clicks: [2.3, 4.6], rightClicks: [1.15, 3.65])
            GuideCaption(text: Tween.caption(t, [
                (0, L("右键单击图标", "Right-click an icon")),
                (1.3, L("置顶到常用 / 退出 都在这里", "Pin and Quit are right here")),
                (2.5, L("✓ 已置顶（左上角带 📌）", "✓ Pinned (📌 at the top left)")),
                (3.0, L("右键顶部的分类", "Right-click a category at the top")),
                (3.9, L("设为默认：每次打开都停在这一类", "Set as default: always open on it")),
                (4.8, L("✓ 「常用」成了默认分类", "✓ “Pinned” is now the default"))
            ]))
            .position(x: 240, y: 15)
        }
    }

    private var pointer: CGPoint {
        let start = CGPoint(x: 440, y: 262)
        let icon = CGPoint(x: panel.minX + firstIcon.x + 100, y: panel.minY + firstIcon.y)
        let pinItem = CGPoint(x: 270, y: 143)
        let chip = CGPoint(x: panel.minX + 14 + 65 + 30, y: panel.minY + 44 + 7)
        let defaultItem = CGPoint(x: 262, y: 103)
        return Tween.track(t, [
            (0, start), (0.3, start), (1.0, icon), (1.3, icon), (1.9, pinItem), (2.5, pinItem),
            (3.5, chip), (3.85, chip), (4.35, defaultItem), (4.9, defaultItem), (5.8, CGPoint(x: 430, y: 240))
        ])
    }
}

// MARK: - Tips catalogue

struct GuideTip: Identifiable {
    let id: Int
    let short: String
    let title: String
    let detail: String
    let extra: String?

    /// Computed, not stored: the text follows the language switch.
    static var all: [GuideTip] { [
        GuideTip(
            id: 0, short: L("点击切换", "Click"),
            title: L("单击图标，直达最近的窗口", "Click an icon to reach its latest window"),
            detail: L("左键单击任意图标，马上切到这个应用 **最近用过的那个窗口**；还没打开的应用会直接启动。",
                      "Left-click any icon to switch straight to that app’s **most recently used window**; apps that aren’t open yet are launched."),
            extra: L("图标下方 **绿点** = 正在运行，右上角 **数字** = 打开的窗口数。按 **⌘1 ~ ⌘9** 可秒开「常用」里的前 9 个。",
                     "A **green dot** under an icon = running; the **number** at its top right = open windows. **⌘1 ~ ⌘9** open the first 9 apps in “Pinned”.")
        ),
        GuideTip(
            id: 1, short: L("悬停预览", "Hover"),
            title: L("悬停图标，看到每一个窗口", "Hover an icon to see every window"),
            detail: L("鼠标在图标上停 **0.3 秒**，会列出这个应用的所有窗口（浏览器会列出每个标签页）。移到某一行，旁边出现 **画面预览**，点一下直达。",
                      "Rest the pointer on an icon for **0.3 s** to list all of the app’s windows (browsers list every tab). Move onto a row and a **live preview** appears beside it; click to go there."),
            extra: L("每行右边的 **×** 可以直接关掉多余的窗口或标签页。",
                     "The **×** at the right of each row closes a window or tab you no longer need.")
        ),
        GuideTip(
            id: 2, short: L("拖动置顶", "Pin"),
            title: L("拖到「常用」置顶，拖回下方取消", "Drag up to “Pinned”, drag back to unpin"),
            detail: L("按住「正在运行」里的图标，拖到上面的 **常用** 区松手，它就固定在最前面；把常用里的图标 **拖回下方**，就取消置顶。",
                      "Hold an icon in “Running” and drop it in the **Pinned** area above to keep it up front; **drag it back down** to unpin it."),
            extra: L("在常用区里左右拖动，可以调整顺序。", "Drag left or right inside Pinned to change the order.")
        ),
        GuideTip(
            id: 3, short: L("打字搜索", "Type"),
            title: L("直接打字，回车直达", "Just type, then press Return"),
            detail: L("呼出面板后不用点搜索框，**直接打字**。支持中文、英文、全拼和 **拼音首字母**（wx → 微信、zd → 终端），窗口标题和网页标签也能搜。",
                      "No need to click the search field: **just start typing**. Any part of a name matches, and so do window titles and browser tabs. Chinese names also match by pinyin and **pinyin initials** (wx → 微信)."),
            extra: L("按一次 **Esc** 清空搜索，再按一次收起面板。", "Press **Esc** once to clear the search, and again to close the panel.")
        ),
        GuideTip(
            id: 4, short: L("滑动分类", "Swipe"),
            title: L("双指左右滑，切换分类", "Swipe with two fingers to change category"),
            detail: L("在面板上 **双指向左滑** = 下一个分类，**向右滑** = 上一个：全部 / 常用 / 运行中 / 窗口 / 应用。上下滑动还是正常滚动。",
                      "On the panel, **swipe left with two fingers** for the next category and **right** for the previous one: All / Pinned / Running / Windows / Apps. Swiping up and down still scrolls."),
            extra: L("面板会记住你上次停在哪个分类，下次打开还在那里。", "The panel remembers the category you were on and opens there next time.")
        ),
        GuideTip(
            id: 5, short: L("拖入脚本", "Scripts"),
            title: L("把脚本、文件夹放进常用", "Put scripts and folders in Pinned"),
            detail: L("在访达里按住脚本或文件夹，**拖着别松手按 ⌥Tab** 呼出面板，拖到「常用」松手。以后点一下：脚本用终端运行，文件夹在访达打开。",
                      "In Finder, hold a script or folder, **keep holding and press ⌥Tab** to bring up the panel, then drop it on “Pinned”. From then on one click runs the script in Terminal or opens the folder in Finder."),
            extra: L("也可以点面板右上角 **⋯** →「添加文件或文件夹到常用…」。", "Or use **⋯** at the top right of the panel → “Add File or Folder to Pinned…”.")
        ),
        GuideTip(
            id: 6, short: L("右键菜单", "Right-click"),
            title: L("右键：置顶、退出、设默认分类", "Right-click: pin, quit, set the default category"),
            detail: L("**右键图标** 可以置顶到常用、取消置顶、新建浏览器窗口或退出应用；**右键顶部的分类**，可以设成每次打开时默认显示的那一类。",
                      "**Right-click an icon** to pin or unpin it, open a new browser window or quit the app; **right-click a category at the top** to make it the one the panel opens on."),
            extra: L("「应用」分类里列出本机所有应用，右键就能置顶到常用。", "The “Apps” category lists every app on this Mac; right-click any of them to pin it.")
        )
    ] }
}

/// Animation for tip `index` of `GuideTip.all`.
struct GuideTipDemo: View {
    let index: Int

    var body: some View {
        switch index {
        case 0: ClickTipDemo()
        case 1: HoverTipDemo()
        case 2: DragTipDemo()
        case 3: SearchTipDemo()
        case 4: SwipeTipDemo()
        case 5: FinderTipDemo()
        default: RightClickTipDemo()
        }
    }
}
