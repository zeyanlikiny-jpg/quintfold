import AppKit
import QuartzCore
import SwiftUI

// MARK: - Preview Target

/// A window (or one browser tab inside it) shown in the hover preview card.
struct PreviewTarget {
    let window: AppWindowInfo
    let tab: BrowserTabInfo?
    let appName: String
    let appIcon: NSImage

    init(window: AppWindowInfo, tab: BrowserTabInfo? = nil, app: HubAppItem) {
        self.window = window
        self.tab = tab
        self.appName = app.name
        self.appIcon = app.icon
    }

    var id: String {
        if let tab {
            return "tab:\(tab.id)"
        }
        return "win:\(window.id)"
    }

    var title: String {
        tab?.title ?? window.displayTitle
    }

    var subtitle: String {
        var parts: [String] = []
        if let tab {
            if let host = tab.host {
                parts.append(host)
            }
            parts.append(appName)
        } else {
            parts.append(appName)
            if window.tabs.count >= 2 {
                parts.append(L("\(window.tabs.count) 个标签页", plural(window.tabs.count, "tab")))
            }
        }
        if window.isMinimized {
            parts.append(L("已最小化", "Minimized"))
        } else if let placement = window.placementLabel {
            parts.append(placement)
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Row Anchors (screen position of a hovered row)

/// Weak handle to an AppKit view behind a SwiftUI row, so the preview card can be placed next to it.
@MainActor
final class ScreenAnchor {
    weak var view: NSView?

    nonisolated init() {}

    var screenRect: CGRect? {
        guard let view, let window = view.window else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }

    var windowFrame: CGRect? {
        view?.window?.frame
    }
}

private final class AnchorView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Put behind a row with `.background(AnchorReader(anchor: anchor))`.
struct AnchorReader: NSViewRepresentable {
    let anchor: ScreenAnchor

    func makeNSView(context: Context) -> NSView {
        let view = AnchorView()
        anchor.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        anchor.view = nsView
    }
}

enum PreviewAnchorStyle {
    /// Card goes beside the whole list window (window picker popover).
    case besideWindow
    /// Card goes beside the row itself (search results inside the hub panel).
    case besideRow
}

enum PreviewSide {
    /// Card to the right of the list, arrow on its left edge.
    case right
    /// Card to the left of the list, arrow on its right edge.
    case left
}

// MARK: - Layout

enum PreviewLayout {
    static let imageSize = CGSize(width: 404, height: 252)
    static let padding: CGFloat = 8
    static let metaHeight: CGFloat = 38
    static let cornerRadius: CGFloat = 20
    static let gap: CGFloat = 12

    static var cardSize: CGSize {
        CGSize(
            width: imageSize.width + padding * 2,
            height: padding + imageSize.height + 8 + metaHeight + padding
        )
    }

    /// Transparent room around the card inside the panel for the shadow, arrow and appear animation.
    static let marginH: CGFloat = 20
    static let marginTop: CGFloat = 14
    static let marginBottom: CGFloat = 28

    static var panelSize: CGSize {
        CGSize(
            width: cardSize.width + marginH * 2,
            height: cardSize.height + marginTop + marginBottom
        )
    }

    struct Placement {
        /// Bottom-left corner of the card in screen coordinates.
        let cardOrigin: CGPoint
        let side: PreviewSide
        let showsArrow: Bool
        /// Screen y the arrow should point at (hovered row's center).
        let arrowScreenY: CGFloat
    }

    static func place(rowRect: CGRect, container: CGRect, visible: CGRect) -> Placement {
        let card = cardSize
        let bounds = visible.insetBy(dx: 6, dy: 6)
        var side = PreviewSide.right
        var showsArrow = true

        var x = container.maxX + gap
        if x + card.width > bounds.maxX {
            let leftX = container.minX - gap - card.width
            if leftX >= bounds.minX {
                x = leftX
                side = .left
            } else {
                // No room on either side: float over the right part of the list
                x = min(max(bounds.minX, container.maxX - card.width - 16), bounds.maxX - card.width)
                showsArrow = false
            }
        }

        var y = rowRect.midY - card.height / 2
        y = min(max(y, bounds.minY), bounds.maxY - card.height)
        return Placement(
            cardOrigin: CGPoint(x: x, y: y),
            side: side,
            showsArrow: showsArrow,
            arrowScreenY: rowRect.midY
        )
    }
}

// MARK: - Card State

enum PreviewImageState: Equatable {
    case live
    case cached(Date)
    case loading
    case info
    case needsPermission
}

@MainActor
final class PreviewCardModel: ObservableObject {
    @Published var target: PreviewTarget?
    @Published var image: NSImage?
    @Published var state: PreviewImageState = .info
    @Published var contentToken = 0
    @Published var isShown = false
    @Published var side: PreviewSide = .right
    @Published var showsArrow = true
    @Published var reduceMotion = false
}

/// Kept apart from the card model: it changes every frame while the card glides between rows.
@MainActor
final class PreviewArrowModel: ObservableObject {
    @Published var offsetFromTop: CGFloat = PreviewLayout.cardSize.height / 2
}

// MARK: - Panel + Hosting View

final class PreviewPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Hover + click handling lives here (own tracking area, works while the app is inactive), so the
/// SwiftUI card itself is display only.
final class PreviewHostingView: NSHostingView<PreviewCardView> {
    var onHoverChange: (@MainActor (Bool) -> Void)?
    var onClick: (@MainActor () -> Void)?
    private var cardTrackingArea: NSTrackingArea?
    private var mouseDownInsideCard = false

    var cardRect: NSRect {
        let size = PreviewLayout.cardSize
        let y = isFlipped ? PreviewLayout.marginTop : PreviewLayout.marginBottom
        return NSRect(x: PreviewLayout.marginH, y: y, width: size.width, height: size.height)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let cardTrackingArea {
            removeTrackingArea(cardTrackingArea)
        }
        let area = NSTrackingArea(
            rect: cardRect,
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        cardTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        if event.trackingArea === cardTrackingArea {
            onHoverChange?(true)
        } else {
            super.mouseEntered(with: event)
        }
    }

    override func mouseExited(with event: NSEvent) {
        if event.trackingArea === cardTrackingArea {
            onHoverChange?(false)
        } else {
            super.mouseExited(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownInsideCard = cardRect.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseDragged(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        let inside = cardRect.contains(convert(event.locationInWindow, from: nil))
        if mouseDownInsideCard && inside {
            onClick?()
        }
        mouseDownInsideCard = false
    }

    override func rightMouseDown(with event: NSEvent) {}
}

// MARK: - Controller

/// Floating preview card next to the hovered window / tab row.
///
/// Rhythm: first hover waits 120 ms (sweeping across rows never flashes), then moving between rows
/// switches instantly while the card glides on a spring (window moved per display frame) and the
/// picture cross-fades; leaving gives 150 ms of grace (crossing gaps, or reaching the card to click it).
@MainActor
final class PreviewPanelController: NSObject, ObservableObject {
    static let shared = PreviewPanelController()

    /// The pointer is over the card (keeps the window picker popover open).
    @Published private(set) var isCardHovered = false

    private let model = PreviewCardModel()
    private let arrowModel = PreviewArrowModel()
    private var panel: PreviewPanel?
    private var hostingView: PreviewHostingView?

    private var currentTarget: PreviewTarget?
    private var pendingTargetID: String?
    private var showWork: DispatchWorkItem?
    private var hideWork: DispatchWorkItem?
    private var orderOutWork: DispatchWorkItem?
    private var loadGeneration = 0

    // Spring state in screen coordinates: card bottom-left corner + the y the arrow points at.
    private var position = CGPoint.zero
    private var velocity = CGVector.zero
    private var goal = CGPoint.zero
    private var arrowY: CGFloat = 0
    private var arrowVelocity: CGFloat = 0
    private var arrowGoal: CGFloat = 0
    private var displayLink: CADisplayLink?
    private var lastTick: CFTimeInterval = 0

    private static let showDelay: TimeInterval = 0.12
    private static let hideGrace: TimeInterval = 0.15
    private static let stiffness: CGFloat = 420
    private static let damping: CGFloat = 36

    private override init() {
        super.init()
    }

    var isVisible: Bool {
        panel?.isVisible == true && model.isShown
    }

    // MARK: Row hover entry point

    func rowHoverChanged(_ hovering: Bool, target: PreviewTarget, anchor: ScreenAnchor, style: PreviewAnchorStyle) {
        if hovering {
            hideWork?.cancel()
            showWork?.cancel()
            if isVisible {
                pendingTargetID = nil
                present(target, anchor: anchor, style: style)
            } else {
                let targetID = target.id
                pendingTargetID = targetID
                let work = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.pendingTargetID == targetID else { return }
                        self.pendingTargetID = nil
                        self.present(target, anchor: anchor, style: style)
                    }
                }
                showWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.showDelay, execute: work)
            }
        } else {
            if pendingTargetID == target.id {
                showWork?.cancel()
                pendingTargetID = nil
            }
            guard currentTarget?.id == target.id else { return }
            scheduleHide()
        }
    }

    func dismiss(animated: Bool = true) {
        showWork?.cancel()
        hideWork?.cancel()
        pendingTargetID = nil
        currentTarget = nil
        loadGeneration &+= 1
        if isCardHovered {
            isCardHovered = false
        }
        stopSpring()

        guard let panel, panel.isVisible else {
            withoutAnimation { model.isShown = false }
            return
        }
        orderOutWork?.cancel()
        if !animated {
            withoutAnimation { model.isShown = false }
            orderOut()
            return
        }
        withAnimation(.easeIn(duration: 0.12)) {
            model.isShown = false
        }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.model.isShown else { return }
                self.orderOut()
            }
        }
        orderOutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: work)
    }

    private func orderOut() {
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    private func scheduleHide() {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isCardHovered else { return }
                self.dismiss(animated: true)
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hideGrace, execute: work)
    }

    private func cardHoverChanged(_ hovering: Bool) {
        guard isCardHovered != hovering else { return }
        isCardHovered = hovering
        if hovering {
            hideWork?.cancel()
        } else if currentTarget != nil {
            scheduleHide()
        }
    }

    private func activateCurrent() {
        guard let target = currentTarget else { return }
        dismiss(animated: false)
        if let tab = target.tab {
            FloatingHubPanelController.shared.switchToTab(tab, in: target.window)
        } else {
            FloatingHubPanelController.shared.switchToWindow(target.window)
        }
    }

    // MARK: Presenting

    private func present(_ target: PreviewTarget, anchor: ScreenAnchor, style: PreviewAnchorStyle) {
        guard let rowRect = anchor.screenRect else { return }
        let container = style == .besideWindow ? (anchor.windowFrame ?? rowRect) : rowRect
        let rowCenter = CGPoint(x: rowRect.midX, y: rowRect.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(rowCenter) }) ?? NSScreen.main else { return }

        let placement = PreviewLayout.place(rowRect: rowRect, container: container, visible: screen.visibleFrame)
        let panel = ensurePanel()
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let appearing = !isVisible
        let targetChanged = currentTarget?.id != target.id
        currentTarget = target
        goal = placement.cardOrigin
        arrowGoal = placement.arrowScreenY

        if appearing {
            orderOutWork?.cancel()
            stopSpring()
            position = goal
            velocity = .zero
            arrowY = arrowGoal
            arrowVelocity = 0
            withoutAnimation {
                model.isShown = false
                model.side = placement.side
                model.showsArrow = placement.showsArrow
                model.reduceMotion = reduceMotion
            }
            loadContent(for: target, animated: false)
            applyFrame()
            if panel.parent == nil, let hub = FloatingHubPanelController.shared.hubWindow, hub.isVisible {
                hub.addChildWindow(panel, ordered: .above)
            }
            panel.orderFront(nil)

            let targetID = target.id
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.currentTarget?.id == targetID else { return }
                    withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.86)) {
                        self.model.isShown = true
                    }
                }
            }
        } else {
            if targetChanged {
                loadContent(for: target, animated: true)
            }
            if model.side != placement.side || model.showsArrow != placement.showsArrow {
                withAnimation(.easeOut(duration: 0.18)) {
                    model.side = placement.side
                    model.showsArrow = placement.showsArrow
                }
            }
            if reduceMotion {
                position = goal
                arrowY = arrowGoal
                applyFrame()
            } else {
                startSpring()
            }
        }
    }

    /// Shows the cached picture at once, then cross-fades to a live screenshot when one is possible.
    private func loadContent(for target: PreviewTarget, animated: Bool) {
        loadGeneration &+= 1
        let generation = loadGeneration
        let service = WindowPreviewService.shared
        let cached = service.cachedPreview(for: target)
        let canLive = service.canCaptureLive(target)

        let state: PreviewImageState
        if let cached {
            state = (canLive && cached.isFresh) ? .live : .cached(cached.capturedAt)
        } else if canLive {
            state = .loading
        } else if !service.hasPermission {
            state = .needsPermission
        } else {
            state = .info
        }

        let apply = {
            self.model.target = target
            self.model.image = cached?.image
            self.model.state = state
            self.model.contentToken &+= 1
        }
        if animated {
            withAnimation(.easeOut(duration: 0.18), apply)
        } else {
            withoutAnimation(apply)
        }

        guard canLive, !(cached?.isFresh ?? false) else { return }
        Task { @MainActor [weak self] in
            let image = await service.capture(target.window)
            guard let self, self.loadGeneration == generation else { return }
            withAnimation(.easeOut(duration: 0.18)) {
                if let image {
                    self.model.image = image
                    self.model.state = .live
                    self.model.contentToken &+= 1
                } else if self.model.state == .loading {
                    self.model.state = cached.map { .cached($0.capturedAt) } ?? .info
                    self.model.contentToken &+= 1
                }
            }
        }
    }

    private func ensurePanel() -> PreviewPanel {
        if let panel {
            return panel
        }
        let size = PreviewLayout.panelSize
        let newPanel = PreviewPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = false
        // Above the hub panel (.floating) and its window picker popover
        newPanel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        newPanel.hidesOnDeactivate = false
        newPanel.isReleasedWhenClosed = false
        newPanel.animationBehavior = .none
        newPanel.isMovable = false

        let hosting = PreviewHostingView(rootView: PreviewCardView(model: model, arrow: arrowModel))
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]
        hosting.sizingOptions = []
        hosting.onHoverChange = { [weak self] hovering in
            self?.cardHoverChanged(hovering)
        }
        hosting.onClick = { [weak self] in
            self?.activateCurrent()
        }
        newPanel.contentView = hosting

        panel = newPanel
        hostingView = hosting
        return newPanel
    }

    // MARK: Spring motion (per display frame)

    private func applyFrame() {
        guard let panel else { return }
        let origin = NSPoint(
            x: ((position.x - PreviewLayout.marginH) * 2).rounded() / 2,
            y: ((position.y - PreviewLayout.marginBottom) * 2).rounded() / 2
        )
        panel.setFrameOrigin(origin)

        let cardHeight = PreviewLayout.cardSize.height
        let offset = (position.y + cardHeight) - arrowY
        arrowModel.offsetFromTop = min(max(offset, 20), cardHeight - 20)
    }

    private func startSpring() {
        guard displayLink == nil, let hostingView else { return }
        let link = hostingView.displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
        lastTick = 0
    }

    private func stopSpring() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = link.timestamp
        var dt = lastTick == 0 ? 1.0 / 120.0 : now - lastTick
        lastTick = now
        dt = min(max(dt, 1.0 / 240.0), 1.0 / 30.0)

        let k = Self.stiffness
        let c = Self.damping
        let t = CGFloat(dt)
        velocity.dx += (-k * (position.x - goal.x) - c * velocity.dx) * t
        velocity.dy += (-k * (position.y - goal.y) - c * velocity.dy) * t
        position.x += velocity.dx * t
        position.y += velocity.dy * t
        arrowVelocity += (-k * (arrowY - arrowGoal) - c * arrowVelocity) * t
        arrowY += arrowVelocity * t

        let settled = abs(position.x - goal.x) < 0.25 &&
            abs(position.y - goal.y) < 0.25 &&
            hypot(velocity.dx, velocity.dy) < 2 &&
            abs(arrowY - arrowGoal) < 0.25 &&
            abs(arrowVelocity) < 2
        if settled {
            position = goal
            velocity = .zero
            arrowY = arrowGoal
            arrowVelocity = 0
            stopSpring()
        }
        applyFrame()
    }

    private func withoutAnimation(_ body: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, body)
    }
}

