import Foundation

struct WorkspaceState: Codable {
    var key: String?
    var serverNow: Double?
    var timer: TimerState
    var tiktok: TikTokState
    var rules: [GiftRule]
    var interactions: InteractionsConfig
    var hls: HLSState?
}

struct HLSState: Codable {
    var active: Bool
    var m3u8Url: String
    var playerUrl: String
}

struct TimerState: Codable {
    var remainingMs: Double
    var running: Bool
    var syncedAt: Double
    var allowNegative: Bool
    var defaultSeconds: Double
    var lastEffect: TimerEffect?
}

struct TimerEffect: Codable, Equatable {
    var kind: String
    var deltaText: String
    var at: Double
    var label: String?
}

struct TikTokState: Codable {
    var status: String
    var username: String
    var roomId: String
    var viewerCount: Int
    var error: String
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
    var url: String
    var durationMs: Double?
    var isCustom: Bool?
}

struct AudioEnqueuePayload: Codable {
    var soundId: String?
    var url: String
    var count: Int
}

struct ActivateResponse: Codable {
    var ok: Bool
    var key: String?
    var activatedAt: Double?
    var error: String?
}

struct VerifyResponse: Codable {
    var ok: Bool
    var key: String?
    var deviceId: String?
    var error: String?
}

struct GiftsResponse: Codable {
    var ok: Bool
    var count: Int?
    var gifts: [GiftItem]?
    var error: String?
}

struct SoundsResponse: Codable {
    var ok: Bool
    var sounds: [SoundItem]?
    var error: String?
}

struct UploadSoundResponse: Codable {
    var ok: Bool
    var sound: SoundItem?
    var sounds: [SoundItem]?
    var error: String?
}

struct RulesResponse: Codable {
    var ok: Bool
    var rules: [GiftRule]?
    var error: String?
}

struct InteractionsResponse: Codable {
    var ok: Bool
    var interactions: InteractionsConfig?
    var error: String?
}

struct TimerControlResponse: Codable {
    var ok: Bool
    var state: WorkspaceState?
    var error: String?
}

struct ConnectResponse: Codable {
    var ok: Bool
    var tiktok: TikTokState?
    var error: String?
}

struct APIErrorEnvelope: Codable {
    var ok: Bool?
    var authError: Bool?
    var error: String?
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
    var sounds: [SoundItem]?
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

    static let initial = ClockRenderSnapshot(
        remainingMs: 3_600_000,
        running: false,
        syncedAt: Date().timeIntervalSince1970,
        allowNegative: false,
        lastEffectKind: "",
        lastEffectDeltaText: "",
        lastEffectAt: 0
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

    static func normalizeViText(_ text: String) -> String {
        let lowered = text
            .replacingOccurrences(of: "đ", with: "d")
            .replacingOccurrences(of: "Đ", with: "d")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "vi_VN"))
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return lowered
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
