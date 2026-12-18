import Foundation

enum RuntimeSecrets {
    private static let xorMask: UInt8 = 0x5A
    private static let eulerKeyObfuscated: [UInt8] = []
    private static let firebaseUrlObfuscated: [UInt8] = []

    static var eulerApiKey: String {
        let bytes = eulerKeyObfuscated.map { $0 ^ xorMask }
        return String(bytes: bytes, encoding: .utf8) ?? ""
    }

    static var firebaseDbURL: String {
        let bytes = firebaseUrlObfuscated.map { $0 ^ xorMask }
        return String(bytes: bytes, encoding: .utf8) ?? ""
    }
}
