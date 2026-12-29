import Foundation

public enum MatrixSweepKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case randomSeeds = "N Random Seeds"
    case attribute = "Attribute Sweep"
    case modelDefaults = "Model Defaults"
    case promptVariants = "Prompt Swap"

    public var id: String { rawValue }
}

public enum SweepableAttribute: String, Codable, CaseIterable, Identifiable, Sendable {
    case steps = "Steps"
    case guidanceScale = "CFG Scale"
    case guidanceEmbed = "Guidance Embed"
    case shift = "Shift"
    case strength = "Strength"
    case loraWeight = "Primary LoRA Weight"
    case width = "Width"
    case height = "Height"
    case maskBlur = "Mask Blur"
    case sampler = "Sampler"

    public var id: String { rawValue }

    public var isDiscrete: Bool {
        self == .sampler
    }

    public var isInteger: Bool {
        switch self {
        case .steps, .width, .height: return true
        default: return false
        }
    }

    public var requiresMultipleOf64: Bool {
        self == .width || self == .height
    }

    public var defaultMin: Double {
        switch self {
        case .steps: return 4
        case .guidanceScale: return 1.0
        case .guidanceEmbed: return 1.5
        case .shift: return 1.0
        case .strength: return 0.40
        case .loraWeight: return 0.50
        case .width: return 512
        case .height: return 512
        case .maskBlur: return 0.0
        case .sampler: return 0
        }
    }

    public var defaultMax: Double {
        switch self {
        case .steps: return 16
        case .guidanceScale: return 5.5
        case .guidanceEmbed: return 5.5
        case .shift: return 7.0
        case .strength: return 1.00
        case .loraWeight: return 1.50
        case .width: return 1280
        case .height: return 1280
        case .maskBlur: return 6.0
        case .sampler: return 0
        }
    }

    public var defaultStep: Double {
        switch self {
        case .steps: return 4
        case .guidanceScale: return 1.5
        case .guidanceEmbed: return 1.0
        case .shift: return 1.5
        case .strength: return 0.20
        case .loraWeight: return 0.25
        case .width: return 256
        case .height: return 256
        case .maskBlur: return 2.0
        case .sampler: return 1
        }
    }

    public var validRange: ClosedRange<Double> {
        switch self {
        case .steps: return 1...60
        case .guidanceScale: return 0.5...20.0
        case .guidanceEmbed: return 0.0...10.0
        case .shift: return 0.5...10.0
        case .strength: return 0.05...1.0
        case .loraWeight: return -1.0...2.5
        case .width: return 256...2048
        case .height: return 256...2048
        case .maskBlur: return 0.0...16.0
        case .sampler: return 0...0
        }
    }

    public func formatValue(_ value: Double) -> String {
        switch self {
        case .steps:
            return "\(Int(value.rounded()))"
        case .width, .height:
            return "\(Int(value.rounded()))px"
        case .guidanceScale, .guidanceEmbed, .shift, .maskBlur:
            return String(format: "%.1f", value)
        case .strength, .loraWeight:
            return String(format: "%.2f", value)
        case .sampler:
            return ""
        }
    }

    public func shortLabel(for value: Double) -> String {
        switch self {
        case .steps: return "Steps = \(formatValue(value))"
        case .guidanceScale: return "CFG = \(formatValue(value))"
        case .guidanceEmbed: return "Embed = \(formatValue(value))"
        case .shift: return "Shift = \(formatValue(value))"
        case .strength: return "Strength = \(formatValue(value))"
        case .loraWeight: return "LoRA w = \(formatValue(value))"
        case .width: return "W = \(formatValue(value))"
        case .height: return "H = \(formatValue(value))"
        case .maskBlur: return "Blur = \(formatValue(value))"
        case .sampler: return "Sampler"
        }
    }

