import Foundation

/// Mutable user annotations stored separately from the immutable GenerationRecipe
/// so naming, tagging, rating, rejecting, or adding notes can never mutate generation provenance.
public struct GenerationAnnotation: Codable, Equatable, Hashable, Sendable {
    public var title: String
    public var notes: String
    public var rating: Int
    public var isFavorite: Bool
    public var isRejected: Bool
    public var rejectionReason: String
    public var rejectionTags: [String]
    public var tags: [String]
    public var colorLabel: String?

    public static let commonRejectionTags: [String] = [
        "Clipping / Boundary",
        "Floating / Physics",
        "Anatomy / Hands",
        "Wrong Pose / Gaze",
        "Wrong Layout",
        "Extraneous Object",
        "Style Drift"
    ]

    public init(
        title: String = "",
        notes: String = "",
        rating: Int = 0,
        isFavorite: Bool = false,
        isRejected: Bool = false,
        rejectionReason: String = "",
        rejectionTags: [String] = [],
        tags: [String] = [],
        colorLabel: String? = nil
    ) {
        self.title = title
        self.notes = notes
        self.rating = max(0, min(5, rating))
        self.isFavorite = isFavorite
        self.isRejected = isRejected
        self.rejectionReason = rejectionReason
        self.rejectionTags = rejectionTags
        self.tags = tags
        self.colorLabel = colorLabel
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        self.rating = max(0, min(5, try c.decodeIfPresent(Int.self, forKey: .rating) ?? 0))
        self.isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        self.isRejected = try c.decodeIfPresent(Bool.self, forKey: .isRejected) ?? false
        self.rejectionReason = try c.decodeIfPresent(String.self, forKey: .rejectionReason) ?? ""
        self.rejectionTags = try c.decodeIfPresent([String].self, forKey: .rejectionTags) ?? []
        self.tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        self.colorLabel = try c.decodeIfPresent(String.self, forKey: .colorLabel)
    }
}

public struct InterrogationRecord: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var createdAt: Date
    public var providerName: String
    public var modelID: String
    public var promptUsed: String
    public var outputText: String
    public var durationSeconds: Double

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        providerName: String,
        modelID: String,
        promptUsed: String,
        outputText: String,
        durationSeconds: Double
    ) {
        self.id = id
        self.createdAt = createdAt
        self.providerName = providerName
        self.modelID = modelID
        self.promptUsed = promptUsed
        self.outputText = outputText
        self.durationSeconds = durationSeconds
    }
}

// MARK: - Spec-Driven Image Brief & Verification Models

public enum RequirementPriority: String, Codable, CaseIterable, Sendable, Identifiable {
    case critical = "Critical"
    case important = "Important"
    case niceToHave = "Nice to Have"

    public var id: String { rawValue }
}

public enum RequirementCategory: String, Codable, CaseIterable, Sendable, Identifiable {
    case subject = "Subject"
    case pose = "Pose & Action"
    case attire = "Attire & Props"
    case setting = "Setting & Environment"
    case composition = "Composition & Camera"
    case lighting = "Lighting & Color"
    case style = "Art Style & Medium"
    case avoid = "Must Avoid"

    public var id: String { rawValue }
}

public struct SpecRequirement: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var category: RequirementCategory
    public var priority: RequirementPriority
    public var description: String
    public var isNegativeConstraint: Bool

    public init(
        id: UUID = UUID(),
        category: RequirementCategory = .subject,
        priority: RequirementPriority = .critical,
        description: String,
        isNegativeConstraint: Bool = false
    ) {
        self.id = id
        self.category = category
        self.priority = priority
        self.description = description
        self.isNegativeConstraint = isNegativeConstraint
    }
}

