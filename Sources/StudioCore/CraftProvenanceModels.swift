import Foundation

/// High-level creative design category for per-element effort accounting on a project.
public enum DesignElementCategory: String, Codable, CaseIterable, Sendable, Identifiable {
    case character = "Character"
    case costume = "Costume"
    case robot = "Robot / Vehicle"
    case weapon = "Weapon / Gear"
    case prop = "Prop"
    case background = "Background / Set"
    case lightingStyle = "Lighting & Style"
    case other = "Other"

    public var id: String { rawValue }

    public var pluralName: String {
        switch self {
        case .character: return "Characters"
        case .costume: return "Costumes"
        case .robot: return "Robots / Vehicles"
        case .weapon: return "Weapons / Gear"
        case .prop: return "Props"
        case .background: return "Backgrounds / Sets"
        case .lightingStyle: return "Lighting & Style"
        case .other: return "Other"
        }
    }

    public func countLabel(_ count: Int) -> String {
        count == 1 ? "1 \(rawValue)" : "\(count) \(pluralName)"
    }

    public var systemImage: String {
        switch self {
        case .character: return "person.fill"
        case .costume: return "tshirt.fill"
        case .robot: return "cpu"
        case .weapon: return "scope"
        case .prop: return "cube.fill"
        case .background: return "photo.artframe"
        case .lightingStyle: return "sun.max.fill"
        case .other: return "tag.fill"
        }
    }

    /// Parses free-form LLM category strings cleanly into a canonical category.
    public static func parse(_ raw: String) -> DesignElementCategory {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let exact = Self.allCases.first(where: { $0.rawValue.lowercased() == lower }) {
            return exact
        }
        if lower.contains("char") || lower.contains("human") || lower.contains("person") || lower.contains("figure") || lower.contains("doctor") || lower.contains("pilot") {
            return .character
        }
        if lower.contains("costume") || lower.contains("outfit") || lower.contains("cloth") || lower.contains("suit") || lower.contains("uniform") || lower.contains("attire") || lower.contains("jacket") || lower.contains("wardrobe") {
            return .costume
        }
        if lower.contains("robot") || lower.contains("mech") || lower.contains("droid") || lower.contains("vehicle") || lower.contains("ship") || lower.contains("machine") {
            return .robot
        }
        if lower.contains("weapon") || lower.contains("gun") || lower.contains("rifle") || lower.contains("gear") || lower.contains("equipment") || lower.contains("tool") {
            return .weapon
        }
        if lower.contains("prop") || lower.contains("object") || lower.contains("item") || lower.contains("device") {
            return .prop
        }
        if lower.contains("back") || lower.contains("env") || lower.contains("set") || lower.contains("room") || lower.contains("scene") || lower.contains("interior") || lower.contains("location") {
            return .background
        }
        if lower.contains("light") || lower.contains("style") || lower.contains("mood") || lower.contains("palette") || lower.contains("color") {
            return .lightingStyle
        }
        return .other
    }
}

/// One distinct designed subject, costume, robot, weapon, or environment tracked in the project's Craft Report.
public struct DesignElementCraftEntry: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var category: DesignElementCategory
    public var summary: String
    public var wordsAuthored: Int
    public var promptRevisions: Int
    public var editPasses: Int
    public var keywords: [String]
    public var isUserEdited: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        category: DesignElementCategory = .other,
        summary: String = "",
        wordsAuthored: Int = 0,
        promptRevisions: Int = 0,
        editPasses: Int = 0,
        keywords: [String] = [],
        isUserEdited: Bool = false
    ) {
        self.id = id
        self.name = name
        self.category = category
        self.summary = summary
        self.wordsAuthored = max(0, wordsAuthored)
        self.promptRevisions = max(0, promptRevisions)
        self.editPasses = max(0, editPasses)
        self.keywords = keywords
        self.isUserEdited = isUserEdited
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Untitled Element"
        if let cat = try? c.decode(DesignElementCategory.self, forKey: .category) {
            self.category = cat
        } else if let raw = try c.decodeIfPresent(String.self, forKey: .category) {
            self.category = DesignElementCategory.parse(raw)
        } else {
            self.category = .other
        }
        self.summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        self.wordsAuthored = max(0, try c.decodeIfPresent(Int.self, forKey: .wordsAuthored) ?? 0)
        self.promptRevisions = max(0, try c.decodeIfPresent(Int.self, forKey: .promptRevisions) ?? 0)
        self.editPasses = max(0, try c.decodeIfPresent(Int.self, forKey: .editPasses) ?? 0)
        self.keywords = try c.decodeIfPresent([String].self, forKey: .keywords) ?? []
        self.isUserEdited = try c.decodeIfPresent(Bool.self, forKey: .isUserEdited) ?? false
    }
}

/// Persisted per-project craft analysis & editorial metadata for the Craft & Provenance Report.
/// Designed cleanly per-project today so future multi-project series rollups can aggregate across projects.
public struct CraftAnalysisDocument: Codable, Equatable, Hashable, Sendable {
    public var elements: [DesignElementCraftEntry]
    public var analyzedAt: Date?
    public var analyzedGenerationCount: Int
    public var analyzerModelID: String?
    public var artistNote: String
    public var heroGenerationId: UUID?

