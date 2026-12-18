import Foundation
import UIKit
import SwiftUI
import CoreText
import CryptoKit

enum FontHelper {
    private static var didRegister = false
    private static let lock = NSLock()

    static func registerBundledFonts() {
        lock.lock()
        if didRegister {
            lock.unlock()
            return
        }
        didRegister = true
        lock.unlock()

        let url = Bundle.main.url(forResource: "LuckiestGuy-Regular", withExtension: "ttf")
            ?? Bundle.main.url(forResource: "LuckiestGuy-Regular", withExtension: "ttf", subdirectory: "Fonts")
            ?? Bundle.main.url(forResource: "LuckiestGuy-Regular", withExtension: "ttf", subdirectory: "Resources/Fonts")
        if let fontURL = url {
            CTFontManagerRegisterFontsForURL(fontURL as CFURL, .process, nil)
        }
    }

    static func luckiestGuyUIFont(size: CGFloat) -> UIFont {
        registerBundledFonts()
        return UIFont(name: "LuckiestGuy-Regular", size: size)
            ?? UIFont.systemFont(ofSize: size, weight: .black)
    }

    static func luckiestGuySwiftUIFont(size: CGFloat) -> Font {
        registerBundledFonts()
        return Font.custom("LuckiestGuy-Regular", size: size)
    }
}

enum GiftGridLayout {
    static func rowCounts(for total: Int) -> [Int] {
        guard total > 0 else { return [] }
        if total <= 6 {
            return [total]
        }
        if total <= 14 {
            let top = (total + 1) / 2
            return [top, total - top]
        }
        let r1 = (total + 2) / 3
        let rem = total - r1
        let r2 = (rem + 1) / 2
        let r3 = rem - r2
        return r3 > 0 ? [r1, r2, r3] : [r1, r2]
    }

    static func splitIntoRows<T>(_ items: [T]) -> [[T]] {
        let counts = rowCounts(for: items.count)
        var rows: [[T]] = []
        var offset = 0
        for count in counts {
            let end = min(items.count, offset + count)
            if offset < end {
                rows.append(Array(items[offset..<end]))
            }
            offset = end
        }
        return rows
    }
}

final class GiftImageCache: ObservableObject {
    static let shared = GiftImageCache()

    @Published private(set) var revision: Int = 0

    private let lock = NSLock()
    private var memCache: [String: UIImage] = [:]
    private var inFlight: Set<String> = []
    private let diskDir: URL
    private let session: URLSession

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        diskDir = caches.appendingPathComponent("TikTokTimerGiftIcons", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskDir, withIntermediateDirectories: true)

        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.requestCachePolicy = .returnCacheDataElseLoad
        session = URLSession(configuration: cfg)
    }

    func cachedImage(primaryUrl: String, fallbacks: [String] = []) -> UIImage? {
        var candidates: [String] = []
        if !primaryUrl.isEmpty {
            candidates.append(primaryUrl)
        }
        for url in fallbacks where !url.isEmpty && !candidates.contains(url) {
            candidates.append(url)
        }

        lock.lock()
        for url in candidates {
            if let img = memCache[url] {
                lock.unlock()
                return img
            }
        }
        lock.unlock()

        for url in candidates {
            let fileURL = diskFileURL(for: url)
            if let data = try? Data(contentsOf: fileURL),
               let img = UIImage(data: data) {
                lock.lock()
                memCache[url] = img
                if !primaryUrl.isEmpty {
                    memCache[primaryUrl] = img
                }
                lock.unlock()
                return img
            }
        }
        return nil
    }

    func prefetch(badges: [PiPGiftBadge], onLoaded: (() -> Void)? = nil) {
        for badge in badges {
            var candidates: [String] = []
            if !badge.iconUrl.isEmpty {
                candidates.append(badge.iconUrl)
            }
            for u in badge.fallbackUrls where !u.isEmpty && !candidates.contains(u) {
                candidates.append(u)
            }
            candidates = sortPreferringPNG(candidates)
            fetchFirstAvailable(candidates: candidates, primaryKey: badge.iconUrl, onLoaded: onLoaded)
        }
    }

    func prefetchUrl(_ urlStr: String, onLoaded: (() -> Void)? = nil) {
        guard !urlStr.isEmpty else { return }
        fetchFirstAvailable(candidates: [urlStr], primaryKey: urlStr, onLoaded: onLoaded)
    }

    private func sortPreferringPNG(_ urls: [String]) -> [String] {
        let pngs = urls.filter { $0.lowercased().contains(".png") }
        let others = urls.filter { !$0.lowercased().contains(".png") }
        return pngs + others
    }

    private func fetchFirstAvailable(candidates: [String], primaryKey: String, onLoaded: (() -> Void)?) {
        guard !candidates.isEmpty else { return }
        let trackKey = primaryKey.isEmpty ? candidates[0] : primaryKey

        if cachedImage(primaryUrl: primaryKey, fallbacks: candidates) != nil {
            return
        }

        lock.lock()
        if inFlight.contains(trackKey) {
            lock.unlock()
            return
        }
        inFlight.insert(trackKey)
        lock.unlock()

        Task.detached(priority: .utility) { [weak self] in
            guard let self = self else { return }
            defer {
                self.lock.lock()
                self.inFlight.remove(trackKey)
                self.lock.unlock()
            }

            for cand in candidates {
                guard let url = URL(string: cand) else { continue }
                var req = URLRequest(url: url)
                req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
                do {
                    let (data, resp) = try await self.session.data(for: req)
                    let status = (resp as? HTTPURLResponse)?.statusCode ?? 500
                    guard (200..<300).contains(status),
                          !data.isEmpty,
                          let img = UIImage(data: data) else {
                        continue
                    }

                    let candFile = self.diskFileURL(for: cand)
                    try? data.write(to: candFile, options: .atomic)
                    if !primaryKey.isEmpty && primaryKey != cand {
                        try? data.write(to: self.diskFileURL(for: primaryKey), options: .atomic)
                    }

                    self.lock.lock()
                    self.memCache[cand] = img
                    if !primaryKey.isEmpty {
                        self.memCache[primaryKey] = img
                    }
                    self.lock.unlock()

                    await MainActor.run {
                        self.revision += 1
                        onLoaded?()
                    }
                    return
                } catch {
                    continue
                }
            }
        }
    }

    private func diskFileURL(for urlStr: String) -> URL {
        let digest = SHA256.hash(data: Data(urlStr.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return diskDir.appendingPathComponent("\(hex).img")
    }
}
