import Foundation

struct TimerEffect: Codable, Equatable {
    var kind: String
    var deltaText: String
    var at: Double
    var label: String?
}

struct TikTokState: Codable, Equatable {
    var status: String
    var username: String
    var roomId: String
    var viewerCount: Int
    var totalLikes: Int = 0
    var error: String

    static let empty = TikTokState(status: "disconnected", username: "", roomId: "", viewerCount: 0, totalLikes: 0, error: "")
}

struct GiftRule: Codable, Identifiable, Equatable {
    var giftId: Int
    var giftName: String
    var giftIcon: String
    var diamondCount: Int
    var deltaSeconds: Int
    var soundId: String

    var id: Int { giftId }
}

struct GiftItem: Codable, Identifiable, Equatable {
    var id: Int
    var name: String
    var diamondCount: Int
    var icon: String
    var iconUrls: [String]?
    var onPanel: Bool?
    var type: Int?
    var combo: Bool?
}

struct LikeConfig: Codable, Equatable {
    var enabled: Bool
    var milestone: Int
    var deltaSeconds: Int
    var soundId: String
}

struct FollowConfig: Codable, Equatable {
    var enabled: Bool
    var deltaSeconds: Int
    var soundId: String
    var oncePerSession: Bool
}

struct ShareConfig: Codable, Equatable {
    var enabled: Bool
    var deltaSeconds: Int
    var soundId: String
    var delaySeconds: Double
}

struct InteractionsConfig: Codable, Equatable {
    var like: LikeConfig
    var follow: FollowConfig
    var share: ShareConfig

    static let `default` = InteractionsConfig(
        like: LikeConfig(enabled: false, milestone: 5, deltaSeconds: 60, soundId: ""),
        follow: FollowConfig(enabled: false, deltaSeconds: 60, soundId: "", oncePerSession: true),
        share: ShareConfig(enabled: false, deltaSeconds: 60, soundId: "", delaySeconds: 0)
    )
}

struct SoundItem: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var fileName: String
    var isBundled: Bool
}

struct LocalWorkspaceBackup: Codable {
    var key: String
    var savedAt: Double
    var username: String
    var defaultSeconds: Double
    var allowNegative: Bool
    var rules: [GiftRule]
    var interactions: InteractionsConfig
    var remainingMs: Double
    var running: Bool
    var syncedAt: Double
    var lastEffect: TimerEffect?
    var customSounds: [SoundItem]?
    var cachedGifts: [GiftItem]?
}

struct PiPGiftBadge: Equatable {
    var giftId: Int
    var iconUrl: String
    var fallbackUrls: [String]
    var deltaText: String
    var isPositive: Bool
}

enum LiveFeedEventKind: String, Equatable {
    case chat
    case gift
    case follow
    case share
    case member
}

struct LiveFeedItem: Identifiable, Equatable {
    let id: UUID
    var kind: LiveFeedEventKind
    var username: String
    var text: String
    var giftIcon: String
    var giftName: String
    var giftCount: Int
    var deltaBadge: String
    var deltaIsPositive: Bool
    var streakKey: String
    var timestamp: TimeInterval
}

struct ClockRenderSnapshot {
    var remainingMs: Double
    var running: Bool
    var syncedAt: TimeInterval
    var allowNegative: Bool
    var lastEffectKind: String
    var lastEffectDeltaText: String
    var lastEffectAt: TimeInterval
    var floorMs: Double = 60_000
    var giftBadges: [PiPGiftBadge] = []
    var isLiveConnected: Bool = false
    var liveUsername: String = ""
    var viewerCount: Int = 0
    var totalLikes: Int = 0
    var recentFeed: [LiveFeedItem] = []

    static let initial = ClockRenderSnapshot(
        remainingMs: 3_600_000,
        running: false,
        syncedAt: Date().timeIntervalSince1970,
        allowNegative: false,
        lastEffectKind: "",
        lastEffectDeltaText: "",
        lastEffectAt: 0,
        floorMs: 60_000,
        giftBadges: [],
        isLiveConnected: false,
        liveUsername: "",
        viewerCount: 0,
        totalLikes: 0,
        recentFeed: []
    )
}