public struct ImageSpecDocument: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var brief: String
    public var styleNotes: String
    public var compositionNotes: String
    public var lightingNotes: String
    public var requirements: [SpecRequirement]
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        title: String = "Untitled Visual Spec",
        brief: String = "",
        styleNotes: String = "",
        compositionNotes: String = "",
        lightingNotes: String = "",
        requirements: [SpecRequirement] = [],
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.brief = brief
        self.styleNotes = styleNotes
        self.compositionNotes = compositionNotes
        self.lightingNotes = lightingNotes
        self.requirements = requirements
        self.updatedAt = updatedAt
    }

    /// Synthesizes a structured prompt draft directly from the specification document.
    public func synthesizePromptDraft() -> String {
        var paragraphs: [String] = []
        if !styleNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            paragraphs.append(styleNotes.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if !brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            paragraphs.append(brief.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let positiveReqs = requirements
            .filter { !$0.isNegativeConstraint && !$0.description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !positiveReqs.isEmpty {
            let grouped = Dictionary(grouping: positiveReqs, by: \.category)
            for category in RequirementCategory.allCases where category != .avoid {
                if let items = grouped[category], !items.isEmpty {
                    let sentence = items.map { $0.description.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: ". ")
                    paragraphs.append(sentence.hasSuffix(".") ? sentence : sentence + ".")
                }
            }
        }
        let extra = [compositionNotes, lightingNotes]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !extra.isEmpty {
            paragraphs.append(extra.joined(separator: " "))
        }
        return paragraphs.joined(separator: "\n\n")
    }

    public func toMarkdown() -> String {
        var md = "# \(title)\n\n"
        if !brief.isEmpty { md += "## Creative Brief\n\(brief)\n\n" }
        if !styleNotes.isEmpty { md += "## Style & Medium\n\(styleNotes)\n\n" }
        if !compositionNotes.isEmpty { md += "## Composition & Framing\n\(compositionNotes)\n\n" }
        if !lightingNotes.isEmpty { md += "## Lighting & Palette\n\(lightingNotes)\n\n" }
        if !requirements.isEmpty {
            md += "## Feature Checklist\n"
            for req in requirements {
                let kind = req.isNegativeConstraint ? "AVOID" : req.priority.rawValue.uppercased()
                md += "- [ ] **[\(kind) / \(req.category.rawValue)]** \(req.description)\n"
            }
        }
        return md
    }
}

public enum VerificationStatus: String, Codable, CaseIterable, Sendable {
    case pass = "pass"
    case partial = "partial"
    case fail = "fail"
    case uncertain = "uncertain"
}

public struct RequirementVerdict: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var requirementId: UUID
    public var requirementText: String
    public var priority: RequirementPriority
    public var status: VerificationStatus
    public var observedEvidence: String
    public var suggestedPromptFix: String

    public init(
        id: UUID = UUID(),
        requirementId: UUID,
        requirementText: String,
        priority: RequirementPriority,
        status: VerificationStatus,
        observedEvidence: String,
        suggestedPromptFix: String = ""
    ) {
        self.id = id
        self.requirementId = requirementId
        self.requirementText = requirementText
        self.priority = priority
        self.status = status
        self.observedEvidence = observedEvidence
        self.suggestedPromptFix = suggestedPromptFix
    }
}

public struct SpecVerificationReport: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var specId: UUID
    public var specTitle: String
    public var createdAt: Date
    public var modelID: String
    public var summary: String
    public var verdicts: [RequirementVerdict]
    public var rawModelOutput: String

    public init(
        id: UUID = UUID(),
        specId: UUID,
        specTitle: String,
        createdAt: Date = Date(),
        modelID: String,
        summary: String,
        verdicts: [RequirementVerdict],
        rawModelOutput: String = ""
    ) {
        self.id = id
        self.specId = specId
        self.specTitle = specTitle
        self.createdAt = createdAt
        self.modelID = modelID
        self.summary = summary
        self.verdicts = verdicts
        self.rawModelOutput = rawModelOutput
    }

    public var passCount: Int { verdicts.filter { $0.status == .pass }.count }
    public var criticalTotal: Int { verdicts.filter { $0.priority == .critical }.count }
    public var criticalPassed: Int { verdicts.filter { $0.priority == .critical && $0.status == .pass }.count }
}

// MARK: - Pose Studio Core Data Model

public enum PoseJointKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case nose, neck
    case rightShoulder, rightElbow, rightWrist
    case leftShoulder, leftElbow, leftWrist
    case midHip
    case rightHip, rightKnee, rightAnkle
    case leftHip, leftKnee, leftAnkle
    case rightEye, leftEye

    public var id: String { rawValue }
}

