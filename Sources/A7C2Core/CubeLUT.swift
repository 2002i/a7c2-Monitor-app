import Foundation

public struct CubeLUT: Sendable {
    public let title: String
    public let dimension: Int
    /// RGBA float32, red axis changes fastest, ready for CIColorCube.
    public let rgba: [Float]

    public init(text: String, fallbackName: String = "Imported LUT") throws {
        guard text.utf8.count <= 16_777_216 else { throw CubeError.invalid("文件超过 16 MB。") }
        var title = fallbackName
        var size: Int?
        var values: [Float] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.components(separatedBy: "#")[0].trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            let tokens = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            switch tokens[0] {
            case "TITLE": title = line.dropFirst(5).trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"")))
            case "LUT_3D_SIZE":
                guard size == nil, tokens.count == 2, let n = Int(tokens[1]), (2...64).contains(n) else { throw CubeError.invalid("仅支持 2–64 阶 3D LUT。") }
                size = n
            case "DOMAIN_MIN", "DOMAIN_MAX":
                let expected: Float = tokens[0] == "DOMAIN_MIN" ? 0 : 1
                guard tokens.count == 4, tokens.dropFirst().allSatisfy({ Float($0) == expected }) else { throw CubeError.invalid("目前仅支持 0–1 的 LUT 输入域。") }
            default:
                guard let n = size, tokens.count == 3, values.count < n * n * n * 4 else { throw CubeError.invalid("LUT 数据或关键字无效。") }
                for token in tokens {
                    guard let v = Float(token), v.isFinite else { throw CubeError.invalid("LUT 含无效颜色数据。") }
                    values.append(v)
                }
                values.append(1)
            }
        }
        guard let n = size, values.count == n * n * n * 4 else { throw CubeError.invalid("LUT 颜色数量不匹配。") }
        self.title = title; dimension = n; rgba = values
    }

    public var data: Data { rgba.withUnsafeBufferPointer { Data(buffer: $0) } }
}

public enum CubeError: LocalizedError {
    case invalid(String)
    public var errorDescription: String? { if case let .invalid(reason) = self { return reason }; return nil }
}
