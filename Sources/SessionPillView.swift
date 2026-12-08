import Cocoa

// MARK: - Animated Status Icon (Spinner / Checkmark / Error)

final class PillStatusIconView: NSView {
    var status: SessionStatus = .working {
        didSet {
            updateTimer()
            needsDisplay = true
        }
    }
    private var angle: CGFloat = 0
    private var spinTimer: Timer?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        spinTimer?.invalidate()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            spinTimer?.invalidate()
            spinTimer = nil
        } else {
            updateTimer()
        }
    }

    private func updateTimer() {
        spinTimer?.invalidate()
        spinTimer = nil
        guard status == .working, window != nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.angle -= 12.0
            if self.angle <= -360 { self.angle += 360 }
            self.needsDisplay = true
        }
        RunLoop.main.add(timer, forMode: .common)
        spinTimer = timer
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        let radius = min(bounds.width, bounds.height) / 2 - 2

        switch status {
        case .working:
            let bg = NSBezierPath()
            bg.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
            NSColor(calibratedRed: 0.30, green: 0.86, blue: 1.0, alpha: 0.22).setStroke()
            bg.lineWidth = 2.2
            bg.stroke()

            let arc = NSBezierPath()
            arc.appendArc(withCenter: center, radius: radius, startAngle: angle, endAngle: angle + 115)
            NSColor(calibratedRed: 0.36, green: 0.90, blue: 1.0, alpha: 1.0).setStroke()
            arc.lineWidth = 2.3
            arc.lineCapStyle = .round
            arc.stroke()

        case .done:
            let circleRect = NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            NSColor(calibratedRed: 0.18, green: 0.80, blue: 0.48, alpha: 1.0).setFill()
            NSBezierPath(ovalIn: circleRect).fill()

            let check = NSBezierPath()
            check.move(to: NSPoint(x: center.x - 4.0, y: center.y - 0.2))
            check.line(to: NSPoint(x: center.x - 1.1, y: center.y - 3.2))
            check.line(to: NSPoint(x: center.x + 4.3, y: center.y + 3.0))
            NSColor.white.setStroke()
            check.lineWidth = 2.1
            check.lineCapStyle = .round
            check.lineJoinStyle = .round
            check.stroke()

        case .error:
            let circleRect = NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            NSColor(calibratedRed: 0.96, green: 0.34, blue: 0.32, alpha: 1.0).setFill()
            NSBezierPath(ovalIn: circleRect).fill()

            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .bold),
                .foregroundColor: NSColor.white
            ]
            let s = "!" as NSString
            let sz = s.size(withAttributes: attrs)
            s.draw(at: NSPoint(x: center.x - sz.width / 2, y: center.y - sz.height / 2 + 0.5), withAttributes: attrs)
        }
    }
}

// MARK: - Session Pill View (Displayed Underneath Pet)

final class SessionPillView: NSView {
    let item: ConversationItem
    let displayTitle: String
    var onClick: ((ConversationItem) -> Void)?
    var onDismiss: ((ConversationItem) -> Void)?

    private let effectView: NSVisualEffectView
    private let iconView: PillStatusIconView
    private let titleLabel: NSTextField
    private let closeBtn: NSButton
    private var trackingRef: NSTrackingArea?
    private var isHovering = false

    init(frame: NSRect, item: ConversationItem, displayTitle: String) {
        self.item = item
        self.displayTitle = displayTitle
        self.effectView = NSVisualEffectView(frame: NSRect(origin: .zero, size: frame.size))
        self.iconView = PillStatusIconView(frame: NSRect(x: 9, y: (frame.height - 20) / 2, width: 20, height: 20))
        self.titleLabel = NSTextField(labelWithString: displayTitle)
        self.closeBtn = NSButton(frame: NSRect(x: frame.width - 24, y: (frame.height - 18) / 2, width: 18, height: 18))
        super.init(frame: frame)

        wantsLayer = true
        toolTip = item.project.isEmpty ? displayTitle : "\(item.project) · \(displayTitle)"

        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 11
        effectView.layer?.masksToBounds = true
        effectView.layer?.borderWidth = 1.0
        updateBorderColor()
        addSubview(effectView)

        iconView.status = item.status
        effectView.addSubview(iconView)

        titleLabel.frame = NSRect(x: 35, y: (frame.height - 17) / 2, width: frame.width - 62, height: 17)
        titleLabel.font = NSFont.systemFont(ofSize: 12.2, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        effectView.addSubview(titleLabel)

        closeBtn.title = "×"
        closeBtn.bezelStyle = .inline
        closeBtn.isBordered = false
        closeBtn.font = NSFont.systemFont(ofSize: 13.5, weight: .medium)
        closeBtn.contentTintColor = .secondaryLabelColor
        closeBtn.isHidden = true
        closeBtn.target = self
        closeBtn.action = #selector(dismissClicked)
        effectView.addSubview(closeBtn)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateBorderColor() {
        let color: NSColor
        switch item.status {
        case .done:
            color = NSColor(calibratedRed: 0.24, green: 0.86, blue: 0.56, alpha: isHovering ? 0.80 : 0.42)
        case .error:
            color = NSColor(calibratedRed: 1.0, green: 0.40, blue: 0.38, alpha: isHovering ? 0.85 : 0.48)
        case .working:
            color = NSColor(calibratedRed: 0.36, green: 0.88, blue: 1.0, alpha: isHovering ? 0.78 : 0.36)
        }
        effectView.layer?.borderColor = color.cgColor
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        return true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if !closeBtn.isHidden && closeBtn.frame.contains(local) {
            return closeBtn
        }
        return bounds.contains(local) ? self : nil
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let ref = trackingRef { removeTrackingArea(ref) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        updateBorderColor()
        closeBtn.isHidden = false
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        updateBorderColor()
        closeBtn.isHidden = true
    }

    override func mouseDown(with event: NSEvent) {
        // Explicit override guarantees mouseUp delivery in non-activating panels
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if !closeBtn.isHidden && closeBtn.frame.contains(pt) {
            return
        }
        if bounds.contains(pt) {
            onClick?(item)
        }
    }

    @objc private func dismissClicked() {
        onDismiss?(item)
    }
}