// MARK: - Card View

struct PreviewCardView: View {
    @ObservedObject var model: PreviewCardModel
    @ObservedObject var arrow: PreviewArrowModel

    static let cardColor = HubTheme.cardFill

    var body: some View {
        let shown = model.isShown
        let animatesGeometry = !model.reduceMotion
        return card
            .scaleEffect(
                shown || !animatesGeometry ? 1 : 0.94,
                anchor: model.side == .right ? .leading : .trailing
            )
            .offset(x: shown || !animatesGeometry ? 0 : (model.side == .right ? -14 : 14))
            .opacity(shown ? 1 : 0)
            .padding(.leading, PreviewLayout.marginH)
            .padding(.top, PreviewLayout.marginTop)
            .frame(
                width: PreviewLayout.panelSize.width,
                height: PreviewLayout.panelSize.height,
                alignment: .topLeading
            )
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 8) {
            screenshot
            meta
        }
        .padding(PreviewLayout.padding)
        .frame(width: PreviewLayout.cardSize.width, height: PreviewLayout.cardSize.height, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: PreviewLayout.cornerRadius, style: .continuous)
                .fill(Self.cardColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PreviewLayout.cornerRadius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.primary.opacity(0.24), Color.primary.opacity(0.08)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.8
                )
        )
        .overlay(alignment: .topLeading) {
            arrowView
        }
        .shadow(color: .black.opacity(0.26), radius: 16, x: 0, y: 8)
    }

    @ViewBuilder
    private var arrowView: some View {
        if model.showsArrow {
            let pointsLeft = model.side == .right
            let width = PreviewLayout.cardSize.width
            let y = arrow.offsetFromTop
            ZStack(alignment: .topLeading) {
                ZStack {
                    PreviewArrowShape(closed: true)
                        .fill(Self.cardColor)
                    PreviewArrowShape(closed: false)
                        .stroke(Color.primary.opacity(0.2), lineWidth: 0.8)
                }
                .frame(width: 8, height: 16)
                .scaleEffect(x: pointsLeft ? 1 : -1, y: 1)
                .offset(x: pointsLeft ? -7.2 : width - 0.8, y: y - 8)

                // Hides the card's border where the arrow attaches
                Rectangle()
                    .fill(Self.cardColor)
                    .frame(width: 1.6, height: 13)
                    .offset(x: pointsLeft ? 0 : width - 1.6, y: y - 6.5)
            }
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    private var screenshot: some View {
        ZStack {
            Color.primary.opacity(0.06)
            content
                .id(model.contentToken)
                .transition(
                    model.reduceMotion
                        ? .opacity
                        : .asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 1.025)),
                            removal: .opacity
                        )
                )
        }
        .frame(width: PreviewLayout.imageSize.width, height: PreviewLayout.imageSize.height)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
        )
    }

    @ViewBuilder
    private var content: some View {
        if let image = model.image {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: PreviewLayout.imageSize.width, height: PreviewLayout.imageSize.height)
        } else if let target = model.target {
            if model.state == .loading {
                PreviewLoadingPlaceholder(icon: target.appIcon)
            } else {
                PreviewInfoCard(target: target, state: model.state)
            }
        } else {
            Color.clear
        }
    }

    private var meta: some View {
        ZStack(alignment: .leading) {
            if let target = model.target {
                HStack(spacing: 9) {
                    Group {
                        if let tab = target.tab {
                            TabGlyph(tab: tab, size: 18)
                        } else {
                            Image(nsImage: target.appIcon)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: 18, height: 18)
                        }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(target.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Color.primary.opacity(0.95))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(target.subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(Color.primary.opacity(0.5))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    HStack(spacing: 3) {
                        Image(systemName: "cursorarrow.click")
                        Text(L("点击切换", "Click to switch"))
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.42))
                }
                .padding(.horizontal, 4)
                .id(target.id)
                .transition(.opacity)
            }
        }
        .frame(height: PreviewLayout.metaHeight)
    }
}

