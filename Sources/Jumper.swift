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
        let targetTitle = (displayTitle ?? item?.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let query = (item?.query ?? targetTitle).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetId.isEmpty || !query.isEmpty else { return true }

        // Never silently overwrite user clipboard when Accessibility is not granted
        guard AXIsProcessTrusted() else {
            return false
        }

        guard let targetApp = existingApp else { return true }
        let targetPID = targetApp.processIdentifier

        jumpQueue.async {
            // 1. Zero-modal direct sidebar AXLink press (works across Spaces & all windows; no frontmost wait needed)
            if !targetId.isEmpty && tryDirectSidebarClickById(pid: targetPID, conversationId: targetId) {
                return
            }

            // 2. Zero-modal unique exact sidebar title press (refuses ambiguous duplicate titles)
            if tryDirectSidebarClickByUniqueExactTitle(pid: targetPID, title: targetTitle) {
                return
            }

            // 3. Hardened adaptive Cmd+K fallback (strictly requires frontmost + focus change to new search field)
            guard !query.isEmpty, wasRunning else { return }

            if !wasAlreadyActive {
                var activated = false
                for _ in 0..<25 {
                    if isAntigravityFrontmost() {
                        activated = true
                        break
                    }
                    usleep(15_000)
                }
                guard activated else { return }
                usleep(25_000)
            }

            guard isAntigravityFrontmost() else { return }

            let beforeFocus = focusedElement(pid: targetPID)
            let savedPasteboard = savePasteboardSnapshot()
            writeTransientStringToPasteboard(query)
            defer {
                usleep(150_000)
                restorePasteboardSnapshot(savedPasteboard)
            }

            guard isAntigravityFrontmost() else { return }
            sendKey(keyCode: 40, flags: .maskCommand, pid: targetPID) // Cmd + K

            // Require focus to move to a NEW text input element (prevents pasting into an already-focused chat/editor)
            var paletteInput: AXUIElement?
            usleep(25_000)
            for _ in 0..<20 {
                guard isAntigravityFrontmost() else { return }
                if let f = focusedElement(pid: targetPID), isTextRole(f),
                   beforeFocus.map({ !CFEqual($0, f) }) ?? true {
                    paletteInput = f
                    break
                }
                usleep(12_000)
            }

            guard let palette = paletteInput, isAntigravityFrontmost() else { return }
            sendKey(keyCode: 9, flags: .maskCommand, pid: targetPID) // Cmd + V

            usleep(180_000)
            guard isAntigravityFrontmost(),
                  let currentFocus = focusedElement(pid: targetPID),
                  CFEqual(currentFocus, palette) else {
                return
            }
            sendKey(keyCode: 36, flags: [], pid: targetPID) // Return
        }
        return true
    }

    static func lookupSidebarTitlesCoalesced(for conversationIds: [String], completion: @escaping ([String: String]) -> Void) {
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
            scanSidebarLinks(pid: pid) { node, _, cid in
                if wanted.contains(cid) {
                    let title = axText(of: node)
                    if !title.isEmpty {
                        found[cid] = title
                    }
                    if found.count == wanted.count {
                        return false
                    }
                }
                return true
            }
            DispatchQueue.main.async {
                isEnrichQueuedOnMain = false
                if !found.isEmpty {
                    completion(found)
                }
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

    private static func tryDirectSidebarClickById(pid: pid_t, conversationId: String) -> Bool {
        var matched: (AXUIElement, AXUIElement)?
        scanSidebarLinks(pid: pid) { node, window, cid in
            if cid == conversationId {
                matched = (node, window)
                return false
            }
            return true
        }
        if let (link, window) = matched {
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            return AXUIElementPerformAction(link, kAXPressAction as CFString) == .success
                || performPressOnSelfOrAncestor(link)
        }
        return false
    }

    private static func tryDirectSidebarClickByUniqueExactTitle(pid: pid_t, title: String) -> Bool {
        let needle = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard needle.count >= 3 else { return false }
        var matches: [(AXUIElement, AXUIElement)] = []
        scanSidebarLinks(pid: pid) { node, window, _ in
            if axText(of: node).lowercased() == needle {
                matches.append((node, window))
                if matches.count > 1 { return false } // Ambiguous duplicate title: refuse to guess
            }
            return true
        }
        guard matches.count == 1, let (link, window) = matches.first else { return false }
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        return AXUIElementPerformAction(link, kAXPressAction as CFString) == .success
            || performPressOnSelfOrAncestor(link)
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
            let sidebarMaxX = winPos.x + min(380.0, winSize.width * 0.36)

            var queue: [AXUIElement] = [window]
            var idx = 0
            let maxNodes = 2600

            while idx < queue.count && idx < maxNodes {
                let node = queue[idx]
                idx += 1

                if idx > 1, let f = axFrame(of: node), f.minX > sidebarMaxX && f.width > 40 {
                    continue
                }

                var roleRef: CFTypeRef?
                AXUIElementCopyAttributeValue(node, kAXRoleAttribute as CFString, &roleRef)
                if let role = roleRef as? String, role == "AXLink" {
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

    private static func isTextRole(_ elem: AXUIElement) -> Bool {
        var roleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(elem, kAXRoleAttribute as CFString, &roleRef) == .success,
           let role = roleRef as? String {
            return role == kAXTextFieldRole || role == kAXTextAreaRole || role == "AXSearchField" || role == kAXComboBoxRole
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

    private static func sendKey(keyCode: CGKeyCode, flags: CGEventFlags, pid: pid_t) {
        let src = CGEventSource(stateID: .hidSystemState)
        if let down = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true),
           let up = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: false) {
            down.flags = flags
            up.flags = flags
            down.postToPid(pid)
            up.postToPid(pid)
        }
    }
}
