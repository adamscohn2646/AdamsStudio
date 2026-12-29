import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Pure-Swift binary codec for Draw Things `NNC.Tensor` payloads exchanged over gRPC with `gRPCServerCLI`.
///
/// Wire layout (matches `s4nnc/nnc/Tensor.swift` `data(using: [])` & `ccv_nnc_tensor_param_t`):
/// - Bytes 0..<4   : `UInt32` codec identifier (`0` = uncompressed raw tensor)
/// - Bytes 4..<8   : `Int32`  `type` (`0x1` = `CCV_TENSOR_CPU_MEMORY`)
/// - Bytes 8..<12  : `Int32`  `format` (`0x02` = `CCV_TENSOR_FORMAT_NHWC`)
/// - Bytes 12..<16 : `Int32`  `datatype` (`0x20000` = `CCV_16F`, `0x01000` = `CCV_8U`, `0x04000` = `CCV_32F`)
/// - Bytes 16..<20 : `Int32`  `reserved` (`0`)
/// - Bytes 20..<68 : `12 × Int32` `dim` (zero-terminated shape dimensions)
/// - Bytes 68...   : contiguous element payload (little-endian `Float16`, `UInt8`, or `Float32`)
public enum DrawThingsTensorCodec {
    public static let headerByteCount = 68

    public static let memoryCPU: Int32 = 0x1
    public static let formatNHWC: Int32 = 0x02
    public static let datatypeUInt8: Int32 = 0x01000
    public static let datatypeFloat32: Int32 = 0x04000
    public static let datatypeFloat16: Int32 = 0x20000

    public struct TensorHeader: Equatable, Sendable {
        public let identifier: UInt32
        public let type: Int32
        public let format: Int32
        public let datatype: Int32
        public let reserved: Int32
        public let dimensions: [Int]

        public init(
            identifier: UInt32 = 0,
            type: Int32 = DrawThingsTensorCodec.memoryCPU,
            format: Int32 = DrawThingsTensorCodec.formatNHWC,
            datatype: Int32,
            reserved: Int32 = 0,
            dimensions: [Int]
        ) {
            self.identifier = identifier
            self.type = type
            self.format = format
            self.datatype = datatype
            self.reserved = reserved
            self.dimensions = dimensions
        }

        public var elementCount: Int {
            guard !dimensions.isEmpty else { return 0 }
            return dimensions.reduce(1, *)
        }
    }

    public enum CodecError: Error, LocalizedError, Sendable {
        case invalidImageData
        case invalidTensorData(String)
        case unsupportedCompressedTensor(UInt32)
        case pngEncodingFailed

        public var errorDescription: String? {
            switch self {
            case .invalidImageData:
                return "Could not decode image data for tensor conversion."
            case .invalidTensorData(let detail):
                return "Invalid tensor payload: \(detail)"
            case .unsupportedCompressedTensor(let id):
                return "Received compressed tensor (codec 0x\(String(id, radix: 16))); ensure gRPCServerCLI runs with --no-response-compression."
            case .pngEncodingFailed:
                return "Failed to encode decoded tensor into PNG."
            }
        }
    }

    // MARK: - Header Serialization

    public static func encodeHeader(_ header: TensorHeader) -> Data {
        var data = Data(capacity: headerByteCount)
        func appendLE<T: FixedWidthInteger>(_ v: T) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        appendLE(header.identifier)
        appendLE(header.type)
        appendLE(header.format)
        appendLE(header.datatype)
        appendLE(header.reserved)
        for i in 0..<12 {
            let dimVal: Int32 = i < header.dimensions.count ? Int32(header.dimensions[i]) : 0
            appendLE(dimVal)
        }
        return data
    }

    public static func parseHeader(from data: Data) throws -> TensorHeader {
        guard data.count >= headerByteCount else {
            throw CodecError.invalidTensorData("Payload too short (\(data.count) bytes, need >= \(headerByteCount)).")
        }
        func readUInt32(at offset: Int) -> UInt32 {
            data.withUnsafeBytes { raw in
                UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
        }
        func readInt32(at offset: Int) -> Int32 {
            data.withUnsafeBytes { raw in
                Int32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: Int32.self))
            }
        }

