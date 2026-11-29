import Foundation

enum MonitorWireError: LocalizedError {
    case malformed
    var errorDescription: String? { "机身返回的数据格式无效或当前版本尚不支持。" }
}

struct PTPBytes {
    let data: Data
    private(set) var offset = 0
    init(_ data: Data) { self.data = data }
    var remaining: Int { data.count - offset }

    mutating func integer(_ bytes: Int) throws -> UInt64 {
        guard (1...8).contains(bytes), bytes <= remaining else { throw MonitorWireError.malformed }
        var value: UInt64 = 0
        for n in 0..<bytes { value |= UInt64(data[data.startIndex + offset + n]) << (8 * n) }
        offset += bytes
        return value
    }
    mutating func skip(_ bytes: Int) throws {
        guard bytes >= 0, bytes <= remaining else { throw MonitorWireError.malformed }
        offset += bytes
    }

    mutating func string() throws -> String {
        let length = Int(try integer(1)) * 2
        let start = data.startIndex + offset
        try skip(length)
        guard length > 0 else { return "" }
        guard let text = String(data: data[start..<start+length], encoding: .utf16LittleEndian) else { throw MonitorWireError.malformed }
        return text.trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
    }

    mutating func value(type: Int) throws -> Int64? {
        if type == 0xffff { let count = try integer(1); try skip(Int(count) * 2); return nil }
        let scalar = type & ~0x4000
        guard (1...10).contains(scalar) else { throw MonitorWireError.malformed }
        let width = 1 << ((scalar - 1) / 2)
        if type != scalar { let count = try integer(4); try skip(Int(count) * width); return nil }
        if width == 16 { try skip(width); return nil }
        let raw = Int64(bitPattern: try integer(width))
        let shift = 64 - width * 8
        return scalar % 2 == 1 ? (raw << shift) >> shift : raw
    }
}

