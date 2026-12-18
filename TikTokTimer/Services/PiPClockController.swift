import Foundation
import UIKit
import SwiftUI
import AVKit
import AVFoundation
import CoreMedia
import CoreVideo

final class SampleBufferContainerView: UIView {
    override class var layerClass: AnyClass {
        AVSampleBufferDisplayLayer.self
    }

    var displayLayer: AVSampleBufferDisplayLayer {
        layer as! AVSampleBufferDisplayLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        displayLayer.videoGravity = .resizeAspect
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        backgroundColor = .clear
        displayLayer.videoGravity = .resizeAspect
    }
}

struct SampleBufferHostView: UIViewRepresentable {
    let view: SampleBufferContainerView

    func makeUIView(context: Context) -> SampleBufferContainerView {
        view
    }

    func updateUIView(_ uiView: SampleBufferContainerView, context: Context) {}
}

final class PiPClockController: NSObject, ObservableObject, AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {
    @Published private(set) var isPiPActive = false
    @Published private(set) var isPiPPossible = false
    @Published private(set) var pipStatusText = "Sẵn sàng"

    let containerView = SampleBufferContainerView(frame: CGRect(x: 0, y: 0, width: 160, height: 130))

    var onToggleRunningRequested: ((Bool) -> Void)?
    var onPiPStateChanged: ((Bool) -> Void)?

    private var pipController: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?
    private var pixelBufferPool: CVPixelBufferPool?
    private var formatDescription: CMVideoFormatDescription?

    private let renderQueue = DispatchQueue(label: "com.tiktoktimer.pip.render", qos: .userInteractive)
    private var renderTimer: DispatchSourceTimer?
    private var frameIndex: Int64 = 0

    private let snapshotLock = NSLock()
    private var latestSnapshot = ClockRenderSnapshot.initial
    private var silentPlayer: AVAudioPlayer?
    private var isLiveConnected = false

    private let frameWidth = 640
    private let frameHeight = 520

    private lazy var eyeIcon: UIImage? = Self.makeSymbol("eye.fill", color: UIColor(red: 37.0/255.0, green: 244.0/255.0, blue: 238.0/255.0, alpha: 1.0), size: 13)
    private lazy var heartIcon: UIImage? = Self.makeSymbol("heart.fill", color: UIColor(red: 254.0/255.0, green: 44.0/255.0, blue: 85.0/255.0, alpha: 1.0), size: 13)
    private lazy var followIcon: UIImage? = Self.makeSymbol("person.badge.plus.fill", color: UIColor(red: 254.0/255.0, green: 44.0/255.0, blue: 85.0/255.0, alpha: 1.0), size: 13)
    private lazy var shareIcon: UIImage? = Self.makeSymbol("arrowshape.turn.up.right.fill", color: UIColor(red: 37.0/255.0, green: 244.0/255.0, blue: 238.0/255.0, alpha: 1.0), size: 13)
    private lazy var joinIcon: UIImage? = Self.makeSymbol("sparkles", color: UIColor(white: 0.65, alpha: 1.0), size: 12)

    private static func makeSymbol(_ name: String, color: UIColor, size: CGFloat) -> UIImage? {
        let cfg = UIImage.SymbolConfiguration(pointSize: size, weight: .bold)
        return UIImage(systemName: name, withConfiguration: cfg)?
            .withTintColor(color, renderingMode: .alwaysOriginal)
    }

    override init() {
        super.init()
        FontHelper.registerBundledFonts()
        setupPixelBufferPool()
        setupSilentKeepAliveAudio()
        DispatchQueue.main.async { [weak self] in
            self?.setupPiPController()
            self?.startRenderingLoop()
        }
    }

    deinit {
        renderTimer?.cancel()
        silentPlayer?.stop()
        possibleObservation?.invalidate()
    }

    func setLiveConnected(_ connected: Bool) {
        isLiveConnected = connected
        DispatchQueue.main.async { [weak self] in
            self?.updateKeepAliveAudio()
        }
    }

    private func updateKeepAliveAudio() {
        if isPiPActive || isLiveConnected {
            activateAudioSession()
            if let sp = silentPlayer, !sp.isPlaying {
                sp.play()
            }
        } else {
            silentPlayer?.stop()
        }
    }

    func updateSnapshot(_ snapshot: ClockRenderSnapshot) {
        snapshotLock.lock()
        latestSnapshot = snapshot
        snapshotLock.unlock()
    }

    private func currentSnapshot() -> ClockRenderSnapshot {
        snapshotLock.lock()
        let copy = latestSnapshot
        snapshotLock.unlock()
        return copy
    }

