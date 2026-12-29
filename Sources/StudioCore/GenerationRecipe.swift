import Foundation

public struct LoRAConfig: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var file: String
    public var weight: Double
    public var mode: String
    public var version: String?

    public init(
        id: UUID = UUID(),
        file: String,
        weight: Double = 1.0,
        mode: String = "all",
        version: String? = nil
    ) {
        self.id = id
        self.file = file
        self.weight = weight
        self.mode = mode
        self.version = version
    }
}

public struct ControlNetConfig: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var file: String
    public var weight: Double
    public var guidanceStart: Double
    public var guidanceEnd: Double
    public var controlMode: String
    public var inputOverride: String

    public init(
        id: UUID = UUID(),
        file: String,
        weight: Double = 1.0,
        guidanceStart: Double = 0.0,
        guidanceEnd: Double = 1.0,
        controlMode: String = "balanced",
        inputOverride: String = "unspecified"
    ) {
        self.id = id
        self.file = file
        self.weight = weight
        self.guidanceStart = guidanceStart
        self.guidanceEnd = guidanceEnd
        self.controlMode = controlMode
        self.inputOverride = inputOverride
    }
}

public struct ReferenceImageRef: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var filename: String
    public var label: String
    public var role: ReferenceRole
    public var weight: Double
    public var sha256: String?
    /// Optional provenance recorded when attaching a Studio generation so Atelier can warn/guard
    /// against same-model + same-seed fixed-point collapse (e.g. Qwen 2.1 -> Qwen 2.1 on identical seed).
    public var sourceModelFile: String?
    public var sourceSeed: UInt32?

    public enum ReferenceRole: String, Codable, CaseIterable, Sendable {
        case canvas = "Canvas"
        case moodboard = "Moodboard"
        case poseGuide = "Pose Guide"
        case depth = "Depth"
        case canny = "Canny"
        case scribble = "Scribble"
        case custom = "Custom Hint"

        /// Corresponding `ControlHintType` rawValue in `draw-things-community` gRPC `HintProto`.
        /// Returns `nil` for `.canvas` because canvas images are sent in `ImageGenerationRequest.image`.
        public var grpcHintType: String? {
            switch self {
            case .canvas: return nil
            case .moodboard: return "shuffle"
            case .poseGuide: return "pose"
            case .depth: return "depth"
            case .canny: return "canny"
            case .scribble: return "scribble"
            case .custom: return "custom"
            }
        }
    }

    public init(
        id: UUID = UUID(),
        filename: String,
        label: String,
        role: ReferenceRole = .moodboard,
        weight: Double = 1.0,
        sha256: String? = nil,
        sourceModelFile: String? = nil,
        sourceSeed: UInt32? = nil
    ) {
        self.id = id
        self.filename = filename
        self.label = label
        self.role = role
        self.weight = max(0.0, min(2.0, weight))
        self.sha256 = sha256
        self.sourceModelFile = sourceModelFile
        self.sourceSeed = sourceSeed
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.filename = try c.decode(String.self, forKey: .filename)
        self.label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        self.role = try c.decodeIfPresent(ReferenceRole.self, forKey: .role) ?? .moodboard
        self.weight = max(0.0, min(2.0, try c.decodeIfPresent(Double.self, forKey: .weight) ?? 1.0))
        self.sha256 = try c.decodeIfPresent(String.self, forKey: .sha256)
        self.sourceModelFile = try c.decodeIfPresent(String.self, forKey: .sourceModelFile)
        self.sourceSeed = try c.decodeIfPresent(UInt32.self, forKey: .sourceSeed)
    }
}

public enum SamplerOption: String, Codable, CaseIterable, Sendable, Identifiable {
    case dpmpp2mAys = "DPM++ 2M AYS"
    case dpmpp2mKarras = "DPM++ 2M Karras"
    case dpmppSdeKarras = "DPM++ SDE Karras"
    case ddimTrailing = "DDIM Trailing"
    case eulerA = "Euler A"
    case eulerATrailing = "Euler A Trailing"
    case eulerASubstep = "Euler A Substep"
    case uniPC = "UniPC"
    case uniPCTrailing = "UniPC Trailing"
    case lcm = "LCM"

    public var id: String { rawValue }

    /// Integer SamplerType enum code expected by Draw Things `JSGenerationConfiguration`.
    public var drawThingsCode: Int {
        switch self {
        case .dpmpp2mKarras: return 0
        case .eulerA: return 1
        case .dpmppSdeKarras: return 4
        case .uniPC: return 5
        case .lcm: return 6
        case .eulerASubstep: return 7
        case .eulerATrailing: return 10
        case .dpmpp2mAys: return 12
        case .ddimTrailing: return 16
        case .uniPCTrailing: return 17
        }
    }

