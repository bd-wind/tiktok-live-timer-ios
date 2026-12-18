import Foundation

@MainActor
final class WindXEventEngine {
    struct TriggerAction {
        var deltaSeconds: Int
        var soundId: String
        var repeatTimes: Int
        var kindLabel: String
    }

    private var sessionConnectedAtMs: Double = 0
    private var giftStreaks: [String: Int] = [:]
    private var giftStreakTimers: [String: DispatchWorkItem] = [:]
    private var endedGiftStreaks: [String: (count: Int, atMs: Double)] = [:]
    private var sessionUserLikeCounts: [String: Int] = [:]
    private var liveFollowedUsers: Set<String> = []
    private var recentFollowTs: [String: Double] = [:]
    private var recentShareTs: [String: Double] = [:]
    private var pendingShareTimers: [UUID: DispatchWorkItem] = [:]

    func resetSession(connectedAtMs: Double) {
        sessionConnectedAtMs = connectedAtMs
        giftStreaks.removeAll()
        for (_, item) in giftStreakTimers {
            item.cancel()
        }
        giftStreakTimers.removeAll()
        endedGiftStreaks.removeAll()
        sessionUserLikeCounts.removeAll()
        liveFollowedUsers.removeAll()
        recentFollowTs.removeAll()
        recentShareTs.removeAll()
        for (_, item) in pendingShareTimers {
            item.cancel()
        }
        pendingShareTimers.removeAll()
        FIFOAudioPlayer.shared.clearQueue()
    }