    public func currentValue(from recipe: GenerationRecipe) -> Double {
        switch self {
        case .steps: return Double(recipe.steps)
        case .guidanceScale: return recipe.guidanceScale
        case .guidanceEmbed: return recipe.guidanceEmbed
        case .shift: return recipe.shift
        case .strength: return recipe.strength
        case .loraWeight: return recipe.loras.first?.weight ?? 1.0
        case .width: return Double(recipe.width)
        case .height: return Double(recipe.height)
        case .maskBlur: return recipe.maskBlur
        case .sampler: return 0
        }
    }

    public func apply(value: Double, to recipe: inout GenerationRecipe) {
        let clamped = min(validRange.upperBound, max(validRange.lowerBound, value))
        switch self {
        case .steps:
            recipe.steps = max(1, Int(clamped.rounded()))
        case .guidanceScale:
            recipe.guidanceScale = (clamped * 100).rounded() / 100
        case .guidanceEmbed:
            recipe.guidanceEmbed = (clamped * 100).rounded() / 100
        case .shift:
            recipe.shift = (clamped * 100).rounded() / 100
        case .strength:
            recipe.strength = (clamped * 100).rounded() / 100
        case .loraWeight:
            if !recipe.loras.isEmpty {
                recipe.loras[0].weight = (clamped * 100).rounded() / 100
            }
        case .width:
            recipe.width = Self.snapTo64(clamped)
        case .height:
            recipe.height = Self.snapTo64(clamped)
        case .maskBlur:
            recipe.maskBlur = (clamped * 100).rounded() / 100
        case .sampler:
            break
        }
    }

    /// Generates clean, deterministic sweep values across `[min, max]` with `step`, avoiding IEEE-754 drift.
    public func generateNumericValues(
        min minVal: Double,
        max maxVal: Double,
        step stepVal: Double,
        maxCount: Int = 24
    ) -> Result<[Double], MatrixSweepValidationError> {
        guard !isDiscrete else {
            return .failure(.invalidRange("Sampler sweep uses discrete sampler checkboxes rather than min/max/step."))
        }
        guard minVal.isFinite, maxVal.isFinite, stepVal.isFinite else {
            return .failure(.invalidRange("Min, Max, and Step must be valid numbers."))
        }
        guard stepVal > 0 else {
            return .failure(.invalidStep("Step must be greater than 0."))
        }
        guard maxVal >= minVal else {
            return .failure(.invalidRange("Max must be greater than or equal to Min."))
        }

        let lo = Swift.max(validRange.lowerBound, Swift.min(validRange.upperBound, minVal))
        let hi = Swift.max(validRange.lowerBound, Swift.min(validRange.upperBound, maxVal))
        guard hi >= lo else {
            return .failure(.invalidRange("Range is outside valid bounds (\(formatValue(validRange.lowerBound))–\(formatValue(validRange.upperBound)))."))
        }

        let estimatedSteps = Int(floor((hi - lo) / stepVal + 1e-6)) + 1
        guard estimatedSteps <= maxCount else {
            return .failure(.tooManySteps("Sweep would generate \(estimatedSteps) images (max \(maxCount)). Increase Step or narrow Min/Max."))
        }

        var raw: [Double] = []
        raw.reserveCapacity(estimatedSteps)
        let eps = stepVal * 1e-6
        var idx = 0
        while idx < maxCount {
            let candidate = lo + Double(idx) * stepVal
            if candidate > hi + eps { break }
            let normalized: Double
            if requiresMultipleOf64 {
                normalized = Double(Self.snapTo64(candidate))
            } else if isInteger {
                normalized = Double(Int(candidate.rounded()))
            } else {
                normalized = (candidate * 10_000).rounded() / 10_000
            }
            if let last = raw.last, abs(last - normalized) < 1e-6 {
                // Skip duplicate rounded values
            } else {
                raw.append(normalized)
            }
            idx += 1
        }

        guard !raw.isEmpty else {
            return .failure(.emptyValues)
        }
        return .success(raw)
    }

    private static func snapTo64(_ value: Double) -> Int {
        let snapped = Int((value / 64.0).rounded()) * 64
        return Swift.max(256, Swift.min(2048, snapped))
    }
}

