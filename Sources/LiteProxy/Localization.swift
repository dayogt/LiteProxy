import Foundation

enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case zh
    case en

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return tr("跟随系统", "System")
        case .zh: return "中文"
        case .en: return "English"
        }
    }

    static let defaultsKey = "appLanguage"

    static var current: AppLanguage {
        AppLanguage(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .system
    }

    static var isChinese: Bool {
        switch current {
        case .zh: return true
        case .en: return false
        case .system: return (Locale.preferredLanguages.first ?? "").hasPrefix("zh")
        }
    }
}

/// Inline bilingual string helper: tr("中文", "English")
func tr(_ zh: String, _ en: String) -> String {
    AppLanguage.isChinese ? zh : en
}

func formatSpeed(_ bytesPerSec: Int64) -> String {
    formatSpeed(Double(bytesPerSec))
}

func formatSpeed(_ bytesPerSec: Double) -> String {
    if bytesPerSec < 1024 {
        return String(format: "%.0f B/s", bytesPerSec)
    } else if bytesPerSec < 1024 * 1024 {
        return String(format: "%.1f KB/s", bytesPerSec / 1024.0)
    } else {
        return String(format: "%.2f MB/s", bytesPerSec / (1024.0 * 1024.0))
    }
}

func formatBytes(_ bytes: Int64) -> String {
    let b = Double(max(0, bytes))
    if b < 1024 {
        return String(format: "%.0f B", b)
    } else if b < 1024 * 1024 {
        return String(format: "%.1f KB", b / 1024.0)
    } else if b < 1024 * 1024 * 1024 {
        return String(format: "%.1f MB", b / (1024.0 * 1024.0))
    } else {
        return String(format: "%.2f GB", b / (1024.0 * 1024.0 * 1024.0))
    }
}