    func togglePiP() {
        activateAudioSession()
        if let sp = silentPlayer, !sp.isPlaying {
            sp.play()
        }

        renderSingleFrameNow()

        guard let pip = pipController else {
            pipStatusText = "Thiết bị không hỗ trợ PiP"
            return
        }

        if pip.isPictureInPictureActive {
            pip.stopPictureInPicture()
            return
        }

        if pip.isPictureInPicturePossible {
            pip.startPictureInPicture()
        } else {
            pipStatusText = "Đang chuẩn bị PiP..."
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                guard let self = self, let pip = self.pipController else { return }
                self.renderSingleFrameNow()
                if pip.isPictureInPicturePossible {
                    pip.startPictureInPicture()
                } else {
                    self.pipStatusText = "Hãy thử bấm Mở PiP lại (chưa sẵn sàng trên Simulator)"
                }
            }
        }
    }

    private func setupPiPController() {
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            pipStatusText = "Không hỗ trợ PiP trên thiết bị này"
            return
        }
        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: containerView.displayLayer,
            playbackDelegate: self
        )
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.requiresLinearPlayback = false
        self.pipController = controller

        possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] ctrl, _ in
            DispatchQueue.main.async {
                self?.isPiPPossible = ctrl.isPictureInPicturePossible
            }
        }
    }

    private func activateAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {}
    }

    private func setupSilentKeepAliveAudio() {
        // WAV 1 giây im lặng 8kHz mono s16le để iOS giữ PiP & kết nối SSE khi ra màn hình khác
        let sampleRate: UInt32 = 8000
        let dataBytes: UInt32 = sampleRate * 2
        var wav = Data(capacity: Int(44 + dataBytes))
        func appendU32(_ v: UInt32) {
            var le = v.littleEndian
            wav.append(Data(bytes: &le, count: 4))
        }
        func appendU16(_ v: UInt16) {
            var le = v.littleEndian
            wav.append(Data(bytes: &le, count: 2))
        }
        wav.append("RIFF".data(using: .ascii)!)
        appendU32(36 + dataBytes)
        wav.append("WAVE".data(using: .ascii)!)
        wav.append("fmt ".data(using: .ascii)!)
        appendU32(16)
        appendU16(1)
        appendU16(1)
        appendU32(sampleRate)
        appendU32(sampleRate * 2)
        appendU16(2)
        appendU16(16)
        wav.append("data".data(using: .ascii)!)
        appendU32(dataBytes)
        wav.append(Data(count: Int(dataBytes)))

        if let p = try? AVAudioPlayer(data: wav) {
            p.numberOfLoops = -1
            p.volume = 0.001
            p.prepareToPlay()
            silentPlayer = p
        }
    }

    private func setupPixelBufferPool() {
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: frameWidth,
            kCVPixelBufferHeightKey as String: frameHeight,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ]
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &pixelBufferPool)
    }

    private func startRenderingLoop() {
        renderTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: renderQueue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(66))
        timer.setEventHandler { [weak self] in
            self?.renderAndEnqueueFrame()
        }
        renderTimer = timer
        timer.resume()
    }

    private func renderSingleFrameNow() {
        renderQueue.async { [weak self] in
            self?.renderAndEnqueueFrame()
        }
    }

    private func renderAndEnqueueFrame() {
        guard let pool = pixelBufferPool else { return }

        var pixelBufferOpt: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBufferOpt)
        guard status == kCVReturnSuccess, let pixelBuffer = pixelBufferOpt else { return }

        let snap = currentSnapshot()
        drawClockFrame(into: pixelBuffer, snapshot: snap)

        if formatDescription == nil {
            var fmt: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescriptionOut: &fmt)
            formatDescription = fmt
        }
        guard let fmtDesc = formatDescription else { return }

        let idx = frameIndex
        frameIndex += 1

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 15),
            presentationTimeStamp: CMTime(value: idx, timescale: 15),
            decodeTimeStamp: .invalid
        )

        var sampleBufferOpt: CMSampleBuffer?
        CMSampleBufferCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: fmtDesc,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBufferOpt
        )
        guard let sampleBuffer = sampleBufferOpt else { return }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let layer = self.containerView.displayLayer
            if #available(iOS 17.0, *) {
                let renderer = layer.sampleBufferRenderer
                if renderer.status == .failed {
                    renderer.flush()
                }
                if renderer.isReadyForMoreMediaData {
                    renderer.enqueue(sampleBuffer)
                }
            } else {
                if layer.status == .failed {
                    layer.flush()
                }
                if layer.isReadyForMoreMediaData {
                    layer.enqueue(sampleBuffer)
                }
            }
        }
    }

    private func drawClockFrame(into pixelBuffer: CVPixelBuffer, snapshot: ClockRenderSnapshot) {
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        guard let ctx = CGContext(
            data: baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo
        ) else { return }

        // Lật tọa độ cho UIKit NSAttributedString vẽ đúng chiều trên BGRA CVPixelBuffer
        ctx.saveGState()
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1.0, y: -1.0)
        UIGraphicsPushContext(ctx)
        defer {
            UIGraphicsPopContext()
            ctx.restoreGState()
        }

        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        UIColor(red: 13.0/255.0, green: 15.0/255.0, blue: 20.0/255.0, alpha: 1.0).setFill()
        ctx.fill(rect)

        let now = Date().timeIntervalSince1970
        let age = now - snapshot.lastEffectAt
        let activeEffect = (snapshot.lastEffectAt > 0 && age >= 0 && age < 1.25)

        var rem = snapshot.remainingMs
        if snapshot.running {
            rem -= max(0, (now - snapshot.syncedAt) * 1000.0)
            if !snapshot.allowNegative && rem <= 0 {
                let floorMs = max(1000.0, snapshot.floorMs)
                rem = floorMs - ((-rem).truncatingRemainder(dividingBy: floorMs))
            }
        } else if !snapshot.allowNegative && rem < 0 {
            rem = 0
        }

        var mainColor = UIColor.white
        var glowColor = UIColor(red: 37.0/255.0, green: 244.0/255.0, blue: 238.0/255.0, alpha: 0.28)
        var offsetX: CGFloat = 0
        var offsetY: CGFloat = 0
        var scale: CGFloat = 1.0

        if activeEffect {
            let progress = age / 1.25
            let damp = exp(-4.0 * progress)
            if snapshot.lastEffectKind == "plus" {
                mainColor = UIColor(red: 37.0/255.0, green: 244.0/255.0, blue: 238.0/255.0, alpha: 1.0)
                glowColor = UIColor(red: 37.0/255.0, green: 244.0/255.0, blue: 238.0/255.0, alpha: CGFloat(0.75 * (1.0 - progress)))
                scale = 1.0 + CGFloat(0.16 * damp * abs(sin(progress * .pi * 2.5)))
                offsetY = CGFloat(-10.0 * damp * abs(sin(progress * .pi * 2.0)))
            } else if snapshot.lastEffectKind == "floor60" {
                mainColor = UIColor(red: 1.0, green: 184.0/255.0, blue: 77.0/255.0, alpha: 1.0)
                glowColor = UIColor(red: 1.0, green: 184.0/255.0, blue: 77.0/255.0, alpha: CGFloat(0.7 * (1.0 - progress)))
                scale = 1.0 + CGFloat(0.10 * damp * sin(progress * .pi * 2.0))
            } else {
                mainColor = UIColor(red: 1.0, green: 77.0/255.0, blue: 121.0/255.0, alpha: 1.0)
                glowColor = UIColor(red: 254.0/255.0, green: 44.0/255.0, blue: 85.0/255.0, alpha: CGFloat(0.75 * (1.0 - progress)))
                offsetX = CGFloat(14.0 * damp * sin(progress * .pi * 7.0))
                scale = 1.0 - CGFloat(0.05 * damp * abs(sin(progress * .pi * 2.0)))
            }
        }

        let cyanColor = UIColor(red: 37.0/255.0, green: 244.0/255.0, blue: 238.0/255.0, alpha: 1.0)
        let pinkColor = UIColor(red: 254.0/255.0, green: 44.0/255.0, blue: 85.0/255.0, alpha: 1.0)

        // Vẽ khung bo góc + phát sáng
        let cardRect = rect.insetBy(dx: 10, dy: 10)
        let cardPath = UIBezierPath(roundedRect: cardRect, cornerRadius: 26)
        UIColor(red: 20.0/255.0, green: 24.0/255.0, blue: 36.0/255.0, alpha: 1.0).setFill()
        cardPath.fill()
        glowColor.setStroke()
        cardPath.lineWidth = activeEffect ? 4.5 : 2.5
        cardPath.stroke()

        let para = NSMutableParagraphStyle()
        para.alignment = .center

        // 1. Dàn quà tặng đã setup ở trên cùng (cân đối xen kẽ, font Luckiest Guy)
        let rows = GiftGridLayout.splitIntoRows(snapshot.giftBadges)
        let giftsBottomY: CGFloat
        let clockBaseFont: CGFloat

        if rows.isEmpty {
            giftsBottomY = 18.0
            clockBaseFont = 64.0
        } else {
            let maxCols = max(1, rows.map(\.count).max() ?? 1)
            let topPadding: CGFloat
            let rowPitch: CGFloat
            let iconSize: CGFloat
            let labelFontSize: CGFloat
            let maxSlotCap: CGFloat

            if rows.count == 1 {
                topPadding = 20.0
                rowPitch = 94.0
                iconSize = maxCols <= 4 ? 62.0 : 54.0
                labelFontSize = maxCols <= 4 ? 24.0 : 21.0
                maxSlotCap = 132.0
                giftsBottomY = 114.0
                clockBaseFont = 58.0
            } else if rows.count == 2 {
                topPadding = 16.0
                rowPitch = 76.0
                iconSize = maxCols <= 6 ? 46.0 : 40.0
                labelFontSize = maxCols <= 6 ? 19.0 : 17.0
                maxSlotCap = 98.0
                giftsBottomY = 168.0
                clockBaseFont = 54.0
            } else {
                topPadding = 14.0
                rowPitch = 60.0
                iconSize = 34.0
                labelFontSize = 15.0
                maxSlotCap = 78.0
                giftsBottomY = 194.0
                clockBaseFont = 54.0
            }

            let usableWidth = CGFloat(width) - 44.0
            let slotWidth = min(maxSlotCap, usableWidth / CGFloat(maxCols))
            let badgeFont = FontHelper.luckiestGuyUIFont(size: labelFontSize)
            let badgePara = NSMutableParagraphStyle()
            badgePara.alignment = .center
            badgePara.lineBreakMode = .byTruncatingTail

            for (rIdx, row) in rows.enumerated() {
                let rowTopY = topPadding + CGFloat(rIdx) * rowPitch
                let rowTotalWidth = CGFloat(row.count) * slotWidth
                let startX = CGFloat(width) / 2.0 - rowTotalWidth / 2.0

                for (cIdx, badge) in row.enumerated() {
                    let cx = startX + (CGFloat(cIdx) + 0.5) * slotWidth
                    let iconBox = CGRect(x: cx - iconSize / 2.0, y: rowTopY, width: iconSize, height: iconSize)

                    if let img = GiftImageCache.shared.cachedImage(primaryUrl: badge.iconUrl, fallbacks: badge.fallbackUrls) {
                        img.draw(in: aspectFitRect(imageSize: img.size, in: iconBox))
                    } else {
                        let phPath = UIBezierPath(ovalIn: iconBox.insetBy(dx: 3, dy: 3))
                        UIColor.white.withAlphaComponent(0.08).setFill()
                        phPath.fill()
                        UIColor.white.withAlphaComponent(0.18).setStroke()
                        phPath.lineWidth = 1.5
                        phPath.stroke()
                    }

                    let labelColor = badge.isPositive ? cyanColor : pinkColor
                    let badgeAttrs: [NSAttributedString.Key: Any] = [
                        .font: badgeFont,
                        .foregroundColor: labelColor,
                        .strokeColor: UIColor.black,
                        .strokeWidth: -4.5,
                        .paragraphStyle: badgePara
                    ]
                    let labelRect = CGRect(
                        x: cx - (slotWidth + 6.0) / 2.0,
                        y: rowTopY + iconSize + 1.0,
                        width: slotWidth + 6.0,
                        height: labelFontSize + 8.0
                    )
                    (badge.deltaText as NSString).draw(in: labelRect, withAttributes: badgeAttrs)
                }
            }

            let divPath = UIBezierPath()
            divPath.move(to: CGPoint(x: 24, y: giftsBottomY + 2.0))
            divPath.addLine(to: CGPoint(x: CGFloat(width) - 24.0, y: giftsBottomY + 2.0))
            UIColor.white.withAlphaComponent(0.08).setStroke()
            divPath.lineWidth = 1.0
            divPath.stroke()
        }

        // 2. Đồng hồ nhỏ gọn + Thanh người xem & tổng lượt tym
        let clockCenterY = giftsBottomY + 38.0
        let timeStr = TimeFormatting.formatMs(rem)
        let fontSize = clockBaseFont * scale
        let clockFont = UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .heavy)
        let clockAttrs: [NSAttributedString.Key: Any] = [
            .font: clockFont,
            .foregroundColor: mainColor,
            .paragraphStyle: para
        ]
        let clockSize = (timeStr as NSString).size(withAttributes: clockAttrs)
        let clockRect = CGRect(
            x: (CGFloat(width) - clockSize.width) / 2.0 + offsetX,
            y: clockCenterY - clockSize.height / 2.0 + offsetY,
            width: clockSize.width,
            height: clockSize.height
        )
        (timeStr as NSString).draw(in: clockRect, withAttributes: clockAttrs)

        let statsY = clockCenterY + 36.0
        drawLiveStatsRow(
            snapshot: snapshot,
            y: statsY,
            canvasWidth: CGFloat(width)
        )

        // 3. Khung chat, quà tặng, follow, share & vào phòng trực tiếp bên dưới trong PiP
        let chatY = statsY + 32.0
        let chatRect = CGRect(
            x: 18.0,
            y: chatY,
            width: CGFloat(width) - 36.0,
            height: CGFloat(height) - 18.0 - chatY
        )
        if chatRect.height > 40.0 {
            drawLiveChatFeed(
                ctx: ctx,
                chatRect: chatRect,
                snapshot: snapshot,
                cyanColor: cyanColor,
                pinkColor: pinkColor
            )
        }

        // Hiệu ứng delta (+01:00:00 / -01:00:00 / ↺ 00:01:00) nổi rõ phía trên đồng hồ
        if activeEffect && !snapshot.lastEffectDeltaText.isEmpty {
            let popAlpha = CGFloat(max(0.0, min(1.0, (1.25 - age) * 1.4)))
            let pillW: CGFloat = 220.0
            let pillH: CGFloat = 34.0
            let popCenterY = max(32.0, clockCenterY - clockSize.height * 0.5 - 20.0 - CGFloat(age * 8.0))
            let pillRect = CGRect(
                x: (CGFloat(width) - pillW) / 2.0,
                y: popCenterY - pillH / 2.0,
                width: pillW,
                height: pillH
            )
            let pillPath = UIBezierPath(roundedRect: pillRect, cornerRadius: 17.0)
            UIColor(red: 12.0/255.0, green: 14.0/255.0, blue: 22.0/255.0, alpha: popAlpha * 0.94).setFill()
            pillPath.fill()
            mainColor.withAlphaComponent(popAlpha * 0.9).setStroke()
            pillPath.lineWidth = 2.0
            pillPath.stroke()

            let popAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 20, weight: .heavy),
                .foregroundColor: mainColor.withAlphaComponent(popAlpha),
                .paragraphStyle: para
            ]
            let popTextSize = (snapshot.lastEffectDeltaText as NSString).size(withAttributes: popAttrs)
            let popTextRect = CGRect(
                x: pillRect.minX,
                y: pillRect.midY - popTextSize.height / 2.0,
                width: pillRect.width,
                height: popTextSize.height
            )
            (snapshot.lastEffectDeltaText as NSString).draw(in: popTextRect, withAttributes: popAttrs)
        }
    }

    private func drawLiveStatsRow(snapshot: ClockRenderSnapshot, y: CGFloat, canvasWidth: CGFloat) {
        let rowHeight: CGFloat = 26.0
        var cursorRight = canvasWidth - 20.0

        // Pill tổng lượt tym phiên live
        let likesStr = TimeFormatting.formatCount(snapshot.totalLikes)
        let likesW = drawStatPill(
            rightX: cursorRight,
            y: y,
            height: rowHeight,
            icon: heartIcon,
            text: likesStr
        )
        cursorRight -= (likesW + 8.0)

        // Pill số người đang xem live
        let viewersStr = TimeFormatting.formatCount(snapshot.viewerCount)
        let viewersW = drawStatPill(
            rightX: cursorRight,
            y: y,
            height: rowHeight,
            icon: eyeIcon,
            text: viewersStr
        )
        cursorRight -= (viewersW + 10.0)

        // Chấm LIVE + ID phòng bên trái
        let dotColor = snapshot.isLiveConnected
            ? UIColor(red: 74.0/255.0, green: 222.0/255.0, blue: 128.0/255.0, alpha: 1.0)
            : UIColor(white: 0.55, alpha: 1.0)
        dotColor.setFill()
        let dotRect = CGRect(x: 24.0, y: y + (rowHeight - 9.0) / 2.0, width: 9.0, height: 9.0)
        UIBezierPath(ovalIn: dotRect).fill()

        let rawTitle = snapshot.liveUsername.isEmpty ? "TikTok LIVE" : "@\(snapshot.liveUsername)"
        let titlePara = NSMutableParagraphStyle()
        titlePara.lineBreakMode = .byTruncatingTail
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 15, weight: .bold),
            .foregroundColor: UIColor(white: snapshot.isLiveConnected ? 0.92 : 0.6, alpha: 1.0),
            .paragraphStyle: titlePara
        ]
        let maxTitleW = max(60.0, cursorRight - 40.0)
        let titleRect = CGRect(x: 38.0, y: y + 4.0, width: maxTitleW, height: rowHeight - 4.0)
        (rawTitle as NSString).draw(in: titleRect, withAttributes: titleAttrs)
    }

    private func drawStatPill(rightX: CGFloat, y: CGFloat, height: CGFloat, icon: UIImage?, text: String) -> CGFloat {
        let font = UIFont.monospacedDigitSystemFont(ofSize: 14.5, weight: .heavy)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor.white
        ]
        let tSize = (text as NSString).size(withAttributes: attrs)
        let iconW: CGFloat = icon == nil ? 0 : 15.0
        let gap: CGFloat = icon == nil ? 0 : 5.0
        let padX: CGFloat = 10.0
        let totalW = padX * 2 + iconW + gap + tSize.width

        let pillRect = CGRect(x: rightX - totalW, y: y, width: totalW, height: height)
        let pillPath = UIBezierPath(roundedRect: pillRect, cornerRadius: height / 2.0)
        UIColor.white.withAlphaComponent(0.11).setFill()
        pillPath.fill()
        UIColor.white.withAlphaComponent(0.14).setStroke()
        pillPath.lineWidth = 1.0
        pillPath.stroke()

        var drawX = pillRect.minX + padX
        if let ic = icon {
            let icRect = CGRect(x: drawX, y: pillRect.midY - 7.5, width: 15.0, height: 15.0)
            ic.draw(in: aspectFitRect(imageSize: ic.size, in: icRect))
            drawX += iconW + gap
        }
        let textRect = CGRect(x: drawX, y: pillRect.midY - tSize.height / 2.0, width: tSize.width + 2.0, height: tSize.height)
        (text as NSString).draw(in: textRect, withAttributes: attrs)
        return totalW
    }

    private func drawLiveChatFeed(
        ctx: CGContext,
        chatRect: CGRect,
        snapshot: ClockRenderSnapshot,
        cyanColor: UIColor,
        pinkColor: UIColor
    ) {
        let chatPath = UIBezierPath(roundedRect: chatRect, cornerRadius: 16.0)
        UIColor(red: 11.0/255.0, green: 13.0/255.0, blue: 20.0/255.0, alpha: 0.90).setFill()
        chatPath.fill()
        UIColor.white.withAlphaComponent(0.09).setStroke()
        chatPath.lineWidth = 1.0
        chatPath.stroke()

        ctx.saveGState()
        chatPath.addClip()
        defer { ctx.restoreGState() }

        if snapshot.recentFeed.isEmpty {
            let emptyPara = NSMutableParagraphStyle()
            emptyPara.alignment = .center
            let emptyStr = snapshot.isLiveConnected
                ? "Đang chờ bình luận, quà tặng, người vào phòng..."
                : "Kết nối LIVE để xem chat, quà, follow, share tại đây"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 15.5, weight: .semibold),
                .foregroundColor: UIColor(white: 0.55, alpha: 1.0),
                .paragraphStyle: emptyPara
            ]
            let sz = (emptyStr as NSString).size(withAttributes: attrs)
            let rect = CGRect(
                x: chatRect.minX + 16.0,
                y: chatRect.midY - sz.height / 2.0,
                width: chatRect.width - 32.0,
                height: sz.height + 6.0
            )
            (emptyStr as NSString).draw(in: rect, withAttributes: attrs)
            return
        }

        let innerX = chatRect.minX + 10.0
        let innerW = chatRect.width - 20.0
        var cursorY = chatRect.maxY - 8.0
        let yellowColor = UIColor(red: 250.0/255.0, green: 204.0/255.0, blue: 21.0/255.0, alpha: 1.0)

        for item in snapshot.recentFeed.reversed() {
            if cursorY <= chatRect.minY + 4.0 { break }

            switch item.kind {
            case .gift:
                let giftH: CGFloat = 34.0
                let rowTop = cursorY - giftH
                let alpha = fadeAlpha(rowTop: rowTop, minY: chatRect.minY)
                let rowRect = CGRect(x: innerX, y: rowTop, width: innerW, height: giftH)

                let bgPath = UIBezierPath(roundedRect: rowRect, cornerRadius: 10.0)
                pinkColor.withAlphaComponent(0.24 * alpha).setFill()
                bgPath.fill()
                yellowColor.withAlphaComponent(0.32 * alpha).setStroke()
                bgPath.lineWidth = 1.0
                bgPath.stroke()

                var xCursor = rowRect.minX + 7.0
                let iconBox = CGRect(x: xCursor, y: rowRect.midY - 12.0, width: 24.0, height: 24.0)
                if let img = GiftImageCache.shared.cachedImage(primaryUrl: item.giftIcon) {
                    img.draw(in: aspectFitRect(imageSize: img.size, in: iconBox), blendMode: .normal, alpha: alpha)
                } else {
                    UIColor.white.withAlphaComponent(0.14 * alpha).setFill()
                    UIBezierPath(ovalIn: iconBox.insetBy(dx: 2, dy: 2)).fill()
                }
                xCursor += 30.0

                var rightLimit = rowRect.maxX - 8.0
                if !item.deltaBadge.isEmpty {
                    let bFont = FontHelper.luckiestGuyUIFont(size: 13.5)
                    let bColor = (item.deltaIsPositive ? cyanColor : pinkColor).withAlphaComponent(alpha)
                    let bAttrs: [NSAttributedString.Key: Any] = [
                        .font: bFont,
                        .foregroundColor: bColor,
                        .strokeColor: UIColor.black.withAlphaComponent(alpha),
                        .strokeWidth: -3.5
                    ]
                    let bSize = (item.deltaBadge as NSString).size(withAttributes: bAttrs)
                    let pillRect = CGRect(
                        x: rightLimit - (bSize.width + 12.0),
                        y: rowRect.midY - 11.0,
                        width: bSize.width + 12.0,
                        height: 22.0
                    )
                    UIColor.black.withAlphaComponent(0.45 * alpha).setFill()
                    UIBezierPath(roundedRect: pillRect, cornerRadius: 6.0).fill()
                    let bDraw = CGRect(
                        x: pillRect.minX + 6.0,
                        y: pillRect.midY - bSize.height / 2.0,
                        width: bSize.width + 2.0,
                        height: bSize.height
                    )
                    (item.deltaBadge as NSString).draw(in: bDraw, withAttributes: bAttrs)
                    rightLimit = pillRect.minX - 6.0
                }

                let cntStr = "x\(item.giftCount)"
                let cntAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.monospacedDigitSystemFont(ofSize: 15.5, weight: .heavy),
                    .foregroundColor: yellowColor.withAlphaComponent(alpha)
                ]
                let cntSize = (cntStr as NSString).size(withAttributes: cntAttrs)
                let cntRect = CGRect(
                    x: rightLimit - cntSize.width,
                    y: rowRect.midY - cntSize.height / 2.0,
                    width: cntSize.width + 2.0,
                    height: cntSize.height
                )
                (cntStr as NSString).draw(in: cntRect, withAttributes: cntAttrs)
                rightLimit = cntRect.minX - 6.0

                let giftAttr = NSMutableAttributedString(
                    string: "\(item.username) ",
                    attributes: [
                        .font: UIFont.systemFont(ofSize: 15, weight: .bold),
                        .foregroundColor: yellowColor.withAlphaComponent(alpha)
                    ]
                )
                giftAttr.append(NSAttributedString(
                    string: "tặng \(item.giftName)",
                    attributes: [
                        .font: UIFont.systemFont(ofSize: 15, weight: .semibold),
                        .foregroundColor: UIColor.white.withAlphaComponent(alpha)
                    ]
                ))
                let giftPara = NSMutableParagraphStyle()
                giftPara.lineBreakMode = .byTruncatingTail
                giftAttr.addAttribute(.paragraphStyle, value: giftPara, range: NSRange(location: 0, length: giftAttr.length))
                let availW = max(40.0, rightLimit - xCursor)
                let tRect = CGRect(x: xCursor, y: rowRect.midY - 9.5, width: availW, height: 20.0)
                giftAttr.draw(with: tRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)

                cursorY = rowTop - 5.0

            case .chat:
                let namePrefix = "\(item.username): "
                let chatAttr = NSMutableAttributedString(
                    string: namePrefix,
                    attributes: [
                        .font: UIFont.systemFont(ofSize: 16, weight: .bold),
                        .foregroundColor: cyanColor
                    ]
                )
                chatAttr.append(NSAttributedString(
                    string: item.text,
                    attributes: [
                        .font: UIFont.systemFont(ofSize: 16, weight: .medium),
                        .foregroundColor: UIColor.white
                    ]
                ))
                let bounds = chatAttr.boundingRect(
                    with: CGSize(width: innerW - 8.0, height: 44.0),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                    context: nil
                )
                let textH = min(44.0, ceil(bounds.height))
                let rowTop = cursorY - textH - 2.0
                let alpha = fadeAlpha(rowTop: rowTop, minY: chatRect.minY)
                let faded = NSMutableAttributedString(attributedString: chatAttr)
                let nameUtf16Len = (namePrefix as NSString).length
                let textUtf16Len = (item.text as NSString).length
                if nameUtf16Len > 0 {
                    faded.addAttribute(.foregroundColor, value: cyanColor.withAlphaComponent(alpha), range: NSRange(location: 0, length: nameUtf16Len))
                }
                if textUtf16Len > 0 {
                    faded.addAttribute(.foregroundColor, value: UIColor.white.withAlphaComponent(alpha), range: NSRange(location: nameUtf16Len, length: textUtf16Len))
                }

                let drawRect = CGRect(x: innerX + 4.0, y: rowTop, width: innerW - 8.0, height: textH)
                faded.draw(with: drawRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
                cursorY = rowTop - 5.0

            case .follow, .share, .member:
                let (sym, nameColor, suffixAlpha): (UIImage?, UIColor, CGFloat) = {
                    switch item.kind {
                    case .follow: return (followIcon, pinkColor, 0.92)
                    case .share: return (shareIcon, cyanColor, 0.92)
                    default: return (joinIcon, UIColor(white: 0.78, alpha: 1.0), 0.62)
                    }
                }()
                let rowH: CGFloat = 21.0
                let rowTop = cursorY - rowH
                let alpha = fadeAlpha(rowTop: rowTop, minY: chatRect.minY)
                var xPos = innerX + 4.0

                if let ic = sym {
                    let icRect = CGRect(x: xPos, y: rowTop + 3.0, width: 15.0, height: 15.0)
                    ic.draw(in: aspectFitRect(imageSize: ic.size, in: icRect), blendMode: .normal, alpha: alpha)
                    xPos += 20.0
                }
                let attr = NSMutableAttributedString(
                    string: "\(item.username) ",
                    attributes: [
                        .font: UIFont.systemFont(ofSize: 15, weight: .bold),
                        .foregroundColor: nameColor.withAlphaComponent(alpha)
                    ]
                )
                attr.append(NSAttributedString(
                    string: item.text,
                    attributes: [
                        .font: UIFont.systemFont(ofSize: 15, weight: .medium),
                        .foregroundColor: UIColor.white.withAlphaComponent(suffixAlpha * alpha)
                    ]
                ))
                let paraLine = NSMutableParagraphStyle()
                paraLine.lineBreakMode = .byTruncatingTail
                attr.addAttribute(.paragraphStyle, value: paraLine, range: NSRange(location: 0, length: attr.length))
                let tRect = CGRect(x: xPos, y: rowTop, width: max(40.0, innerX + innerW - xPos), height: rowH)
                attr.draw(with: tRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
                cursorY = rowTop - 4.0
            }
        }
    }

    private func fadeAlpha(rowTop: CGFloat, minY: CGFloat) -> CGFloat {
        let dist = rowTop - minY
        if dist >= 22.0 { return 1.0 }
        return max(0.45, min(1.0, (dist + 8.0) / 30.0))
    }

    private func aspectFitRect(imageSize: CGSize, in target: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return target }
        let scale = min(target.width / imageSize.width, target.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(
            x: target.midX - w / 2.0,
            y: target.midY - h / 2.0,
            width: w,
            height: h
        )
    }

    // MARK: - AVPictureInPictureControllerDelegate
    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        DispatchQueue.main.async {
            self.isPiPActive = true
            self.pipStatusText = "PiP đang bật nổi"
            self.updateKeepAliveAudio()
            self.onPiPStateChanged?(true)
        }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        DispatchQueue.main.async {
            self.isPiPActive = false
            self.pipStatusText = "Sẵn sàng"
            self.updateKeepAliveAudio()
            self.onPiPStateChanged?(false)
        }
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        DispatchQueue.main.async {
            self.isPiPActive = false
            self.pipStatusText = "Không mở được PiP: \(error.localizedDescription)"
            self.updateKeepAliveAudio()
            self.onPiPStateChanged?(false)
        }
    }

    // MARK: - AVPictureInPictureSampleBufferPlaybackDelegate
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {
        DispatchQueue.main.async {
            self.onToggleRunningRequested?(playing)
        }
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        false
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, skipByInterval skipInterval: CMTime, completion completionHandler: @escaping () -> Void) {
        completionHandler()
    }

    func pictureInPictureControllerShouldProhibitBackgroundAudioPlayback(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        false
    }
}
