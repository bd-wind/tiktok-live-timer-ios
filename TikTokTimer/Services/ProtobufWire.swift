import Foundation

enum GzipHelper {
    static func decompress(_ data: Data) -> Data? {
        guard data.count >= 2 else { return nil }
        if data[data.startIndex] != 0x1F || data[data.startIndex + 1] != 0x8B {
            return nil
        }

        var stream = z_stream()
        let initStatus = inflateInit2_(
            &stream,
            16 + MAX_WBITS,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else { return nil }
        defer { inflateEnd(&stream) }

        var outData = Data()
        let chunkSize = 16384
        var chunk = [UInt8](repeating: 0, count: chunkSize)

        let ok: Bool = data.withUnsafeBytes { rawIn -> Bool in
            guard let inBase = rawIn.bindMemory(to: Bytef.self).baseAddress else { return false }
            stream.next_in = UnsafeMutablePointer(mutating: inBase)
            stream.avail_in = uInt(data.count)

            while true {
                var bytesWritten = 0
                var status: Int32 = Z_OK
                chunk.withUnsafeMutableBufferPointer { outPtr in
                    stream.next_out = outPtr.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    status = inflate(&stream, Z_NO_FLUSH)
                    bytesWritten = chunkSize - Int(stream.avail_out)
                }
                if bytesWritten > 0 {
                    outData.append(chunk, count: bytesWritten)
                }
                if status == Z_STREAM_END {
                    return true
                }
                if status != Z_OK {
                    return false
                }
            }
        }
        return ok ? outData : nil
    }
}

final class ProtobufReader {
    private let bytes: [UInt8]
    private var pos: Int = 0
    private let end: Int

    init(data: Data) {
        self.bytes = [UInt8](data)
        self.end = self.bytes.count
    }

    var hasMore: Bool { pos < end }

    func readVarint64() -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while pos < end && shift < 64 {
            let b = bytes[pos]
            pos += 1
            result |= UInt64(b & 0x7F) << shift
            if (b & 0x80) == 0 {
                return result
            }
            shift += 7
        }
        return result
    }

    func readSignedInt64() -> Int64 {
        Int64(bitPattern: readVarint64())
    }

    func readInt32() -> Int32 {
        Int32(truncatingIfNeeded: readVarint64())
    }

    func readBool() -> Bool {
        readVarint64() != 0
    }

    func readBytes() -> Data {
        let len = Int(clamping: readVarint64())
        guard len > 0, pos < end else { return Data() }
        let safeEnd = min(end, pos + len)
        let sub = Data(bytes[pos..<safeEnd])
        pos = safeEnd
        return sub
    }

    func readString() -> String {
        let d = readBytes()
        return String(data: d, encoding: .utf8) ?? ""
    }

    func skipField(wireType: Int) {
        switch wireType {
        case 0:
            _ = readVarint64()
        case 1:
            pos = min(end, pos + 8)
        case 2:
            let len = Int(clamping: readVarint64())
            if len > 0 {
                pos = min(end, pos + len)
            }
        case 3:
            while hasMore {
                let tag = readVarint64()
                let wt = Int(tag & 7)
                if wt == 4 || tag == 0 { break }
                skipField(wireType: wt)
            }
        case 4:
            break
        case 5:
            pos = min(end, pos + 4)
        default:
            pos = end
        }
    }
}

final class ProtobufWriter {
    private(set) var data = Data()

    func writeVarint64(_ value: UInt64) {
        var v = value
        while true {
            if (v & ~0x7F) == 0 {
                data.append(UInt8(v))
                return
            }
            data.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
    }

    func writeTag(fieldNumber: Int, wireType: Int) {
        writeVarint64(UInt64((fieldNumber << 3) | (wireType & 7)))
    }

    func writeInt64(fieldNumber: Int, value: Int64) {
        writeTag(fieldNumber: fieldNumber, wireType: 0)
        writeVarint64(UInt64(bitPattern: value))
    }

    func writeString(fieldNumber: Int, value: String) {
        guard !value.isEmpty, let d = value.data(using: .utf8) else { return }
        writeTag(fieldNumber: fieldNumber, wireType: 2)
        writeVarint64(UInt64(d.count))
        data.append(d)
    }

    func writeBytes(fieldNumber: Int, value: Data) {
        guard !value.isEmpty else { return }
        writeTag(fieldNumber: fieldNumber, wireType: 2)
        writeVarint64(UInt64(value.count))
        data.append(value)
    }
}

// MARK: - Protobuf Wire Structs

struct ProtoPushFrame {
    var seqId: Int64 = 0
    var logId: Int64 = 0
    var payloadEncoding: String = ""
    var payloadType: String = ""
    var payload: Data = Data()