enum CoinRangeFilter: String, CaseIterable, Identifiable {
    case all = "Tất cả"
    case one = "1 xu"
    case r2_50 = "2–50 xu"
    case r51_500 = "51–500 xu"
    case r501_5000 = "501–5K xu"
    case r5001plus = "5K+ xu"

    var id: String { rawValue }

    func matches(_ coins: Int) -> Bool {
        switch self {
        case .all: return true
        case .one: return coins == 1
        case .r2_50: return coins >= 2 && coins <= 50
        case .r51_500: return coins >= 51 && coins <= 500
        case .r501_5000: return coins >= 501 && coins <= 5000
        case .r5001plus: return coins >= 5001
        }
    }
}

enum TimeFormatting {
    static func formatMs(_ ms: Double) -> String {
        let neg = ms < 0
        let totalSec = neg ? Int(ceil(abs(ms) / 1000.0)) : Int(floor(max(0, ms) / 1000.0))
        let h = totalSec / 3600
        let m = (totalSec % 3600) / 60
        let s = totalSec % 60
        let prefix = neg ? "-" : ""
        return String(format: "%@%02d:%02d:%02d", prefix, h, m, s)
    }

    static func formatSignedSeconds(_ sec: Int) -> String {
        let sign = sec >= 0 ? "+" : "-"
        let absVal = abs(sec)
        let h = absVal / 3600
        let m = (absVal % 3600) / 60
        let s = absVal % 60
        return String(format: "%@%02d:%02d:%02d", sign, h, m, s)
    }

    static func formatCompactRuleDelta(_ sec: Int) -> String {
        let sign = sec >= 0 ? "+" : "-"
        let a = abs(sec)
        if a >= 3600 {
            let h = a / 3600
            let m = (a % 3600) / 60
            let s = a % 60
            if m == 0 && s == 0 {
                return "\(sign)\(h)H"
            } else if s == 0 {
                return "\(sign)\(h)H\(m)P"
            } else {
                return "\(sign)\(h)H\(m)P\(s)S"
            }
        } else if a >= 60 {
            let m = a / 60
            let s = a % 60
            if s == 0 {
                return "\(sign)\(m)P"
            } else {
                return "\(sign)\(m)P\(s)S"
            }
        } else {
            return "\(sign)\(a)S"
        }
    }

    static func formatCount(_ n: Int) -> String {
        let val = max(0, n)
        if val < 10_000 {
            let fmt = NumberFormatter()
            fmt.numberStyle = .decimal
            fmt.groupingSeparator = "."
            return fmt.string(from: NSNumber(value: val)) ?? "\(val)"
        }
        if val < 1_000_000 {
            let s = String(format: "%.1f", Double(val) / 1000.0)
            return (s.hasSuffix(".0") ? String(s.dropLast(2)) : s) + "K"
        }
        let s = String(format: "%.1f", Double(val) / 1_000_000.0)
        return (s.hasSuffix(".0") ? String(s.dropLast(2)) : s) + "M"
    }

    static func normalizeViText(_ text: String) -> String {
        text.replacingOccurrences(of: "đ", with: "d")
            .replacingOccurrences(of: "Đ", with: "d")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "vi_VN"))
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let giftSynonyms: [String: [String]] = [
        "hoa hong": ["rose"],
        "rose": ["hoa hong"],
        "meo": ["cat", "kitty", "meow"],
        "con meo": ["cat", "kitty"],
        "cat": ["meo", "con meo"],
        "tim": ["heart", "finger heart", "love"],
        "trai tim": ["heart", "love"],
        "heart": ["tim", "trai tim"],
        "su tu": ["lion"],
        "lion": ["su tu"],
        "gau": ["bear", "teddy"],
        "kem": ["ice cream"],
        "corgi": ["corgi"]
    ]
}
