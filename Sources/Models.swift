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
}

// MARK: - Data Models

struct ConversationItem: Codable {
    var conversationId: String
    var title: String
    var project: String
    var body: String
    var query: String
    var status: String       // "working" | "done" | "error"
    var timestamp: Double
    var unread: Bool
    var visible: Bool?
    var remoteURL: String?

    var isVisiblePill: Bool {
        if let v = visible { return v }
        return status == "working" || unread
    }
}

struct PetStateFile: Codable {
    var state: String        // "idle" | "working" | "done" | "error"
    var recent: [ConversationItem]
    var updatedAt: Double
    var eventSeq: Int
}

struct PetPrefs: Codable {
    var x: Double?
    var y: Double?
    var soundEnabled: Bool
    var petVisible: Bool
}

// MARK: - Paths

enum PetPaths {
    static let hooksDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".gemini/config/hooks")
    static let stateFile = hooksDir.appendingPathComponent("pet-state.json")
    static let prefsFile = hooksDir.appendingPathComponent("pet-prefs.json")
}
