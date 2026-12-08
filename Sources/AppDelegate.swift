import Cocoa
import ServiceManagement

// MARK: - Main Desktop Pet App Delegate

final class AgyPetAppDelegate: NSObject, NSApplicationDelegate {
    private var petPanel: NSPanel!
    private var petView: CosmicPetView!
    private var trayPanel: NSPanel!
    private var trayContainer: NSView!
    private var statusItem: NSStatusItem!

    private var state = PetStateFile(
        state: "idle",
        recent: [],
        updatedAt: 0,
        eventSeq: -1
    )
    private var prefs = PetPrefs(
        x: nil,
        y: nil,
        soundEnabled: true,
        petVisible: true
    )

    private var lastHandledSeq: Int = -1
    private var dirFD: CInt = -1
    private var dirWatcher: DispatchSourceFileSystemObject?
    private var fallbackTimer: Timer?
    private var lastStateMTime: Date = .distantPast

    private let petWindowSize: CGFloat = 86
    private let pillWidth: CGFloat = 232
    private let pillHeight: CGFloat = 34
    private let pillGap: CGFloat = 6
    private let maxVisiblePills = 5

    func applicationDidFinishLaunching(_ notification: Notification) {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
        if running.count > 1 {
            NSApp.terminate(nil)
            return
        }

        NSApp.setActivationPolicy(.accessory)
        try? FileManager.default.createDirectory(at: PetPaths.hooksDir, withIntermediateDirectories: true)

        loadPrefs()
        setupStatusBar()
        setupPetPanel()
        setupTrayPanel()
        loadState(initial: true)
        startWatchingStateDirectory()

        if prefs.petVisible {
            petPanel.orderFrontRegardless()
            refreshTrayUI()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        dirWatcher?.cancel()
        fallbackTimer?.invalidate()
    }

    // MARK: - Persistence

    private func loadPrefs() {
        guard let data = try? Data(contentsOf: PetPaths.prefsFile),
              let decoded = try? JSONDecoder().decode(PetPrefs.self, from: data) else {
            return
        }
        prefs = decoded
    }

    private func savePrefs() {
        if let o = petPanel?.frame.origin {
            prefs.x = Double(o.x)
            prefs.y = Double(o.y)
        }
        if let data = try? JSONEncoder().encode(prefs) {
            try? data.write(to: PetPaths.prefsFile, options: .atomic)
        }
    }

    // MARK: - Login Item (macOS 13+ SMAppService)

    private func isLaunchAtLoginEnabled() -> Bool {
        return SMAppService.mainApp.status == .enabled
    }

    private func toggleLaunchAtLogin() {
        do {
            if isLaunchAtLoginEnabled() {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            // Silently ignore if app is run outside a registered bundle location
        }
        rebuildStatusMenu()
    }

    // MARK: - Status Bar & Context Menu

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.title = "🐾"
            button.toolTip = L10n.appTooltip
        }
        rebuildStatusMenu()
    }