public enum MatrixSweepValidationError: Error, LocalizedError, Equatable, Sendable {
    case emptyPrompt
    case missingLoRA
    case invalidStep(String)
    case invalidRange(String)
    case tooManySteps(String)
    case emptyValues
    case noModelsSelected

    public var errorDescription: String? {
        switch self {
        case .emptyPrompt:
            return "Enter a base prompt before running a matrix sweep."
        case .missingLoRA:
            return "Attach at least one LoRA before running a LoRA Weight Sweep."
        case .invalidStep(let msg), .invalidRange(let msg), .tooManySteps(let msg):
            return msg
        case .emptyValues:
            return "No valid sweep values configured."
        case .noModelsSelected:
            return "Select at least one model to compare."
        }
    }
}

public struct MatrixSweepItem: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID { generationId }
    public let generationId: UUID
    public let settingLabel: String
    public let detailSubtitle: String

    public init(generationId: UUID, settingLabel: String, detailSubtitle: String) {
        self.generationId = generationId
        self.settingLabel = settingLabel
        self.detailSubtitle = detailSubtitle
    }
}

public struct MatrixSweepRun: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let createdAt: Date
    public var title: String
    public var sweepKindSummary: String
    public var sweptAttributeLabel: String
    public var basePrompt: String
    public var fixedSeed: UInt32?
    public var commonSettingsSummary: String
    public var items: [MatrixSweepItem]

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        title: String,
        sweepKindSummary: String,
        sweptAttributeLabel: String,
        basePrompt: String,
        fixedSeed: UInt32?,
        commonSettingsSummary: String,
        items: [MatrixSweepItem] = []
    ) {
        self.id = id
        self.createdAt = createdAt
        self.title = title
        self.sweepKindSummary = sweepKindSummary
        self.sweptAttributeLabel = sweptAttributeLabel
        self.basePrompt = basePrompt
        self.fixedSeed = fixedSeed
        self.commonSettingsSummary = commonSettingsSummary
        self.items = items
    }
}

public struct MatrixSweepJob: Equatable, Sendable {
    public let recipe: GenerationRecipe
    public let suggestedTitle: String
    public let settingLabel: String
    public let detailSubtitle: String

    public init(recipe: GenerationRecipe, suggestedTitle: String, settingLabel: String, detailSubtitle: String) {
        self.recipe = recipe
        self.suggestedTitle = suggestedTitle
        self.settingLabel = settingLabel
        self.detailSubtitle = detailSubtitle
    }
}

public struct MatrixSweepPlan: Equatable, Sendable {
    public let run: MatrixSweepRun
    public let jobs: [MatrixSweepJob]

    public init(run: MatrixSweepRun, jobs: [MatrixSweepJob]) {
        self.run = run
        self.jobs = jobs
    }
}

