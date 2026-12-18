import SwiftUI
import UniformTypeIdentifiers

private enum SettingsTab: String, CaseIterable, Identifiable {
    case gifts = "Quà tặng"
    case like = "Tap Tim"
    case follow = "Follow"
    case share = "Share"

    var id: String { rawValue }
}

private enum AudioUploadTarget {
    case giftRule
    case like
    case follow
    case share
}

struct GiftIconImage: View {
    @ObservedObject var vm: AppViewModel
    let rawIcon: String
    let size: CGFloat

    @State private var useProxyFallback = false

    var body: some View {
        Group {
            if let url = vm.giftImageURL(for: rawIcon, useProxy: useProxyFallback) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let img):
                        img.resizable().scaledToFit()
                    case .failure:
                        if !useProxyFallback {
                            Color.clear
                                .onAppear { useProxyFallback = true }
                        } else {
                            Image(systemName: "gift.fill")
                                .foregroundColor(.pink)
                        }
                    default:
                        ProgressView().scaleEffect(0.65)
                    }
                }
                .id(url)
            } else {
                Image(systemName: "gift.fill")
                    .foregroundColor(.pink)
            }
        }
        .frame(width: size, height: size)
    }
}

struct SettingsSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var vm: AppViewModel

    @State private var activeTab: SettingsTab = .gifts
    @State private var searchText = ""
    @State private var coinFilter: CoinRangeFilter = .all
    @State private var visibleLimit = 90
    @State private var selectedGift: GiftItem?

    // Gift rule draft
    @State private var ruleOp = 1
    @State private var ruleH = "1"
    @State private var ruleM = "0"
    @State private var ruleS = "0"
    @State private var ruleSoundId = ""

    // Like draft
    @State private var likeEnabled = false
    @State private var likeMilestone = "5"
    @State private var likeOp = 1
    @State private var likeH = "0"
    @State private var likeM = "1"
    @State private var likeS = "0"
    @State private var likeSoundId = ""

    // Follow draft
    @State private var followEnabled = false
    @State private var followOnce = true
    @State private var followOp = 1
    @State private var followH = "0"
    @State private var followM = "1"
    @State private var followS = "0"
    @State private var followSoundId = ""

    // Share draft
    @State private var shareEnabled = false
    @State private var shareDelay = "0"
    @State private var shareOp = 1
    @State private var shareH = "0"
    @State private var shareM = "1"
    @State private var shareS = "0"
    @State private var shareSoundId = ""

    // File importer
    @State private var showAudioPicker = false
    @State private var uploadTarget: AudioUploadTarget = .giftRule

    private var filteredGifts: [GiftItem] {
        let q = TimeFormatting.normalizeViText(searchText)
        let terms = q.isEmpty ? [] : ([q] + (TimeFormatting.giftSynonyms[q] ?? []))

        return vm.allGifts.filter { gift in
            guard coinFilter.matches(gift.diamondCount) else { return false }
            if q.isEmpty { return true }
            let nameNorm = TimeFormatting.normalizeViText(gift.name)
            let idStr = String(gift.id)
            return terms.contains { nameNorm.contains($0) || idStr == $0 }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Mục", selection: $activeTab) {
                    ForEach(SettingsTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                Divider().background(Color.white.opacity(0.1))

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        switch activeTab {
                        case .gifts:
                            giftsTabContent
                        case .like:
                            likeTabContent
                        case .follow:
                            followTabContent
                        case .share:
                            shareTabContent
                        }
                    }
                    .padding(14)
                }
            }
            .background(Color(red: 13.0/255.0, green: 15.0/255.0, blue: 20.0/255.0).ignoresSafeArea())
            .navigationTitle("Set Quà & Sự kiện")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            syncInteractionDrafts()
        }
        .fileImporter(
            isPresented: $showAudioPicker,
            allowedContentTypes: [.audio],
            allowsMultipleSelection: false
        ) { result in
            handleAudioFilePicked(result)
        }
    }

    // MARK: - Tab 1: Quà tặng
    private var giftsTabContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                TextField("Tìm quà (hoa hồng, rose, mèo, cat)...", text: $searchText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color(red: 22.0/255.0, green: 25.0/255.0, blue: 34.0/255.0))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                Button("Tải lại") {
                    Task { await vm.loadGifts(forceRefresh: true) }
                }
                .font(.caption.weight(.bold))
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .background(Color.white.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(CoinRangeFilter.allCases) { range in
                        Button {
                            coinFilter = range
                            visibleLimit = 90
                        } label: {
                            Text(range.rawValue)
                                .font(.caption.weight(.bold))
                                .foregroundColor(coinFilter == range ? .black : .white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(coinFilter == range ? Color(red: 37.0/255.0, green: 244.0/255.0, blue: 238.0/255.0) : Color.white.opacity(0.1))
                                .clipShape(RoundedRectangle(cornerRadius: 99, style: .continuous))
                        }
                    }
                }
            }

            let list = filteredGifts
            let shown = Array(list.prefix(visibleLimit))

            HStack {
                Text("Hiển thị \(shown.count) / \(list.count) quà (Tổng API: \(vm.allGifts.count))")
                    .font(.caption)
                    .foregroundColor(Color.white.opacity(0.6))
                Spacer()
                if shown.count < list.count {
                    Button("Hiện tất cả") {
                        visibleLimit = list.count
                    }
                    .font(.caption.weight(.bold))
                    .foregroundColor(Color(red: 37.0/255.0, green: 244.0/255.0, blue: 238.0/255.0))
                }
            }

            if vm.isLoadingGifts && vm.allGifts.isEmpty {
                HStack {
                    Spacer()
                    ProgressView().tint(.white)
                    Text("Đang tải toàn bộ quà TikTok...")
                        .font(.footnote)
                        .foregroundColor(.gray)
                    Spacer()
                }
                .padding(.vertical, 24)
            } else if !vm.giftsError.isEmpty && vm.allGifts.isEmpty {
                Text("Lỗi tải quà: \(vm.giftsError)")
                    .font(.footnote)
                    .foregroundColor(.pink)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], spacing: 8) {
                    ForEach(shown) { gift in
                        let isSel = selectedGift?.id == gift.id
                        Button {
                            selectGift(gift)
                        } label: {
                            VStack(spacing: 5) {
                                GiftIconImage(vm: vm, rawIcon: gift.icon, size: 42)
                                Text(gift.name)
                                    .font(.caption2.weight(.bold))
                                    .foregroundColor(.white)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.center)
                                Text("\(gift.diamondCount) xu")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundColor(Color.yellow)
                            }
                            .frame(maxWidth: .infinity, minHeight: 96)
                            .padding(6)
                            .background(Color(red: 22.0/255.0, green: 25.0/255.0, blue: 34.0/255.0))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(isSel ? Color(red: 37.0/255.0, green: 244.0/255.0, blue: 238.0/255.0) : Color.white.opacity(0.08), lineWidth: isSel ? 2 : 1)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                }
            }

            if let gift = selectedGift {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        GiftIconImage(vm: vm, rawIcon: gift.icon, size: 38)
                        Text("\(gift.name) (\(gift.diamondCount) xu)")
                            .font(.subheadline.weight(.heavy))
                            .foregroundColor(.white)
                    }

                    opSelectorRow(op: $ruleOp)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            presetChip(title: "1 giờ", h: "1", m: "0", s: "0")
                            presetChip(title: "30 phút", h: "0", m: "30", s: "0")
                            presetChip(title: "10 phút", h: "0", m: "10", s: "0")
                            presetChip(title: "5 phút", h: "0", m: "5", s: "0")
                            presetChip(title: "1 phút", h: "0", m: "1", s: "0")
                        }
                    }

                    hmsRow(h: $ruleH, m: $ruleM, s: $ruleS)

                    soundPickerBox(label: "Âm thanh khi nhận quà", selectedId: $ruleSoundId, target: .giftRule)

                    Button {
                        let sec = computeSeconds(h: ruleH, m: ruleM, s: ruleS, op: ruleOp)
                        guard sec != 0 else {
                            vm.showToast("Thời gian phải lớn hơn 0 giây")
                            return
                        }
                        let rule = GiftRule(
                            giftId: gift.id,
                            giftName: gift.name,
                            giftIcon: gift.icon,
                            diamondCount: gift.diamondCount,
                            deltaSeconds: sec,
                            soundId: ruleSoundId
                        )
                        Task { await vm.saveGiftRule(rule) }
                    } label: {
                        Text("Lưu quy tắc quà này")
                            .font(.subheadline.weight(.heavy))
                            .foregroundColor(.black)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.yellow)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
                .padding(14)
                .background(Color(red: 22.0/255.0, green: 25.0/255.0, blue: 34.0/255.0))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color(red: 37.0/255.0, green: 244.0/255.0, blue: 238.0/255.0).opacity(0.45), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }

            // Danh sách quy tắc đã cài
            VStack(alignment: .leading, spacing: 8) {
                Text("Quy tắc quà đã cài (\(vm.rules.count))")
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(.white)

                if vm.rules.isEmpty {
                    Text("Chưa có quy tắc nào.")
                        .font(.footnote)
                        .foregroundColor(.gray)
                } else {
                    ForEach(vm.rules) { r in
                        HStack(spacing: 10) {
                            GiftIconImage(vm: vm, rawIcon: r.giftIcon, size: 34)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(r.giftName) (\(r.diamondCount) xu)")
                                    .font(.caption.weight(.bold))
                                    .foregroundColor(.white)
                                Text(TimeFormatting.formatSignedSeconds(r.deltaSeconds))
                                    .font(.caption.monospaced().weight(.heavy))
                                    .foregroundColor(r.deltaSeconds >= 0 ? Color(red: 37.0/255.0, green: 244.0/255.0, blue: 238.0/255.0) : .pink)
                                if !r.soundId.isEmpty {
                                    let sName = vm.sounds.first(where: { $0.id == r.soundId })?.name ?? r.soundId
                                    Text("♪ \(sName)")
                                        .font(.caption2)
                                        .foregroundColor(.gray)
                                }
                            }
                            Spacer()
                            Button("Test") {
                                Task { await vm.sendTestEvent(type: "gift", giftId: r.giftId, count: 1) }
                            }
                            .font(.caption.weight(.bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                            Button("Xóa") {
                                Task { await vm.deleteGiftRule(giftId: r.giftId) }
                            }
                            .font(.caption.weight(.bold))
                            .foregroundColor(.pink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.pink.opacity(0.16))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .padding(10)
                        .background(Color(red: 22.0/255.0, green: 25.0/255.0, blue: 34.0/255.0))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
            }
        }
    }

    // MARK: - Tab 2: Tap Tim
    private var likeTabContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle("Bật cộng/trừ giờ khi có người Tap Tim", isOn: $likeEnabled)
                .tint(Color(red: 37.0/255.0, green: 244.0/255.0, blue: 238.0/255.0))

            VStack(alignment: .leading, spacing: 6) {
                Text("Mỗi bao nhiêu tim của cùng 1 người thì kích hoạt 1 lần?")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.gray)
                TextField("5", text: $likeMilestone)
                    .keyboardType(.numberPad)
                    .foregroundColor(.white)
                    .padding(10)
                    .background(Color(red: 22.0/255.0, green: 25.0/255.0, blue: 34.0/255.0))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            opSelectorRow(op: $likeOp)
            hmsRow(h: $likeH, m: $likeM, s: $likeS)
            soundPickerBox(label: "Âm thanh Tap Tim", selectedId: $likeSoundId, target: .like)

            HStack(spacing: 10) {
                Button {
                    let cfg = LikeConfig(
                        enabled: likeEnabled,
                        milestone: max(1, Int(likeMilestone) ?? 5),
                        deltaSeconds: max(1, abs(computeSeconds(h: likeH, m: likeM, s: likeS, op: 1))) * likeOp,
                        soundId: likeSoundId
                    )
                    Task { await vm.saveLikeConfig(cfg) }
                } label: {
                    Text("Lưu Tap Tim")
                        .font(.subheadline.weight(.heavy))
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.yellow)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                Button {
                    Task { await vm.sendTestEvent(type: "like", likeCount: 12, toastMsg: "Đã test 12 Tap Tim") }
                } label: {
                    Text("Test (12 tim)")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.white.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
        }
    }

    // MARK: - Tab 3: Follow
    private var followTabContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle("Bật cộng/trừ giờ khi có người Follow", isOn: $followEnabled)
                .tint(Color(red: 37.0/255.0, green: 244.0/255.0, blue: 238.0/255.0))

            Toggle("Chỉ tính 1 lần / tài khoản trong phiên LIVE (chống spam)", isOn: $followOnce)
                .tint(Color(red: 37.0/255.0, green: 244.0/255.0, blue: 238.0/255.0))

            opSelectorRow(op: $followOp)
            hmsRow(h: $followH, m: $followM, s: $followS)
            soundPickerBox(label: "Âm thanh Follow", selectedId: $followSoundId, target: .follow)

            HStack(spacing: 10) {
                Button {
                    let cfg = FollowConfig(
                        enabled: followEnabled,
                        deltaSeconds: max(1, abs(computeSeconds(h: followH, m: followM, s: followS, op: 1))) * followOp,
                        soundId: followSoundId,
                        oncePerSession: followOnce
                    )
                    Task { await vm.saveFollowConfig(cfg) }
                } label: {
                    Text("Lưu Follow")
                        .font(.subheadline.weight(.heavy))
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.yellow)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                Button {
                    Task { await vm.sendTestEvent(type: "follow", toastMsg: "Đã test Follow") }
                } label: {
                    Text("Test Follow")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.white.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
        }
    }

    // MARK: - Tab 4: Share
    private var shareTabContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle("Bật cộng/trừ giờ khi có người Share", isOn: $shareEnabled)
                .tint(Color(red: 37.0/255.0, green: 244.0/255.0, blue: 238.0/255.0))

            VStack(alignment: .leading, spacing: 6) {
                Text("Độ trễ trước khi kích hoạt (giây, để 0 là nổ ngay)")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.gray)
                TextField("0", text: $shareDelay)
                    .keyboardType(.decimalPad)
                    .foregroundColor(.white)
                    .padding(10)
                    .background(Color(red: 22.0/255.0, green: 25.0/255.0, blue: 34.0/255.0))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            opSelectorRow(op: $shareOp)
            hmsRow(h: $shareH, m: $shareM, s: $shareS)
            soundPickerBox(label: "Âm thanh Share", selectedId: $shareSoundId, target: .share)

            HStack(spacing: 10) {
                Button {
                    let cfg = ShareConfig(
                        enabled: shareEnabled,
                        deltaSeconds: max(1, abs(computeSeconds(h: shareH, m: shareM, s: shareS, op: 1))) * shareOp,
                        soundId: shareSoundId,
                        delaySeconds: max(0, Double(shareDelay) ?? 0)
                    )
                    Task { await vm.saveShareConfig(cfg) }
                } label: {
                    Text("Lưu Share")
                        .font(.subheadline.weight(.heavy))
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.yellow)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                Button {
                    Task { await vm.sendTestEvent(type: "share", toastMsg: "Đã test Share") }
                } label: {
                    Text("Test Share")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.white.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
        }
    }

    // MARK: - Helpers
    private func opSelectorRow(op: Binding<Int>) -> some View {
        HStack(spacing: 8) {
            Button {
                op.wrappedValue = 1
            } label: {
                Text("+ Cộng giờ")
                    .font(.caption.weight(.heavy))
                    .foregroundColor(op.wrappedValue >= 0 ? .black : .white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(op.wrappedValue >= 0 ? Color(red: 37.0/255.0, green: 244.0/255.0, blue: 238.0/255.0) : Color.white.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            Button {
                op.wrappedValue = -1
            } label: {
                Text("- Trừ giờ")
                    .font(.caption.weight(.heavy))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(op.wrappedValue < 0 ? Color(red: 254.0/255.0, green: 44.0/255.0, blue: 85.0/255.0) : Color.white.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private func presetChip(title: String, h: String, m: String, s: String) -> some View {
        Button {
            ruleH = h
            ruleM = m
            ruleS = s
        } label: {
            Text(title)
                .font(.caption.weight(.bold))
                .foregroundColor(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private func hmsRow(h: Binding<String>, m: Binding<String>, s: Binding<String>) -> some View {
        HStack(spacing: 8) {
            hmsBox(label: "Giờ", value: h)
            hmsBox(label: "Phút", value: m)
            hmsBox(label: "Giây", value: s)
        }
    }

    private func hmsBox(label: String, value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundColor(.gray)
            TextField("0", text: value)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.center)
                .font(.subheadline.monospacedDigit().weight(.bold))
                .foregroundColor(.white)
                .padding(.vertical, 8)
                .background(Color(red: 11.0/255.0, green: 13.0/255.0, blue: 20.0/255.0))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .frame(maxWidth: .infinity)
    }

    private func soundPickerBox(label: String, selectedId: Binding<String>, target: AudioUploadTarget) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundColor(.gray)

            HStack(spacing: 8) {
                Picker("Âm thanh", selection: selectedId) {
                    Text("Không âm thanh").tag("")
                    ForEach(vm.sounds) { snd in
                        Text(snd.name).tag(snd.id)
                    }
                }
                .pickerStyle(.menu)
                .tint(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color(red: 11.0/255.0, green: 13.0/255.0, blue: 20.0/255.0))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                Button("Nghe") {
                    Task { await vm.previewSound(soundId: selectedId.wrappedValue) }
                }
                .font(.caption.weight(.bold))
                .foregroundColor(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
                .background(Color.white.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                Button("Tải lên") {
                    uploadTarget = target
                    showAudioPicker = true
                }
                .font(.caption.weight(.bold))
                .foregroundColor(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
                .background(Color.white.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private func selectGift(_ gift: GiftItem) {
        selectedGift = gift
        if let existing = vm.rules.first(where: { $0.giftId == gift.id }) {
            ruleOp = existing.deltaSeconds >= 0 ? 1 : -1
            let absVal = abs(existing.deltaSeconds)
            ruleH = String(absVal / 3600)
            ruleM = String((absVal % 3600) / 60)
            ruleS = String(absVal % 60)
            ruleSoundId = existing.soundId
        }
    }

    private func syncInteractionDrafts() {
        let l = vm.interactions.like
        likeEnabled = l.enabled
        likeMilestone = String(max(1, l.milestone))
        likeOp = l.deltaSeconds >= 0 ? 1 : -1
        let lAbs = abs(l.deltaSeconds)
        likeH = String(lAbs / 3600)
        likeM = String((lAbs % 3600) / 60)
        likeS = String(lAbs % 60)
        likeSoundId = l.soundId

        let f = vm.interactions.follow
        followEnabled = f.enabled
        followOnce = f.oncePerSession
        followOp = f.deltaSeconds >= 0 ? 1 : -1
        let fAbs = abs(f.deltaSeconds)
        followH = String(fAbs / 3600)
        followM = String((fAbs % 3600) / 60)
        followS = String(fAbs % 60)
        followSoundId = f.soundId

        let s = vm.interactions.share
        shareEnabled = s.enabled
        shareDelay = String(Int(s.delaySeconds))
        shareOp = s.deltaSeconds >= 0 ? 1 : -1
        let sAbs = abs(s.deltaSeconds)
        shareH = String(sAbs / 3600)
        shareM = String((sAbs % 3600) / 60)
        shareS = String(sAbs % 60)
        shareSoundId = s.soundId
    }

    private func computeSeconds(h: String, m: String, s: String, op: Int) -> Int {
        let hVal = max(0, Int(h) ?? 0)
        let mVal = max(0, Int(m) ?? 0)
        let sVal = max(0, Int(s) ?? 0)
        return (hVal * 3600 + mVal * 60 + sVal) * (op >= 0 ? 1 : -1)
    }

    private func handleAudioFilePicked(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let fileURL = urls.first else {
            return
        }
        Task {
            let accessed = fileURL.startAccessingSecurityScopedResource()
            defer {
                if accessed { fileURL.stopAccessingSecurityScopedResource() }
            }
            guard let data = try? Data(contentsOf: fileURL) else {
                vm.showToast("Không đọc được file âm thanh đã chọn")
                return
            }
            if let uploaded = await vm.uploadAudioFile(fileName: fileURL.lastPathComponent, data: data) {
                switch uploadTarget {
                case .giftRule: ruleSoundId = uploaded.id
                case .like: likeSoundId = uploaded.id
                case .follow: followSoundId = uploaded.id
                case .share: shareSoundId = uploaded.id
                }
            }
        }
    }
}
