import Foundation

public struct ModelDescriptor: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String { file }
    public var file: String
    public var name: String
    public var version: String
    public var modifier: String?
    public var huggingFaceLink: String?
    public var note: String?
    public var fileSizeBytes: Int64?

    public init(
        file: String,
        name: String,
        version: String = "unknown",
        modifier: String? = nil,
        huggingFaceLink: String? = nil,
        note: String? = nil,
        fileSizeBytes: Int64? = nil
    ) {
        self.file = file
        self.name = name
        self.version = version
        self.modifier = modifier
        self.huggingFaceLink = huggingFaceLink
        self.note = note
        self.fileSizeBytes = fileSizeBytes
    }

    public var supportsReferenceEditing: Bool {
        modifier == "kontext" || version.contains("qwen")
    }

    /// VLM / Kontext instruction-editing models (like Qwen Image 2.1) never consume a mask channel inside
    /// the network; using Crop & Stitch + post-mask compositing avoids Draw Things' per-step latent clamping
    /// strangling small masks and gives the VLM zoomed resolution on fine details.
    /// True mask-channel inpainting models (`modifier == "inpainting"`, e.g. Flux.1 Fill / SDXL Inpaint)
    /// return `false` so they continue receiving native engine mask tensors.
    public var usesCropAndStitchMasking: Bool {
        supportsReferenceEditing && modifier != "inpainting"
    }

    /// True for models natively trained on structured JSON bounding-box layout prompts
    /// (e.g., OpenMOSS MOSS-Image `yxyx` `abs_centralized` schema).
    public var supportsJSONBBoxLayout: Bool {
        version == "moss_image" || file.lowercased().contains("moss_image")
    }

    /// True ONLY for dedicated mask-channel inpainting architectures (`modifier == "inpainting"`,
    /// e.g., FLUX.1 Fill, SDXL Inpaint) whose UNet/DiT directly ingests a mask channel.
    public var supportsNativeInpaintingMask: Bool {
        modifier == "inpainting"
    }
}

public struct LoRADescriptor: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String { file }
    public var file: String
    public var name: String
    public var version: String?
    public var prefix: String?

    public init(file: String, name: String, version: String? = nil, prefix: String? = nil) {
        self.file = file
        self.name = name
        self.version = version
        self.prefix = prefix
    }
}

public struct ControlNetDescriptor: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String { file }
    public var file: String
    public var name: String
    public var version: String?
    public var modifier: String?

    public init(file: String, name: String, version: String? = nil, modifier: String? = nil) {
        self.file = file
        self.name = name
        self.version = version
        self.modifier = modifier
    }
}

public struct ModelProfile: Codable, Equatable, Hashable, Sendable {
    public var modelFile: String
    public var sampler: String
    public var steps: Int
    public var width: Int
    public var height: Int
    public var guidanceScale: Double
    public var guidanceEmbed: Double
    public var speedUpWithGuidanceEmbed: Bool
    public var shift: Double
    public var resolutionDependentShift: Bool
    public var defaultLoRAs: [LoRAConfig]

    public init(
        modelFile: String,
        sampler: String,
        steps: Int,
        width: Int = 1024,
        height: Int = 1024,
        guidanceScale: Double,
        guidanceEmbed: Double,
        speedUpWithGuidanceEmbed: Bool,
        shift: Double,
        resolutionDependentShift: Bool,
        defaultLoRAs: [LoRAConfig] = []
    ) {
        self.modelFile = modelFile
        self.sampler = sampler
        self.steps = steps
        self.width = width
        self.height = height
        self.guidanceScale = guidanceScale
        self.guidanceEmbed = guidanceEmbed
        self.speedUpWithGuidanceEmbed = speedUpWithGuidanceEmbed
        self.shift = shift
        self.resolutionDependentShift = resolutionDependentShift
        self.defaultLoRAs = defaultLoRAs
    }