    private func buildContextMenu() -> NSMenu {
        let menu = NSMenu()

        let visibleItems = currentVisiblePills()
        if !visibleItems.isEmpty {
            let clearItem = NSMenuItem(
                title: L10n.clearPills(visibleItems.count),
                action: #selector(menuClearAllPills),
                keyEquivalent: ""
            )
            clearItem.target = self
            menu.addItem(clearItem)
            menu.addItem(.separator())
        }

        let header = NSMenuItem(title: L10n.recentHeader, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        if state.recent.isEmpty {
            let empty = NSMenuItem(title: L10n.emptyRecent, action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            for (idx, item) in state.recent.prefix(8).enumerated() {
                let prefix: String
                if item.status == "working" && item.isVisiblePill {
                    prefix = "⏳ "
                } else if item.unread && item.isVisiblePill {
                    prefix = "✓ "
                } else {
                    prefix = "   "
                }
                let proj = item.project.isEmpty ? "" : " [\(item.project)]"
                let mi = NSMenuItem(
                    title: "\(prefix)\(truncate(item.title, 28))\(proj)",
                    action: #selector(menuJumpIndex(_:)),
                    keyEquivalent: ""
                )
                mi.tag = idx
                mi.target = self
                menu.addItem(mi)
            }
        }

        menu.addItem(.separator())

        if AntigravityJumper.isAccessibilityGranted() {
            let ok = NSMenuItem(title: L10n.axGranted, action: nil, keyEquivalent: "")
            ok.isEnabled = false
            menu.addItem(ok)
        } else {
            let grant = NSMenuItem(
                title: L10n.axMissing,
                action: #selector(menuOpenAccessibility),
                keyEquivalent: ""
            )
            grant.target = self
            menu.addItem(grant)
        }

        let soundItem = NSMenuItem(
            title: L10n.sound(prefs.soundEnabled),
            action: #selector(menuToggleSound),
            keyEquivalent: ""
        )
        soundItem.target = self
        menu.addItem(soundItem)

        let loginItem = NSMenuItem(
            title: L10n.launchAtLogin(isLaunchAtLoginEnabled()),
            action: #selector(menuToggleLaunchAtLogin),
            keyEquivalent: ""
        )
        loginItem.target = self
        menu.addItem(loginItem)

        let visItem = NSMenuItem(
            title: L10n.visibility(prefs.petVisible),
            action: #selector(menuToggleVisibility),
            keyEquivalent: ""
        )
        visItem.target = self
        menu.addItem(visItem)

        let resetPos = NSMenuItem(title: L10n.resetPosition, action: #selector(menuResetPosition), keyEquivalent: "")
        resetPos.target = self
        menu.addItem(resetPos)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: L10n.quit, action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    private func rebuildStatusMenu() {
        statusItem.menu = buildContextMenu()
        if let button = statusItem.button {
            let visible = currentVisiblePills()
            let doneCount = visible.filter { $0.status != "working" }.count
            let workingCount = visible.filter { $0.status == "working" }.count
            if doneCount > 0 {
                button.title = "🐾✓\(doneCount)"
            } else if workingCount > 0 {
                button.title = "🐾·"
            } else {
                button.title = "🐾"
            }
        }
    }

    // MARK: - Panels Setup

    private func setupPetPanel() {
        let screen = NSScreen.main ?? NSScreen.screens.first!
        let vf = screen.visibleFrame
        let defaultX = vf.maxX - petWindowSize - 24
        let defaultY = vf.maxY - petWindowSize - 20

        let rawX = CGFloat(prefs.x ?? Double(defaultX))
        let rawY = CGFloat(prefs.y ?? Double(defaultY))
        let centerPt = NSPoint(x: rawX + petWindowSize / 2, y: rawY + petWindowSize / 2)

        let onAnyScreen = NSScreen.screens.contains { $0.visibleFrame.contains(centerPt) }
        let clampedX = onAnyScreen ? rawX : min(max(rawX, vf.minX), vf.maxX - petWindowSize)
        let clampedY = onAnyScreen ? rawY : min(max(rawY, vf.minY), vf.maxY - petWindowSize)

        petPanel = NSPanel(
            contentRect: NSRect(x: clampedX, y: clampedY, width: petWindowSize, height: petWindowSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        petPanel.level = .floating
        petPanel.isOpaque = false
        petPanel.backgroundColor = .clear
        petPanel.hasShadow = false
        petPanel.hidesOnDeactivate = false
        petPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        petView = CosmicPetView(frame: NSRect(x: 0, y: 0, width: petWindowSize, height: petWindowSize))
        petView.onShortClick = { [weak self] in self?.handlePetClick() }
        petView.onRightClick = { [weak self] event in
            guard let self = self else { return }
            NSMenu.popUpContextMenu(self.buildContextMenu(), with: event, for: self.petView)
        }
        petView.onDragDelta = { [weak self] dx, dy in
            guard let self = self else { return }
            var origin = self.petPanel.frame.origin
            origin.x += dx
            origin.y += dy
            self.petPanel.setFrameOrigin(origin)
            self.repositionTray()
        }
        petView.onDragEnded = { [weak self] in
            self?.savePrefs()
            self?.repositionTray()
        }

        petPanel.contentView = petView
    }

    private func setupTrayPanel() {
        trayPanel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: pillWidth, height: pillHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        trayPanel.level = .floating
        trayPanel.isOpaque = false
        trayPanel.backgroundColor = .clear
        trayPanel.hasShadow = true
        trayPanel.hidesOnDeactivate = false
        trayPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        trayContainer = NSView(frame: NSRect(x: 0, y: 0, width: pillWidth, height: pillHeight))
        trayContainer.wantsLayer = true
        trayPanel.contentView = trayContainer
    }

    // MARK: - Live Session Pills Stack Below Pet

    private func currentVisiblePills() -> [ConversationItem] {
        let now = Date().timeIntervalSince1970
        let items = state.recent.filter { item in
            guard item.isVisiblePill else { return false }
            if item.status == "working" && (now - item.timestamp) > 2700 {
                return false
            }
            return true
        }
        return Array(items.prefix(maxVisiblePills))
    }

    private func refreshTrayUI() {
        guard prefs.petVisible else {
            trayPanel.orderOut(nil)
            return
        }

        let pills = currentVisiblePills()
        for sub in trayContainer.subviews {
            sub.removeFromSuperview()
        }

        if pills.isEmpty {
            trayPanel.orderOut(nil)
            return
        }

        let totalHeight = CGFloat(pills.count) * pillHeight + CGFloat(max(0, pills.count - 1)) * pillGap
        trayPanel.setContentSize(NSSize(width: pillWidth, height: totalHeight))
        trayContainer.frame = NSRect(x: 0, y: 0, width: pillWidth, height: totalHeight)

        for (i, item) in pills.enumerated() {
            let y = totalHeight - CGFloat(i + 1) * pillHeight - CGFloat(i) * pillGap
            let pillView = SessionPillView(
                frame: NSRect(x: 0, y: y, width: pillWidth, height: pillHeight),
                item: item
            )
            pillView.onClick = { [weak self] clicked in
                self?.handlePillClick(clicked)
            }
            pillView.onDismiss = { [weak self] dismissed in
                self?.dismissPill(conversationId: dismissed.conversationId)
            }
            trayContainer.addSubview(pillView)
        }

        repositionTray()
        trayPanel.orderFrontRegardless()
    }

    private func repositionTray() {
        guard trayPanel.isVisible || !currentVisiblePills().isEmpty else { return }
        let petFrame = petPanel.frame
        let traySize = trayPanel.frame.size
        let screen = petPanel.screen ?? NSScreen.main ?? NSScreen.screens.first!
        let vf = screen.visibleFrame
        let gap: CGFloat = 4

        var tx = petFrame.midX - traySize.width / 2
        tx = min(max(tx, vf.minX + 10), vf.maxX - traySize.width - 10)

        var ty = petFrame.minY - traySize.height - gap
        if ty < vf.minY + 10 {
            ty = petFrame.maxY + gap
        }
        ty = min(max(ty, vf.minY + 10), vf.maxY - traySize.height - 10)

        trayPanel.setFrameOrigin(NSPoint(x: tx, y: ty))
    }

    // MARK: - State Watching

    private func startWatchingStateDirectory() {
        dirFD = open(PetPaths.hooksDir.path, O_EVTONLY)
        if dirFD >= 0 {
            let src = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: dirFD,
                eventMask: [.write, .rename, .extend],
                queue: DispatchQueue.main
            )
            src.setEventHandler { [weak self] in
                self?.loadStateIfChanged()
            }
            src.setCancelHandler { [weak self] in
                if let fd = self?.dirFD, fd >= 0 { close(fd) }
            }
            dirWatcher = src
            src.resume()
        }

        fallbackTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.loadStateIfChanged()
        }
    }

    private func loadStateIfChanged() {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: PetPaths.stateFile.path),
              let mtime = attrs[.modificationDate] as? Date else {
            return
        }
        if mtime > lastStateMTime {
            lastStateMTime = mtime
            loadState(initial: false)
        }
    }

    private func syncPetMood() {
        let visible = currentVisiblePills()
        let doneUnreadCount = visible.filter { $0.status != "working" }.count
        let hasWorking = visible.contains { $0.status == "working" }
        let hasError = visible.contains { $0.status == "error" }

        if hasWorking {
            petView.mode = "working"
        } else if hasError {
            petView.mode = "error"
        } else if doneUnreadCount > 0 {
            petView.mode = "done"
        } else {
            petView.mode = "idle"
        }
        petView.unreadCount = doneUnreadCount
        rebuildStatusMenu()
        refreshTrayUI()
    }

    private func loadState(initial: Bool) {
        guard let data = try? Data(contentsOf: PetPaths.stateFile),
              let decoded = try? JSONDecoder().decode(PetStateFile.self, from: data) else {
            return
        }
        state = decoded
        let isNewCompletion = (!initial && decoded.eventSeq != lastHandledSeq)
        lastHandledSeq = decoded.eventSeq

        syncPetMood()
        enrichVisibleTitlesFromSidebar()

        if isNewCompletion {
            petView.triggerCelebrate()
            if prefs.soundEnabled {
                let isErr = state.recent.first?.status == "error"
                let soundName = isErr ? "Basso" : "Glass"
                if let s = NSSound(named: NSSound.Name(soundName)) {
                    s.volume = 0.50
                    s.play()
                }
            }
        }
    }

    private func enrichVisibleTitlesFromSidebar() {
        let visibleIds = currentVisiblePills().map { $0.conversationId }
        guard !visibleIds.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let titles = AntigravityJumper.lookupSidebarTitles(for: visibleIds)
            guard !titles.isEmpty else { return }
            DispatchQueue.main.async {
                guard let self = self else { return }
                var changed = false
                for i in self.state.recent.indices {
                    let cid = self.state.recent[i].conversationId
                    if let realTitle = titles[cid], !realTitle.isEmpty, self.state.recent[i].title != realTitle {
                        self.state.recent[i].title = realTitle
                        self.state.recent[i].query = realTitle
                        changed = true
                    }
                }
                if changed {
                    self.persistState()
                    self.rebuildStatusMenu()
                    self.refreshTrayUI()
                }
            }
        }
    }

    private func persistState() {
        let visible = currentVisiblePills()
        if visible.contains(where: { $0.status == "working" }) {
            state.state = "working"
        } else if visible.contains(where: { $0.status == "error" }) {
            state.state = "error"
        } else if visible.contains(where: { $0.status == "done" }) {
            state.state = "done"
        } else {
            state.state = "idle"
        }
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: PetPaths.stateFile, options: .atomic)
            if let attrs = try? FileManager.default.attributesOfItem(atPath: PetPaths.stateFile.path),
               let mtime = attrs[.modificationDate] as? Date {
                lastStateMTime = mtime
            }
        }
    }

