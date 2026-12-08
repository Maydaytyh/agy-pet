import Cocoa
import ApplicationServices

// MARK: - Antigravity Conversation Jumper

enum AntigravityJumper {
    static let bundleId = "com.google.antigravity"
    static let allowedRemoteHosts: Set<String> = ["antigravity.google.com"]

    private static let jumpQueue = DispatchQueue(label: "io.github.agypet.jump", qos: .userInteractive)
    private static let enrichQueue = DispatchQueue(label: "io.github.agypet.enrich", qos: .utility)
    private static let pidLock = NSLock()
    private static var axEnabledPIDs: Set<pid_t> = []
    private static var isEnrichQueuedOnMain = false

    static func isAccessibilityGranted() -> Bool {
        return AXIsProcessTrusted()
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        let appURL = Bundle.main.bundleURL
        if appURL.pathExtension == "app" {
            NSWorkspace.shared.activateFileViewerSelecting([appURL])
        }
    }

    static func validatedRemoteURL(_ raw: String?) -> URL? {
        guard let str = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !str.isEmpty,
              let url = URL(string: str),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              allowedRemoteHosts.contains(host) else {
            return nil
        }
        return url
    }

    /// Jumps to the target conversation:
    /// 1. Validated HTTPS Remote Control URL (if user configured one)
    /// 2. Zero-modal direct Accessibility press on the exact `/c/<conversationId>` AXLink in Antigravity's sidebar
    /// 3. Unique exact sidebar title match via AX
    /// 4. Hardened adaptive Cmd+K search fallback (only when Antigravity is verified frontmost and search box is focused)
    static func jump(to item: ConversationItem?, displayTitle: String? = nil) -> Bool {
        if let remoteURL = validatedRemoteURL(item?.remoteURL) {
            NSWorkspace.shared.open(remoteURL)
            return true
        }

        let existingApp = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first
        let wasRunning = (existingApp != nil)
        let wasAlreadyActive = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleId

        if let app = existingApp {
            app.activate(options: [.activateAllWindows])
        } else if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
            NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
            // Cold launch takes several seconds; never inject keystrokes during cold launch
            return true
        }