    static func decode(_ data: Data) -> ProtoPushFrame {
        var frame = ProtoPushFrame()
        let reader = ProtobufReader(data: data)
        while reader.hasMore {
            let tag = reader.readVarint64()
            if tag == 0 { break }
            let field = Int(tag >> 3)
            let wt = Int(tag & 7)
            switch (field, wt) {
            case (1, 0): frame.seqId = reader.readSignedInt64()
            case (2, 0): frame.logId = reader.readSignedInt64()
            case (6, 2): frame.payloadEncoding = reader.readString()
            case (7, 2): frame.payloadType = reader.readString()
            case (8, 2): frame.payload = reader.readBytes()
            default: reader.skipField(wireType: wt)
            }
        }
        return frame
    }

    func encode() -> Data {
        let w = ProtobufWriter()
        if seqId != 0 { w.writeInt64(fieldNumber: 1, value: seqId) }
        if logId != 0 { w.writeInt64(fieldNumber: 2, value: logId) }
        if !payloadEncoding.isEmpty { w.writeString(fieldNumber: 6, value: payloadEncoding) }
        if !payloadType.isEmpty { w.writeString(fieldNumber: 7, value: payloadType) }
        if !payload.isEmpty { w.writeBytes(fieldNumber: 8, value: payload) }
        return w.data
    }
}

struct ProtoBaseMessage {
    var method: String = ""
    var payload: Data = Data()
    var msgId: Int64 = 0

    static func decode(_ data: Data) -> ProtoBaseMessage {
        var msg = ProtoBaseMessage()
        let reader = ProtobufReader(data: data)
        while reader.hasMore {
            let tag = reader.readVarint64()
            if tag == 0 { break }
            let field = Int(tag >> 3)
            let wt = Int(tag & 7)
            switch (field, wt) {
            case (1, 2): msg.method = reader.readString()
            case (2, 2): msg.payload = reader.readBytes()
            case (3, 0): msg.msgId = reader.readSignedInt64()
            default: reader.skipField(wireType: wt)
            }
        }
        return msg
    }
}

struct ProtoFetchResult {
    var messages: [ProtoBaseMessage] = []
    var cursor: String = ""
    var internalExt: String = ""
    var routeParams: [String: String] = [:]
    var needAck: Bool = false
    var pushServer: String = ""

    static func decode(_ data: Data) -> ProtoFetchResult {
        var res = ProtoFetchResult()
        let reader = ProtobufReader(data: data)
        while reader.hasMore {
            let tag = reader.readVarint64()
            if tag == 0 { break }
            let field = Int(tag >> 3)
            let wt = Int(tag & 7)
            switch (field, wt) {
            case (1, 2):
                res.messages.append(ProtoBaseMessage.decode(reader.readBytes()))
            case (2, 2):
                res.cursor = reader.readString()
            case (5, 2):
                res.internalExt = reader.readString()
            case (7, 2):
                let entryData = reader.readBytes()
                let entryReader = ProtobufReader(data: entryData)
                var k = ""
                var v = ""
                while entryReader.hasMore {
                    let etag = entryReader.readVarint64()
                    if etag == 0 { break }
                    let ef = Int(etag >> 3)
                    let ewt = Int(etag & 7)
                    switch (ef, ewt) {
                    case (1, 2): k = entryReader.readString()
                    case (2, 2): v = entryReader.readString()
                    default: entryReader.skipField(wireType: ewt)
                    }
                }
                if !k.isEmpty && !v.isEmpty {
                    res.routeParams[k] = v
                }
            case (9, 0):
                res.needAck = reader.readBool()
            case (10, 2):
                res.pushServer = reader.readString()
            default:
                reader.skipField(wireType: wt)
            }
        }
        return res
    }
}

struct ProtoDisplayText {
    var key: String = ""
    var defaultPattern: String = ""

    static func decode(_ data: Data) -> ProtoDisplayText {
        var txt = ProtoDisplayText()
        let reader = ProtobufReader(data: data)
        while reader.hasMore {
            let tag = reader.readVarint64()
            if tag == 0 { break }
            let field = Int(tag >> 3)
            let wt = Int(tag & 7)
            switch (field, wt) {
            case (1, 2): txt.key = reader.readString()
            case (2, 2): txt.defaultPattern = reader.readString()
            default: reader.skipField(wireType: wt)
            }
        }
        return txt
    }
}

struct ProtoCommonData {
    var msgId: Int64 = 0
    var createTime: Int64 = 0
    var displayText: ProtoDisplayText?