/// Small triangle pointing left (tip at minX); `closed: false` draws only its two outer edges.
struct PreviewArrowShape: Shape {
    var closed: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        if closed {
            path.closeSubpath()
        }
        return path
    }
}

struct PreviewInfoCard: View {
    let target: PreviewTarget
    let state: PreviewImageState

    var body: some View {
        VStack(spacing: 9) {
            if let tab = target.tab {
                TabGlyph(tab: tab, size: 46)
            } else {
                Image(nsImage: target.appIcon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 52, height: 52)
            }
            Text(target.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.92))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.horizontal, 28)
            if let host = target.tab?.host {
                Text(host)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.primary.opacity(0.5))
            }
            Text(reason)
                .font(.system(size: 10.5))
                .foregroundStyle(Color.primary.opacity(0.4))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RadialGradient(
                colors: [Color.primary.opacity(0.10), Color.primary.opacity(0.03)],
                center: .top,
                startRadius: 10,
                endRadius: 330
            )
        )
    }

    private var reason: String {
        if state == .needsPermission {
            return L("开启「屏幕录制」权限后可显示页面画面", "Allow Screen Recording to see the page")
        }
        if target.window.isMinimized {
            return L("窗口已最小化，暂时没有画面 · 点击即可恢复", "The window is minimized, so there’s no picture yet · click to restore it")
        }
        if let tab = target.tab, !tab.isActive {
            return L("后台标签页还没显示过，暂无画面 · 点击即可切换过去", "This background tab hasn’t been shown yet · click to switch to it")
        }
        return L("暂时无法获取画面", "Can’t capture a picture right now")
    }
}