        let targetId = item?.conversationId ?? ""
        let cleanDisplay = (displayTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let targetTitle = (!cleanDisplay.isEmpty ? cleanDisplay : (item?.title ?? "")).trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackQuery = (!cleanDisplay.isEmpty ? cleanDisplay : (item?.query ?? targetTitle)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetId.isEmpty || !fallbackQuery.isEmpty else { return true }

        // Never silently overwrite user clipboard when Accessibility is not granted
        guard AXIsProcessTrusted() else {
            return false
        }

        guard let targetApp = existingApp else { return true }
        let targetPID = targetApp.processIdentifier

        jumpQueue.async {
            var trace: [String] = ["jump cid=\(targetId) title=\(targetTitle)"]
            defer { logDebug(trace) }

            if !wasAlreadyActive {
                for _ in 0..<25 {
                    if isAntigravityFrontmost() { break }
                    usleep(15_000)
                }
                usleep(25_000)
            }

            // 1. Zero-modal direct sidebar AXLink press (scrolls into view if off-screen & verifies window title changed)
            if !targetId.isEmpty {
                if tryDirectSidebarClickById(pid: targetPID, conversationId: targetId, trace: &trace) {
                    trace.append("DONE=sidebar_id")
                    return
                }
            } else if tryDirectSidebarClickByUniqueExactTitle(pid: targetPID, title: targetTitle, trace: &trace) {
                trace.append("DONE=sidebar_title")
                return
            }

            // 2. Hardened adaptive Cmd+K fallback (only when conversation is absent from sidebar DOM)
            trace.append("FALLBACK=cmdk")
            guard !fallbackQuery.isEmpty, wasRunning, isAntigravityFrontmost() else { return }

            let beforeFocus = focusedElement(pid: targetPID)
            let savedPasteboard = savePasteboardSnapshot()
            writeTransientStringToPasteboard(fallbackQuery)
            defer {
                usleep(130_000)
                restorePasteboardSnapshot(savedPasteboard)
            }

            guard isAntigravityFrontmost() else { return }
            sendKey(keyCode: 40, flags: .maskCommand) // Cmd + K

            // Wait until focus moves away from the previous element into the newly opened Cmd+K palette.
            // Note: Electron's palette reports focus as AXTextField, AXComboBox, AXSearchField, or AXStaticText/AXGroup.
            var paletteFocused = false
            usleep(20_000)
            for _ in 0..<24 {
                guard isAntigravityFrontmost() else { return }
                if let f = focusedElement(pid: targetPID),
                   isPaletteFocusRole(f),
                   beforeFocus.map({ !CFEqual($0, f) }) ?? true {
                    paletteFocused = true
                    break
                }
                usleep(10_000)
            }

            guard paletteFocused, isAntigravityFrontmost() else { return }
            sendKey(keyCode: 9, flags: .maskCommand) // Cmd + V

            usleep(115_000)
            guard isAntigravityFrontmost() else { return }
            // Ensure focus did not bounce back to the original chat/editor element before pressing Return
            if let before = beforeFocus, let current = focusedElement(pid: targetPID), CFEqual(before, current) {
                return
            }
            sendKey(keyCode: 36, flags: []) // Return
        }
        return true
    }

    static func lookupSidebarTitlesCoalesced(
        for conversationIds: [String],
        completion: @escaping (_ titles: [String: String], _ totalSidebarLinks: Int) -> Void
    ) {
        let wanted = Set(conversationIds.filter { !$0.isEmpty })
        guard !wanted.isEmpty,
              AXIsProcessTrusted(),
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first else {
            return
        }
        // Coalesce on main thread so redundant background scans never pile up
        guard !isEnrichQueuedOnMain else { return }
        isEnrichQueuedOnMain = true

        let pid = app.processIdentifier
        enrichQueue.async {
            var found: [String: String] = [:]
            var totalLinks = 0
            scanSidebarLinks(pid: pid) { node, _, cid in
                totalLinks += 1
                if wanted.contains(cid) {
                    let title = axText(of: node)
                    if !title.isEmpty {
                        found[cid] = title
                    }
                }
                return true
            }
            DispatchQueue.main.async {
                isEnrichQueuedOnMain = false
                completion(found, totalLinks)
            }
        }
    }

    // MARK: - Pasteboard Full Snapshot (Preserves Images/RTF/Files + Marks Transient/Concealed)

    private struct SavedPasteboardItem {
        let dataByType: [NSPasteboard.PasteboardType: Data]
    }

    private static func savePasteboardSnapshot() -> [SavedPasteboardItem] {
        var snapshot: [SavedPasteboardItem] = []
        DispatchQueue.main.sync {
            let pb = NSPasteboard.general
            for item in pb.pasteboardItems ?? [] {
                var dict: [NSPasteboard.PasteboardType: Data] = [:]
                for type in item.types {
                    if let data = item.data(forType: type) {
                        dict[type] = data
                    }
                }
                if !dict.isEmpty {
                    snapshot.append(SavedPasteboardItem(dataByType: dict))
                }
            }
        }
        return snapshot
    }

    private static func writeTransientStringToPasteboard(_ text: String) {
        DispatchQueue.main.sync {
            let pb = NSPasteboard.general
            pb.clearContents()
            let item = NSPasteboardItem()
            item.setString(text, forType: .string)
            // Hint clipboard managers & Universal Clipboard to ignore this temporary paste
            item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
            item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            pb.writeObjects([item])
        }
    }

    private static func restorePasteboardSnapshot(_ snapshot: [SavedPasteboardItem]) {
        DispatchQueue.main.async {
            let pb = NSPasteboard.general
            pb.clearContents()
            guard !snapshot.isEmpty else { return }
            let restored: [NSPasteboardItem] = snapshot.map { saved in
                let item = NSPasteboardItem()
                for (type, data) in saved.dataByType {
                    item.setData(data, forType: type)
                }
                return item
            }
            pb.writeObjects(restored)
        }
    }

    // MARK: - Frontmost & AX Helpers (Safe CF Type Checks + Timeout)

    private static func logDebug(_ lines: [String]) {
        let flag = PetPaths.hooksDir.appendingPathComponent(".debug")
        guard FileManager.default.fileExists(atPath: flag.path) else { return }
        let out = PetPaths.hooksDir.appendingPathComponent("pet-jump.log")
        try? (lines.joined(separator: "\n") + "\n").write(to: out, atomically: true, encoding: .utf8)
    }

    private static func isAntigravityFrontmost() -> Bool {
        var front = false
        if Thread.isMainThread {
            front = (NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleId)
        } else {
            DispatchQueue.main.sync {
                front = (NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleId)
            }
        }
        return front
    }

    private static func makeAppElement(pid: pid_t) -> AXUIElement {
        let appElem = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElem, 0.35)
        pidLock.lock()
        let needsEnable = !axEnabledPIDs.contains(pid)
        if needsEnable { axEnabledPIDs.insert(pid) }
        pidLock.unlock()
        if needsEnable {
            AXUIElementSetAttributeValue(appElem, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        return appElem
    }

    private static func asAXElement(_ ref: CFTypeRef?) -> AXUIElement? {
        guard let ref = ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(ref, to: AXUIElement.self)
    }

    private static func asAXValue(_ ref: CFTypeRef?) -> AXValue? {
        guard let ref = ref, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        return unsafeBitCast(ref, to: AXValue.self)
    }

    static func extractConversationId(from urlStr: String) -> String? {
        guard let range = urlStr.range(of: "/c/") else { return nil }
        let tail = String(urlStr[range.upperBound...])
        guard let segment = tail.split(whereSeparator: { $0 == "?" || $0 == "#" || $0 == "/" }).first else {
            return nil
        }
        let cid = String(segment)
        return cid.isEmpty ? nil : cid
    }

    private static func pressAndVerifySidebarLink(_ link: AXUIElement, in window: AXUIElement, trace: inout [String]) -> Bool {
        let linkTitle = axText(of: link).trimmingCharacters(in: .whitespacesAndNewlines)
        let titlePrefix = String(linkTitle.prefix(16)).lowercased()
        let winTitleBefore = axText(of: window)
        let fBefore = axFrame(of: link)
        trace.append("hit link=\(linkTitle) f=\(fBefore.map { "\(Int($0.minX)),\(Int($0.minY)),\(Int($0.width))x\(Int($0.height))" } ?? "nil") winBefore=\(winTitleBefore.prefix(32))")

        AXUIElementPerformAction(window, kAXRaiseAction as CFString)

        if !titlePrefix.isEmpty && winTitleBefore.lowercased().contains(titlePrefix) {
            trace.append("alreadyOnTarget")
            return true
        }

        if let f = fBefore, f.height < 6 {
            let sr = AXUIElementPerformAction(link, "AXScrollToVisible" as CFString)
            usleep(80_000)
            let fAfter = axFrame(of: link)
            trace.append("scroll=\(sr.rawValue) fAfter=\(fAfter.map { "\(Int($0.minX)),\(Int($0.minY)),\(Int($0.width))x\(Int($0.height))" } ?? "nil")")
        }

        let pr = AXUIElementPerformAction(link, kAXPressAction as CFString)
        let pressed = (pr == .success) || performPressOnSelfOrAncestor(link)
        trace.append("press=\(pr.rawValue) ok=\(pressed)")
        guard pressed else { return false }

        for _ in 0..<12 {
            usleep(20_000)
            let winTitleNow = axText(of: window)
            if winTitleNow != winTitleBefore {
                trace.append("winNow=\(winTitleNow.prefix(32))")
                return true
            }
            if !titlePrefix.isEmpty && winTitleNow.lowercased().contains(titlePrefix) {
                return true
            }
        }
        trace.append("winUnchanged=\(axText(of: window).prefix(32))")
        return false
    }

    private static func tryDirectSidebarClickById(pid: pid_t, conversationId: String, trace: inout [String]) -> Bool {
        var matched: (AXUIElement, AXUIElement)?
        var seen = 0
        scanSidebarLinks(pid: pid) { node, window, cid in
            seen += 1
            if cid == conversationId {
                matched = (node, window)
                return false
            }
            return true
        }
        trace.append("byId seen=\(seen) found=\(matched != nil)")
        if let (link, window) = matched {
            return pressAndVerifySidebarLink(link, in: window, trace: &trace)
        }
        return false
    }

    private static func tryDirectSidebarClickByUniqueExactTitle(pid: pid_t, title: String, trace: inout [String]) -> Bool {
        let needle = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard needle.count >= 3 else { return false }
        var matches: [(AXUIElement, AXUIElement)] = []
        scanSidebarLinks(pid: pid) { node, window, _ in
            if axText(of: node).lowercased() == needle {
                matches.append((node, window))
                if matches.count > 1 { return false }
            }
            return true
        }
        trace.append("byTitle matches=\(matches.count)")
        guard matches.count == 1, let (link, window) = matches.first else { return false }
        return pressAndVerifySidebarLink(link, in: window, trace: &trace)
    }

    private static func allAppWindows(appElem: AXUIElement) -> [AXUIElement] {
        var ordered: [AXUIElement] = []
        var winRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElem, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
           let focused = asAXElement(winRef) {
            ordered.append(focused)
        }
        var winsRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElem, kAXWindowsAttribute as CFString, &winsRef) == .success,
           let wins = winsRef as? [AnyObject] {
            for raw in wins {
                if let w = asAXElement(raw), !ordered.contains(where: { CFEqual($0, w) }) {
                    ordered.append(w)
                }
            }
        }
        return ordered
    }

    private static func findSidebarContainer(in window: AXUIElement, winPos: CGPoint, winSize: CGSize) -> AXUIElement? {
        var queue: [AXUIElement] = [window]
        var idx = 0
        let maxProbe = 250
        while idx < queue.count && idx < maxProbe {
            let node = queue[idx]
            idx += 1

            if idx > 1 {
                let txt = axText(of: node).lowercased()
                if let f = axFrame(of: node),
                   f.minX <= winPos.x + 24,
                   f.width >= 150 && f.width <= 420,
                   f.height >= winSize.height * 0.55 {
                    if txt == "侧边栏" || txt == "sidebar" {
                        return node
                    }
                }
            }

            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(node, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AnyObject] {
                for rawChild in children {
                    if queue.count >= maxProbe { break }
                    if let child = asAXElement(rawChild) {
                        queue.append(child)
                    }
                }
            }
        }
        return nil
    }

    private static func scanSidebarLinks(pid: pid_t, visitor: (AXUIElement, AXUIElement, String) -> Bool) {
        let appElem = makeAppElement(pid: pid)
        let windows = allAppWindows(appElem: appElem)

        for window in windows {
            AXUIElementSetMessagingTimeout(window, 0.35)
            var winPos = CGPoint.zero
            var winSize = CGSize(width: 1200, height: 800)
            if let f = axFrame(of: window) {
                winPos = f.origin
                winSize = f.size
            }

            // Prefer scoping BFS strictly to the dedicated Sidebar container (zero chat-canvas pollution!)
            let sidebarRoot = findSidebarContainer(in: window, winPos: winPos, winSize: winSize)
            let scanRoot = sidebarRoot ?? window
            let sidebarMaxX: CGFloat
            if let sb = sidebarRoot, let sbFrame = axFrame(of: sb) {
                sidebarMaxX = sbFrame.maxX + 8
            } else {
                sidebarMaxX = winPos.x + min(280.0, winSize.width * 0.30)
            }

            var queue: [AXUIElement] = [scanRoot]
            var idx = 0
            let maxNodes = 25_000

            while idx < queue.count && idx < maxNodes {
                let node = queue[idx]
                idx += 1

                if sidebarRoot == nil, idx > 1, let f = axFrame(of: node), f.minX >= sidebarMaxX && f.width > 20 {
                    continue
                }

                var roleRef: CFTypeRef?
                AXUIElementCopyAttributeValue(node, kAXRoleAttribute as CFString, &roleRef)
                if let role = roleRef as? String {
                    if role == "AXLink" {
                        var urlRef: CFTypeRef?
                        if AXUIElementCopyAttributeValue(node, kAXURLAttribute as CFString, &urlRef) == .success,
                           let u = urlRef {
                            let urlStr = (u as? URL)?.absoluteString ?? String(describing: u)
                            if let cid = extractConversationId(from: urlStr) {
                                if !visitor(node, window, cid) {
                                    return
                                }
                                continue
                            }
                        }
                    } else if role == kAXStaticTextRole || role == kAXImageRole || role == kAXButtonRole {
                        // Leaf elements inside sidebar rows never contain nested conversation AXLinks
                        continue
                    }
                }

                var childrenRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(node, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                   let children = childrenRef as? [AnyObject] {
                    for rawChild in children {
                        if queue.count >= maxNodes { break }
                        if let child = asAXElement(rawChild) {
                            queue.append(child)
                        }
                    }
                }
            }
        }
    }

    private static func focusedElement(pid: pid_t) -> AXUIElement? {
        let appElem = makeAppElement(pid: pid)
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElem, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success else {
            return nil
        }
        return asAXElement(focusedRef)
    }

    private static func isPaletteFocusRole(_ elem: AXUIElement) -> Bool {
        var roleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(elem, kAXRoleAttribute as CFString, &roleRef) == .success,
           let role = roleRef as? String {
            return role == kAXTextFieldRole
                || role == "AXSearchField"
                || role == kAXComboBoxRole
                || role == kAXStaticTextRole
                || role == kAXGroupRole
                || role == kAXListRole
        }
        return false
    }

    private static func axText(of elem: AXUIElement) -> String {
        for attr in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute] {
            var val: CFTypeRef?
            if AXUIElementCopyAttributeValue(elem, attr as CFString, &val) == .success,
               let s = val as? String {
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return ""
    }

    private static func axFrame(of elem: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(elem, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(elem, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let p = asAXValue(posRef), let s = asAXValue(sizeRef) else {
            return nil
        }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(p, .cgPoint, &pt), AXValueGetValue(s, .cgSize, &sz) else {
            return nil
        }
        return CGRect(origin: pt, size: sz)
    }

    private static func performPressOnSelfOrAncestor(_ elem: AXUIElement) -> Bool {
        var current: AXUIElement? = elem
        for _ in 0..<5 {
            guard let node = current else { break }
            var actionsRef: CFArray?
            if AXUIElementCopyActionNames(node, &actionsRef) == .success,
               let actions = actionsRef as? [String],
               actions.contains(kAXPressAction as String) {
                if AXUIElementPerformAction(node, kAXPressAction as CFString) == .success {
                    return true
                }
            }
            var parentRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(node, kAXParentAttribute as CFString, &parentRef) == .success,
               let parent = asAXElement(parentRef) {
                current = parent
            } else {
                break
            }
        }
        return false
    }

    private static func sendKey(keyCode: CGKeyCode, flags: CGEventFlags) {
        let src = CGEventSource(stateID: .hidSystemState)
        if let down = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true),
           let up = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: false) {
            down.flags = flags
            up.flags = flags
            down.post(tap: .cgAnnotatedSessionEventTap)
            up.post(tap: .cgAnnotatedSessionEventTap)
        }
    }
}