    // MARK: - Actions

    private func handlePillClick(_ item: ConversationItem) {
        if let idx = state.recent.firstIndex(where: { $0.conversationId == item.conversationId }) {
            if state.recent[idx].status != "working" {
                state.recent[idx].unread = false
                state.recent[idx].visible = false
                persistState()
                syncPetMood()
            }
        }
        petView.triggerCelebrate()
        _ = AntigravityJumper.jump(to: item)
    }

    private func dismissPill(conversationId: String) {
        if let idx = state.recent.firstIndex(where: { $0.conversationId == conversationId }) {
            state.recent[idx].unread = false
            state.recent[idx].visible = false
            persistState()
            syncPetMood()
        }
    }

    private func handlePetClick() {
        let visible = currentVisiblePills()
        if let finished = visible.first(where: { $0.status != "working" }) {
            handlePillClick(finished)
            return
        }
        if let running = visible.first(where: { $0.status == "working" }) {
            handlePillClick(running)
            return
        }
        _ = AntigravityJumper.jump(to: nil)
    }

    @objc private func menuClearAllPills() {
        for i in state.recent.indices {
            state.recent[i].unread = false
            state.recent[i].visible = false
        }
        persistState()
        syncPetMood()
    }

    @objc private func menuJumpIndex(_ sender: NSMenuItem) {
        let idx = sender.tag
        guard idx >= 0 && idx < state.recent.count else { return }
        handlePillClick(state.recent[idx])
    }

    @objc private func menuOpenAccessibility() {
        AntigravityJumper.openAccessibilitySettings()
    }

    @objc private func menuToggleSound() {
        prefs.soundEnabled.toggle()
        savePrefs()
        rebuildStatusMenu()
    }

    @objc private func menuToggleLaunchAtLogin() {
        toggleLaunchAtLogin()
    }

    @objc private func menuToggleVisibility() {
        prefs.petVisible.toggle()
        savePrefs()
        if prefs.petVisible {
            petPanel.orderFrontRegardless()
            refreshTrayUI()
        } else {
            trayPanel.orderOut(nil)
            petPanel.orderOut(nil)
        }
        rebuildStatusMenu()
    }

    @objc private func menuResetPosition() {
        let screen = NSScreen.main ?? NSScreen.screens.first!
        let vf = screen.visibleFrame
        petPanel.setFrameOrigin(NSPoint(x: vf.maxX - petWindowSize - 24, y: vf.maxY - petWindowSize - 20))
        repositionTray()
        savePrefs()
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }

    private func truncate(_ s: String, _ limit: Int) -> String {
        if s.count <= limit { return s }
        return String(s.prefix(limit - 1)) + "…"
    }
}