enum SonyMonitorWire {
    static func littleEndian(_ value: UInt64, bytes: Int) -> Data {
        Data((0..<bytes).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) })
    }
    static func command(_ operation: UInt16, transaction: UInt32, params: [UInt32]) -> Data {
        var data = littleEndian(UInt64(12 + 4 * params.count), bytes: 4)
        data += littleEndian(1, bytes: 2)
        data += littleEndian(UInt64(operation), bytes: 2)
        data += littleEndian(UInt64(transaction), bytes: 4)
        for param in params { data += littleEndian(UInt64(param), bytes: 4) }
        return data
    }

    struct Field {
        let property: RemoteProperty
        let width: Int
    }
    static func properties(_ data: Data, directWrites: Bool) throws -> [Field] {
        let names = [0x5007: "光圈", 0xd20d: "快门", 0xd21e: "ISO", 0x500f: "ISO", 0x5010: "曝光补偿", 0x5005: "白平衡", 0x5008: "焦距",
                     0xd0df: "快门类型", 0xd20f: "色温", 0x500a: "对焦模式", 0x500e: "曝光模式",
                     0xd22c: "对焦区域", 0x5013: "驱动模式", 0xd222: "照片保存位置", 0xd268: "传输图像尺寸", 0xd269: "传输文件格式", 0xd215: "待传照片"]
        var reader = PTPBytes(data)
        let count = Int(try reader.integer(4))
        try reader.skip(4)
        guard count <= reader.remaining / 7 else { throw MonitorWireError.malformed }
        var result: [Field] = []
        for _ in 0..<count {
            let code = Int(try reader.integer(2)), type = Int(try reader.integer(2))
            let access = try reader.integer(1), enabled = try reader.integer(1)
            _ = try reader.value(type: type)
            let current = try reader.value(type: type)
            let form = try reader.integer(1)
            var choices: [Int64] = []
            switch form {
            case 0: break
            case 1:
                let low = try reader.value(type: type), high = try reader.value(type: type), step = try reader.value(type: type)
                if let low, let high, let step, step > 0, low <= high, names[code] != nil {
                    var value = low
                    while value <= high && choices.count < 1000 {
                        choices.append(value)
                        let (next, overflow) = value.addingReportingOverflow(step)
                        if overflow { break }
                        value = next
                    }
                }
            case 2:
                let length = try reader.integer(2)
                for _ in 0..<length { if let v = try reader.value(type: type) { choices.append(v) } }
                // Some firmware appends a second list before the next property code.
                var peek = reader
                if let next = try? peek.integer(2), next < 0x5000 {
                    reader = peek
                    var secondary: [Int64] = []
                    for _ in 0..<next { if let v = try reader.value(type: type) { secondary.append(v) } }
                    let allowed = Set(secondary)
                    choices = choices.filter(allowed.contains)
                }
            default: throw MonitorWireError.malformed
            }
            if let name = names[code], let current, (1...8).contains(type) {
                let writable = directWrites && access == 1 && enabled == 1 && !choices.isEmpty && ![0x5008, 0xd215].contains(code)
                let p = RemoteProperty(code: code, name: name, group: "曝光", current: current, writable: writable, values: choices)
                result.append(Field(property: p, width: 1 << ((type - 1) / 2)))
            }
        }
        return result
    }

    static func extendedCodes(_ data: Data) throws -> Set<UInt16> {
        var reader = PTPBytes(data)
        try reader.skip(2)
        var codes = Set<UInt16>()
        for _ in 0..<2 {
            let count = Int(try reader.integer(4))
            guard count <= reader.remaining / 2 else { throw MonitorWireError.malformed }
            for _ in 0..<count { codes.insert(UInt16(try reader.integer(2))) }
        }
        return codes
    }

    static func originalInfo(_ data: Data) throws -> CameraOriginalMetadata {
        var reader = PTPBytes(data)
        try reader.skip(4)
        let format = Int(try reader.integer(2))
        try reader.skip(2)
        let size = try reader.integer(4)
        try reader.skip(40)
        let name = try reader.string()
        let created = reader.remaining > 0 ? try reader.string() : ""
        guard size > 0, size != UInt32.max, !name.isEmpty, name == (name as NSString).lastPathComponent,
              !name.contains("\\"), ["jpg","jpeg","arw","heic","heif","hif","dng","tif","tiff","sr2","srf"].contains((name as NSString).pathExtension.lowercased()) else {
            throw MonitorWireError.malformed
        }
        return .init(name: name, format: format, size: size, created: created)
    }

    static func previewJPEG(_ object: Data) throws -> Data {
        let marker = Data([0xff, 0xd8, 0xff])
        var reader = PTPBytes(object)
        let offset = Int((try? reader.integer(4)) ?? 0)
        let base = object.startIndex
        let start: Int
        if offset <= object.count - min(3, object.count), object.dropFirst(offset).starts(with: marker) {
            start = base + offset
        } else if let found = object.range(of: marker) {
            start = found.lowerBound
        } else { throw MonitorWireError.malformed }
        guard let end = object.range(of: Data([0xff, 0xd9]), options: .backwards, in: start..<object.endIndex) else {
            throw MonitorWireError.malformed
        }
        return object.subdata(in: start..<end.upperBound)
    }
}

/// Sony Smart Remote sends an 8-byte common header and 128-byte payload header.
/// URLSession may split either header or deliver multiple packets in one callback.
struct SmartRemotePackets {
    private var buffer = Data()
    mutating func append(_ data: Data) throws -> Data? {
        buffer.append(data)
        var latest: Data?
        while buffer.count >= 136 {
            let i = buffer.startIndex
            guard buffer[i] == 0xff, buffer[i+1] == 1 || buffer[i+1] == 2,
                  buffer[i+8..<i+12].elementsEqual([0x24,0x35,0x68,0x79]) else { throw MonitorWireError.malformed }
            let size = Int(buffer[i+12]) << 16 | Int(buffer[i+13]) << 8 | Int(buffer[i+14])
            guard size <= 8 * 1024 * 1024 else { throw MonitorWireError.malformed }
            let packet = 136 + size + Int(buffer[i+15])
            guard buffer.count >= packet else { break }
            if buffer[i+1] == 1 { latest = buffer.subdata(in: i+136..<i+136+size) }
            buffer.removeFirst(packet)
        }
        return latest
    }
}