struct PreviewLoadingPlaceholder: View {
    let icon: NSImage
    @State private var pulse = false

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color.primary.opacity(0.08), Color.primary.opacity(0.04)],
                startPoint: .top,
                endPoint: .bottom
            )
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 44, height: 44)
                .opacity(pulse ? 0.5 : 0.22)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }
}

// MARK: - Tab Glyph (favicon stand-in)

/// Rounded letter badge colored per site; a "+" for blank new tabs.
struct TabGlyph: View {
    let tab: BrowserTabInfo
    var size: CGFloat = 16

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                .fill(background)
            if tab.isNewTab {
                Image(systemName: "plus")
                    .font(.system(size: size * 0.55, weight: .bold))
            } else {
                Text(letter)
                    .font(.system(size: size * 0.56, weight: .bold, design: .rounded))
            }
        }
        .foregroundStyle(.white)
        .frame(width: size, height: size)
    }

    private var seed: String {
        tab.host ?? tab.title
    }

    private var letter: String {
        guard let first = seed.first(where: { $0.isLetter || $0.isNumber }) else { return "·" }
        return String(first).uppercased()
    }

    private var background: Color {
        if tab.isNewTab {
            return Color(white: 0.36)
        }
        var hash: UInt64 = 5381
        for byte in seed.utf8 {
            hash = (hash &<< 5) &+ hash &+ UInt64(byte)
        }
        return Color(hue: Double(hash % 360) / 360.0, saturation: 0.55, brightness: 0.72)
    }
}