    func normalizeVnStr(_ s: String) -> String {
        s.replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "đ", with: "d")
            .replacingOccurrences(of: "Đ", with: "d")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "vi_VN"))
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func normalizedUniqueId(from user: ProtoUser?) -> String {
        guard let u = user else { return "anonymous_user" }
        if !u.displayId.isEmpty { return u.displayId }
        if !u.id.isEmpty && u.id != "0" { return u.id }
        if !u.secUid.isEmpty { return u.secUid }
        if !u.nickname.isEmpty { return u.nickname }
        return "anonymous_user"
    }

    private func isStaleEvent(common: ProtoCommonData?) -> Bool {
        guard sessionConnectedAtMs > 0, let common = common, common.createTime > 0 else {
            return false
        }
        var ts = Double(common.createTime)
        if ts < 1_000_000_000_000 {
            ts *= 1000.0
        }
        return ts < (sessionConnectedAtMs - 1000.0)
    }

    private func findGiftRule(rules: [GiftRule], giftId: Int, resolvedName: String, rawName: String) -> GiftRule? {
        if giftId > 0, let byId = rules.first(where: { $0.giftId == giftId }) {
            return byId
        }
        let normEvt = normalizeVnStr(resolvedName)
        let normRaw = normalizeVnStr(rawName)
        let normEvtFlat = normEvt.replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
        let normRawFlat = normRaw.replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)

        for r in rules {
            let normAct = normalizeVnStr(r.giftName)
            if normAct.isEmpty { continue }
            let normActFlat = normAct.replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
            if !normEvt.isEmpty && (normAct == normEvt || normActFlat == normEvtFlat) {
                return r
            }
            if !normRaw.isEmpty && (normAct == normRaw || normActFlat == normRawFlat) {
                return r
            }
        }
        return nil
    }

    func processGift(
        event: ProtoGiftEvent,
        isSimulated: Bool,
        isTimerRunning: Bool,
        rules: [GiftRule],
        catalog: [GiftItem]
    ) -> TriggerAction? {
        if !isSimulated && isStaleEvent(common: event.common) {
            return nil
        }

        let uid = normalizedUniqueId(from: event.user)
        let giftIdNum = event.giftId > 0 ? event.giftId : (event.gift?.id ?? 0)
        let catalogGift = catalog.first(where: { $0.id == giftIdNum })

        let rawName = (event.gift?.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = (catalogGift?.name ?? (rawName.isEmpty ? (event.gift?.describe ?? "Gift \(giftIdNum)") : rawName))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let giftType = event.gift?.type ?? catalogGift?.type ?? 0
        let isComboGift = (giftType == 1) || (event.gift?.combo == true) || (catalogGift?.combo == true)
        let hasValidGroup = !event.groupId.isEmpty && event.groupId != "0"
        let isRepeatEnd = event.repeatEnd != 0
        let currentCount = max(1, event.repeatCount)
        let nowMs = Date().timeIntervalSince1970 * 1000.0

        // Dọn endedGiftStreaks cũ hơn 15s
        endedGiftStreaks = endedGiftStreaks.filter { nowMs - $0.value.atMs <= 15_000 }

        var newRepeats = 1
        if isComboGift && hasValidGroup {
            let streakKey = "\(uid)_\(event.groupId)"

            if isRepeatEnd, let ended = endedGiftStreaks[streakKey], ended.count >= currentCount {
                return nil
            }
            if !isRepeatEnd {
                endedGiftStreaks.removeValue(forKey: streakKey)
            }

            let lastCount = giftStreaks[streakKey] ?? 0
            let delta = currentCount - lastCount
            if delta <= 0 {
                if isRepeatEnd {
                    giftStreaks.removeValue(forKey: streakKey)
                    giftStreakTimers[streakKey]?.cancel()
                    giftStreakTimers.removeValue(forKey: streakKey)
                    endedGiftStreaks[streakKey] = (max(lastCount, currentCount), nowMs)
                }
                return nil
            }

            newRepeats = delta
            giftStreaks[streakKey] = currentCount

            if isRepeatEnd {
                giftStreaks.removeValue(forKey: streakKey)
                giftStreakTimers[streakKey]?.cancel()
                giftStreakTimers.removeValue(forKey: streakKey)
                endedGiftStreaks[streakKey] = (currentCount, nowMs)
            } else {
                giftStreakTimers[streakKey]?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    self?.giftStreaks.removeValue(forKey: streakKey)
                    self?.giftStreakTimers.removeValue(forKey: streakKey)
                }
                giftStreakTimers[streakKey] = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 60.0, execute: work)
            }
        } else {
            newRepeats = currentCount
        }

        if !isSimulated && !isTimerRunning {
            return nil
        }

        guard let rule = findGiftRule(rules: rules, giftId: giftIdNum, resolvedName: resolvedName, rawName: rawName) else {
            return nil
        }

        return TriggerAction(
            deltaSeconds: rule.deltaSeconds * newRepeats,
            soundId: rule.soundId,
            repeatTimes: newRepeats,
            kindLabel: "\(rule.giftName) x\(newRepeats)"
        )
    }

    func processLike(
        event: ProtoLikeEvent,
        isSimulated: Bool,
        isTimerRunning: Bool,
        config: LikeConfig
    ) -> TriggerAction? {
        if !isSimulated && (!isTimerRunning || !config.enabled || isStaleEvent(common: event.common)) {
            return nil
        }

        let userKey = normalizedUniqueId(from: event.user).lowercased()
        let burst = max(1, event.count)
        let milestone = max(1, config.milestone)

        let current = (sessionUserLikeCounts[userKey] ?? 0) + burst
        if current >= milestone {
            let triggers = current / milestone
            sessionUserLikeCounts[userKey] = current % milestone
            return TriggerAction(
                deltaSeconds: config.deltaSeconds * triggers,
                soundId: config.soundId,
                repeatTimes: triggers,
                kindLabel: "Tap Tim x\(triggers)"
            )
        } else {
            sessionUserLikeCounts[userKey] = current
            return nil
        }
    }

    func processSocial(
        event: ProtoSocialEvent,
        isSimulated: Bool,
        isTimerRunning: Bool,
        followCfg: FollowConfig,
        shareCfg: ShareConfig,
        onShareTriggered: @escaping (TriggerAction) -> Void
    ) -> TriggerAction? {
        let key = (event.common?.displayText?.key ?? "").lowercased()
        let pattern = (event.common?.displayText?.defaultPattern ?? "").lowercased()

        if key.contains("follow") || pattern.contains("follow") || pattern.contains("theo dõi") || event.followType > 0 || event.action == 1 {
            return processFollow(user: event.user, common: event.common, isSimulated: isSimulated, isTimerRunning: isTimerRunning, config: followCfg)
        } else if key.contains("share") || pattern.contains("share") || pattern.contains("chia sẻ") || event.action == 3 || event.shareType > 0 {
            scheduleShare(user: event.user, common: event.common, isSimulated: isSimulated, isTimerRunning: isTimerRunning, config: shareCfg, onTriggered: onShareTriggered)
        }
        return nil
    }

    func processFollow(
        user: ProtoUser?,
        common: ProtoCommonData?,
        isSimulated: Bool,
        isTimerRunning: Bool,
        config: FollowConfig
    ) -> TriggerAction? {
        if !isSimulated && (!isTimerRunning || !config.enabled || isStaleEvent(common: common)) {
            return nil
        }

        let uid = normalizedUniqueId(from: user).lowercased()
        guard !uid.isEmpty else { return nil }

        let nowMs = Date().timeIntervalSince1970 * 1000.0
        if let lastAt = recentFollowTs[uid], (nowMs - lastAt) < 1500.0 {
            return nil
        }
        recentFollowTs[uid] = nowMs

        if config.oncePerSession {
            let fKey = "follow_\(uid)"
            if liveFollowedUsers.contains(fKey) {
                return nil
            }
            liveFollowedUsers.insert(fKey)
        }

        return TriggerAction(
            deltaSeconds: config.deltaSeconds,
            soundId: config.soundId,
            repeatTimes: 1,
            kindLabel: "Follow"
        )
    }

    func scheduleShare(
        user: ProtoUser?,
        common: ProtoCommonData?,
        isSimulated: Bool,
        isTimerRunning: Bool,
        config: ShareConfig,
        onTriggered: @escaping (TriggerAction) -> Void
    ) {
        if !isSimulated && (!isTimerRunning || !config.enabled || isStaleEvent(common: common)) {
            return
        }

        let uid = normalizedUniqueId(from: user).lowercased()
        let nowMs = Date().timeIntervalSince1970 * 1000.0
        if let lastAt = recentShareTs[uid], (nowMs - lastAt) < 1500.0 {
            return
        }
        recentShareTs[uid] = nowMs

        let action = TriggerAction(
            deltaSeconds: config.deltaSeconds,
            soundId: config.soundId,
            repeatTimes: 1,
            kindLabel: "Share"
        )

        let delaySec = max(0, config.delaySeconds)
        if delaySec > 0 {
            let token = UUID()
            let item = DispatchWorkItem { [weak self] in
                self?.pendingShareTimers.removeValue(forKey: token)
                onTriggered(action)
            }
            pendingShareTimers[token] = item
            DispatchQueue.main.asyncAfter(deadline: .now() + delaySec, execute: item)
        } else {
            onTriggered(action)
        }
    }
}
