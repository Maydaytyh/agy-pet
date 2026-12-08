import Cocoa
import ServiceManagement

// MARK: - Main Desktop Pet App Delegate

final class AgyPetAppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var petPanel: NSPanel!
    private var petView: CosmicPetView!
    private var trayPanel: NSPanel!
    private var trayContainer: NSView!
    private var statusItem: NSStatusItem!
    private var statusMenu: NSMenu!

    // Single-writer separation:
    // - `hookState` is read-only from ~/.gemini/config/hooks/pet-state.json (written only by pet-hook.py)
    // - `uiState` is owned exclusively by AgyPet.app in ~/.gemini/config/hooks/pet-ui.json (0600)
    private var hookState = PetStateFile()
    private var uiState = PetUIState()

    private var lastHandledSeq: Int = -1
    private var dirFD: CInt = -1
    private var dirWatcher: DispatchSourceFileSystemObject?
    private var fallbackTimer: Timer?
    private var staleRefreshTimer: Timer?
    private var lastStateMTime: Date = .distantPast
    private var screenObserver: NSObjectProtocol?
    private var occlusionObserver: NSObjectProtocol?

    private let petWindowSize: CGFloat = 86
    private let pillWidth: CGFloat = 232
    private let pillHeight: CGFloat = 34
    private let pillGap: CGFloat = 6
    private let maxVisiblePills = 5
    private let workingStaleSeconds: TimeInterval = 2700 // 45 min

    // MARK: - UserDefaults Preferences

    private enum PrefKey {
        static let posX = "AgyPet.posX"
        static let posY = "AgyPet.posY"
        static let soundEnabled = "AgyPet.soundEnabled"
        static let petVisible = "AgyPet.petVisible"
    }

    private var soundEnabled: Bool {
        get { UserDefaults.standard.object(forKey: PrefKey.soundEnabled) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: PrefKey.soundEnabled) }
    }

    private var petVisible: Bool {
        get { UserDefaults.standard.object(forKey: PrefKey.petVisible) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: PrefKey.petVisible) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if shouldYieldToEarlierInstance() {
            NSApp.terminate(nil)
            return
        }

        NSApp.setActivationPolicy(.accessory)
        try? FileManager.default.createDirectory(at: PetPaths.hooksDir, withIntermediateDirectories: true)

        migrateLegacyPrefsIfNeeded()
        loadUIState()
        setupStatusBar()
        setupPetPanel()
        setupTrayPanel()
        observeScreenAndOcclusion()
        loadHookState(initial: true)
        startWatchingStateDirectory()

        if petVisible {
            petPanel.orderFrontRegardless()
            petView.isAnimating = true
            refreshTrayUI()
        } else {
            petView.isAnimating = false
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        dirWatcher?.cancel()
        fallbackTimer?.invalidate()
        staleRefreshTimer?.invalidate()
        if let obs = screenObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = occlusionObserver { NotificationCenter.default.removeObserver(obs) }
    }

    /// Prevents race where two simultaneous launches both exit: keep the oldest instance.
    private func shouldYieldToEarlierInstance() -> Bool {
        guard let bid = Bundle.main.bundleIdentifier, !bid.isEmpty else { return false }
        let instances = NSRunningApplication.runningApplications(withBundleIdentifier: bid)
        guard instances.count > 1 else { return false }
        let me = NSRunningApplication.current
        let sorted = instances.sorted { a, b in
            let da = a.launchDate ?? .distantFuture
            let db = b.launchDate ?? .distantFuture
            if da != db { return da < db }
            return a.processIdentifier < b.processIdentifier
        }
        return sorted.first?.processIdentifier != me.processIdentifier
    }

    // MARK: - Persistence (UI State & Legacy Prefs Migration)

    private func migrateLegacyPrefsIfNeeded() {
        let ud = UserDefaults.standard
        guard ud.object(forKey: PrefKey.posX) == nil,
              let data = try? Data(contentsOf: PetPaths.legacyPrefsFile),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        if let x = dict["x"] as? Double { ud.set(x, forKey: PrefKey.posX) }
        if let y = dict["y"] as? Double { ud.set(y, forKey: PrefKey.posY) }
        if let s = dict["soundEnabled"] as? Bool { ud.set(s, forKey: PrefKey.soundEnabled) }
        if let v = dict["petVisible"] as? Bool { ud.set(v, forKey: PrefKey.petVisible) }
    }

    private func savePetOrigin() {
        guard let o = petPanel?.frame.origin else { return }
        UserDefaults.standard.set(Double(o.x), forKey: PrefKey.posX)
        UserDefaults.standard.set(Double(o.y), forKey: PrefKey.posY)
    }

    private func loadUIState() {
        guard let data = try? Data(contentsOf: PetPaths.uiStateFile),
              let decoded = try? JSONDecoder().decode(PetUIState.self, from: data) else {
            return
        }
        uiState = decoded
    }

    private func saveUIState() {
        // Bound dictionary size so pet-ui.json stays tiny indefinitely
        if uiState.dismissed.count > 64 {
            let keep = uiState.dismissed.sorted { $0.value > $1.value }.prefix(48)
            uiState.dismissed = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        if uiState.titleOverrides.count > 64 {
            let activeIds = Set(hookState.recent.map { $0.conversationId })
            uiState.titleOverrides = uiState.titleOverrides.filter { activeIds.contains($0.key) }
        }
        if uiState.ephemeralIds.count > 64 {
            let keep = uiState.ephemeralIds.sorted { $0.value > $1.value }.prefix(48)
            uiState.ephemeralIds = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        if let data = try? JSONEncoder().encode(uiState) {
            PetPaths.writePrivateData(data, to: PetPaths.uiStateFile)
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
                if SMAppService.mainApp.status == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
        } catch {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = L10n.loginItemErrorTitle
            alert.informativeText = "\(L10n.loginItemApprovalBody)\n\n(\(error.localizedDescription))"
            alert.alertStyle = .informational
            alert.addButton(withTitle: L10n.openSettings)
            alert.addButton(withTitle: L10n.cancel)
            if alert.runModal() == .alertFirstButtonReturn {
                SMAppService.openSystemSettingsLoginItems()
            }
        }
        updateStatusBarTitle()
    }

    // MARK: - Status Bar & Dynamic NSMenuDelegate

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.title = "🐾"
            button.toolTip = L10n.appTooltip
        }
        statusMenu = NSMenu()
        statusMenu.delegate = self
        statusItem.menu = statusMenu
        updateStatusBarTitle()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        populateMenu(menu)
    }

    private func populateMenu(_ menu: NSMenu) {
        menu.removeAllItems()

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

        if hookState.recent.isEmpty {
            let empty = NSMenuItem(title: L10n.emptyRecent, action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            let now = Date().timeIntervalSince1970
            let navigable = hookState.recent.filter { uiState.ephemeralIds[$0.conversationId] == nil }
            for item in navigable.prefix(8) {
                let isVisible = isItemCurrentlyVisible(item, now: now)
                let isStaleWorking = item.status == .working && (now - item.timestamp) > workingStaleSeconds
                let prefix: String
                if item.status == .working && isVisible {
                    prefix = "⏳ "
                } else if item.status == .error && isVisible {
                    prefix = "! "
                } else if isVisible {
                    prefix = "✓ "
                } else {
                    prefix = "   "
                }
                let shownTitle = resolvedTitle(for: item)
                let proj = item.project.isEmpty ? "" : " [\(item.project)]"
                let stale = isStaleWorking ? L10n.staleSuffix : ""
                let mi = NSMenuItem(
                    title: "\(prefix)\(truncate(shownTitle, 28))\(proj)\(stale)",
                    action: #selector(menuJumpConversation(_:)),
                    keyEquivalent: ""
                )
                mi.representedObject = item.conversationId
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
            title: L10n.sound(soundEnabled),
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
            title: L10n.visibility(petVisible),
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
    }

    private func updateStatusBarTitle() {
        guard let button = statusItem?.button else { return }
        let visible = currentVisiblePills()
        let doneCount = visible.filter { $0.status != .working }.count
        let workingCount = visible.filter { $0.status == .working }.count
        if doneCount > 0 {
            button.title = "🐾✓\(doneCount)"
        } else if workingCount > 0 {
            button.title = "🐾·"
        } else {
            button.title = "🐾"
        }
    }

    // MARK: - Panels Setup & Screen Safety

    private func primaryVisibleFrame() -> NSRect {
        if let vf = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            return vf
        }
        return NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    private func clampedOrigin(rawX: CGFloat, rawY: CGFloat) -> NSPoint {
        let centerPt = NSPoint(x: rawX + petWindowSize / 2, y: rawY + petWindowSize / 2)
        if NSScreen.screens.contains(where: { $0.visibleFrame.contains(centerPt) }) {
            return NSPoint(x: rawX, y: rawY)
        }
        let vf = primaryVisibleFrame()
        let x = min(max(rawX, vf.minX), max(vf.minX, vf.maxX - petWindowSize))
        let y = min(max(rawY, vf.minY), max(vf.minY, vf.maxY - petWindowSize))
        return NSPoint(x: x, y: y)
    }

    private func setupPetPanel() {
        let vf = primaryVisibleFrame()
        let defaultX = vf.maxX - petWindowSize - 24
        let defaultY = vf.maxY - petWindowSize - 20

        let ud = UserDefaults.standard
        let rawX = (ud.object(forKey: PrefKey.posX) as? Double).map { CGFloat($0) } ?? defaultX
        let rawY = (ud.object(forKey: PrefKey.posY) as? Double).map { CGFloat($0) } ?? defaultY
        let startOrigin = clampedOrigin(rawX: rawX, rawY: rawY)

        petPanel = NSPanel(
            contentRect: NSRect(origin: startOrigin, size: NSSize(width: petWindowSize, height: petWindowSize)),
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
            let ctxMenu = NSMenu()
            self.populateMenu(ctxMenu)
            NSMenu.popUpContextMenu(ctxMenu, with: event, for: self.petView)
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
            self?.savePetOrigin()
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

    private func observeScreenAndOcclusion() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self, let panel = self.petPanel else { return }
            let adjusted = self.clampedOrigin(rawX: panel.frame.origin.x, rawY: panel.frame.origin.y)
            panel.setFrameOrigin(adjusted)
            self.repositionTray()
        }

        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: petPanel,
            queue: .main
        ) { [weak self] _ in
            guard let self = self, let panel = self.petPanel else { return }
            let visibleOnScreen = self.petVisible && panel.occlusionState.contains(.visible)
            self.petView.isAnimating = visibleOnScreen
        }
    }

    // MARK: - Live Session Pills Stack Below Pet

    private func resolvedTitle(for item: ConversationItem) -> String {
        if let override = uiState.titleOverrides[item.conversationId], !override.isEmpty {
            return override
        }
        return item.title
    }

    private func isItemCurrentlyVisible(_ item: ConversationItem, now: TimeInterval) -> Bool {
        guard item.visible else { return false }
        // Hide ephemeral /btw side-conversations confirmed absent from Antigravity's sidebar
        if uiState.ephemeralIds[item.conversationId] != nil {
            return false
        }
        // While Accessibility is active, hold unverified branched chats briefly until sidebar check confirms /fork vs /btw
        if item.isBranch && AntigravityJumper.isAccessibilityGranted() && uiState.titleOverrides[item.conversationId] == nil {
            return false
        }
        let dismissedAt = uiState.dismissed[item.conversationId] ?? 0
        if dismissedAt >= item.timestamp {
            return false
        }
        if item.status == .working && (now - item.timestamp) > workingStaleSeconds {
            return false
        }
        return true
    }

    private func currentVisiblePills() -> [ConversationItem] {
        let now = Date().timeIntervalSince1970
        let items = hookState.recent.filter { isItemCurrentlyVisible($0, now: now) }
        return Array(items.prefix(maxVisiblePills))
    }

    private func scheduleTrayRefresh() {
        DispatchQueue.main.async { [weak self] in
            self?.syncPetMood()
        }
    }

    private func refreshTrayUI() {
        for sub in trayContainer.subviews {
            sub.removeFromSuperview()
        }

        guard petVisible else {
            trayPanel.orderOut(nil)
            return
        }

        let pills = currentVisiblePills()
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
                item: item,
                displayTitle: resolvedTitle(for: item)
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
        trayPanel.invalidateShadow()
    }

    private func repositionTray() {
        guard trayPanel.isVisible || !currentVisiblePills().isEmpty else { return }
        let petFrame = petPanel.frame
        let traySize = trayPanel.frame.size
        let vf = (petPanel.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? primaryVisibleFrame()
        let gap: CGFloat = 4

        var tx = petFrame.midX - traySize.width / 2
        tx = min(max(tx, vf.minX + 10), max(vf.minX + 10, vf.maxX - traySize.width - 10))

        var ty = petFrame.minY - traySize.height - gap
        if ty < vf.minY + 10 {
            ty = petFrame.maxY + gap
        }
        ty = min(max(ty, vf.minY + 10), max(vf.minY + 10, vf.maxY - traySize.height - 10))

        trayPanel.setFrameOrigin(NSPoint(x: tx, y: ty))
    }

    // MARK: - State Watching (Hook Writes pet-state.json; Swift Only Reads)

    private func startWatchingStateDirectory() {
        dirFD = open(PetPaths.hooksDir.path, O_EVTONLY)
        if dirFD >= 0 {
            let src = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: dirFD,
                eventMask: [.write, .rename, .extend],
                queue: DispatchQueue.main
            )
            src.setEventHandler { [weak self] in
                self?.loadHookStateIfChanged()
            }
            src.setCancelHandler { [weak self] in
                if let fd = self?.dirFD, fd >= 0 { close(fd) }
            }
            dirWatcher = src
            src.resume()
        }

        // Low-frequency fallback in case of coalesced FS events
        fallbackTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            self?.loadHookStateIfChanged()
        }

        // Periodically expire stale >45m working pills even when no new Hook events arrive
        staleRefreshTimer = Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { [weak self] _ in
            self?.syncPetMood()
        }
    }

    private func loadHookStateIfChanged() {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: PetPaths.stateFile.path),
              let mtime = attrs[.modificationDate] as? Date else {
            return
        }
        if mtime > lastStateMTime {
            lastStateMTime = mtime
            loadHookState(initial: false)
        }
    }

    private func syncPetMood() {
        let visible = currentVisiblePills()
        let doneUnreadCount = visible.filter { $0.status != .working }.count
        let hasWorking = visible.contains { $0.status == .working }
        let hasError = visible.contains { $0.status == .error }

        if hasWorking {
            petView.mode = .working
        } else if hasError {
            petView.mode = .error
        } else if doneUnreadCount > 0 {
            petView.mode = .done
        } else {
            petView.mode = .idle
        }
        petView.unreadCount = doneUnreadCount
        updateStatusBarTitle()
        refreshTrayUI()
    }

    private func loadHookState(initial: Bool) {
        guard let data = try? Data(contentsOf: PetPaths.stateFile),
              let decoded = try? JSONDecoder().decode(PetStateFile.self, from: data) else {
            return
        }
        hookState = decoded
        let isNewCompletion = !initial && decoded.eventSeq > 0 && decoded.eventSeq != lastHandledSeq
        lastHandledSeq = decoded.eventSeq

        syncPetMood()
        enrichVisibleTitlesFromSidebar()

        if isNewCompletion {
            // Do not celebrate ephemeral /btw side-conversations
            if let newest = hookState.recent.first,
               newest.isBranch && uiState.titleOverrides[newest.conversationId] == nil && AntigravityJumper.isAccessibilityGranted() {
                return
            }
            petView.triggerCelebrate()
            if soundEnabled {
                let isErr = hookState.recent.first?.status == .error
                let soundName = isErr ? "Basso" : "Glass"
                if let s = NSSound(named: NSSound.Name(soundName)) {
                    s.volume = 0.50
                    s.play()
                }
            }
        }
    }

    private func enrichVisibleTitlesFromSidebar() {
        let now = Date().timeIntervalSince1970
        let candidateIds = hookState.recent
            .filter { item in
                item.visible
                    && uiState.ephemeralIds[item.conversationId] == nil
                    && (uiState.dismissed[item.conversationId] ?? 0) < item.timestamp
                    && !(item.status == .working && (now - item.timestamp) > workingStaleSeconds)
            }
            .prefix(8)
            .map { $0.conversationId }
        guard !candidateIds.isEmpty else { return }

        AntigravityJumper.lookupSidebarTitlesCoalesced(for: candidateIds) { [weak self] titles, totalSidebarLinks in
            guard let self = self else { return }
            var changed = false

            for (cid, realTitle) in titles {
                if self.uiState.titleOverrides[cid] != realTitle {
                    self.uiState.titleOverrides[cid] = realTitle
                    changed = true
                }
                if self.uiState.ephemeralIds.removeValue(forKey: cid) != nil {
                    changed = true
                }
            }

            // If sidebar is open (totalSidebarLinks > 0), any branched chat NOT in sidebar is an ephemeral /btw side-question
            if totalSidebarLinks > 0 {
                let nowTs = Date().timeIntervalSince1970
                for item in self.hookState.recent where item.isBranch && item.visible {
                    if titles[item.conversationId] == nil && candidateIds.contains(item.conversationId) {
                        if self.uiState.ephemeralIds[item.conversationId] == nil {
                            self.uiState.ephemeralIds[item.conversationId] = nowTs
                            changed = true
                        }
                    }
                }
            }

            if changed {
                self.saveUIState()
                self.syncPetMood()
            }
        }
    }

    // MARK: - Actions

    private func handlePillClick(_ item: ConversationItem) {
        let canOpenDirectly = (AntigravityJumper.validatedRemoteURL(item.remoteURL) != nil)
            || !NSRunningApplication.runningApplications(withBundleIdentifier: AntigravityJumper.bundleId).isEmpty

        if item.status != .working && canOpenDirectly {
            uiState.dismissed[item.conversationId] = max(Date().timeIntervalSince1970, item.timestamp)
            saveUIState()
            scheduleTrayRefresh()
        }
        petView.triggerCelebrate()
        let ok = AntigravityJumper.jump(to: item, displayTitle: resolvedTitle(for: item))
        if !ok {
            showAccessibilityAlert()
        }
    }

    private func dismissPill(conversationId: String) {
        let itemTs = hookState.recent.first(where: { $0.conversationId == conversationId })?.timestamp ?? 0
        uiState.dismissed[conversationId] = max(Date().timeIntervalSince1970, itemTs)
        saveUIState()
        scheduleTrayRefresh()
    }

    private func handlePetClick() {
        let visible = currentVisiblePills()
        if let finished = visible.first(where: { $0.status != .working }) {
            handlePillClick(finished)
            return
        }
        if let running = visible.first(where: { $0.status == .working }) {
            handlePillClick(running)
            return
        }
        _ = AntigravityJumper.jump(to: nil)
    }

    private func showAccessibilityAlert() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = L10n.axAlertTitle
        alert.informativeText = L10n.axAlertBody
        alert.alertStyle = .informational
        alert.addButton(withTitle: L10n.openSettings)
        alert.addButton(withTitle: L10n.cancel)
        if alert.runModal() == .alertFirstButtonReturn {
            AntigravityJumper.openAccessibilitySettings()
        }
    }

    @objc private func menuClearAllPills() {
        let now = Date().timeIntervalSince1970
        for item in hookState.recent {
            uiState.dismissed[item.conversationId] = max(now, item.timestamp)
        }
        saveUIState()
        scheduleTrayRefresh()
    }

    @objc private func menuJumpConversation(_ sender: NSMenuItem) {
        guard let cid = sender.representedObject as? String,
              let item = hookState.recent.first(where: { $0.conversationId == cid }) else {
            return
        }
        handlePillClick(item)
    }

    @objc private func menuOpenAccessibility() {
        AntigravityJumper.openAccessibilitySettings()
    }

    @objc private func menuToggleSound() {
        soundEnabled.toggle()
        updateStatusBarTitle()
    }

    @objc private func menuToggleLaunchAtLogin() {
        toggleLaunchAtLogin()
    }

    @objc private func menuToggleVisibility() {
        petVisible.toggle()
        if petVisible {
            petPanel.orderFrontRegardless()
            petView.isAnimating = true
            refreshTrayUI()
        } else {
            trayPanel.orderOut(nil)
            petPanel.orderOut(nil)
            petView.isAnimating = false
        }
        updateStatusBarTitle()
    }

    @objc private func menuResetPosition() {
        let vf = primaryVisibleFrame()
        petPanel.setFrameOrigin(NSPoint(x: vf.maxX - petWindowSize - 24, y: vf.maxY - petWindowSize - 20))
        repositionTray()
        savePetOrigin()
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }

    private func truncate(_ s: String, _ limit: Int) -> String {
        if s.count <= limit { return s }
        return String(s.prefix(limit - 1)) + "…"
    }
}
