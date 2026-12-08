import Darwin
import Foundation

// MARK: - Localization (Auto EN / zh-CN)

enum L10n {
    static let isChinese: Bool = {
        guard let first = Locale.preferredLanguages.first?.lowercased() else { return false }
        return first.hasPrefix("zh")
    }()

    static func t(_ en: String, _ zh: String) -> String {
        return isChinese ? zh : en
    }

    static var appTooltip: String { t("AgyPet · Antigravity Desktop Companion", "AgyPet · Antigravity 桌宠") }
    static var recentHeader: String { t("Recent Conversations", "最近会话记录") }
    static var emptyRecent: String { t("  (No conversations yet)", "  (暂无记录)") }
    static func clearPills(_ n: Int) -> String { t("Clear Session Pills (\(n))", "清空小猫下方胶囊 (\(n))") }
    static var axGranted: String { t("✅ One-Click Jump Active (Accessibility Granted)", "✅ 一键直达已启用（辅助功能已授权）") }
    static var axMissing: String { t("⚠️ Enable One-Click Jump (Accessibility…)", "⚠️ 开启一键直达（去授权辅助功能…）") }
    static func sound(_ on: Bool) -> String {
        on ? t("🔊 Sound: On", "🔊 提示音：已开启") : t("🔇 Sound: Muted", "🔇 提示音：已静音")
    }
    static func launchAtLogin(_ on: Bool) -> String {
        on ? t("🚀 Launch at Login: On", "🚀 开机自启：已开启") : t("🚀 Launch at Login: Off", "🚀 开机自启：未开启")
    }
    static func visibility(_ visible: Bool) -> String {
        visible ? t("Hide Pet (Keep Menu Bar)", "隐藏桌宠（保留菜单栏）") : t("Show Pet", "显示桌宠")
    }
    static var resetPosition: String { t("Reset Pet to Top-Right", "重置桌宠到右上角") }
    static var quit: String { t("Quit AgyPet", "退出 AgyPet") }

    static var loginItemErrorTitle: String { t("Could not update Launch at Login", "无法更新开机自启动设置") }
    static var loginItemApprovalBody: String {
        t("Please approve AgyPet in System Settings → General → Login Items.",
          "请在「系统设置 → 通用 → 登录项」中允许 AgyPet。")
    }
    static var axAlertTitle: String { t("Accessibility Permission Required", "需要辅助功能权限") }
    static var axAlertBody: String {
        t("Grant Accessibility access to AgyPet so clicking a session pill jumps directly to that conversation.",
          "授予 AgyPet 辅助功能权限后，点击会话胶囊即可直接跳转到对应对话。")
    }
    static var openSettings: String { t("Open Settings", "打开设置") }
    static var cancel: String { t("Cancel", "取消") }
    static var staleSuffix: String { t(" (may be stale)", "（可能已失联）") }
}

// MARK: - Strongly Typed Status & Mood

enum SessionStatus: String, Codable {
    case working
    case done
    case error

    init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "done"
        self = SessionStatus(rawValue: raw) ?? .done
    }
}

enum PetMood: String {
    case idle
    case working
    case done
    case error
}

// MARK: - Hook State File (Read-Only in Swift; Written Exclusively by pet-hook.py)

struct ConversationItem: Codable {
    var conversationId: String
    var title: String
    var project: String
    var body: String
    var query: String
    var status: SessionStatus
    var timestamp: Double
    var unread: Bool
    var visible: Bool
    var isBranch: Bool
    var remoteURL: String?

    enum CodingKeys: String, CodingKey {
        case conversationId, title, project, body, query, status, timestamp, unread, visible, isBranch, remoteURL
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.conversationId = (try? c.decodeIfPresent(String.self, forKey: .conversationId)) ?? ""
        self.title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? "Antigravity Session"
        self.project = (try? c.decodeIfPresent(String.self, forKey: .project)) ?? ""
        self.body = (try? c.decodeIfPresent(String.self, forKey: .body)) ?? ""
        self.query = (try? c.decodeIfPresent(String.self, forKey: .query)) ?? ""
        self.status = (try? c.decodeIfPresent(SessionStatus.self, forKey: .status)) ?? .done
        self.timestamp = (try? c.decodeIfPresent(Double.self, forKey: .timestamp)) ?? 0
        self.unread = (try? c.decodeIfPresent(Bool.self, forKey: .unread)) ?? false
        if let v = try? c.decodeIfPresent(Bool.self, forKey: .visible) {
            self.visible = v
        } else {
            self.visible = (self.status == .working || self.unread)
        }
        self.isBranch = (try? c.decodeIfPresent(Bool.self, forKey: .isBranch)) ?? false
        self.remoteURL = try? c.decodeIfPresent(String.self, forKey: .remoteURL)
    }
}

/// Wrapper allowing per-item tolerant decoding so one corrupt entry never breaks the entire file.
private struct LossyConversationItem: Decodable {
    let value: ConversationItem?

    init(from decoder: Decoder) throws {
        self.value = try? ConversationItem(from: decoder)
    }
}

struct PetStateFile: Decodable {
    var schemaVersion: Int
    var state: String
    var recent: [ConversationItem]
    var updatedAt: Double
    var eventSeq: Int

    enum CodingKeys: String, CodingKey {
        case schemaVersion, state, recent, updatedAt, eventSeq
    }

    init(schemaVersion: Int = 1, state: String = "idle", recent: [ConversationItem] = [], updatedAt: Double = 0, eventSeq: Int = -1) {
        self.schemaVersion = schemaVersion
        self.state = state
        self.recent = recent
        self.updatedAt = updatedAt
        self.eventSeq = eventSeq
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = (try? c.decodeIfPresent(Int.self, forKey: .schemaVersion)) ?? 1
        self.state = (try? c.decodeIfPresent(String.self, forKey: .state)) ?? "idle"
        let lossy = (try? c.decodeIfPresent([LossyConversationItem].self, forKey: .recent)) ?? []
        self.recent = lossy.compactMap { $0.value }.filter { !$0.conversationId.isEmpty }
        self.updatedAt = (try? c.decodeIfPresent(Double.self, forKey: .updatedAt)) ?? 0
        self.eventSeq = (try? c.decodeIfPresent(Int.self, forKey: .eventSeq)) ?? 0
    }
}

// MARK: - Swift-Owned UI State (Written Exclusively by AgyPet.app -> Eliminates Dual-Writer Race)

struct PetUIState: Codable {
    var dismissed: [String: Double] = [:]       // conversationId -> timestamp when dismissed
    var titleOverrides: [String: String] = [:]  // conversationId -> real sidebar title
    var ephemeralIds: [String: Double] = [:]    // /btw side-conversations absent from sidebar (auto-hidden)
}

// MARK: - Paths & Secure File Helper

enum PetPaths {
    static let hooksDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".gemini/config/hooks")
    static let stateFile = hooksDir.appendingPathComponent("pet-state.json")
    static let uiStateFile = hooksDir.appendingPathComponent("pet-ui.json")
    static let legacyPrefsFile = hooksDir.appendingPathComponent("pet-prefs.json")

    static func writePrivateData(_ data: Data, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(ProcessInfo.processInfo.processIdentifier).tmp")
        do {
            try data.write(to: tmp, options: [])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
            if Darwin.rename(tmp.path, url.path) != 0 {
                try? FileManager.default.removeItem(at: tmp)
            } else {
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
        } catch {
            try? FileManager.default.removeItem(at: tmp)
        }
    }
}
