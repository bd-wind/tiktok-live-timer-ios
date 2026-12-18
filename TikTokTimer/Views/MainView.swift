import SwiftUI

struct MainView: View {
    @ObservedObject var vm: AppViewModel
    @ObservedObject var pip: PiPClockController
    @ObservedObject private var imageCache = GiftImageCache.shared

    @State private var showSettingsSheet = false
    @State private var showSetTimerSheet = false
    @State private var showAccountSheet = false

    @State private var setHoursStr = "1"
    @State private var setMinutesStr = "0"
    @State private var setSecondsStr = "0"
    @State private var saveAsDefault = true

    @State private var bounceScale: CGFloat = 1.0
    @State private var shakeX: CGFloat = 0
    @State private var isPinnedToBottom = true

    init(vm: AppViewModel) {
        self.vm = vm
        self._pip = ObservedObject(wrappedValue: vm.pipController)
    }

    private var cyan: Color { Color(red: 37.0/255.0, green: 244.0/255.0, blue: 238.0/255.0) }
    private var pink: Color { Color(red: 254.0/255.0, green: 44.0/255.0, blue: 85.0/255.0) }
    private var cardBg: Color { Color(red: 22.0/255.0, green: 25.0/255.0, blue: 34.0/255.0) }
    private var inputBg: Color { Color(red: 11.0/255.0, green: 13.0/255.0, blue: 20.0/255.0) }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                // Top Bar
                HStack(spacing: 10) {
                    Image("BrandLogo")
                        .resizable()
                        .scaledToFill()
                        .frame(width: 32, height: 32)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                    Text("TikTok Timer")
                        .font(.system(size: 18, weight: .heavy))
                        .foregroundColor(.white)

                    Spacer()

                    HStack(spacing: 6) {
                        Circle()
                            .fill(vm.tiktokState.status == "connected" ? Color.green : (vm.tiktokState.status == "connecting" ? Color.orange : Color.gray))
                            .frame(width: 7, height: 7)
                        Text(maskedKeyLabel(vm.activeKey))
                            .font(.caption.monospaced().weight(.bold))
                            .foregroundColor(Color.white.opacity(0.75))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 99, style: .continuous))

                    Button {
                        showAccountSheet = true
                    } label: {
                        Image(systemName: "person.badge.key.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(Color.white.opacity(0.82))
                            .padding(8)
                            .background(Color.white.opacity(0.08))
                            .clipShape(Circle())
                    }
                }
                .padding(.top, 4)