        let identifier = readUInt32(at: 0)
        if identifier != 0 {
            throw CodecError.unsupportedCompressedTensor(identifier)
        }
        let type = readInt32(at: 4)
        let format = readInt32(at: 8)
        let datatype = readInt32(at: 12)
        let reserved = readInt32(at: 16)
        var dims: [Int] = []
        for i in 0..<12 {
            let d = Int(readInt32(at: 20 + i * 4))
            if d == 0 { break }
            dims.append(d)
        }
        return TensorHeader(
            identifier: identifier,
            type: type,
            format: format,
            datatype: datatype,
            reserved: reserved,
            dimensions: dims
        )
    }

    // MARK: - Image -> Float16 Tensor (Canvas / Moodboard / ControlNet Hint)

    /// Encodes an encoded image (PNG/JPEG/TIFF) into a Draw Things NHWC `Float16` tensor:
    /// - `preserveAlpha == false`: `[1, H, W, 3]` RGB in `[-1, 1]`
    /// - `preserveAlpha == true` (for Qwen Image 2.1): `[1, H, W, 4]` alpha-first `[A, R, G, B]` where
    ///   `A` is in `[0, 1]` and unpremultiplied `R, G, B` are in `[-1, 1]`.
    /// - When `targetSize` is provided, resizes to cover `targetSize` (aspect-fill + center-crop) when
    ///   `cropToFit == true`, or scales to fit inside `targetSize` while preserving aspect ratio when `false`.
    public static func encodeImageTensor(
        imageData: Data,
        targetSize: (width: Int, height: Int)? = nil,
        cropToFit: Bool = true,
        preserveAlpha: Bool = false
    ) throws -> Data {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw CodecError.invalidImageData
        }
        return try encodeImageTensor(
            cgImage: cgImage,
            targetSize: targetSize,
            cropToFit: cropToFit,
            preserveAlpha: preserveAlpha
        )
    }

    public static func encodeImageTensor(
        cgImage: CGImage,
        targetSize: (width: Int, height: Int)? = nil,
        cropToFit: Bool = true,
        preserveAlpha: Bool = false
    ) throws -> Data {
        let outW: Int
        let outH: Int
        let drawRect: CGRect

        if let target = targetSize, target.width > 0, target.height > 0 {
            if cropToFit {
                outW = target.width
                outH = target.height
                let scaledW: Double
                let scaledH: Double
                if cgImage.width * outH > cgImage.height * outW {
                    scaledH = Double(outH)
                    scaledW = Double(cgImage.width) * Double(outH) / Double(cgImage.height)
                } else {
                    scaledW = Double(outW)
                    scaledH = Double(cgImage.height) * Double(outW) / Double(cgImage.width)
                }
                drawRect = CGRect(
                    x: (Double(outW) - scaledW) / 2.0,
                    y: (Double(outH) - scaledH) / 2.0,
                    width: scaledW,
                    height: scaledH
                )
            } else {
                // Scale to cover target without cropping (matches Draw Things moodboard scaling)
                if target.width * cgImage.height > cgImage.width * target.height {
                    outW = target.width
                    outH = max(1, Int((Double(cgImage.height) * Double(target.width) / Double(cgImage.width)).rounded()))
                } else {
                    outH = target.height
                    outW = max(1, Int((Double(cgImage.width) * Double(target.height) / Double(cgImage.height)).rounded()))
                }
                drawRect = CGRect(x: 0, y: 0, width: outW, height: outH)
            }
        } else {
            outW = cgImage.width
            outH = cgImage.height
            drawRect = CGRect(x: 0, y: 0, width: outW, height: outH)
        }

        let bytesPerRow = outW * 4
        var rgba = [UInt8](repeating: 0, count: outH * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

        guard let ctx = CGContext(
            data: &rgba,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw CodecError.invalidImageData
        }
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: drawRect)

        let channels = preserveAlpha ? 4 : 3
        let header = TensorHeader(
            datatype: datatypeFloat16,
            dimensions: [1, outH, outW, channels]
        )
        var result = encodeHeader(header)
        let pixelCount = outW * outH
        var payload = [UInt16](repeating: 0, count: pixelCount * channels)

        for i in 0..<pixelCount {
            let p = i * 4
            let rByte = rgba[p]
            let gByte = rgba[p + 1]
            let bByte = rgba[p + 2]
            let aByte = rgba[p + 3]

            let alphaF = Float(aByte) / 255.0
            let rNorm: Float
            let gNorm: Float
            let bNorm: Float

            if aByte == 255 {
                rNorm = Float(rByte) * (2.0 / 255.0) - 1.0
                gNorm = Float(gByte) * (2.0 / 255.0) - 1.0
                bNorm = Float(bByte) * (2.0 / 255.0) - 1.0
            } else if aByte == 0 {
                rNorm = preserveAlpha ? -1.0 : 0.0
                gNorm = preserveAlpha ? -1.0 : 0.0
                bNorm = preserveAlpha ? -1.0 : 0.0
            } else {
                // Unpremultiply
                let invAlpha = 255.0 / Float(aByte)
                rNorm = min(max((Float(rByte) * invAlpha) * (2.0 / 255.0) - 1.0, -1.0), 1.0)
                gNorm = min(max((Float(gByte) * invAlpha) * (2.0 / 255.0) - 1.0, -1.0), 1.0)
                bNorm = min(max((Float(bByte) * invAlpha) * (2.0 / 255.0) - 1.0, -1.0), 1.0)
            }

            let dst = i * channels
            if preserveAlpha {
                payload[dst] = Float16(alphaF).bitPattern.littleEndian
                payload[dst + 1] = Float16(rNorm).bitPattern.littleEndian
                payload[dst + 2] = Float16(gNorm).bitPattern.littleEndian
                payload[dst + 3] = Float16(bNorm).bitPattern.littleEndian
            } else {
                payload[dst] = Float16(rNorm).bitPattern.littleEndian
                payload[dst + 1] = Float16(gNorm).bitPattern.littleEndian
                payload[dst + 2] = Float16(bNorm).bitPattern.littleEndian
            }
        }

        payload.withUnsafeBytes { result.append(contentsOf: $0) }
        return result
    }

    // MARK: - Mask PNG -> UInt8 Binary Mask Tensor

    /// Encodes a grayscale mask PNG (white = edit/inpaint region, black = keep original) into a
    /// Draw Things 2D `.NC(height, width)` `UInt8` binary mask tensor.
    ///
    /// Matches `LocalImageGenerator.swift` `generateImageWithMask`:
    /// - `0`: retain original pixels across all denoising steps
    /// - `2 | keepBits`: explicitly masked region to inpaint (with top 5 bits `0xf8` encoding anti-aliased edge feathering;
    ///   pure white `255` maps to `2`, which works identically across Qwen 2.1, Krea 2, SDXL, and Flux).
    public static func encodeMaskTensor(
        maskImageData: Data,
        width: Int,
        height: Int
    ) throws -> Data {
        guard let source = CGImageSourceCreateWithData(maskImageData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw CodecError.invalidImageData
        }
        return try encodeMaskTensor(cgImage: cgImage, width: width, height: height)
    }

    public static func encodeMaskTensor(
        cgImage: CGImage,
        width: Int,
        height: Int
    ) throws -> Data {
        let bytesPerRow = width * 4
        var rgba = [UInt8](repeating: 0, count: height * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

        guard let ctx = CGContext(
            data: &rgba,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw CodecError.invalidImageData
        }
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        let header = TensorHeader(
            datatype: datatypeUInt8,
            dimensions: [height, width]
        )
        var result = encodeHeader(header)
        let pixelCount = width * height
        var maskBytes = [UInt8](repeating: 0, count: pixelCount)

        for i in 0..<pixelCount {
            let p = i * 4
            let r = Int(rgba[p])
            let g = Int(rgba[p + 1])
            let b = Int(rgba[p + 2])
            let luma = (r * 6969 + g * 23434 + b * 2365) >> 15
            if luma < 8 {
                maskBytes[i] = 0 // Retain original
            } else {
                let keepBits = UInt8(max(0, min(255, 255 - luma))) & 0xf8
                maskBytes[i] = 2 | keepBits
            }
        }

        result.append(contentsOf: maskBytes)
        return result
    }

    // MARK: - Generated Image Tensor -> PNG

    /// Decodes a returned Draw Things image tensor (`[1, H, W, 3]` RGB or `[1, H, W, 4]` alpha-first ARGB)
    /// into a standard PNG `Data`.
    public static func decodeImageTensorToPNG(_ data: Data) throws -> Data {
        let header = try parseHeader(from: data)
        guard header.dimensions.count >= 3 else {
            throw CodecError.invalidTensorData("Expected 3D/4D image tensor, got \(header.dimensions).")
        }
        let channels = header.dimensions[header.dimensions.count - 1]
        let width = header.dimensions[header.dimensions.count - 2]
        let height = header.dimensions[header.dimensions.count - 3]
        guard width > 0, height > 0, (channels == 3 || channels == 4) else {
            throw CodecError.invalidTensorData("Unsupported image tensor shape \(header.dimensions).")
        }

        let elemSize: Int
        switch header.datatype {
        case datatypeFloat16: elemSize = 2
        case datatypeFloat32: elemSize = 4
        default:
            throw CodecError.invalidTensorData("Unsupported image tensor datatype 0x\(String(header.datatype, radix: 16)).")
        }

        let pixelCount = width * height
        let expectedBytes = headerByteCount + pixelCount * channels * elemSize
        guard data.count >= expectedBytes else {
            throw CodecError.invalidTensorData("Truncated image tensor: got \(data.count) bytes, expected \(expectedBytes).")
        }

        var rgba = [UInt8](repeating: 255, count: pixelCount * 4)
        let hasAlpha = (channels == 4)

        data.withUnsafeBytes { raw in
            let base = raw.baseAddress!.advanced(by: headerByteCount)

            @inline(__always)
            func readFloat(index: Int) -> Float {
                if header.datatype == datatypeFloat16 {
                    let bits = UInt16(littleEndian: base.loadUnaligned(fromByteOffset: index * 2, as: UInt16.self))
                    return Float(Float16(bitPattern: bits))
                } else {
                    let bits = UInt32(littleEndian: base.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self))
                    return Float(bitPattern: bits)
                }
            }

            @inline(__always)
            func clampByte(_ v: Float) -> UInt8 {
                guard v.isFinite else { return 0 }
                return UInt8(min(max(Int(v.rounded()), 0), 255))
            }

            for i in 0..<pixelCount {
                let src = i * channels
                let dst = i * 4
                if hasAlpha {
                    // Draw Things 4-channel transparent tensors are alpha-first: [A in 0..1, R in -1..1, G in -1..1, B in -1..1]
                    let a = clampByte(readFloat(index: src) * 255.0)
                    let r = clampByte((readFloat(index: src + 1) + 1.0) * 127.5)
                    let g = clampByte((readFloat(index: src + 2) + 1.0) * 127.5)
                    let b = clampByte((readFloat(index: src + 3) + 1.0) * 127.5)
                    rgba[dst] = r
                    rgba[dst + 1] = g
                    rgba[dst + 2] = b
                    rgba[dst + 3] = a
                } else {
                    let r = clampByte((readFloat(index: src) + 1.0) * 127.5)
                    let g = clampByte((readFloat(index: src + 1) + 1.0) * 127.5)
                    let b = clampByte((readFloat(index: src + 2) + 1.0) * 127.5)
                    rgba[dst] = r
                    rgba[dst + 1] = g
                    rgba[dst + 2] = b
                    rgba[dst + 3] = 255
                }
            }
        }

        return try encodeRGBAToPNG(rgba: rgba, width: width, height: height, preserveAlpha: hasAlpha)
    }

    // MARK: - Live Step Preview Latent Tensor -> PNG

    /// Decodes a streamed intermediate latent preview tensor (`response.previewImage`) into a fast PNG
    /// using the exact upstream linear latent-to-RGB projections from `ImageConverter.swift`.
    public static func decodePreviewLatentToPNG(_ data: Data, modelFile: String) -> Data? {
        guard let header = try? parseHeader(from: data),
              header.dimensions.count >= 3,
              header.datatype == datatypeFloat16 else {
            return nil
        }

        let channels = header.dimensions[header.dimensions.count - 1]
        let width = header.dimensions[header.dimensions.count - 2]
        let height = header.dimensions[header.dimensions.count - 3]
        guard width > 0, height > 0 else { return nil }

        // If the server already sent an RGB/RGBA pixel preview, decode directly
        if channels == 3 {
            return try? decodeImageTensorToPNG(data)
        }

        let pixelCount = width * height
        let expectedBytes = headerByteCount + pixelCount * channels * 2
        guard data.count >= expectedBytes else { return nil }

        let lower = modelFile.lowercased()
        let isFlux1 = lower.contains("flux_1") || lower.contains("flux1") || lower.contains("hidream") || lower.contains("z_image")

        var rgba = [UInt8](repeating: 255, count: pixelCount * 4)

        data.withUnsafeBytes { raw in
            let base = raw.baseAddress!.advanced(by: headerByteCount)

            @inline(__always)
            func v(_ pixel: Int, _ c: Int) -> Float {
                let idx = pixel * channels + c
                let bits = UInt16(littleEndian: base.loadUnaligned(fromByteOffset: idx * 2, as: UInt16.self))
                let f = Float(Float16(bitPattern: bits))
                return f.isFinite ? f : 0
            }

            @inline(__always)
            func clampByte(_ x: Float) -> UInt8 {
                guard x.isFinite else { return 0 }
                return UInt8(min(max(Int(x), 0), 255))
            }

            switch channels {
            case 64:
                // Qwen Image 2.1 64-channel latent linear RGB projection (from ImageConverter.swift)
                let wR: [Float] = [
                    -0.0158, 0.0030, 0.0637, 0.0360, 0.0159, 0.0132, 0.0191, -0.0146,
                    0.0187, -0.1059, -0.0195, -0.0295, 0.0191, -0.0144, 0.0389, -0.0153,
                    0.0339, -0.0136, -0.0340, -0.0133, 0.0109, -0.0010, 0.0301, -0.0281,
                    -0.0725, -0.0036, 0.0087, -0.0260, -0.0039, -0.0026, 0.0088, -0.0087,
                    -0.0027, -0.0064, 0.0594, 0.0103, -0.0091, 0.0178, -0.0063, 0.0452,
                    0.0149, 0.1484, -0.0120, 0.0181, 0.0132, 0.0291, 0.0066, -0.1153,
                    0.0258, 0.0375, -0.0142, 0.0339, 0.0346, 0.0369, -0.0052, -0.0279,
                    0.0036, -0.0441, -0.0001, -0.0222, 0.0039, -0.0094, -0.0066, 0.0220
                ]
                let wG: [Float] = [
                    -0.0115, 0.0120, 0.0470, 0.0661, 0.0181, 0.0326, 0.0261, -0.0276,
                    -0.0024, -0.0090, -0.0226, 0.0024, -0.0393, -0.0166, 0.0430, -0.0336,
                    0.0122, -0.0078, -0.0282, -0.0176, -0.0087, 0.0044, 0.0053, -0.0205,
                    0.0002, 0.0158, 0.0040, 0.0183, -0.0035, 0.0172, 0.0078, -0.0310,
                    0.0018, 0.0292, 0.1049, -0.0103, 0.0025, 0.0243, -0.0012, 0.0246,
                    0.0270, 0.0801, 0.0040, 0.0051, 0.0050, 0.0020, -0.0410, -0.0629,
                    0.0378, 0.1139, -0.0126, 0.0153, 0.0211, -0.0431, -0.0092, 0.0410,
                    0.0017, -0.0367, -0.0092, -0.0183, 0.0053, -0.0075, -0.0088, 0.0074
                ]
                let wB: [Float] = [
                    -0.0174, 0.0027, -0.0127, -0.0030, 0.0082, 0.0169, 0.0136, -0.0361,
                    -0.0072, 0.0350, -0.0138, -0.0215, -0.0001, -0.0272, 0.0445, 0.0031,
                    0.0220, -0.0120, -0.0245, -0.0133, 0.0096, 0.0016, 0.0361, -0.0032,
                    0.0160, 0.0807, -0.0053, -0.0077, -0.0107, 0.0237, 0.0078, -0.0122,
                    0.0094, -0.0256, 0.1180, -0.0026, -0.0015, 0.0292, 0.0202, 0.0143,
                    0.0052, 0.0804, 0.0010, -0.0021, 0.0019, 0.0092, -0.1314, -0.0802,
                    0.0298, 0.0468, -0.0276, 0.0138, 0.0267, -0.0993, 0.0056, -0.0357,
                    -0.0083, -0.0454, -0.0001, -0.0051, -0.0184, -0.0143, -0.0063, 0.0100
                ]
                for i in 0..<pixelCount {
                    var r: Float = -0.1228
                    var g: Float = -0.1869
                    var b: Float = -0.3083
                    for c in 0..<64 {
                        let vc = v(i, c)
                        r += wR[c] * vc
                        g += wG[c] * vc
                        b += wB[c] * vc
                    }
                    rgba[i * 4] = clampByte(r * 127.5 + 127.5)
                    rgba[i * 4 + 1] = clampByte(g * 127.5 + 127.5)
                    rgba[i * 4 + 2] = clampByte(b * 127.5 + 127.5)
                }

            case 16:
                // Krea 2 / Qwen Image 16-channel vs Flux 1 16-channel
                let wR: [Float] = isFlux1
                    ? [-0.0346, 0.0034, 0.0275, -0.0174, 0.0859, 0.0004, 0.0405, -0.0236, -0.0245, 0.1008, -0.0515, 0.0428, 0.0817, -0.1264, -0.0280, -0.1262]
                    : [-0.1299, 0.0671, 0.3568, 0.0372, 0.0313, 0.0296, -0.3477, 0.0166, -0.0412, -0.1293, 0.0680, 0.0032, -0.1251, 0.0060, 0.3477, 0.1984]
                let wG: [Float] = isFlux1
                    ? [0.0244, 0.0210, -0.0668, 0.0160, 0.0721, 0.0383, 0.0861, -0.0185, 0.0250, 0.0755, 0.0201, -0.0012, 0.0765, -0.0522, -0.0881, -0.0982]
                    : [-0.1692, 0.0406, 0.2548, 0.2344, 0.0189, -0.0956, -0.4059, 0.1902, 0.0267, 0.0740, 0.3019, 0.0581, 0.0927, -0.0633, 0.2275, 0.0913]
                let wB: [Float] = isFlux1
                    ? [0.0681, 0.0687, -0.0433, 0.0617, 0.0329, 0.0115, 0.0915, -0.0259, 0.1180, -0.0421, 0.0011, -0.0036, 0.0749, -0.1103, -0.0499, -0.0778]
                    : [0.2932, 0.0442, 0.1747, 0.1420, -0.0328, -0.0665, -0.2925, 0.1975, -0.1364, 0.1636, 0.1128, 0.0639, 0.1699, 0.0005, 0.2950, 0.1861]
                let bR: Float = isFlux1 ? -0.0329 : -0.1835
                let bG: Float = isFlux1 ? -0.0718 : -0.0868
                let bB: Float = isFlux1 ? -0.0851 : -0.3360
                for i in 0..<pixelCount {
                    var r = bR, g = bG, b = bB
                    for c in 0..<16 {
                        let vc = v(i, c)
                        r += wR[c] * vc
                        g += wG[c] * vc
                        b += wB[c] * vc
                    }
                    rgba[i * 4] = clampByte(r * 127.5 + 127.5)
                    rgba[i * 4 + 1] = clampByte(g * 127.5 + 127.5)
                    rgba[i * 4 + 2] = clampByte(b * 127.5 + 127.5)
                }

            case 32:
                // Flux 2 / Flux 3 / Ernie / MOSS-Image / Ideogram 4.6 32-channel projection (from ImageConverter.swift L1504)
                let wR: [Float] = [
                    0.0058, 0.0495, -0.0099, 0.2144, 0.0166, 0.0157, -0.0398, -0.0052,
                    -0.3527, -0.0301, -0.0107, 0.0746, 0.0156, -0.0034, 0.0032, -0.0939,
                    0.0018, 0.0284, -0.0024, 0.1207, 0.0128, 0.0137, 0.0095, 0.0000,
                    -0.0465, 0.0095, 0.0290, 0.0220, -0.0332, -0.0085, -0.0076, -0.0111
                ]
                let wG: [Float] = [
                    0.0113, 0.0443, 0.0096, 0.3009, -0.0039, 0.0103, 0.0902, 0.0095,
                    -0.2712, -0.0356, 0.0078, 0.0090, 0.0169, -0.0040, 0.0181, -0.0008,
                    0.0043, 0.0056, -0.0022, -0.0026, 0.0101, -0.0072, 0.0092, -0.0077,
                    -0.0204, 0.0012, -0.0034, 0.0169, -0.0457, 0.0389, 0.0003, -0.0460
                ]
                let wB: [Float] = [
                    0.0073, 0.0836, 0.0644, 0.3652, -0.0054, -0.0160, -0.0235, 0.0109,
                    -0.1666, -0.0180, 0.0013, -0.0941, 0.0070, -0.0114, 0.0080, 0.0186,
                    0.0104, -0.0127, -0.0030, 0.0065, 0.0142, -0.0007, -0.0059, -0.0049,
                    -0.0312, -0.0066, 0.0025, -0.0048, -0.0468, 0.0609, -0.0043, -0.0614
                ]
                for i in 0..<pixelCount {
                    var r: Float = -0.0329, g: Float = -0.0718, b: Float = -0.0851
                    for c in 0..<32 {
                        let vc = v(i, c)
                        r += wR[c] * vc
                        g += wG[c] * vc
                        b += wB[c] * vc
                    }
                    rgba[i * 4] = clampByte(r * 127.5 + 127.5)
                    rgba[i * 4 + 1] = clampByte(g * 127.5 + 127.5)
                    rgba[i * 4 + 2] = clampByte(b * 127.5 + 127.5)
                }

            case 4:
                // SD 1.5 / SDXL 4-channel latent projection
                for i in 0..<pixelCount {
                    let v0 = v(i, 0), v1 = v(i, 1), v2 = v(i, 2), v3 = v(i, 3)
                    let r = 49.5210 * v0 + 29.0283 * v1 - 23.9673 * v2 - 39.4981 * v3 + 99.9368
                    let g = 41.1373 * v0 + 42.4951 * v1 + 24.7349 * v2 - 50.8279 * v3 + 99.8421
                    let b = 40.2919 * v0 + 18.9304 * v1 + 30.0236 * v2 - 81.9976 * v3 + 99.5384
                    rgba[i * 4] = clampByte(r)
                    rgba[i * 4 + 1] = clampByte(g)
                    rgba[i * 4 + 2] = clampByte(b)
                }

            default:
                return
            }
        }

        return try? encodeRGBAToPNG(rgba: rgba, width: width, height: height, preserveAlpha: false)
    }

    // MARK: - PNG Helper

    private static func encodeRGBAToPNG(
        rgba: [UInt8],
        width: Int,
        height: Int,
        preserveAlpha: Bool
    ) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let alphaInfo: CGImageAlphaInfo = preserveAlpha ? .last : .noneSkipLast
        let bitmapInfo = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Big.rawValue | alphaInfo.rawValue)

        let rawData = Data(rgba)
        guard let provider = CGDataProvider(data: rawData as CFData),
              let cgImage = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: width * 4,
                  space: colorSpace,
                  bitmapInfo: bitmapInfo,
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              ) else {
            throw CodecError.pngEncodingFailed
        }

        let mutable = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutable, UTType.png.identifier as CFString, 1, nil) else {
            throw CodecError.pngEncodingFailed
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw CodecError.pngEncodingFailed
        }
        return mutable as Data
    }
}