/// Pure, testable builder for all Batch Matrix sweep types (Random Seeds, Attribute Min/Max/Step,
/// Model Defaults Comparison, and Prompt Token Swap).
public enum MatrixSweepBuilder {
    public static func buildRandomSeedsPlan(
        baseRecipe: GenerationRecipe,
        count: Int
    ) -> Result<MatrixSweepPlan, MatrixSweepValidationError> {
        guard !baseRecipe.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(.emptyPrompt)
        }
        let clamped = max(1, min(16, count))
        var jobs: [MatrixSweepJob] = []
        for idx in 1...clamped {
            var r = baseRecipe
            r.seed = SeedGenerator.resolve(locked: false, currentSeed: 0)
            let label = "Seed \(r.seed)"
            let detail = "#\(idx) · \(r.steps) st · CFG \(fmt1(r.guidanceScale)) · \(r.width)×\(r.height)"
            jobs.append(MatrixSweepJob(
                recipe: r,
                suggestedTitle: "Seed Sweep #\(idx)",
                settingLabel: label,
                detailSubtitle: detail
            ))
        }
        let run = MatrixSweepRun(
            title: "Random Seeds (\(clamped))",
            sweepKindSummary: MatrixSweepKind.randomSeeds.rawValue,
            sweptAttributeLabel: "Seed",
            basePrompt: baseRecipe.prompt,
            fixedSeed: nil,
            commonSettingsSummary: "\(baseRecipe.modelDisplayName) · \(baseRecipe.sampler) · \(baseRecipe.steps) steps · CFG \(fmt1(baseRecipe.guidanceScale)) · \(baseRecipe.width)×\(baseRecipe.height)"
        )
        return .success(MatrixSweepPlan(run: run, jobs: jobs))
    }

    public static func buildNumericAttributePlan(
        baseRecipe: GenerationRecipe,
        attribute: SweepableAttribute,
        min minVal: Double,
        max maxVal: Double,
        step stepVal: Double
    ) -> Result<MatrixSweepPlan, MatrixSweepValidationError> {
        guard !baseRecipe.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(.emptyPrompt)
        }
        if attribute == .loraWeight && baseRecipe.loras.isEmpty {
            return .failure(.missingLoRA)
        }
        switch attribute.generateNumericValues(min: minVal, max: maxVal, step: stepVal) {
        case .failure(let err):
            return .failure(err)
        case .success(let values):
            let fixedSeed = SeedGenerator.resolve(locked: true, currentSeed: baseRecipe.seed)
            let jobs = values.map { val -> MatrixSweepJob in
                var r = baseRecipe
                r.seed = fixedSeed
                attribute.apply(value: val, to: &r)
                let label = attribute.shortLabel(for: val)
                let detail = attributeDetailSubtitle(attribute: attribute, recipe: r)
                return MatrixSweepJob(
                    recipe: r,
                    suggestedTitle: "\(label) (Seed \(fixedSeed))",
                    settingLabel: label,
                    detailSubtitle: detail
                )
            }
            let rangeText = "\(attribute.formatValue(values.first ?? minVal)) → \(attribute.formatValue(values.last ?? maxVal)), step \(attribute.formatValue(stepVal))"
            let run = MatrixSweepRun(
                title: "\(attribute.rawValue) Sweep (\(rangeText))",
                sweepKindSummary: "Attribute: \(attribute.rawValue)",
                sweptAttributeLabel: attribute.rawValue,
                basePrompt: baseRecipe.prompt,
                fixedSeed: fixedSeed,
                commonSettingsSummary: "\(baseRecipe.modelDisplayName) · Seed \(fixedSeed) · \(baseRecipe.width)×\(baseRecipe.height)"
            )
            return .success(MatrixSweepPlan(run: run, jobs: jobs))
        }
    }

    public static func buildSamplerPlan(
        baseRecipe: GenerationRecipe,
        samplers: [SamplerOption]
    ) -> Result<MatrixSweepPlan, MatrixSweepValidationError> {
        guard !baseRecipe.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(.emptyPrompt)
        }
        guard !samplers.isEmpty else {
            return .failure(.emptyValues)
        }
        let fixedSeed = SeedGenerator.resolve(locked: true, currentSeed: baseRecipe.seed)
        let jobs = samplers.map { sampler -> MatrixSweepJob in
            var r = baseRecipe
            r.seed = fixedSeed
            r.sampler = sampler.rawValue
            return MatrixSweepJob(
                recipe: r,
                suggestedTitle: "\(sampler.rawValue) (Seed \(fixedSeed))",
                settingLabel: sampler.rawValue,
                detailSubtitle: "\(r.steps) st · CFG \(fmt1(r.guidanceScale)) · Sh \(fmt1(r.shift))"
            )
        }
        let run = MatrixSweepRun(
            title: "Sampler Sweep (\(samplers.count) samplers)",
            sweepKindSummary: "Attribute: Sampler",
            sweptAttributeLabel: "Sampler",
            basePrompt: baseRecipe.prompt,
            fixedSeed: fixedSeed,
            commonSettingsSummary: "\(baseRecipe.modelDisplayName) · \(baseRecipe.steps) steps · CFG \(fmt1(baseRecipe.guidanceScale)) · Seed \(fixedSeed)"
        )
        return .success(MatrixSweepPlan(run: run, jobs: jobs))
    }

    /// Runs the same prompt + locked seed across multiple selected models, applying each model's
    /// saved custom profile or built-in recommended defaults (and ONLY that model's compatible LoRAs).
    public static func buildModelDefaultsPlan(
        baseRecipe: GenerationRecipe,
        models: [ModelDescriptor],
        customProfiles: [String: ModelProfile],
        availableLoRAs: [LoRADescriptor],
        preserveDraftDimensions: Bool = true
    ) -> Result<MatrixSweepPlan, MatrixSweepValidationError> {
        guard !baseRecipe.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(.emptyPrompt)
        }
        guard !models.isEmpty else {
            return .failure(.noModelsSelected)
        }
        let fixedSeed = SeedGenerator.resolve(locked: true, currentSeed: baseRecipe.seed)
        let jobs = models.map { model -> MatrixSweepJob in
            let profile = resolvedProfile(
                for: model,
                customProfiles: customProfiles,
                availableLoRAs: availableLoRAs
            )
            var r = baseRecipe
            r.seed = fixedSeed
            profile.apply(to: &r, modelDisplayName: model.name)
            if preserveDraftDimensions {
                r.width = baseRecipe.width
                r.height = baseRecipe.height
            }
            r.strength = 1.0
            r.hasMask = false
            let subtitle = profileSummary(profile, width: r.width, height: r.height)
            return MatrixSweepJob(
                recipe: r,
                suggestedTitle: "\(model.name) (Defaults)",
                settingLabel: model.name,
                detailSubtitle: subtitle
            )
        }
        let dimNote = preserveDraftDimensions ? "\(baseRecipe.width)×\(baseRecipe.height)" : "Model Default Sizes"
        let run = MatrixSweepRun(
            title: "Model Defaults (\(models.count) models)",
            sweepKindSummary: MatrixSweepKind.modelDefaults.rawValue,
            sweptAttributeLabel: "Model",
            basePrompt: baseRecipe.prompt,
            fixedSeed: fixedSeed,
            commonSettingsSummary: "Seed \(fixedSeed) · \(dimNote) · Same Prompt"
        )
        return .success(MatrixSweepPlan(run: run, jobs: jobs))
    }

    public static func buildPromptSwapPlan(
        baseRecipe: GenerationRecipe,
        placeholder: String,
        variants: [String]
    ) -> Result<MatrixSweepPlan, MatrixSweepValidationError> {
        guard !baseRecipe.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(.emptyPrompt)
        }
        let cleaned = variants
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty else {
            return .failure(.emptyValues)
        }
        let fixedSeed = SeedGenerator.resolve(locked: true, currentSeed: baseRecipe.seed)
        let token = placeholder.trimmingCharacters(in: .whitespacesAndNewlines)
        let jobs = cleaned.map { variant -> MatrixSweepJob in
            var r = baseRecipe
            r.seed = fixedSeed
            if !token.isEmpty && r.prompt.contains(token) {
                r.prompt = r.prompt.replacingOccurrences(of: token, with: variant)
            } else {
                r.prompt = "\(r.prompt), \(variant)"
            }
            return MatrixSweepJob(
                recipe: r,
                suggestedTitle: variant,
                settingLabel: variant,
                detailSubtitle: "\(r.modelDisplayName) · \(r.steps) st · Seed \(fixedSeed)"
            )
        }
        let run = MatrixSweepRun(
            title: "Prompt Swap (\(cleaned.count) variants)",
            sweepKindSummary: MatrixSweepKind.promptVariants.rawValue,
            sweptAttributeLabel: token.isEmpty ? "Variant" : token,
            basePrompt: baseRecipe.prompt,
            fixedSeed: fixedSeed,
            commonSettingsSummary: "\(baseRecipe.modelDisplayName) · \(baseRecipe.steps) steps · Seed \(fixedSeed)"
        )
        return .success(MatrixSweepPlan(run: run, jobs: jobs))
    }

    public static func resolvedProfile(
        for model: ModelDescriptor,
        customProfiles: [String: ModelProfile],
        availableLoRAs: [LoRADescriptor]
    ) -> ModelProfile {
        customProfiles[model.file]
            ?? LocalModelCatalog.recommendedProfile(for: model, availableLoRAs: availableLoRAs)
    }

    public static func profileSummary(_ profile: ModelProfile, width: Int? = nil, height: Int? = nil) -> String {
        var parts = [
            profile.sampler,
            "\(profile.steps) st",
            "CFG \(fmt1(profile.guidanceScale))",
            "Sh \(fmt1(profile.shift))"
        ]
        if let w = width, let h = height {
            parts.append("\(w)×\(h)")
        }
        if !profile.defaultLoRAs.isEmpty {
            let loraText = profile.defaultLoRAs.count == 1
                ? "1 LoRA @ \(String(format: "%.2f", profile.defaultLoRAs[0].weight))"
                : "\(profile.defaultLoRAs.count) LoRAs"
            parts.append(loraText)
        }
        return parts.joined(separator: " · ")
    }

    /// Picks the canonical key models by default (Krea 2 Turbo, Krea 2 Raw, MOSS Image SFT, Qwen 2.1 Turbo)
    /// when present in the catalog, falling back to up to 4 installed models.
    public static func defaultSelectedModelFiles(from models: [ModelDescriptor]) -> [String] {
        let preferredPatterns = ["krea_2_turbo", "krea_2_raw", "moss_image_sft", "qwen_image_2.1_turbo"]
        var picked: [String] = []
        for pattern in preferredPatterns {
            if let match = models.first(where: { $0.file.lowercased().contains(pattern) && !picked.contains($0.file) }) {
                picked.append(match.file)
            }
        }
        if picked.isEmpty {
            picked = Array(models.prefix(4).map(\.file))
        }
        return picked
    }

    private static func attributeDetailSubtitle(attribute: SweepableAttribute, recipe: GenerationRecipe) -> String {
        switch attribute {
        case .steps:
            return "\(recipe.sampler) · CFG \(fmt1(recipe.guidanceScale)) · Sh \(fmt1(recipe.shift))"
        case .guidanceScale:
            return "\(recipe.steps) st · Embed \(fmt1(recipe.guidanceEmbed)) · Sh \(fmt1(recipe.shift))"
        case .guidanceEmbed:
            return "\(recipe.steps) st · CFG \(fmt1(recipe.guidanceScale)) · Sh \(fmt1(recipe.shift))"
        case .shift:
            return "\(recipe.steps) st · CFG \(fmt1(recipe.guidanceScale)) · \(recipe.sampler)"
        case .strength:
            return "\(recipe.steps) st · CFG \(fmt1(recipe.guidanceScale)) · \(recipe.modelDisplayName)"
        case .loraWeight:
            let loraName = recipe.loras.first?.file.replacingOccurrences(of: ".ckpt", with: "") ?? "LoRA"
            return "\(loraName) · \(recipe.steps) st · CFG \(fmt1(recipe.guidanceScale))"
        case .width, .height:
            return "\(recipe.width)×\(recipe.height) · \(recipe.steps) st · CFG \(fmt1(recipe.guidanceScale))"
        case .maskBlur:
            return "Outset \(recipe.maskBlurOutset)px · \(recipe.steps) st"
        case .sampler:
            return "\(recipe.steps) st · CFG \(fmt1(recipe.guidanceScale)) · Sh \(fmt1(recipe.shift))"
        }
    }

    private static func fmt1(_ val: Double) -> String {
        String(format: "%.1f", val)
    }
}
