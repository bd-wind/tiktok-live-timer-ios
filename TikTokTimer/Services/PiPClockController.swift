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

    let containerView = SampleBufferContainerView(frame: CGRect(x: 0, y: 0, width: 160, height: 90))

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

    private let frameWidth = 720
    private let frameHeight = 405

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

        // Vẽ khung bo góc + phát sáng (đã bỏ dòng chữ ĐANG CHẠY/TẠM DỪNG)
        let cardRect = rect.insetBy(dx: 12, dy: 12)
        let cardPath = UIBezierPath(roundedRect: cardRect, cornerRadius: 28)
        UIColor(red: 22.0/255.0, green: 26.0/255.0, blue: 38.0/255.0, alpha: 1.0).setFill()
        cardPath.fill()
        glowColor.setStroke()
        cardPath.lineWidth = activeEffect ? 5.0 : 2.5
        cardPath.stroke()

        let para = NSMutableParagraphStyle()
        para.alignment = .center

        let rows = GiftGridLayout.splitIntoRows(snapshot.giftBadges)
        let clockBaseFont: CGFloat
        let clockCenterY: CGFloat

        if rows.isEmpty {
            clockBaseFont = 90.0
            clockCenterY = CGFloat(height) / 2.0
        } else {
            let maxCols = max(1, rows.map(\.count).max() ?? 1)
            let topPadding: CGFloat
            let rowPitch: CGFloat
            let iconSize: CGFloat
            let labelFontSize: CGFloat
            let maxSlotCap: CGFloat

            if rows.count == 1 {
                topPadding = 28.0
                rowPitch = 150.0
                iconSize = maxCols <= 4 ? 92.0 : 78.0
                labelFontSize = maxCols <= 4 ? 32.0 : 28.0
                maxSlotCap = 150.0
                clockCenterY = 308.0
                clockBaseFont = 82.0
            } else if rows.count == 2 {
                topPadding = 22.0
                rowPitch = 110.0
                iconSize = maxCols <= 6 ? 62.0 : 54.0
                labelFontSize = maxCols <= 6 ? 22.0 : 20.0
                maxSlotCap = 116.0
                clockCenterY = 318.0
                clockBaseFont = 74.0
            } else {
                topPadding = 20.0
                rowPitch = 80.0
                iconSize = 44.0
                labelFontSize = 17.0
                maxSlotCap = 94.0
                clockCenterY = 330.0
                clockBaseFont = 64.0
            }

            let usableWidth = CGFloat(width) - 56.0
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
                        let phPath = UIBezierPath(ovalIn: iconBox.insetBy(dx: 4, dy: 4))
                        UIColor.white.withAlphaComponent(0.08).setFill()
                        phPath.fill()
                        UIColor.white.withAlphaComponent(0.18).setStroke()
                        phPath.lineWidth = 1.5
                        phPath.stroke()
                    }

                    let labelColor = badge.isPositive
                        ? UIColor(red: 37.0/255.0, green: 244.0/255.0, blue: 238.0/255.0, alpha: 1.0)
                        : UIColor(red: 254.0/255.0, green: 44.0/255.0, blue: 85.0/255.0, alpha: 1.0)
                    let badgeAttrs: [NSAttributedString.Key: Any] = [
                        .font: badgeFont,
                        .foregroundColor: labelColor,
                        .strokeColor: UIColor.black,
                        .strokeWidth: -4.5,
                        .paragraphStyle: badgePara
                    ]
                    let labelRect = CGRect(
                        x: cx - (slotWidth + 8.0) / 2.0,
                        y: rowTopY + iconSize + 2.0,
                        width: slotWidth + 8.0,
                        height: labelFontSize + 10.0
                    )
                    (badge.deltaText as NSString).draw(in: labelRect, withAttributes: badgeAttrs)
                }
            }
        }

        // Đồng hồ nhỏ gọn cân đối bên dưới dàn quà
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

        // Hiệu ứng delta (+01:00:00 / -01:00:00 / ↺ 00:01:00) nổi rõ ngay trên đồng hồ
        if activeEffect && !snapshot.lastEffectDeltaText.isEmpty {
            let popAlpha = CGFloat(max(0.0, min(1.0, (1.25 - age) * 1.4)))
            let pillW: CGFloat = 240.0
            let pillH: CGFloat = 36.0
            let popCenterY = max(40.0, clockCenterY - clockSize.height * 0.5 - 24.0 - CGFloat(age * 10.0))
            let pillRect = CGRect(
                x: (CGFloat(width) - pillW) / 2.0,
                y: popCenterY - pillH / 2.0,
                width: pillW,
                height: pillH
            )
            let pillPath = UIBezierPath(roundedRect: pillRect, cornerRadius: 18.0)
            UIColor(red: 12.0/255.0, green: 14.0/255.0, blue: 22.0/255.0, alpha: popAlpha * 0.92).setFill()
            pillPath.fill()
            mainColor.withAlphaComponent(popAlpha * 0.9).setStroke()
            pillPath.lineWidth = 2.0
            pillPath.stroke()

            let popAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 22, weight: .heavy),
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