public struct PoseJoint: Codable, Equatable, Hashable, Sendable {
    public var kind: PoseJointKind
    /// Normalized [0, 1] canvas coordinates (origin top-left).
    public var x: Double
    public var y: Double

    public init(kind: PoseJointKind, x: Double, y: Double) {
        self.kind = kind
        self.x = x
        self.y = y
    }
}

public struct PoseDocument: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var joints: [PoseJoint]
    public var cameraAngle: String
    public var gazeDirection: String
    public var framing: String

    public init(
        id: UUID = UUID(),
        name: String = "Standing Heroic",
        joints: [PoseJoint] = PoseDocument.standingHeroicJoints(),
        cameraAngle: String = "eye-level three-quarter view",
        gazeDirection: String = "looking toward viewer",
        framing: String = "full-body shot"
    ) {
        self.id = id
        self.name = name
        self.joints = joints
        self.cameraAngle = cameraAngle
        self.gazeDirection = gazeDirection
        self.framing = framing
    }

    public func point(for kind: PoseJointKind) -> (x: Double, y: Double)? {
        joints.first(where: { $0.kind == kind }).map { ($0.x, $0.y) }
    }

    public mutating func setPoint(_ kind: PoseJointKind, x: Double, y: Double) {
        let clampedX = max(0.02, min(0.98, x))
        let clampedY = max(0.02, min(0.98, y))
        if let idx = joints.firstIndex(where: { $0.kind == kind }) {
            joints[idx].x = clampedX
            joints[idx].y = clampedY
        } else {
            joints.append(PoseJoint(kind: kind, x: clampedX, y: clampedY))
        }
    }

    public static func standingHeroicJoints() -> [PoseJoint] {
        [
            PoseJoint(kind: .nose, x: 0.50, y: 0.14),
            PoseJoint(kind: .rightEye, x: 0.48, y: 0.125),
            PoseJoint(kind: .leftEye, x: 0.52, y: 0.125),
            PoseJoint(kind: .neck, x: 0.50, y: 0.22),
            PoseJoint(kind: .rightShoulder, x: 0.41, y: 0.25),
            PoseJoint(kind: .rightElbow, x: 0.36, y: 0.40),
            PoseJoint(kind: .rightWrist, x: 0.38, y: 0.53),
            PoseJoint(kind: .leftShoulder, x: 0.59, y: 0.25),
            PoseJoint(kind: .leftElbow, x: 0.64, y: 0.40),
            PoseJoint(kind: .leftWrist, x: 0.62, y: 0.53),
            PoseJoint(kind: .midHip, x: 0.50, y: 0.51),
            PoseJoint(kind: .rightHip, x: 0.44, y: 0.52),
            PoseJoint(kind: .rightKnee, x: 0.43, y: 0.72),
            PoseJoint(kind: .rightAnkle, x: 0.41, y: 0.90),
            PoseJoint(kind: .leftHip, x: 0.56, y: 0.52),
            PoseJoint(kind: .leftKnee, x: 0.58, y: 0.72),
            PoseJoint(kind: .leftAnkle, x: 0.60, y: 0.90)
        ]
    }
}

// MARK: - Prompt Revision & Immutable Generation Record

public struct PromptRevision: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var timestamp: Date
    public var prompt: String
    public var negativePrompt: String
    public var label: String?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        prompt: String,
        negativePrompt: String = "",
        label: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.prompt = prompt
        self.negativePrompt = negativePrompt
        self.label = label
    }
}

