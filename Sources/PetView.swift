import Cocoa

// MARK: - Cute Vector Cosmic Cat Desktop Pet

final class CosmicPetView: NSView {
    var mode: PetMood = .idle {
        didSet {
            if oldValue != mode {
                updateAnimationTimer()
                needsDisplay = true
            }
        }
    }
    var unreadCount: Int = 0 {
        didSet {
            if oldValue != unreadCount { needsDisplay = true }
        }
    }
    var isAnimating: Bool = true {
        didSet {
            if oldValue != isAnimating { updateAnimationTimer() }
        }
    }
    private(set) var isHovering: Bool = false

    var onShortClick: (() -> Void)?
    var onRightClick: ((NSEvent) -> Void)?
    var onDragDelta: ((CGFloat, CGFloat) -> Void)?
    var onDragEnded: (() -> Void)?

    private var phase: CGFloat = 0
    private var celebrationBoost: CGFloat = 0
    private var animTimer: Timer?
    private var trackingRef: NSTrackingArea?

    private var mouseDownScreenPoint: NSPoint = .zero
    private var lastDragScreenPoint: NSPoint = .zero
    private var didDrag = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        updateAnimationTimer()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        animTimer?.invalidate()
    }

    func triggerCelebrate() {
        celebrationBoost = 1.0
        updateAnimationTimer()
        needsDisplay = true
    }

    private func updateAnimationTimer() {
        animTimer?.invalidate()
        animTimer = nil
        guard isAnimating else { return }

        // Lower refresh rate (~10fps) in calm idle mode to minimize CPU; 30fps while active/celebrating
        let active = (mode != .idle) || isHovering || celebrationBoost > 0.02
        let interval: TimeInterval = active ? (1.0 / 30.0) : (1.0 / 10.0)

        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let step: CGFloat
            switch self.mode {
            case .working: step = 0.16
            case .done: step = 0.14
            case .error: step = 0.11
            case .idle: step = active ? 0.075 : 0.22
            }
            self.phase += step
            if self.celebrationBoost > 0.02 {
                self.celebrationBoost *= 0.90
            } else if self.celebrationBoost > 0 {
                self.celebrationBoost = 0
                if self.mode == .idle && !self.isHovering {
                    self.updateAnimationTimer()
                }
            }
            self.needsDisplay = true
        }
        RunLoop.main.add(timer, forMode: .common)
        animTimer = timer
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        return true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        // Let clicks on transparent outer margins pass through to underlying windows
        let interactiveRect = bounds.insetBy(dx: 8, dy: 6)
        return interactiveRect.contains(local) ? self : nil
    }

    override func resetCursorRects() {
        addCursorRect(bounds.insetBy(dx: 8, dy: 6), cursor: .pointingHand)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let ref = trackingRef { removeTrackingArea(ref) }
        let area = NSTrackingArea(
            rect: bounds.insetBy(dx: 8, dy: 6),
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        celebrationBoost = max(celebrationBoost, 0.35)
        updateAnimationTimer()
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        updateAnimationTimer()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownScreenPoint = NSEvent.mouseLocation
        lastDragScreenPoint = mouseDownScreenPoint
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        let current = NSEvent.mouseLocation
        let totalDx = current.x - mouseDownScreenPoint.x
        let totalDy = current.y - mouseDownScreenPoint.y
        if hypot(totalDx, totalDy) >= 5.0 {
            didDrag = true
        }
        if didDrag {
            let dx = current.x - lastDragScreenPoint.x
            let dy = current.y - lastDragScreenPoint.y
            lastDragScreenPoint = current
            onDragDelta?(dx, dy)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if didDrag {
            onDragEnded?()
        } else {
            onShortClick?()
        }
        didDrag = false
    }

    override func rightMouseDown(with event: NSEvent) {
        onRightClick?(event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSGraphicsContext.current?.imageInterpolation = .high

        let w = bounds.width
        let amp: CGFloat = (mode == .done) ? 4.5 : (mode == .working ? 3.2 : 2.5)
        let bob = sin(phase) * amp + celebrationBoost * 6.0

        // Floating shadow
        let shadowScale = max(0.62, 1.0 - (bob + 4.0) / 36.0)
        let shadowW: CGFloat = 38 * shadowScale
        let shadowH: CGFloat = 7 * shadowScale
        let shadowRect = NSRect(x: (w - shadowW) / 2, y: 5, width: shadowW, height: shadowH)
        NSColor.black.withAlphaComponent(0.22).setFill()
        NSBezierPath(ovalIn: shadowRect).fill()

        let bodySize: CGFloat = 54
        let bodyRect = NSRect(
            x: (w - bodySize) / 2,
            y: 14 + bob,
            width: bodySize,
            height: bodySize * 0.94
        )

        // Ambient glow
        let glowColor: NSColor
        switch mode {
        case .working:
            glowColor = NSColor(calibratedRed: 0.20, green: 0.82, blue: 1.0, alpha: 0.30)
        case .done:
            glowColor = NSColor(calibratedRed: 0.22, green: 0.90, blue: 0.56, alpha: 0.34)
        case .error:
            glowColor = NSColor(calibratedRed: 1.0, green: 0.36, blue: 0.36, alpha: 0.34)
        case .idle:
            glowColor = NSColor(calibratedRed: 0.45, green: 0.52, blue: 1.0, alpha: isHovering ? 0.34 : 0.20)
        }
        let pulse = 1.0 + 0.06 * sin(phase * 1.4)
        let glowInset = -6.0 * pulse
        glowColor.setFill()
        NSBezierPath(ovalIn: bodyRect.insetBy(dx: glowInset, dy: glowInset)).fill()

        drawEar(bodyRect: bodyRect, isLeft: true)
        drawEar(bodyRect: bodyRect, isLeft: false)

        let bodyPath = NSBezierPath(roundedRect: bodyRect, xRadius: bodyRect.width * 0.46, yRadius: bodyRect.height * 0.46)
        let bodyGrad: NSGradient?
        switch mode {
        case .done:
            bodyGrad = NSGradient(
                starting: NSColor(calibratedRed: 0.24, green: 0.82, blue: 0.72, alpha: 1.0),
                ending: NSColor(calibratedRed: 0.28, green: 0.50, blue: 0.98, alpha: 1.0)
            )
        case .error:
            bodyGrad = NSGradient(
                starting: NSColor(calibratedRed: 1.0, green: 0.45, blue: 0.42, alpha: 1.0),
                ending: NSColor(calibratedRed: 0.80, green: 0.22, blue: 0.46, alpha: 1.0)
            )
        default:
            bodyGrad = NSGradient(
                starting: NSColor(calibratedRed: 0.38, green: 0.62, blue: 1.0, alpha: 1.0),
                ending: NSColor(calibratedRed: 0.52, green: 0.33, blue: 0.98, alpha: 1.0)
            )
        }
        bodyGrad?.draw(in: bodyPath, angle: -55)

        let highlightRect = NSRect(x: bodyRect.minX + 11, y: bodyRect.maxY - 12, width: bodyRect.width - 22, height: 7)
        NSColor.white.withAlphaComponent(0.28).setFill()
        NSBezierPath(ovalIn: highlightRect).fill()

        let visor = NSRect(x: bodyRect.minX + 7, y: bodyRect.minY + 11, width: bodyRect.width - 14, height: bodyRect.height * 0.48)
        NSColor(calibratedWhite: 0.08, alpha: 0.90).setFill()
        NSBezierPath(roundedRect: visor, xRadius: visor.height * 0.48, yRadius: visor.height * 0.48).fill()

        NSColor.white.withAlphaComponent(0.18).setStroke()
        let visorBorder = NSBezierPath(roundedRect: visor, xRadius: visor.height * 0.48, yRadius: visor.height * 0.48)
        visorBorder.lineWidth = 0.8
        visorBorder.stroke()

        drawFace(visor: visor)

        if mode == .working || mode == .done {
            let orbitAngle = phase * (mode == .working ? 1.6 : 1.0)
            let cx = bodyRect.midX + cos(orbitAngle) * (bodyRect.width * 0.58)
            let cy = bodyRect.midY + sin(orbitAngle) * (bodyRect.height * 0.28) + 8
            let starColor: NSColor = (mode == .done)
                ? NSColor(calibratedRed: 1.0, green: 0.88, blue: 0.32, alpha: 0.95)
                : NSColor(calibratedRed: 0.48, green: 0.96, blue: 1.0, alpha: 0.95)
            starColor.setFill()
            NSBezierPath(ovalIn: NSRect(x: cx - 3.5, y: cy - 3.5, width: 7, height: 7)).fill()
        }

        if unreadCount > 0 {
            let badgeSize: CGFloat = 20
            let badgeRect = NSRect(x: bodyRect.maxX - 10, y: bodyRect.maxY - 10, width: badgeSize, height: badgeSize)
            let badgeColor: NSColor = (mode == .error)
                ? NSColor.systemRed
                : NSColor(calibratedRed: 0.18, green: 0.78, blue: 0.48, alpha: 1.0)
            badgeColor.setFill()
            NSBezierPath(ovalIn: badgeRect).fill()

            NSColor.white.setStroke()
            let badgeStroke = NSBezierPath(ovalIn: badgeRect)
            badgeStroke.lineWidth = 1.6
            badgeStroke.stroke()

            let label = unreadCount > 9 ? "9+" : "\(unreadCount)"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10.5, weight: .bold),
                .foregroundColor: NSColor.white
            ]
            let size = (label as NSString).size(withAttributes: attrs)
            (label as NSString).draw(
                at: NSPoint(x: badgeRect.midX - size.width / 2, y: badgeRect.midY - size.height / 2 + 0.5),
                withAttributes: attrs
            )
        }
    }

    private func drawEar(bodyRect: NSRect, isLeft: Bool) {
        let earPath = NSBezierPath()
        if isLeft {
            earPath.move(to: NSPoint(x: bodyRect.minX + 6, y: bodyRect.maxY - 12))
            earPath.line(to: NSPoint(x: bodyRect.minX + 4, y: bodyRect.maxY + 5))
            earPath.line(to: NSPoint(x: bodyRect.minX + 20, y: bodyRect.maxY - 3))
        } else {
            earPath.move(to: NSPoint(x: bodyRect.maxX - 6, y: bodyRect.maxY - 12))
            earPath.line(to: NSPoint(x: bodyRect.maxX - 4, y: bodyRect.maxY + 5))
            earPath.line(to: NSPoint(x: bodyRect.maxX - 20, y: bodyRect.maxY - 3))
        }
        earPath.close()
        let earColor: NSColor = (mode == .done)
            ? NSColor(calibratedRed: 0.24, green: 0.78, blue: 0.76, alpha: 1.0)
            : (mode == .error
               ? NSColor(calibratedRed: 0.94, green: 0.38, blue: 0.42, alpha: 1.0)
               : NSColor(calibratedRed: 0.42, green: 0.55, blue: 1.0, alpha: 1.0))
        earColor.setFill()
        earPath.fill()
    }

    private func drawFace(visor: NSRect) {
        let eyeColor: NSColor
        switch mode {
        case .done:
            eyeColor = NSColor(calibratedRed: 0.44, green: 1.0, blue: 0.76, alpha: 1.0)
        case .error:
            eyeColor = NSColor(calibratedRed: 1.0, green: 0.52, blue: 0.48, alpha: 1.0)
        default:
            eyeColor = NSColor(calibratedRed: 0.52, green: 0.96, blue: 1.0, alpha: 1.0)
        }

        let leftX = visor.minX + visor.width * 0.28
        let rightX = visor.maxX - visor.width * 0.28
        let midY = visor.midY + 1

        if mode == .done || isHovering {
            eyeColor.setStroke()
            for cx in [leftX, rightX] {
                let arc = NSBezierPath()
                arc.move(to: NSPoint(x: cx - 4.2, y: midY - 1.2))
                arc.curve(
                    to: NSPoint(x: cx + 4.2, y: midY - 1.2),
                    controlPoint1: NSPoint(x: cx - 2.0, y: midY + 4.0),
                    controlPoint2: NSPoint(x: cx + 2.0, y: midY + 4.0)
                )
                arc.lineWidth = 2.2
                arc.lineCapStyle = .round
                arc.stroke()
            }
            NSColor(calibratedRed: 1.0, green: 0.52, blue: 0.72, alpha: 0.55).setFill()
            NSBezierPath(ovalIn: NSRect(x: leftX - 6, y: midY - 6.5, width: 5.5, height: 3.0)).fill()
            NSBezierPath(ovalIn: NSRect(x: rightX + 0.5, y: midY - 6.5, width: 5.5, height: 3.0)).fill()
        } else if mode == .error {
            eyeColor.setStroke()
            let l = NSBezierPath()
            l.move(to: NSPoint(x: leftX - 3.5, y: midY + 3))
            l.line(to: NSPoint(x: leftX + 2.5, y: midY))
            l.line(to: NSPoint(x: leftX - 3.5, y: midY - 3))
            l.lineWidth = 2.0
            l.lineCapStyle = .round
            l.lineJoinStyle = .round
            l.stroke()

            let r = NSBezierPath()
            r.move(to: NSPoint(x: rightX + 3.5, y: midY + 3))
            r.line(to: NSPoint(x: rightX - 2.5, y: midY))
            r.line(to: NSPoint(x: rightX + 3.5, y: midY - 3))
            r.lineWidth = 2.0
            r.lineCapStyle = .round
            r.lineJoinStyle = .round
            r.stroke()
        } else {
            let lookOffsetX: CGFloat = (mode == .working) ? sin(phase * 0.8) * 2.5 : 0
            let blinking = (mode == .idle) && (phase.truncatingRemainder(dividingBy: 14.0) > 13.45)
            let eyeH: CGFloat = blinking ? 1.8 : 6.4
            let eyeW: CGFloat = 5.4
            eyeColor.setFill()
            for cx in [leftX, rightX] {
                let r = NSRect(x: cx - eyeW / 2 + lookOffsetX, y: midY - eyeH / 2, width: eyeW, height: eyeH)
                NSBezierPath(roundedRect: r, xRadius: eyeH / 2, yRadius: eyeH / 2).fill()
            }
            if mode == .idle {
                eyeColor.withAlphaComponent(0.75).setStroke()
                let smile = NSBezierPath()
                smile.move(to: NSPoint(x: visor.midX - 3, y: visor.minY + 5.5))
                smile.curve(
                    to: NSPoint(x: visor.midX + 3, y: visor.minY + 5.5),
                    controlPoint1: NSPoint(x: visor.midX - 1.5, y: visor.minY + 3.2),
                    controlPoint2: NSPoint(x: visor.midX + 1.5, y: visor.minY + 3.2)
                )
                smile.lineWidth = 1.4
                smile.lineCapStyle = .round
                smile.stroke()
            }
        }
    }
}
