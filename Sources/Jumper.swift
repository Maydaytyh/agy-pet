import Cocoa
import ApplicationServices

// MARK: - Antigravity Conversation Jumper

enum AntigravityJumper {
    static let bundleId = "com.google.antigravity"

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

    /// Jumps to the target conversation:
    /// 1. Remote Control URL (if user configured one)
    /// 2. Zero-modal direct Accessibility press on the exact `/c/<conversationId>` AXLink in Antigravity's sidebar
    /// 3. Direct sidebar title match via AX
    /// 4. Adaptive Cmd+K search fallback (when sidebar is collapsed or conversation is hidden)
    static func jump(to item: ConversationItem?) -> Bool {
        if let urlStr = item?.remoteURL, !urlStr.isEmpty, let url = URL(string: urlStr) {
            NSWorkspace.shared.open(url)
            return true
        }

        let wasAlreadyActive = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleId
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first {
            app.activate(options: [.activateAllWindows])
        } else if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
            NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
        }

        let query = (item?.query ?? item?.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }

        guard AXIsProcessTrusted() else {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(query, forType: .string)
            return false
        }

        let targetTitle = (item?.title ?? query).trimmingCharacters(in: .whitespacesAndNewlines)
        let targetId = item?.conversationId ?? ""

        DispatchQueue.global(qos: .userInteractive).async {
            if !wasAlreadyActive {
                for _ in 0..<14 {
                    if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first,
                       app.isActive {
                        break
                    }
                    usleep(15_000)
                }
                usleep(20_000)
            }

            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first {
                if !targetId.isEmpty && tryDirectSidebarClickById(pid: app.processIdentifier, conversationId: targetId) {
                    return
                }
                if tryDirectSidebarClickByTitle(pid: app.processIdentifier, title: targetTitle) {
                    return
                }
            }

            // Fallback: adaptive Cmd+K palette search
            var previousClipboard: String?
            DispatchQueue.main.sync {
                let pb = NSPasteboard.general
                previousClipboard = pb.string(forType: .string)
                pb.clearContents()
                pb.setString(query, forType: .string)
            }

            sendKey(keyCode: 40, flags: .maskCommand) // Cmd + K

            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first {
                usleep(20_000)
                for _ in 0..<14 {
                    if isTextInputFocused(pid: app.processIdentifier) {
                        break
                    }
                    usleep(10_000)
                }
            } else {
                usleep(55_000)
            }

            sendKey(keyCode: 9, flags: .maskCommand)  // Cmd + V
            usleep(180_000)
            sendKey(keyCode: 36, flags: [])           // Return

            usleep(150_000)
            if let prev = previousClipboard {
                DispatchQueue.main.async {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(prev, forType: .string)
                }
            }
        }
        return true
    }

    static func lookupSidebarTitles(for conversationIds: [String]) -> [String: String] {
        guard !conversationIds.isEmpty,
              AXIsProcessTrusted(),
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first else {
            return [:]
        }
        let wanted = Set(conversationIds.filter { !$0.isEmpty })
        guard !wanted.isEmpty else { return [:] }

        var found: [String: String] = [:]
        scanSidebarLinks(pid: app.processIdentifier) { node, urlStr in
            guard let range = urlStr.range(of: "/c/") else { return true }
            let tail = String(urlStr[range.upperBound...])
            let cid = tail.split(whereSeparator: { $0 == "?" || $0 == "#" || $0 == "/" }).first.map(String.init) ?? tail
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
        return found
    }

    // MARK: - Private AX Helpers

    private static func tryDirectSidebarClickById(pid: pid_t, conversationId: String) -> Bool {
        let needle = "/c/\(conversationId)"
        var matched: AXUIElement?
        scanSidebarLinks(pid: pid) { node, urlStr in
            if urlStr.contains(needle) {
                matched = node
                return false
            }
            return true
        }
        if let link = matched {
            return AXUIElementPerformAction(link, kAXPressAction as CFString) == .success
                || performPressOnSelfOrAncestor(link)
        }
        return false
    }

    private static func tryDirectSidebarClickByTitle(pid: pid_t, title: String) -> Bool {
        let needle = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard needle.count >= 3 else { return false }
        var matched: AXUIElement?
        scanSidebarLinks(pid: pid) { node, _ in
            let txt = axText(of: node).lowercased()
            if !txt.isEmpty && (txt == needle || (needle.count >= 6 && txt.contains(needle))) {
                matched = node
                return false
            }
            return true
        }
        if let link = matched {
            return AXUIElementPerformAction(link, kAXPressAction as CFString) == .success
                || performPressOnSelfOrAncestor(link)
        }
        return false
    }

    private static func scanSidebarLinks(pid: pid_t, visitor: (AXUIElement, String) -> Bool) {
        let appElem = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(appElem, "AXManualAccessibility" as CFString, kCFBooleanTrue)

        var winRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElem, kAXFocusedWindowAttribute as CFString, &winRef) != .success || winRef == nil {
            var winsRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(appElem, kAXWindowsAttribute as CFString, &winsRef) == .success,
               let wins = winsRef as? [AXUIElement], let first = wins.first {
                winRef = first
            }
        }
        guard let window = winRef else { return }
        let winElem = window as! AXUIElement

        var winPos = CGPoint.zero
        var winSize = CGSize(width: 1200, height: 800)
        if let f = axFrame(of: winElem) {
            winPos = f.origin
            winSize = f.size
        }
        let sidebarMaxX = winPos.x + min(380.0, winSize.width * 0.36)

        var queue: [AXUIElement] = [winElem]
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
                    if urlStr.contains("/c/") {
                        if !visitor(node, urlStr) {
                            return
                        }
                        continue
                    }
                }
            }

            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(node, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children {
                    if queue.count >= maxNodes { break }
                    queue.append(child)
                }
            }
        }
    }

    private static func isTextInputFocused(pid: pid_t) -> Bool {
        let appElem = AXUIElementCreateApplication(pid)
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElem, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focused = focusedRef else {
            return false
        }
        let elem = focused as! AXUIElement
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
              let p = posRef, let s = sizeRef else {
            return nil
        }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &pt)
        AXValueGetValue(s as! AXValue, .cgSize, &sz)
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
               let parent = parentRef {
                current = (parent as! AXUIElement)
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
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
    }
}