    public init(
        elements: [DesignElementCraftEntry] = [],
        analyzedAt: Date? = nil,
        analyzedGenerationCount: Int = 0,
        analyzerModelID: String? = nil,
        artistNote: String = "",
        heroGenerationId: UUID? = nil
    ) {
        self.elements = elements
        self.analyzedAt = analyzedAt
        self.analyzedGenerationCount = max(0, analyzedGenerationCount)
        self.analyzerModelID = analyzerModelID
        self.artistNote = artistNote
        self.heroGenerationId = heroGenerationId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.elements = try c.decodeIfPresent([DesignElementCraftEntry].self, forKey: .elements) ?? []
        self.analyzedAt = try c.decodeIfPresent(Date.self, forKey: .analyzedAt)
        self.analyzedGenerationCount = max(0, try c.decodeIfPresent(Int.self, forKey: .analyzedGenerationCount) ?? 0)
        self.analyzerModelID = try c.decodeIfPresent(String.self, forKey: .analyzerModelID)
        self.artistNote = try c.decodeIfPresent(String.self, forKey: .artistNote) ?? ""
        self.heroGenerationId = try c.decodeIfPresent(UUID.self, forKey: .heroGenerationId)
    }
}

/// A contiguous working session derived from generation timestamps (clustered by idle gap).
public struct CraftSessionSlice: Equatable, Sendable, Identifiable {
    public let id: Int
    public let start: Date
    public let end: Date
    public let baseCount: Int
    public let editCount: Int
    public let activeSeconds: Double
    public let gpuSeconds: Double

    public var totalRuns: Int { baseCount + editCount }

    public init(
        id: Int,
        start: Date,
        end: Date,
        baseCount: Int,
        editCount: Int,
        activeSeconds: Double,
        gpuSeconds: Double
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.baseCount = baseCount
        self.editCount = editCount
        self.activeSeconds = activeSeconds
        self.gpuSeconds = gpuSeconds
    }
}

public struct CraftModelBreakdown: Equatable, Sendable, Identifiable {
    public var id: String { modelName }
    public let modelName: String
    public let runCount: Int
    public let gpuSeconds: Double

    public init(modelName: String, runCount: Int, gpuSeconds: Double) {
        self.modelName = modelName
        self.runCount = runCount
        self.gpuSeconds = gpuSeconds
    }
}

/// Pure, verifiable statistical summary of the human creative labor recorded in a project's generation ledger.
public struct ProjectCraftSummary: Equatable, Sendable {
    public let projectId: UUID
    public let projectName: String
    public let totalGenerations: Int
    public let baseCompositions: Int
    public let editPasses: Int
    public let maskedEditPasses: Int
    public let uniquePrompts: Int
    public let peakPromptWords: Int
    /// Honest word-level diff total of newly authored or revised words (base & edit streams diffed separately
    /// so hopping between models or re-rolling seeds NEVER inflates word count).
    public let netWordsAuthored: Int
    public let wordsRevisedOrRemoved: Int
    public let gpuRenderSeconds: Double
    public let activeStudioSeconds: Double
    public let calendarSpanSeconds: Double
    public let firstActivityDate: Date?
    public let lastActivityDate: Date?
    public let sessions: [CraftSessionSlice]
    public let models: [CraftModelBreakdown]
    public let curatedCount: Int
    public let favoriteCount: Int
    public let rejectedCount: Int
    public let layoutRegionCount: Int
    public let specRequirementCount: Int
    public let heroGenerationId: UUID?
    public let milestoneGenerationIds: [UUID]

    public var sessionCount: Int { sessions.count }

    public init(
        projectId: UUID,
        projectName: String,
        totalGenerations: Int,
        baseCompositions: Int,
        editPasses: Int,
        maskedEditPasses: Int,
        uniquePrompts: Int,
        peakPromptWords: Int,
        netWordsAuthored: Int,
        wordsRevisedOrRemoved: Int,
        gpuRenderSeconds: Double,
        activeStudioSeconds: Double,
        calendarSpanSeconds: Double,
        firstActivityDate: Date?,
        lastActivityDate: Date?,
        sessions: [CraftSessionSlice],
        models: [CraftModelBreakdown],
        curatedCount: Int,
        favoriteCount: Int,
        rejectedCount: Int,
        layoutRegionCount: Int,
        specRequirementCount: Int,
        heroGenerationId: UUID?,
        milestoneGenerationIds: [UUID]
    ) {
        self.projectId = projectId
        self.projectName = projectName
        self.totalGenerations = totalGenerations
        self.baseCompositions = baseCompositions
        self.editPasses = editPasses
        self.maskedEditPasses = maskedEditPasses
        self.uniquePrompts = uniquePrompts
        self.peakPromptWords = peakPromptWords
        self.netWordsAuthored = netWordsAuthored
        self.wordsRevisedOrRemoved = wordsRevisedOrRemoved
        self.gpuRenderSeconds = gpuRenderSeconds
        self.activeStudioSeconds = activeStudioSeconds
        self.calendarSpanSeconds = calendarSpanSeconds
        self.firstActivityDate = firstActivityDate
        self.lastActivityDate = lastActivityDate
        self.sessions = sessions
        self.models = models
        self.curatedCount = curatedCount
        self.favoriteCount = favoriteCount
        self.rejectedCount = rejectedCount
        self.layoutRegionCount = layoutRegionCount
        self.specRequirementCount = specRequirementCount
        self.heroGenerationId = heroGenerationId
        self.milestoneGenerationIds = milestoneGenerationIds
    }

    public static func formatDuration(_ seconds: Double) -> String {
        let clamped = max(0, Int(seconds.rounded()))
        if clamped < 60 {
            return "\(clamped)s"
        }
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        if hours >= 48 {
            let days = hours / 24
            let remHours = hours % 24
            return remHours > 0 ? "\(days)d \(remHours)h" : "\(days)d"
        }
        if hours > 0 {
            return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        }
        return "\(minutes)m"
    }
}
