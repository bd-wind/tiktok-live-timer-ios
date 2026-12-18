import Foundation

final class LocalWorkspaceStore {
    static let shared = LocalWorkspaceStore()

    private let fm = FileManager.default
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private init() {
        encoder.outputFormatting = [.prettyPrinted]
    }

    private func safeKeySlug(_ key: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
        return String(key.uppercased().unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
    }

    private func appSupportDir() -> URL {
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let dir = base.appendingPathComponent("TikTokTimer", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private func workspaceFileURL(forKey key: String) -> URL {
        appSupportDir().appendingPathComponent("workspace_\(safeKeySlug(key)).json")
    }

    func soundCacheDirectory(forKey key: String) -> URL {
        let base = fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let dir = base
            .appendingPathComponent("TikTokTimerSounds", isDirectory: true)
            .appendingPathComponent(safeKeySlug(key), isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    func save(_ backup: LocalWorkspaceBackup, forKey key: String) {
        let url = workspaceFileURL(forKey: key)
        if let data = try? encoder.encode(backup) {
            try? data.write(to: url, options: .atomic)
        }
    }

    func load(forKey key: String) -> LocalWorkspaceBackup? {
        let url = workspaceFileURL(forKey: key)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(LocalWorkspaceBackup.self, from: data)
    }

    func cachedSoundURL(soundId: String, forKey key: String) -> URL {
        let safeFile = URL(fileURLWithPath: soundId).lastPathComponent
        return soundCacheDirectory(forKey: key).appendingPathComponent(safeFile)
    }

    func saveSoundData(_ data: Data, soundId: String, forKey key: String) -> URL? {
        let url = cachedSoundURL(soundId: soundId, forKey: key)
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}