/// An atomic, immutable record of a single generated image.
/// `recipe` is `let`-semantics frozen at dispatch time so prompts & seeds can never drift.
public struct GenerationRecord: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let projectId: UUID
    public let createdAt: Date
    public let recipe: GenerationRecipe
    public let imageFilename: String
    public let durationSeconds: Double
    public let parentGenerationId: UUID?
    public let maskFilename: String?
    /// Sequential per-project generation index (1 -> img00001, 2 -> img00002, ...).
    public var sequenceNumber: Int?

    // User-editable annotations & post-generation analysis (kept strictly separate from `recipe`).
    public var annotation: GenerationAnnotation
    public var interrogations: [InterrogationRecord]
    public var verificationReports: [SpecVerificationReport]

    public init(
        id: UUID = UUID(),
        projectId: UUID,
        createdAt: Date = Date(),
        recipe: GenerationRecipe,
        imageFilename: String,
        durationSeconds: Double,
        parentGenerationId: UUID? = nil,
        maskFilename: String? = nil,
        sequenceNumber: Int? = nil,
        annotation: GenerationAnnotation = GenerationAnnotation(),
        interrogations: [InterrogationRecord] = [],
        verificationReports: [SpecVerificationReport] = []
    ) {
        self.id = id
        self.projectId = projectId
        self.createdAt = createdAt
        self.recipe = recipe
        self.imageFilename = imageFilename
        self.durationSeconds = durationSeconds
        self.parentGenerationId = parentGenerationId
        self.maskFilename = maskFilename
        self.sequenceNumber = sequenceNumber
        self.annotation = annotation
        self.interrogations = interrogations
        self.verificationReports = verificationReports
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.projectId = try c.decode(UUID.self, forKey: .projectId)
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.recipe = try c.decode(GenerationRecipe.self, forKey: .recipe)
        self.imageFilename = try c.decode(String.self, forKey: .imageFilename)
        self.durationSeconds = try c.decodeIfPresent(Double.self, forKey: .durationSeconds) ?? 0
        self.parentGenerationId = try c.decodeIfPresent(UUID.self, forKey: .parentGenerationId)
        self.maskFilename = try c.decodeIfPresent(String.self, forKey: .maskFilename)
        self.sequenceNumber = try c.decodeIfPresent(Int.self, forKey: .sequenceNumber)
        self.annotation = try c.decodeIfPresent(GenerationAnnotation.self, forKey: .annotation) ?? GenerationAnnotation()
        self.interrogations = try c.decodeIfPresent([InterrogationRecord].self, forKey: .interrogations) ?? []
        self.verificationReports = try c.decodeIfPresent([SpecVerificationReport].self, forKey: .verificationReports) ?? []
    }

    public var sequenceCode: String {
        if let seq = sequenceNumber, seq > 0 {
            return String(format: "img%05d", seq)
        }
        return "img00000"
    }

    public var displayTitle: String {
        let trimmed = annotation.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let seq = sequenceNumber, seq > 0 {
            let code = String(format: "img%05d", seq)
            return trimmed.isEmpty ? code : "\(code) · \(trimmed)"
        }
        if !trimmed.isEmpty { return trimmed }
        return "Seed \(String(recipe.seed))"
    }
}

/// Structured cross-project failure record exported as JSONL for prompt engineering analysis.
public struct FailureAnalysisEntry: Codable, Equatable, Sendable {
    public let projectName: String
    public let projectId: UUID
    public let generationId: UUID
    public let sequenceCode: String
    public let createdAt: Date
    public let modelFile: String
    public let seed: UInt32
    public let sampler: String
    public let steps: Int
    public let width: Int
    public let height: Int
    public let loras: [LoRAConfig]
    public let prompt: String
    public let negativePrompt: String
    public let rejectionReason: String
    public let rejectionTags: [String]
    public let notes: String

    public init(projectName: String, record: GenerationRecord) {
        self.projectName = projectName
        self.projectId = record.projectId
        self.generationId = record.id
        self.sequenceCode = record.sequenceCode
        self.createdAt = record.createdAt
        self.modelFile = record.recipe.modelFile
        self.seed = record.recipe.seed
        self.sampler = record.recipe.sampler
        self.steps = record.recipe.steps
        self.width = record.recipe.width
        self.height = record.recipe.height
        self.loras = record.recipe.loras
        self.prompt = record.recipe.prompt
        self.negativePrompt = record.recipe.negativePrompt
        self.rejectionReason = record.annotation.rejectionReason
        self.rejectionTags = record.annotation.rejectionTags
        self.notes = record.annotation.notes
    }
}