    public static func drawThingsCode(for name: String) -> Int {
        if let opt = SamplerOption(rawValue: name) {
            return opt.drawThingsCode
        }
        return SamplerOption.dpmpp2mAys.drawThingsCode
    }
}

public enum SeedModeOption: String, Codable, CaseIterable, Sendable, Identifiable {
    case scaleAlike = "Scale Alike"
    case nvidiaGpuCompatible = "NVIDIA GPU Compatible"
    case torchCpuCompatible = "Torch CPU Compatible"
    case legacy = "Legacy"

    public var id: String { rawValue }

    /// Integer SeedMode enum code expected by Draw Things `JSGenerationConfiguration`.
    public var drawThingsCode: Int {
        switch self {
        case .legacy: return 0
        case .torchCpuCompatible: return 1
        case .scaleAlike: return 2
        case .nvidiaGpuCompatible: return 3
        }
    }

    public static func drawThingsCode(for name: String) -> Int {
        if let opt = SeedModeOption(rawValue: name) {
            return opt.drawThingsCode
        }
        return SeedModeOption.scaleAlike.drawThingsCode
    }
}

public struct SeedGenerator: Sendable {
    /// Always resolves to a concrete, non-zero UInt32 seed BEFORE dispatch so random seeds
    /// are never lost, misreported, or mutated by an external inference engine.
    public static func resolve(locked: Bool, currentSeed: UInt32) -> UInt32 {
        if locked && currentSeed > 0 {
            return currentSeed
        }
        return UInt32.random(in: 1...UInt32.max)
    }

    /// Parses a user-pasted seed string cleanly (strips whitespace, commas, underscores, and "Seed:" labels).
    /// Returns `nil` for empty, zero, non-numeric, or out-of-range (> UInt32.max) inputs so seeds are never silently truncated to 0.
    public static func parseSeed(from text: String) -> UInt32? {
        let digitsOnly = text.filter { $0.isASCII && $0.isNumber }
        guard !digitsOnly.isEmpty,
              let value = UInt64(digitsOnly),
              value >= 1,
              value <= UInt64(UInt32.max) else {
            return nil
        }
        return UInt32(value)
    }
}

public struct RecipeDiffItem: Equatable, Identifiable, Sendable {
    public var id: String { field }
    public let field: String
    public let leftValue: String
    public let rightValue: String

    public init(field: String, leftValue: String, rightValue: String) {
        self.field = field
        self.leftValue = leftValue
        self.rightValue = rightValue
    }
}

