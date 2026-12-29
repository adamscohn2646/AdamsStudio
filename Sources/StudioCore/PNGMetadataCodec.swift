import Foundation

/// Pure-Swift PNG tEXt metadata codec for embedding and extracting complete `GenerationRecipe` JSON
/// directly inside PNG files without altering image pixels.
public enum PNGMetadataCodec {
    public static let recipeKeyword = "AtelierRecipe"
    public static let parametersKeyword = "parameters"
    private static let pngSignature: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]

    public enum CodecError: Error, LocalizedError {
        case invalidPNG
        case missingEndChunk

        public var errorDescription: String? {
            switch self {
            case .invalidPNG: return "File is not a valid PNG image."
            case .missingEndChunk: return "PNG image is missing an IEND chunk."
            }
        }
    }

    /// Embeds both `AtelierRecipe` (canonical JSON) and `parameters` (human-readable) into a PNG file.
    public static func embed(recipe: GenerationRecipe, into pngData: Data) throws -> Data {
        let recipeJSON = try recipe.toPrettyJSON()
        return try embedTextChunks(
            [
                (recipeKeyword, recipeJSON),
                (parametersKeyword, recipe.humanReadableSummary)
            ],
            into: pngData
        )
    }

    /// Strips all `tEXt`, `iTXt`, and `zTXt` metadata chunks from a PNG without re-encoding pixels.
    public static func stripTextChunks(from pngData: Data) throws -> Data {
        let bytes = [UInt8](pngData)
        guard bytes.count >= 8, Array(bytes[0..<8]) == pngSignature else {
            throw CodecError.invalidPNG
        }
        var output = Data(pngSignature)
        var offset = 8
        var foundIEND = false

        while offset + 12 <= bytes.count {
            let length = Int(readUInt32BE(bytes, at: offset))
            let typeStart = offset + 4
            let dataStart = offset + 8
            let dataEnd = dataStart + length
            let crcEnd = dataEnd + 4
            guard crcEnd <= bytes.count else { throw CodecError.invalidPNG }

            let typeStr = String(bytes: bytes[typeStart..<dataStart], encoding: .ascii) ?? ""
            if typeStr != "tEXt" && typeStr != "iTXt" && typeStr != "zTXt" {
                output.append(contentsOf: bytes[offset..<crcEnd])
            }
            offset = crcEnd
            if typeStr == "IEND" {
                foundIEND = true
                break
            }
        }
        guard foundIEND else { throw CodecError.missingEndChunk }
        return output
    }

    /// Reads an embedded `GenerationRecipe` back from a PNG file, if present.
    public static func extractRecipe(from pngData: Data) throws -> GenerationRecipe? {
        let chunks = try readTextChunks(from: pngData)
        guard let json = chunks[recipeKeyword] else { return nil }
        return try GenerationRecipe.fromJSON(json)
    }

    /// Reads all PNG `tEXt` chunks as a dictionary of keyword -> text.
    public static func readTextChunks(from pngData: Data) throws -> [String: String] {
        let bytes = [UInt8](pngData)
        guard bytes.count >= 8, Array(bytes[0..<8]) == pngSignature else {
            throw CodecError.invalidPNG
        }
        var result: [String: String] = [:]
        var offset = 8
        while offset + 12 <= bytes.count {
            let length = Int(readUInt32BE(bytes, at: offset))
            let typeStart = offset + 4
            let dataStart = offset + 8
            let dataEnd = dataStart + length
            let crcEnd = dataEnd + 4
            guard crcEnd <= bytes.count else { break }

            let typeStr = String(bytes: bytes[typeStart..<dataStart], encoding: .ascii) ?? ""
            if typeStr == "tEXt", length > 0 {
                let payload = Array(bytes[dataStart..<dataEnd])
                if let nullIdx = payload.firstIndex(of: 0) {
                    let key = String(bytes: payload[0..<nullIdx], encoding: .isoLatin1) ?? ""
                    let valBytes = Array(payload[(nullIdx + 1)...])
                    let val = String(bytes: valBytes, encoding: .utf8)
                        ?? String(bytes: valBytes, encoding: .isoLatin1)
                        ?? ""
                    if !key.isEmpty {
                        result[key] = val
                    }
                }
            }
            offset = crcEnd
            if typeStr == "IEND" { break }
        }
        return result
    }

    /// Injects `tEXt` chunks right before `IEND` (replacing any existing chunks with the same keywords).
    public static func embedTextChunks(_ entries: [(String, String)], into pngData: Data) throws -> Data {
        let bytes = [UInt8](pngData)
        guard bytes.count >= 8, Array(bytes[0..<8]) == pngSignature else {
            throw CodecError.invalidPNG
        }
        let replacingKeys = Set(entries.map(\.0))
        var output = Data(pngSignature)
        var offset = 8
        var foundIEND = false

        while offset + 12 <= bytes.count {
            let length = Int(readUInt32BE(bytes, at: offset))
            let typeStart = offset + 4
            let dataStart = offset + 8
            let dataEnd = dataStart + length
            let crcEnd = dataEnd + 4
            guard crcEnd <= bytes.count else { throw CodecError.invalidPNG }

            let typeStr = String(bytes: bytes[typeStart..<dataStart], encoding: .ascii) ?? ""

            if typeStr == "tEXt" {
                let payload = Array(bytes[dataStart..<dataEnd])
                if let nullIdx = payload.firstIndex(of: 0),
                   let key = String(bytes: payload[0..<nullIdx], encoding: .isoLatin1),
                   replacingKeys.contains(key) {
                    offset = crcEnd
                    continue
                }
            }

            if typeStr == "IEND" {
                for (key, value) in entries {
                    output.append(makeTextChunk(keyword: key, value: value))
                }
                output.append(contentsOf: bytes[offset..<crcEnd])
                foundIEND = true
                break
            } else {
                output.append(contentsOf: bytes[offset..<crcEnd])
            }
            offset = crcEnd
        }

        guard foundIEND else { throw CodecError.missingEndChunk }
        return output
    }

    private static func makeTextChunk(keyword: String, value: String) -> Data {
        let typeBytes: [UInt8] = Array("tEXt".utf8)
        var payload: [UInt8] = Array(keyword.utf8)
        payload.append(0)
        payload.append(contentsOf: value.utf8)

        var chunk = Data()
        chunk.append(contentsOf: uint32BE(UInt32(payload.count)))
        chunk.append(contentsOf: typeBytes)
        chunk.append(contentsOf: payload)

        var crcInput = typeBytes
        crcInput.append(contentsOf: payload)
        chunk.append(contentsOf: uint32BE(crc32(crcInput)))
        return chunk
    }

    private static func readUInt32BE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }

    private static func uint32BE(_ value: UInt32) -> [UInt8] {
        [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF)
        ]
    }

    private static let crcTable: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    private static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFFFFFF
        for b in bytes {
            c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8)
        }
        return c ^ 0xFFFFFFFF
    }
}