    static func decode(_ data: Data) -> ProtoCommonData {
        var c = ProtoCommonData()
        let reader = ProtobufReader(data: data)
        while reader.hasMore {
            let tag = reader.readVarint64()
            if tag == 0 { break }
            let field = Int(tag >> 3)
            let wt = Int(tag & 7)
            switch (field, wt) {
            case (2, 0): c.msgId = reader.readSignedInt64()
            case (4, 0): c.createTime = reader.readSignedInt64()
            case (8, 2): c.displayText = ProtoDisplayText.decode(reader.readBytes())
            default: reader.skipField(wireType: wt)
            }
        }
        return c
    }
}

struct ProtoUser {
    var id: String = ""
    var nickname: String = ""
    var displayId: String = ""
    var secUid: String = ""

    static func decode(_ data: Data) -> ProtoUser {
        var u = ProtoUser()
        let reader = ProtobufReader(data: data)
        while reader.hasMore {
            let tag = reader.readVarint64()
            if tag == 0 { break }
            let field = Int(tag >> 3)
            let wt = Int(tag & 7)
            switch (field, wt) {
            case (1, 0): u.id = String(reader.readSignedInt64())
            case (3, 2): u.nickname = reader.readString()
            case (38, 2): u.displayId = reader.readString()
            case (46, 2): u.secUid = reader.readString()
            default: reader.skipField(wireType: wt)
            }
        }
        return u
    }
}

struct ProtoGiftMeta {
    var id: Int = 0
    var describe: String = ""
    var combo: Bool = false
    var type: Int = 0
    var diamondCount: Int = 0
    var name: String = ""

    static func decode(_ data: Data) -> ProtoGiftMeta {
        var g = ProtoGiftMeta()
        let reader = ProtobufReader(data: data)
        while reader.hasMore {
            let tag = reader.readVarint64()
            if tag == 0 { break }
            let field = Int(tag >> 3)
            let wt = Int(tag & 7)
            switch (field, wt) {
            case (2, 2): g.describe = reader.readString()
            case (5, 0): g.id = Int(reader.readSignedInt64())
            case (10, 0): g.combo = reader.readBool()
            case (11, 0): g.type = Int(reader.readInt32())
            case (12, 0): g.diamondCount = Int(reader.readInt32())
            case (16, 2): g.name = reader.readString()
            default: reader.skipField(wireType: wt)
            }
        }
        return g
    }
}

struct ProtoGiftEvent {
    var common: ProtoCommonData?
    var giftId: Int = 0
    var repeatCount: Int = 1
    var user: ProtoUser?
    var repeatEnd: Int = 0
    var groupId: String = ""
    var gift: ProtoGiftMeta?

    static func decode(_ data: Data) -> ProtoGiftEvent {
        var ev = ProtoGiftEvent()
        let reader = ProtobufReader(data: data)
        while reader.hasMore {
            let tag = reader.readVarint64()
            if tag == 0 { break }
            let field = Int(tag >> 3)
            let wt = Int(tag & 7)
            switch (field, wt) {
            case (1, 2): ev.common = ProtoCommonData.decode(reader.readBytes())
            case (2, 0): ev.giftId = Int(reader.readSignedInt64())
            case (5, 0): ev.repeatCount = Int(reader.readInt32())
            case (7, 2): ev.user = ProtoUser.decode(reader.readBytes())
            case (9, 0): ev.repeatEnd = Int(reader.readInt32())
            case (11, 0): ev.groupId = String(reader.readSignedInt64())
            case (15, 2): ev.gift = ProtoGiftMeta.decode(reader.readBytes())
            default: reader.skipField(wireType: wt)
            }
        }
        return ev
    }
}

struct ProtoLikeEvent {
    var common: ProtoCommonData?
    var count: Int = 1
    var total: Int = 0
    var user: ProtoUser?

    static func decode(_ data: Data) -> ProtoLikeEvent {
        var ev = ProtoLikeEvent()
        let reader = ProtobufReader(data: data)
        while reader.hasMore {
            let tag = reader.readVarint64()
            if tag == 0 { break }
            let field = Int(tag >> 3)
            let wt = Int(tag & 7)
            switch (field, wt) {
            case (1, 2): ev.common = ProtoCommonData.decode(reader.readBytes())
            case (2, 0): ev.count = Int(reader.readInt32())
            case (3, 0): ev.total = Int(reader.readSignedInt64())
            case (5, 2): ev.user = ProtoUser.decode(reader.readBytes())
            default: reader.skipField(wireType: wt)
            }
        }
        return ev
    }
}

struct ProtoSocialEvent {
    var common: ProtoCommonData?
    var user: ProtoUser?
    var shareType: Int = 0
    var action: Int64 = 0
    var followType: Int = 0