/// Complete, versioned, immutable specification of everything required to reproduce a generation.
public struct GenerationRecipe: Codable, Equatable, Hashable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var prompt: String
    public var negativePrompt: String
    public var seed: UInt32
    public var seedMode: String
    public var modelFile: String
    public var modelDisplayName: String
    public var loras: [LoRAConfig]
    public var controls: [ControlNetConfig]
    public var sampler: String
    public var steps: Int
    public var width: Int
    public var height: Int
    public var guidanceScale: Double
    public var guidanceEmbed: Double
    public var speedUpWithGuidanceEmbed: Bool
    public var shift: Double
    public var resolutionDependentShift: Bool
    public var strength: Double
    public var clipSkip: Int
    public var maskBlur: Double
    public var maskBlurOutset: Int
    public var preserveOriginalAfterInpaint: Bool
    public var referenceImages: [ReferenceImageRef]
    public var hasMask: Bool
    public var engineIdentifier: String
    public var engineVersion: String

    public init(
        schemaVersion: Int = GenerationRecipe.currentSchemaVersion,
        prompt: String = "",
        negativePrompt: String = "",
        seed: UInt32 = 123456789,
        seedMode: String = SeedModeOption.scaleAlike.rawValue,
        modelFile: String = "krea_2_turbo_i8x.ckpt",
        modelDisplayName: String = "Krea 2 Turbo (8-bit S)",
        loras: [LoRAConfig] = [],
        controls: [ControlNetConfig] = [],
        sampler: String = SamplerOption.dpmpp2mAys.rawValue,
        steps: Int = 8,
        width: Int = 1024,
        height: Int = 1024,
        guidanceScale: Double = 1.0,
        guidanceEmbed: Double = 3.5,
        speedUpWithGuidanceEmbed: Bool = true,
        shift: Double = 3.0,
        resolutionDependentShift: Bool = false,
        strength: Double = 1.0,
        clipSkip: Int = 1,
        maskBlur: Double = 1.5,
        maskBlurOutset: Int = 0,
        preserveOriginalAfterInpaint: Bool = true,
        referenceImages: [ReferenceImageRef] = [],
        hasMask: Bool = false,
        engineIdentifier: String = "draw-things-cli",
        engineVersion: String = "unknown"
    ) {
        self.schemaVersion = schemaVersion
        self.prompt = prompt
        self.negativePrompt = negativePrompt
        self.seed = seed
        self.seedMode = seedMode
        self.modelFile = modelFile
        self.modelDisplayName = modelDisplayName
        self.loras = loras
        self.controls = controls
        self.sampler = sampler
        self.steps = steps
        self.width = width
        self.height = height
        self.guidanceScale = guidanceScale
        self.guidanceEmbed = guidanceEmbed
        self.speedUpWithGuidanceEmbed = speedUpWithGuidanceEmbed
        self.shift = shift
        self.resolutionDependentShift = resolutionDependentShift
        self.strength = strength
        self.clipSkip = clipSkip
        self.maskBlur = maskBlur
        self.maskBlurOutset = maskBlurOutset
        self.preserveOriginalAfterInpaint = preserveOriginalAfterInpaint
        self.referenceImages = referenceImages
        self.hasMask = hasMask
        self.engineIdentifier = engineIdentifier
        self.engineVersion = engineVersion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? GenerationRecipe.currentSchemaVersion
        self.prompt = try c.decodeIfPresent(String.self, forKey: .prompt) ?? ""
        self.negativePrompt = try c.decodeIfPresent(String.self, forKey: .negativePrompt) ?? ""
        self.seed = try c.decodeIfPresent(UInt32.self, forKey: .seed) ?? 123456789
        self.seedMode = try c.decodeIfPresent(String.self, forKey: .seedMode) ?? SeedModeOption.scaleAlike.rawValue
        self.modelFile = try c.decodeIfPresent(String.self, forKey: .modelFile) ?? "krea_2_turbo_i8x.ckpt"
        self.modelDisplayName = try c.decodeIfPresent(String.self, forKey: .modelDisplayName) ?? self.modelFile
        self.loras = try c.decodeIfPresent([LoRAConfig].self, forKey: .loras) ?? []
        self.controls = try c.decodeIfPresent([ControlNetConfig].self, forKey: .controls) ?? []
        self.sampler = try c.decodeIfPresent(String.self, forKey: .sampler) ?? SamplerOption.dpmpp2mAys.rawValue
        self.steps = max(1, try c.decodeIfPresent(Int.self, forKey: .steps) ?? 8)
        self.width = max(64, try c.decodeIfPresent(Int.self, forKey: .width) ?? 1024)
        self.height = max(64, try c.decodeIfPresent(Int.self, forKey: .height) ?? 1024)
        self.guidanceScale = try c.decodeIfPresent(Double.self, forKey: .guidanceScale) ?? 1.0
        self.guidanceEmbed = try c.decodeIfPresent(Double.self, forKey: .guidanceEmbed) ?? 3.5
        self.speedUpWithGuidanceEmbed = try c.decodeIfPresent(Bool.self, forKey: .speedUpWithGuidanceEmbed) ?? true
        self.shift = try c.decodeIfPresent(Double.self, forKey: .shift) ?? 3.0
        self.resolutionDependentShift = try c.decodeIfPresent(Bool.self, forKey: .resolutionDependentShift) ?? false
        self.strength = try c.decodeIfPresent(Double.self, forKey: .strength) ?? 1.0
        self.clipSkip = try c.decodeIfPresent(Int.self, forKey: .clipSkip) ?? 1
        self.maskBlur = try c.decodeIfPresent(Double.self, forKey: .maskBlur) ?? 1.5
        self.maskBlurOutset = try c.decodeIfPresent(Int.self, forKey: .maskBlurOutset) ?? 0
        self.preserveOriginalAfterInpaint = try c.decodeIfPresent(Bool.self, forKey: .preserveOriginalAfterInpaint) ?? true
        self.referenceImages = try c.decodeIfPresent([ReferenceImageRef].self, forKey: .referenceImages) ?? []
        self.hasMask = try c.decodeIfPresent(Bool.self, forKey: .hasMask) ?? false
        self.engineIdentifier = try c.decodeIfPresent(String.self, forKey: .engineIdentifier) ?? "draw-things-cli"
        self.engineVersion = try c.decodeIfPresent(String.self, forKey: .engineVersion) ?? "unknown"
    }

    /// Canonical stable ordering for reference images (Canvas images first, preserving relative order within each role group).
    /// Shared by UI display, reordering, and engine CLI dispatch so Img 1 / Img 2 always match `--image` order.
    public static func canonicalOrderedReferences(_ refs: [ReferenceImageRef]) -> [ReferenceImageRef] {
        let canvas = refs.filter { $0.role == .canvas }
        let nonCanvas = refs.filter { $0.role != .canvas }
        return canvas + nonCanvas
    }

    public var orderedReferenceImages: [ReferenceImageRef] {
        Self.canonicalOrderedReferences(referenceImages)
    }

    public func toPrettyJSON() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        guard let str = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return str
    }

    public static func fromJSON(_ json: String) throws -> GenerationRecipe {
        guard let data = json.data(using: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try JSONDecoder().decode(GenerationRecipe.self, from: data)
    }

    /// Exports a `JSGenerationConfiguration`-compatible JSON object for `draw-things-cli --config-file`.
    public func toDrawThingsConfigJSON() throws -> Data {
        var dict: [String: Any] = [
            "width": width,
            "height": height,
            "steps": steps,
            "seed": Int(seed),
            "seedMode": SeedModeOption.drawThingsCode(for: seedMode),
            "sampler": SamplerOption.drawThingsCode(for: sampler),
            "guidanceScale": guidanceScale,
            "guidanceEmbed": guidanceEmbed,
            "speedUpWithGuidanceEmbed": speedUpWithGuidanceEmbed,
            "shift": shift,
            "resolutionDependentShift": resolutionDependentShift,
            "strength": strength,
            "clipSkip": clipSkip,
            // CRITICAL: Only preserve original pixels when an actual inpaint mask is active.
            // Sending `true` without a mask causes Qwen 2.1 / kontext edits to paste the original
            // input image back over 100% of the generated output!
            "preserveOriginalAfterInpaint": hasMask ? preserveOriginalAfterInpaint : false,
            "batchCount": 1,
            "batchSize": 1
        ]

        if hasMask {
            dict["maskBlur"] = maskBlur
            dict["maskBlurOutset"] = maskBlurOutset
        }

        if !loras.isEmpty {
            dict["loras"] = loras.map { lora -> [String: Any] in
                var entry: [String: Any] = [
                    "file": lora.file,
                    "weight": lora.weight,
                    "mode": lora.mode
                ]
                if let version = lora.version, !version.isEmpty {
                    entry["version"] = version
                }
                return entry
            }
        } else {
            dict["loras"] = []
        }

        return try JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys])
    }

    /// Human-readable one-block summary for clipboard / PNG `parameters` compatibility.
    public var humanReadableSummary: String {
        var lines: [String] = []
        lines.append("Prompt: \(prompt)")
        if !negativePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("Negative Prompt: \(negativePrompt)")
        }
        lines.append("Model: \(modelDisplayName) (\(modelFile))")
        lines.append("Seed: \(seed) | Seed Mode: \(seedMode)")
        lines.append("Sampler: \(sampler) | Steps: \(steps) | Size: \(width)x\(height)")
        lines.append("CFG: \(guidanceScale) | Guidance Embed: \(guidanceEmbed) | Shift: \(shift) | Strength: \(strength)")
        if !loras.isEmpty {
            let loraDesc = loras.map { "\($0.file) (w=\($0.weight), \($0.mode))" }.joined(separator: ", ")
            lines.append("LoRAs: \(loraDesc)")
        }
        if !referenceImages.isEmpty {
            let refDesc = referenceImages.map { "\($0.label) [\($0.role.rawValue)]" }.joined(separator: ", ")
            lines.append("References: \(refDesc)")
        }
        lines.append("Engine: \(engineIdentifier) (\(engineVersion))")
        return lines.joined(separator: "\n")
    }

    /// Computes structured differences between two recipes for side-by-side comparison.
    public func diff(against other: GenerationRecipe) -> [RecipeDiffItem] {
        var items: [RecipeDiffItem] = []
        func check(_ field: String, _ a: String, _ b: String) {
            if a != b {
                items.append(RecipeDiffItem(field: field, leftValue: a, rightValue: b))
            }
        }
        check("Model", modelFile, other.modelFile)
        check("Seed", "\(seed)", "\(other.seed)")
        check("Seed Mode", seedMode, other.seedMode)
        check("Sampler", sampler, other.sampler)
        check("Steps", "\(steps)", "\(other.steps)")
        check("Size", "\(width)×\(height)", "\(other.width)×\(other.height)")
        check("CFG Scale", String(format: "%.2f", guidanceScale), String(format: "%.2f", other.guidanceScale))
        check("Guidance Embed", String(format: "%.2f", guidanceEmbed), String(format: "%.2f", other.guidanceEmbed))
        check("Shift", String(format: "%.2f", shift), String(format: "%.2f", other.shift))
        check("Strength", String(format: "%.2f", strength), String(format: "%.2f", other.strength))
        let loraA = loras.map { "\($0.file)@\(String(format: "%.2f", $0.weight))" }.joined(separator: ", ")
        let loraB = other.loras.map { "\($0.file)@\(String(format: "%.2f", $0.weight))" }.joined(separator: ", ")
        check("LoRAs", loraA.isEmpty ? "None" : loraA, loraB.isEmpty ? "None" : loraB)
        check("Prompt", prompt, other.prompt)
        check("Negative Prompt", negativePrompt, other.negativePrompt)
        return items
    }
}
