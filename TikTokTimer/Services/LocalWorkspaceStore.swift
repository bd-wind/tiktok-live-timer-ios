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

    func soundStorageDirectory(forKey key: String) -> URL {
        let dir = appSupportDir()
            .appendingPathComponent("sounds", isDirectory: true)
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

    func builtInSounds() -> [SoundItem] {
        [
            SoundItem(id: "ting_cong.wav", name: "Ting cộng (Chuông sáng)", fileName: "ting_cong.wav", isBundled: true),
            SoundItem(id: "canh_bao_tru.wav", name: "Cảnh báo trừ", fileName: "canh_bao_tru.wav", isBundled: true),
            SoundItem(id: "xu_roi.wav", name: "Tiếng xu rơi", fileName: "xu_roi.wav", isBundled: true),
            SoundItem(id: "chuong_vang.wav", name: "Chuông vàng đôi", fileName: "chuong_vang.wav", isBundled: true)
        ]
    }

    private func sniffAudioExtension(from data: Data) -> String? {
        guard data.count >= 4 else { return nil }
        let b = [UInt8](data.prefix(12))
        if b.count >= 3, b[0] == 0x49, b[1] == 0x44, b[2] == 0x33 { return "mp3" } // ID3
        if b[0] == 0xFF, (b[1] & 0xE0) == 0xE0 { return "mp3" } // MPEG frame sync
        if b[0] == 0x52, b[1] == 0x49, b[2] == 0x46, b[3] == 0x46 { return "wav" } // RIFF
        if b.count >= 8, b[4] == 0x66, b[5] == 0x74, b[6] == 0x79, b[7] == 0x70 { return "m4a" } // ftyp
        if b[0] == 0x4F, b[1] == 0x67, b[2] == 0x67, b[3] == 0x53 { return "ogg" } // OggS
        if b[0] == 0x66, b[1] == 0x4C, b[2] == 0x61, b[3] == 0x43 { return "flac" } // fLaC
        if b[0] == 0x63, b[1] == 0x61, b[2] == 0x66, b[3] == 0x66 { return "caf" } // caff
        if b[0] == 0x46, b[1] == 0x4F, b[2] == 0x52, b[3] == 0x4D { return "aiff" } // FORM
        return nil
    }

    func importCustomSound(originalName: String, data: Data, forKey key: String) -> SoundItem? {
        let cleanOrig = URL(fileURLWithPath: originalName).lastPathComponent
        let ext = URL(fileURLWithPath: cleanOrig).pathExtension.lowercased()
        let allowed = ["wav", "mp3", "m4a", "ogg", "aac", "caf", "flac", "aiff", "aif"]
        let sniffed = sniffAudioExtension(from: data)
        let validExt = sniffed ?? (allowed.contains(ext) ? ext : "mp3")
        let baseRaw = URL(fileURLWithPath: cleanOrig).deletingPathExtension().lastPathComponent
        let safeBase = baseRaw
            .replacingOccurrences(of: "[^a-zA-Z0-9_-]", with: "_", options: .regularExpression)
            .prefix(28)
        let hexTag = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(6)).lowercased()
        let fileName = "custom_\(hexTag)_\(safeBase.isEmpty ? "sound" : String(safeBase)).\(validExt)"
        let outURL = soundStorageDirectory(forKey: key).appendingPathComponent(fileName)

        do {
            try data.write(to: outURL, options: .atomic)
            let displayName = baseRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            return SoundItem(
                id: fileName,
                name: displayName.isEmpty ? fileName : displayName,
                fileName: fileName,
                isBundled: false
            )
        } catch {
            return nil
        }
    }

    func resolveSoundURL(soundId: String, customSounds: [SoundItem], forKey key: String) -> URL? {
        let cleanFile = URL(fileURLWithPath: soundId).lastPathComponent
        guard !cleanFile.isEmpty else { return nil }

        let customURL = soundStorageDirectory(forKey: key).appendingPathComponent(cleanFile)
        if fm.fileExists(atPath: customURL.path) {
            return customURL
        }

        if let matchedCustom = customSounds.first(where: { $0.id == soundId || $0.fileName == cleanFile }) {
            let url = soundStorageDirectory(forKey: key).appendingPathComponent(matchedCustom.fileName)
            if fm.fileExists(atPath: url.path) {
                return url
            }
        }

        let nameNoExt = URL(fileURLWithPath: cleanFile).deletingPathExtension().lastPathComponent
        let ext = URL(fileURLWithPath: cleanFile).pathExtension
        if let bundleUrl = Bundle.main.url(forResource: nameNoExt, withExtension: ext)
            ?? Bundle.main.url(forResource: nameNoExt, withExtension: ext, subdirectory: "Sounds")
            ?? Bundle.main.url(forResource: nameNoExt, withExtension: ext, subdirectory: "Resources/Sounds") {
            return bundleUrl
        }
        return nil
    }
}