    static func decode(_ data: Data) -> ProtoSocialEvent {
        var ev = ProtoSocialEvent()
        let reader = ProtobufReader(data: data)
        while reader.hasMore {
            let tag = reader.readVarint64()
            if tag == 0 { break }
            let field = Int(tag >> 3)
            let wt = Int(tag & 7)
            switch (field, wt) {
            case (1, 2): ev.common = ProtoCommonData.decode(reader.readBytes())
            case (2, 2): ev.user = ProtoUser.decode(reader.readBytes())
            case (3, 0): ev.shareType = Int(reader.readInt32())
            case (4, 0): ev.action = reader.readSignedInt64()
            case (13, 0): ev.followType = Int(reader.readInt32())
            default: reader.skipField(wireType: wt)
            }
        }
        return ev
    }
}

struct ProtoRoomUserEvent {
    var total: Int = 0

    static func decode(_ data: Data) -> ProtoRoomUserEvent {
        var ev = ProtoRoomUserEvent()
        let reader = ProtobufReader(data: data)
        while reader.hasMore {
            let tag = reader.readVarint64()
            if tag == 0 { break }
            let field = Int(tag >> 3)
            let wt = Int(tag & 7)
            switch (field, wt) {
            case (3, 0): ev.total = Int(clamping: reader.readSignedInt64())
            default: reader.skipField(wireType: wt)
            }
        }
        return ev
    }
}

struct ProtoChatEvent {
    var common: ProtoCommonData?
    var user: ProtoUser?
    var content: String = ""

    static func decode(_ data: Data) -> ProtoChatEvent {
        var ev = ProtoChatEvent()
        let reader = ProtobufReader(data: data)
        while reader.hasMore {
            let tag = reader.readVarint64()
            if tag == 0 { break }
            let field = Int(tag >> 3)
            let wt = Int(tag & 7)
            switch (field, wt) {
            case (1, 2): ev.common = ProtoCommonData.decode(reader.readBytes())
            case (2, 2): ev.user = ProtoUser.decode(reader.readBytes())
            case (3, 2): ev.content = reader.readString()
            default: reader.skipField(wireType: wt)
            }
        }
        return ev
    }
}

struct ProtoMemberEvent {
    var common: ProtoCommonData?
    var user: ProtoUser?
    var memberCount: Int = 0
    var action: Int = 0
    var actionDescription: String = ""

    static func decode(_ data: Data) -> ProtoMemberEvent {
        var ev = ProtoMemberEvent()
        let reader = ProtobufReader(data: data)
        while reader.hasMore {
            let tag = reader.readVarint64()
            if tag == 0 { break }
            let field = Int(tag >> 3)
            let wt = Int(tag & 7)
            switch (field, wt) {
            case (1, 2): ev.common = ProtoCommonData.decode(reader.readBytes())
            case (2, 2): ev.user = ProtoUser.decode(reader.readBytes())
            case (3, 0): ev.memberCount = Int(reader.readInt32())
            case (10, 0): ev.action = Int(reader.readInt32())
            case (11, 2): ev.actionDescription = reader.readString()
            default: reader.skipField(wireType: wt)
            }
        }
        return ev
    }
}

struct ProtoControlEvent {
    var action: Int = 0

    static func decode(_ data: Data) -> ProtoControlEvent {
        var ev = ProtoControlEvent()
        let reader = ProtobufReader(data: data)
        while reader.hasMore {
            let tag = reader.readVarint64()
            if tag == 0 { break }
            let field = Int(tag >> 3)
            let wt = Int(tag & 7)
            switch (field, wt) {
            case (2, 0): ev.action = Int(reader.readInt32())
            default: reader.skipField(wireType: wt)
            }
        }
        return ev
    }
}

enum ProtoWebcastFrames {
    static func encodeImEnterRoom(roomId: Int64, enterUniqueId: Int64) -> Data {
        let enterWriter = ProtobufWriter()
        enterWriter.writeInt64(fieldNumber: 1, value: roomId)
        enterWriter.writeInt64(fieldNumber: 4, value: 12)
        enterWriter.writeString(fieldNumber: 5, value: "audience")
        enterWriter.writeInt64(fieldNumber: 8, value: enterUniqueId)

        var frame = ProtoPushFrame()
        frame.payloadEncoding = "pb"
        frame.payloadType = "im_enter_room"
        frame.payload = enterWriter.data
        return frame.encode()
    }

    static func encodeHeartbeat(roomId: Int64, seqId: Int64) -> Data {
        let hbWriter = ProtobufWriter()
        hbWriter.writeInt64(fieldNumber: 1, value: roomId)
        hbWriter.writeInt64(fieldNumber: 2, value: seqId)

        var frame = ProtoPushFrame()
        frame.payloadEncoding = "pb"
        frame.payloadType = "hb"
        frame.payload = hbWriter.data
        return frame.encode()
    }

    static func encodeAck(logId: Int64, internalExt: String) -> Data {
        var frame = ProtoPushFrame()
        frame.logId = logId
        frame.payloadEncoding = "pb"
        frame.payloadType = "ack"
        frame.payload = Data(internalExt.utf8)
        return frame.encode()
    }
}
