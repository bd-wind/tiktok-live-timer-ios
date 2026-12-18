import Foundation
import AVFoundation

@MainActor
final class FIFOAudioPlayer: NSObject, AVAudioPlayerDelegate {
    static let shared = FIFOAudioPlayer()

    private var queue: [URL] = []
    private var isPlaying = false
    private var currentPath = ""
    private var player: AVAudioPlayer?

    private override init() {
        super.init()
    }

    func enqueue(url: URL, count: Int = 1) {
        let n = max(1, min(50, count))
        for _ in 0..<n {
            if queue.count < 200 {
                queue.append(url)
            }
        }
        playNextIfNeeded()
    }

    func clearQueue() {
        queue.removeAll()
        isPlaying = false
        player?.stop()
        player?.currentTime = 0
    }

    private func ensureSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {}
    }

    private func playNextIfNeeded() {
        guard !isPlaying, !queue.isEmpty else { return }
        isPlaying = true

        let nextURL = queue.removeFirst()
        guard FileManager.default.fileExists(atPath: nextURL.path) else {
            isPlaying = false
            playNextIfNeeded()
            return
        }

        ensureSession()

        // Lặp lại cùng file đang nạp: đặt currentTime = 0, không nạp lại file để độ trễ 0ms
        if currentPath == nextURL.path, let existing = player {
            existing.currentTime = 0
            existing.volume = 1.0
            if existing.play() {
                return
            }
        }

        do {
            let newPlayer: AVAudioPlayer
            do {
                newPlayer = try AVAudioPlayer(contentsOf: nextURL)
            } catch {
                let raw = try Data(contentsOf: nextURL)
                newPlayer = try AVAudioPlayer(data: raw)
            }
            newPlayer.delegate = self
            newPlayer.volume = 1.0
            newPlayer.prepareToPlay()
            self.player = newPlayer
            self.currentPath = nextURL.path
            if !newPlayer.play() {
                self.currentPath = ""
                self.isPlaying = false
                playNextIfNeeded()
            }
        } catch {
            self.currentPath = ""
            self.isPlaying = false
            playNextIfNeeded()
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            self?.isPlaying = false
            self?.playNextIfNeeded()
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor [weak self] in
            self?.currentPath = ""
            self?.isPlaying = false
            self?.playNextIfNeeded()
        }
    }
}