                // Khung Đồng Hồ Thu Gọn + Dàn Quà Đã Setup Cân Đối Phía Trên
                VStack(spacing: 10) {
                    if !vm.rules.isEmpty {
                        setupGiftsHeaderView
                    }

                    ZStack(alignment: .top) {
                        if let eff = vm.activeEffect {
                            Text(eff.deltaText)
                                .font(.system(size: 16, weight: .heavy, design: .monospaced))
                                .foregroundColor(eff.kind == "plus" ? cyan : (eff.kind == "floor60" ? .orange : pink))
                                .offset(y: -2)
                                .transition(.opacity)
                        }

                        Text(vm.clockText)
                            .font(.system(size: 38, weight: .heavy, design: .monospaced))
                            .foregroundColor(clockForegroundColor)
                            .scaleEffect(bounceScale)
                            .offset(x: shakeX)
                            .padding(.top, vm.activeEffect == nil ? 4 : 16)
                            .padding(.bottom, 2)
                    }

                    HStack(spacing: 8) {
                        Button {
                            vm.toggleTimer()
                        } label: {
                            Text(vm.isRunning ? "Tạm dừng" : "Bắt đầu")
                                .font(.subheadline.weight(.heavy))
                                .foregroundColor(vm.isRunning ? .black : .white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(vm.isRunning ? Color.orange : Color(red: 22.0/255.0, green: 163.0/255.0, blue: 74.0/255.0))
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }

                        Button {
                            openSetTimerModal()
                        } label: {
                            Text("Đặt giờ")
                                .font(.subheadline.weight(.bold))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(Color.white.opacity(0.11))
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }

                        Button {
                            vm.resetTimer()
                        } label: {
                            Text("Đặt lại")
                                .font(.subheadline.weight(.bold))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(Color.white.opacity(0.11))
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                }
                .padding(14)
                .background(cardBg)
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(timerBorderColor, lineWidth: vm.activeEffect == nil ? 1 : 2)
                )
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .onChange(of: vm.effectSequence) { _ in
                    runEffectAnimation()
                }

                // Khung Chat / Quà / Follow / Share / Vào Phòng + Thống Kê Mắt Xem & Tym
                liveFeedCardView

                // Khung Kết nối TikTok Live + Mở PiP
                VStack(alignment: .leading, spacing: 11) {
                    Text("Kết nối TikTok Live")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(Color.white.opacity(0.75))

                    HStack(spacing: 8) {
                        Text("@")
                            .font(.headline.weight(.bold))
                            .foregroundColor(Color.white.opacity(0.55))
                        TextField("Nhập ID TikTok (vd: tenkenh)", text: $vm.usernameInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .foregroundColor(.white)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(inputBg)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color.white.opacity(0.12), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    HStack(spacing: 8) {
                        Button {
                            Task { await vm.connectTikTok() }
                        } label: {
                            Text(vm.isConnectingTikTok ? "Đang kết nối..." : (vm.tiktokState.status == "connected" ? "Kết nối lại" : "Kết nối"))
                                .font(.subheadline.weight(.heavy))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(
                                    LinearGradient(colors: [cyan, pink], startPoint: .leading, endPoint: .trailing)
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .disabled(vm.isConnectingTikTok)

                        if vm.tiktokState.status == "connected" || vm.tiktokState.status == "connecting" {
                            Button {
                                vm.disconnectTikTok()
                            } label: {
                                Text("Ngắt")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 11)
                                    .background(Color.white.opacity(0.12))
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                        }
                    }

                    Text(tiktokStatusLabel)
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(tiktokStatusColor)

                    Button {
                        pip.togglePiP()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: pip.isPiPActive ? "pip.exit" : "pip.enter")
                                .font(.headline.weight(.bold))
                            Text(pip.isPiPActive ? "Đóng PiP" : "Mở PiP")
                                .font(.headline.weight(.heavy))
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(
                            LinearGradient(
                                colors: pip.isPiPActive
                                    ? [Color.orange, pink]
                                    : [Color(red: 14.0/255.0, green: 165.0/255.0, blue: 233.0/255.0), cyan],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    Text("PiP: \(pip.pipStatusText)")
                        .font(.caption)
                        .foregroundColor(Color.white.opacity(0.55))
                }
                .padding(14)
                .background(cardBg)
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Color.white.opacity(0.1), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))

                // Mục 2 gọn thành 1 nút duy nhất
                Button {
                    showSettingsSheet = true
                    if vm.allGifts.isEmpty {
                        Task { await vm.loadGifts(forceRefresh: false) }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "gift.fill")
                        Text("Set Quà & Sự kiện")
                            .font(.headline.weight(.heavy))
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(cardBg)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(Color.white.opacity(0.16), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $showSettingsSheet) {
            SettingsSheetView(vm: vm)
        }
        .sheet(isPresented: $showSetTimerSheet) {
            setTimerModalView
        }
        .sheet(isPresented: $showAccountSheet) {
            accountInfoModalView
        }
    }

    // MARK: - Balanced Setup Gifts Above Main Clock
    @ViewBuilder
    private var setupGiftsHeaderView: some View {
        let rows = GiftGridLayout.splitIntoRows(vm.rules)
        let maxCols = max(1, rows.map(\.count).max() ?? 1)
        let usable = max(240.0, UIScreen.main.bounds.width - 64.0)
        let slotWidth = min(66.0, usable / CGFloat(maxCols))
        let iconSize: CGFloat = rows.count == 1 ? 38.0 : (rows.count == 2 ? 32.0 : 28.0)
        let labelSize: CGFloat = rows.count == 1 ? 14.0 : 12.0

        VStack(spacing: 6) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 0) {
                    ForEach(row) { rule in
                        let fallbacks = vm.allGifts.first(where: { $0.id == rule.giftId })?.iconUrls ?? []
                        let badgeText = TimeFormatting.formatCompactRuleDelta(rule.deltaSeconds)
                        VStack(spacing: 2) {
                            CachedGiftIconView(
                                cache: imageCache,
                                url: rule.giftIcon,
                                fallbacks: fallbacks,
                                size: iconSize
                            )
                            Text(badgeText)
                                .font(FontHelper.luckiestGuySwiftUIFont(size: labelSize))
                                .foregroundColor(rule.deltaSeconds >= 0 ? cyan : pink)
                                .shadow(color: .black, radius: 0, x: 1, y: 1)
                                .shadow(color: .black, radius: 1, x: -1, y: -1)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        }
                        .frame(width: slotWidth)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Live Chat, Events & Stats Box
    private var liveFeedCardView: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(vm.tiktokState.status == "connected" ? Color.green : (vm.tiktokState.status == "connecting" ? Color.orange : Color.gray))
                    .frame(width: 8, height: 8)

                Text(vm.tiktokState.username.isEmpty ? "Luồng LIVE" : "LIVE @\(vm.tiktokState.username)")
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer()

                HStack(spacing: 4) {
                    Image(systemName: "eye.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(cyan)
                    Text(TimeFormatting.formatCount(vm.tiktokState.viewerCount))
                        .font(.caption.monospacedDigit().weight(.heavy))
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.09))
                .clipShape(RoundedRectangle(cornerRadius: 99, style: .continuous))

                HStack(spacing: 4) {
                    Image(systemName: "heart.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(pink)
                    Text(TimeFormatting.formatCount(vm.tiktokState.totalLikes))
                        .font(.caption.monospacedDigit().weight(.heavy))
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.09))
                .clipShape(RoundedRectangle(cornerRadius: 99, style: .continuous))
            }

            ScrollViewReader { proxy in
                ZStack(alignment: .bottomTrailing) {
                    ScrollView(.vertical, showsIndicators: true) {
                        if vm.liveFeed.isEmpty {
                            VStack(spacing: 6) {
                                Image(systemName: "bubble.left.and.bubble.right")
                                    .font(.title3)
                                    .foregroundColor(Color.white.opacity(0.28))
                                Text(vm.tiktokState.status == "connected"
                                     ? "Đang chờ bình luận, quà tặng, người vào phòng..."
                                     : "Kết nối TikTok Live để xem chat, quà tặng và thống kê")
                                    .font(.caption)
                                    .foregroundColor(Color.white.opacity(0.45))
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 70)
                            .padding(.horizontal, 16)
                        } else {
                            LazyVStack(alignment: .leading, spacing: 6) {
                                ForEach(vm.liveFeed) { item in
                                    liveFeedRow(item)
                                }
                                Color.clear
                                    .frame(height: 1)
                                    .id("FEED_BOTTOM")
                                    .onAppear { isPinnedToBottom = true }
                                    .onDisappear { isPinnedToBottom = false }
                            }
                            .padding(10)
                        }
                    }
                    .frame(height: 245)
                    .background(inputBg)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Color.white.opacity(0.08), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .onChange(of: vm.liveFeedVersion) { _ in
                        if isPinnedToBottom {
                            withAnimation(.easeOut(duration: 0.15)) {
                                proxy.scrollTo("FEED_BOTTOM", anchor: .bottom)
                            }
                        }
                    }

                    if !isPinnedToBottom && !vm.liveFeed.isEmpty {
                        Button {
                            isPinnedToBottom = true
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo("FEED_BOTTOM", anchor: .bottom)
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.down")
                                Text("Tin mới")
                            }
                            .font(.caption2.weight(.heavy))
                            .foregroundColor(.black)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(cyan)
                            .clipShape(RoundedRectangle(cornerRadius: 99, style: .continuous))
                            .shadow(radius: 4)
                        }
                        .padding(10)
                    }
                }
            }
        }
        .padding(14)
        .background(cardBg)
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.white.opacity(0.1), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    @ViewBuilder
    private func liveFeedRow(_ item: LiveFeedItem) -> some View {
        switch item.kind {
        case .chat:
            (
                Text(item.username + ": ")
                    .font(.caption.weight(.bold))
                    .foregroundColor(cyan)
                +
                Text(item.text)
                    .font(.caption)
                    .foregroundColor(.white)
            )
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)

        case .gift:
            HStack(spacing: 6) {
                CachedGiftIconView(cache: imageCache, url: item.giftIcon, fallbacks: [], size: 22)

                (
                    Text(item.username)
                        .font(.caption.weight(.bold))
                        .foregroundColor(.yellow)
                    +
                    Text(" tặng \(item.giftName)")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.white)
                )
                .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 4)

                Text("x\(item.giftCount)")
                    .font(.caption.monospacedDigit().weight(.heavy))
                    .foregroundColor(.yellow)

                if !item.deltaBadge.isEmpty {
                    Text(item.deltaBadge)
                        .font(FontHelper.luckiestGuySwiftUIFont(size: 12))
                        .foregroundColor(item.deltaIsPositive ? cyan : pink)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.45))
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                LinearGradient(
                    colors: [pink.opacity(0.24), Color.purple.opacity(0.20)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.yellow.opacity(0.28), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

        case .follow:
            HStack(spacing: 5) {
                Image(systemName: "person.badge.plus.fill")
                    .font(.caption2.weight(.bold))
                    .foregroundColor(pink)
                (
                    Text(item.username + " ")
                        .font(.caption.weight(.bold))
                        .foregroundColor(pink)
                    +
                    Text(item.text)
                        .font(.caption)
                        .foregroundColor(Color.white.opacity(0.9))
                )
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)

        case .share:
            HStack(spacing: 5) {
                Image(systemName: "arrowshape.turn.up.right.fill")
                    .font(.caption2.weight(.bold))
                    .foregroundColor(cyan)
                (
                    Text(item.username + " ")
                        .font(.caption.weight(.bold))
                        .foregroundColor(cyan)
                    +
                    Text(item.text)
                        .font(.caption)
                        .foregroundColor(Color.white.opacity(0.9))
                )
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)

        case .member:
            HStack(spacing: 5) {
                Image(systemName: "sparkles")
                    .font(.caption2)
                    .foregroundColor(Color.white.opacity(0.45))
                (
                    Text(item.username + " ")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(Color.white.opacity(0.72))
                    +
                    Text(item.text)
                        .font(.caption)
                        .foregroundColor(Color.white.opacity(0.5))
                )
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
        }
    }

    private var clockForegroundColor: Color {
        guard let eff = vm.activeEffect else { return .white }
        if eff.kind == "plus" { return cyan }
        if eff.kind == "floor60" { return .orange }
        return pink
    }

    private var timerBorderColor: Color {
        guard let eff = vm.activeEffect else { return Color.white.opacity(0.1) }
        if eff.kind == "plus" { return cyan.opacity(0.85) }
        if eff.kind == "floor60" { return Color.orange.opacity(0.85) }
        return pink.opacity(0.85)
    }

    private var tiktokStatusLabel: String {
        switch vm.tiktokState.status {
        case "connected":
            return "Đã kết nối LIVE @\(vm.tiktokState.username) (\(vm.tiktokState.viewerCount) xem)"
        case "connecting":
            return vm.tiktokState.error.isEmpty ? "Đang kết nối @\(vm.tiktokState.username)..." : vm.tiktokState.error
        case "error":
            return vm.tiktokState.error.isEmpty ? "Không kết nối được LIVE" : vm.tiktokState.error
        default:
            return "Chưa kết nối LIVE"
        }
    }

    private var tiktokStatusColor: Color {
        switch vm.tiktokState.status {
        case "connected": return Color(red: 74.0/255.0, green: 222.0/255.0, blue: 128.0/255.0)
        case "connecting": return .orange
        case "error": return Color(red: 1.0, green: 110.0/255.0, blue: 140.0/255.0)
        default: return Color.white.opacity(0.6)
        }
    }

    private func maskedKeyLabel(_ key: String) -> String {
        if key.count <= 4 { return key }
        return "KEY ••••" + String(key.suffix(4))
    }

    private func openSetTimerModal() {
        let total = max(60, Int(vm.defaultSeconds))
        setHoursStr = String(total / 3600)
        setMinutesStr = String((total % 3600) / 60)
        setSecondsStr = String(total % 60)
        showSetTimerSheet = true
    }

    private func runEffectAnimation() {
        guard let eff = vm.activeEffect else { return }
        if eff.kind == "plus" {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.45)) {
                bounceScale = 1.14
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) {
                withAnimation(.easeOut(duration: 0.25)) {
                    bounceScale = 1.0
                }
            }
        } else {
            withAnimation(.easeInOut(duration: 0.08)) {
                shakeX = -9
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                withAnimation(.easeInOut(duration: 0.08)) {
                    shakeX = 9
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                withAnimation(.easeOut(duration: 0.12)) {
                    shakeX = 0
                }
            }
        }
    }

    private var setTimerModalView: some View {
        NavigationStack {
            VStack(spacing: 16) {
                HStack(spacing: 10) {
                    hmsField(title: "Giờ", text: $setHoursStr)
                    hmsField(title: "Phút", text: $setMinutesStr)
                    hmsField(title: "Giây", text: $setSecondsStr)
                }

                Toggle("Lưu làm mặc định khi bấm Đặt lại", isOn: $saveAsDefault)
                    .tint(cyan)
                    .foregroundColor(.white)

                Button {
                    let h = max(0, Int(setHoursStr) ?? 0)
                    let m = max(0, Int(setMinutesStr) ?? 0)
                    let s = max(0, Int(setSecondsStr) ?? 0)
                    let totalSec = max(1, h * 3600 + m * 60 + s)
                    vm.setTimer(seconds: totalSec, saveDefault: saveAsDefault)
                    showSetTimerSheet = false
                } label: {
                    Text("Xác nhận")
                        .font(.headline.weight(.heavy))
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.yellow)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                Spacer()
            }
            .padding(20)
            .background(Color(red: 13.0/255.0, green: 15.0/255.0, blue: 20.0/255.0).ignoresSafeArea())
            .navigationTitle("Đặt thời gian đồng hồ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") { showSetTimerSheet = false }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var accountInfoModalView: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Chế độ chạy:")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.gray)
                    Text("Độc lập 100% trên iPhone (Wi-Fi / 4G, không cần PC/Server)")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(cyan)

                    Text("Key đang kích hoạt:")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.gray)
                        .padding(.top, 6)
                    Text(vm.activeKey)
                        .font(.footnote.monospaced().weight(.bold))
                        .foregroundColor(.white)

                    Text("Mã thiết bị iPhone (Keychain):")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.gray)
                        .padding(.top, 6)
                    Text(vm.deviceId)
                        .font(.caption2.monospaced())
                        .foregroundColor(Color.white.opacity(0.65))

                    Text("Dữ liệu đã lưu riêng cho Key này:")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.gray)
                        .padding(.top, 6)
                    Text("\(vm.rules.count) quy tắc quà • \(vm.customSounds.count) âm thanh tải lên")
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(.white)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(cardBg)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                Button {
                    showAccountSheet = false
                    vm.switchToAnotherKey()
                } label: {
                    Text("Đổi sang Key khác")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(pink)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(pink.opacity(0.16))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                Spacer()
            }
            .padding(20)
            .background(Color(red: 13.0/255.0, green: 15.0/255.0, blue: 20.0/255.0).ignoresSafeArea())
            .navigationTitle("Thông tin Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") { showAccountSheet = false }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func hmsField(title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundColor(.gray)
            TextField("0", text: text)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.center)
                .font(.title3.monospacedDigit().weight(.bold))
                .foregroundColor(.white)
                .padding(.vertical, 10)
                .background(Color(red: 22.0/255.0, green: 25.0/255.0, blue: 34.0/255.0))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .frame(maxWidth: .infinity)
    }
}

private struct CachedGiftIconView: View {
    @ObservedObject var cache: GiftImageCache
    let url: String
    let fallbacks: [String]
    let size: CGFloat

    var body: some View {
        let _ = cache.revision
        if let uiImg = cache.cachedImage(primaryUrl: url, fallbacks: fallbacks) {
            Image(uiImage: uiImg)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
        } else {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(0.08))
                Image(systemName: "gift.fill")
                    .font(.system(size: size * 0.45))
                    .foregroundColor(Color.white.opacity(0.45))
            }
            .frame(width: size, height: size)
            .onAppear {
                if !url.isEmpty {
                    cache.prefetchUrl(url)
                }
            }
        }
    }
}