    public func apply(to recipe: inout GenerationRecipe, modelDisplayName: String) {
        recipe.modelFile = modelFile
        recipe.modelDisplayName = modelDisplayName
        recipe.sampler = sampler
        recipe.steps = steps
        recipe.width = width
        recipe.height = height
        recipe.guidanceScale = guidanceScale
        recipe.guidanceEmbed = guidanceEmbed
        recipe.speedUpWithGuidanceEmbed = speedUpWithGuidanceEmbed
        recipe.shift = shift
        recipe.resolutionDependentShift = resolutionDependentShift
        recipe.loras = defaultLoRAs
    }
}

public struct LocalModelCatalog: Sendable {
    public let models: [ModelDescriptor]
    public let loras: [LoRADescriptor]
    public let controlNets: [ControlNetDescriptor]

    public init(
        models: [ModelDescriptor] = [],
        loras: [LoRADescriptor] = [],
        controlNets: [ControlNetDescriptor] = []
    ) {
        self.models = models
        self.loras = loras
        self.controlNets = controlNets
    }

    /// Scans any models directory independently of the Draw Things app.
    public static func scan(directory: URL) -> LocalModelCatalog {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else {
            return LocalModelCatalog()
        }

        let filesOnDisk = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        var sizeByFile: [String: Int64] = [:]
        for url in filesOnDisk {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            if let size { sizeByFile[url.lastPathComponent] = size }
        }

        var modelsByFile: [String: ModelDescriptor] = [:]
        var lorasByFile: [String: LoRADescriptor] = [:]
        var controlNetsByFile: [String: ControlNetDescriptor] = [:]

        // 1. Parse custom.json if present
        let customJSON = directory.appendingPathComponent("custom.json")
        if let data = try? Data(contentsOf: customJSON),
           let rawArray = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            for item in rawArray {
                guard let file = item["file"] as? String else { continue }
                guard sizeByFile[file] != nil else { continue } // Only show models physically present
                let name = (item["name"] as? String) ?? file
                let version = (item["version"] as? String) ?? "unknown"
                let modifier = item["modifier"] as? String
                let hf = item["hugging_face_link"] as? String
                let note = item["note"] as? String
                modelsByFile[file] = ModelDescriptor(
                    file: file,
                    name: name,
                    version: version,
                    modifier: modifier,
                    huggingFaceLink: hf,
                    note: note,
                    fileSizeBytes: sizeByFile[file]
                )
            }
        }

        // 2. Parse custom_lora.json if present
        let customLoRAJSON = directory.appendingPathComponent("custom_lora.json")
        if let data = try? Data(contentsOf: customLoRAJSON),
           let rawArray = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            for item in rawArray {
                guard let file = item["file"] as? String else { continue }
                guard sizeByFile[file] != nil else { continue }
                let name = (item["name"] as? String) ?? file
                let version = item["version"] as? String
                let prefix = item["prefix"] as? String
                lorasByFile[file] = LoRADescriptor(file: file, name: name, version: version, prefix: prefix)
            }
        }

        // 2b. Parse custom_controlnet.json if present
        let customCNJSON = directory.appendingPathComponent("custom_controlnet.json")
        if let data = try? Data(contentsOf: customCNJSON),
           let rawArray = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            for item in rawArray {
                guard let file = item["file"] as? String else { continue }
                guard sizeByFile[file] != nil else { continue }
                let name = (item["name"] as? String) ?? file
                let version = item["version"] as? String
                let modifier = item["modifier"] as? String
                controlNetsByFile[file] = ControlNetDescriptor(file: file, name: name, version: version, modifier: modifier)
            }
        }

        // 3. Discover any additional standalone .ckpt LoRA, ControlNet, or diffusion models not in JSON
        let helperKeywords = ["vae", "clip", "siglip", "moondream", "qwen_3_vl", "qwen_3.5", "t5", "open_clip", "encoder"]
        for url in filesOnDisk where url.pathExtension == "ckpt" {
            let fname = url.lastPathComponent
            let lower = fname.lowercased()
            if lower.contains("controlnet") || lower.contains("t2i_adapter") || lower.contains("ip_adapter") {
                if controlNetsByFile[fname] == nil {
                    controlNetsByFile[fname] = ControlNetDescriptor(file: fname, name: fname.replacingOccurrences(of: ".ckpt", with: ""))
                }
            } else if lower.contains("lora") {
                if lorasByFile[fname] == nil {
                    lorasByFile[fname] = LoRADescriptor(file: fname, name: fname.replacingOccurrences(of: ".ckpt", with: ""))
                }
            } else if modelsByFile[fname] == nil && !helperKeywords.contains(where: { lower.contains($0) }) {
                if let builtIn = knownBuiltInDescriptor(for: fname, fileSizeBytes: sizeByFile[fname]) {
                    modelsByFile[fname] = builtIn
                } else {
                    modelsByFile[fname] = ModelDescriptor(
                        file: fname,
                        name: fname.replacingOccurrences(of: ".ckpt", with: ""),
                        version: "custom",
                        fileSizeBytes: sizeByFile[fname]
                    )
                }
            }
        }

        let sortedModels = modelsByFile.values.sorted { a, b in
            // Prefer Krea 2 Turbo, Qwen 2.1 Turbo, MOSS Image SFT, then alphabetical
            let rank: (ModelDescriptor) -> Int = { m in
                if m.file.contains("krea_2_turbo") { return 0 }
                if m.file.contains("krea_2_raw") { return 1 }
                if m.file.contains("qwen_image_2.1_turbo") { return 2 }
                if m.file.contains("qwen_image_2.1") { return 3 }
                if m.file.contains("moss_image_sft") { return 4 }
                if m.file.contains("moss_image_base") { return 5 }
                return 10
            }
            let ra = rank(a), rb = rank(b)
            return ra != rb ? ra < rb : a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }

        let sortedLoRAs = lorasByFile.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }

        let sortedControlNets = controlNetsByFile.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }

        return LocalModelCatalog(models: sortedModels, loras: sortedLoRAs, controlNets: sortedControlNets)
    }

    /// Sensible built-in default profiles tailored to modern models (overridable per user in AppSettings).
    public static func recommendedProfile(
        for model: ModelDescriptor,
        availableLoRAs: [LoRADescriptor]
    ) -> ModelProfile {
        let lower = model.file.lowercased()
        let refusalLoRA = availableLoRAs.first(where: { $0.file.lowercased().contains("krea2") && $0.file.lowercased().contains("refusal") })

        if lower.contains("krea_2_turbo") {
            var defaultLoRAs: [LoRAConfig] = []
            if let lora = refusalLoRA {
                defaultLoRAs.append(LoRAConfig(file: lora.file, weight: 1.5, mode: "all", version: lora.version))
            }
            return ModelProfile(
                modelFile: model.file,
                sampler: SamplerOption.dpmpp2mAys.rawValue,
                steps: 8,
                width: 1024,
                height: 1024,
                guidanceScale: 1.0,
                guidanceEmbed: 3.5,
                speedUpWithGuidanceEmbed: true,
                shift: 3.0,
                resolutionDependentShift: false,
                defaultLoRAs: defaultLoRAs
            )
        } else if lower.contains("krea_2_raw") {
            var defaultLoRAs: [LoRAConfig] = []
            if let lora = refusalLoRA {
                defaultLoRAs.append(LoRAConfig(file: lora.file, weight: 1.0, mode: "all", version: lora.version))
            }
            return ModelProfile(
                modelFile: model.file,
                sampler: SamplerOption.dpmpp2mAys.rawValue,
                steps: 40,
                width: 1024,
                height: 1024,
                guidanceScale: 3.5,
                guidanceEmbed: 3.5,
                speedUpWithGuidanceEmbed: false,
                shift: 3.0,
                resolutionDependentShift: false,
                defaultLoRAs: defaultLoRAs
            )
        } else if lower.contains("qwen_image_2.1_turbo") {
            return ModelProfile(
                modelFile: model.file,
                sampler: SamplerOption.ddimTrailing.rawValue,
                steps: 8,
                width: 1024,
                height: 1024,
                guidanceScale: 1.0,
                guidanceEmbed: 3.5,
                speedUpWithGuidanceEmbed: false,
                shift: 6.5,
                resolutionDependentShift: false,
                defaultLoRAs: []
            )
        } else if lower.contains("qwen_image_2.1") {
            return ModelProfile(
                modelFile: model.file,
                sampler: SamplerOption.ddimTrailing.rawValue,
                steps: 40,
                width: 1024,
                height: 1024,
                guidanceScale: 1.0,
                guidanceEmbed: 3.5,
                speedUpWithGuidanceEmbed: false,
                shift: 1.0,
                resolutionDependentShift: true,
                defaultLoRAs: []
            )
        } else if lower.contains("moss_image") {
            // Native undistilled MOSS-Image SFT preserves full oil-on-masonite / painterly brushwork,
            // whereas the optional 8-step DMD LoRA trades brushwork texture for ~18s speed.
            // Empirically verified on M5 Pro: 20-25 steps @ CFG 3.0, Shift 5.0 matches 50-step quality
            // at ~2-3x faster speed; users can manually add the 8-Step DMD LoRA (w=0.70, 8 steps, CFG 1.0)
            // for fast layout/poster drafts.
            return ModelProfile(
                modelFile: model.file,
                sampler: SamplerOption.ddimTrailing.rawValue,
                steps: 25,
                width: 1024,
                height: 1024,
                guidanceScale: 3.0,
                guidanceEmbed: 3.5,
                speedUpWithGuidanceEmbed: false,
                shift: 5.0,
                resolutionDependentShift: false,
                defaultLoRAs: []
            )
        }

        return ModelProfile(
            modelFile: model.file,
            sampler: SamplerOption.dpmpp2mAys.rawValue,
            steps: 20,
            width: 1024,
            height: 1024,
            guidanceScale: 4.5,
            guidanceEmbed: 3.5,
            speedUpWithGuidanceEmbed: false,
            shift: 3.0,
            resolutionDependentShift: false,
            defaultLoRAs: []
        )
    }

    /// Recognizes official built-in Draw Things checkpoints stored in the models folder without a `custom.json` entry
    /// so their human-readable names, versions, and capability flags resolve accurately.
    private static func knownBuiltInDescriptor(for file: String, fileSizeBytes: Int64?) -> ModelDescriptor? {
        switch file {
        case "moss_image_sft_i8x.ckpt":
            return ModelDescriptor(
                file: file,
                name: "MOSS Image SFT (8-bit S)",
                version: "moss_image",
                modifier: nil,
                huggingFaceLink: "OpenMOSS-Team/MOSS-Image-SFT",
                note: "Apache 2.0 text-to-image model supporting natural language, tag lists, and native JSON bounding-box layouts (50 steps, CFG 3.0, Shift 5.0).",
                fileSizeBytes: fileSizeBytes
            )
        case "moss_image_sft_q8p.ckpt":
            return ModelDescriptor(
                file: file,
                name: "MOSS Image SFT",
                version: "moss_image",
                modifier: nil,
                huggingFaceLink: "OpenMOSS-Team/MOSS-Image-SFT",
                note: "Apache 2.0 text-to-image model supporting natural language, tag lists, and native JSON bounding-box layouts (50 steps, CFG 3.0, Shift 5.0).",
                fileSizeBytes: fileSizeBytes
            )
        case "moss_image_sft_i4x.ckpt":
            return ModelDescriptor(
                file: file,
                name: "MOSS Image SFT (4-bit S)",
                version: "moss_image",
                modifier: nil,
                huggingFaceLink: "OpenMOSS-Team/MOSS-Image-SFT",
                note: "4-bit quantized MOSS Image SFT supporting native JSON bounding-box layouts (50 steps, CFG 3.0, Shift 5.0).",
                fileSizeBytes: fileSizeBytes
            )
        case "moss_image_base_i8x.ckpt", "moss_image_base_q8p.ckpt", "moss_image_base_i4x.ckpt":
            let suffix = file.contains("i8x") ? " (8-bit S)" : (file.contains("i4x") ? " (4-bit S)" : "")
            return ModelDescriptor(
                file: file,
                name: "MOSS Image Base\(suffix)",
                version: "moss_image",
                modifier: nil,
                huggingFaceLink: "OpenMOSS-Team/MOSS-Image-Base",
                note: "Apache 2.0 MOSS Image Base checkpoint supporting natural language and JSON bounding-box layouts (50 steps, CFG 3.0, Shift 5.0).",
                fileSizeBytes: fileSizeBytes
            )
        default:
            return nil
        }
    }
}
