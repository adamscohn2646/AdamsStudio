import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Preserved per-project draft workspace state so switching projects is instantaneous
/// and never loses your active prompt, settings, seed lock, spec, pose, or selection.
public struct ProjectDraftState: Codable, Equatable, Sendable {
    public var recipe: GenerationRecipe
    public var seedLocked: Bool
    public var selectedGenerationId: UUID?
    public var baselineGenerationId: UUID?
    public var comparisonGenerationId: UUID?
    public var promptHistory: [PromptRevision]
    public var specDocument: ImageSpecDocument
    public var poseDocument: PoseDocument
    public var layoutDocument: LayoutDocument
    public var editSession: ImageEditSession
    public var craftAnalysis: CraftAnalysisDocument
    public var sweepRuns: [MatrixSweepRun]

    public init(
        recipe: GenerationRecipe = GenerationRecipe(),
        seedLocked: Bool = false,
        selectedGenerationId: UUID? = nil,
        baselineGenerationId: UUID? = nil,
        comparisonGenerationId: UUID? = nil,
        promptHistory: [PromptRevision] = [],
        specDocument: ImageSpecDocument = ImageSpecDocument(),
        poseDocument: PoseDocument = PoseDocument(),
        layoutDocument: LayoutDocument = LayoutDocument(),
        editSession: ImageEditSession = ImageEditSession(),
        craftAnalysis: CraftAnalysisDocument = CraftAnalysisDocument(),
        sweepRuns: [MatrixSweepRun] = []
    ) {
        self.recipe = recipe
        self.seedLocked = seedLocked
        self.selectedGenerationId = selectedGenerationId
        self.baselineGenerationId = baselineGenerationId
        self.comparisonGenerationId = comparisonGenerationId
        self.promptHistory = promptHistory
        self.specDocument = specDocument
        self.poseDocument = poseDocument
        self.layoutDocument = layoutDocument
        self.editSession = editSession
        self.craftAnalysis = craftAnalysis
        self.sweepRuns = sweepRuns
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.recipe = try c.decodeIfPresent(GenerationRecipe.self, forKey: .recipe) ?? GenerationRecipe()
        self.seedLocked = try c.decodeIfPresent(Bool.self, forKey: .seedLocked) ?? false
        self.selectedGenerationId = try c.decodeIfPresent(UUID.self, forKey: .selectedGenerationId)
        self.baselineGenerationId = try c.decodeIfPresent(UUID.self, forKey: .baselineGenerationId)
        self.comparisonGenerationId = try c.decodeIfPresent(UUID.self, forKey: .comparisonGenerationId)
        self.promptHistory = try c.decodeIfPresent([PromptRevision].self, forKey: .promptHistory) ?? []
        self.specDocument = try c.decodeIfPresent(ImageSpecDocument.self, forKey: .specDocument) ?? ImageSpecDocument()
        self.poseDocument = try c.decodeIfPresent(PoseDocument.self, forKey: .poseDocument) ?? PoseDocument()
        self.layoutDocument = try c.decodeIfPresent(LayoutDocument.self, forKey: .layoutDocument) ?? LayoutDocument()
        self.editSession = try c.decodeIfPresent(ImageEditSession.self, forKey: .editSession) ?? ImageEditSession()
        self.craftAnalysis = try c.decodeIfPresent(CraftAnalysisDocument.self, forKey: .craftAnalysis) ?? CraftAnalysisDocument()
        self.sweepRuns = try c.decodeIfPresent([MatrixSweepRun].self, forKey: .sweepRuns) ?? []
    }
}

public struct Project: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    /// Optional parent project ID for master-project / subproject nesting. `nil` = top-level project.
    public var parentProjectId: UUID?
    /// Optional single generation designated as this project's "Current Best" image.
    public var currentBestGenerationId: UUID?
    public let createdAt: Date
    public var updatedAt: Date
    public var notes: String
    public var draft: ProjectDraftState
    public var generations: [GenerationRecord]
    /// Next sequential generation number (img00001, img00002, ...). Monotonically increases even if old items are deleted.
    public var nextSequenceNumber: Int

    public init(
        id: UUID = UUID(),
        name: String,
        parentProjectId: UUID? = nil,
        currentBestGenerationId: UUID? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        notes: String = "",
        draft: ProjectDraftState = ProjectDraftState(),
        generations: [GenerationRecord] = [],
        nextSequenceNumber: Int = 1
    ) {
        self.id = id
        self.name = name
        self.parentProjectId = parentProjectId
        self.currentBestGenerationId = currentBestGenerationId
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.notes = notes
        self.draft = draft
        self.generations = generations
        self.nextSequenceNumber = max(1, nextSequenceNumber)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.parentProjectId = try c.decodeIfPresent(UUID.self, forKey: .parentProjectId)
        self.currentBestGenerationId = try c.decodeIfPresent(UUID.self, forKey: .currentBestGenerationId)
        self.createdAt = try c.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        self.notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        self.draft = try c.decodeIfPresent(ProjectDraftState.self, forKey: .draft) ?? ProjectDraftState()
        var gens = try c.decodeIfPresent([GenerationRecord].self, forKey: .generations) ?? []
        var nextSeq = try c.decodeIfPresent(Int.self, forKey: .nextSequenceNumber) ?? 1

        // Retroactively backfill chronological sequence numbers for legacy projects (oldest = img00001)
        let missingIndices = gens.indices.filter { gens[$0].sequenceNumber == nil }
        if !missingIndices.isEmpty {
            let maxExisting = gens.compactMap(\.sequenceNumber).max() ?? 0
            var cursor = max(maxExisting + 1, 1)
            let chronological = missingIndices.sorted { gens[$0].createdAt < gens[$1].createdAt }
            for idx in chronological {
                gens[idx].sequenceNumber = cursor
                cursor += 1
            }
            nextSeq = max(nextSeq, cursor)
        } else {
            let maxExisting = gens.compactMap(\.sequenceNumber).max() ?? 0
            nextSeq = max(nextSeq, maxExisting + 1)
        }

        self.generations = gens
        self.nextSequenceNumber = nextSeq
    }

    public var currentBestGeneration: GenerationRecord? {
        guard let id = currentBestGenerationId else { return nil }
        return generations.first(where: { $0.id == id })
    }

    public mutating func allocateSequenceNumber() -> Int {
        let maxExisting = generations.compactMap(\.sequenceNumber).max() ?? 0
        let allocated = max(nextSequenceNumber, maxExisting + 1)
        nextSequenceNumber = allocated + 1
        return allocated
    }
}

/// Clean folder-per-project persistence with atomic JSON writes and zero orphaned SQLite `.shm` clutter.
public final class ProjectStore: Sendable {
    public let rootDirectory: URL

    public init(rootDirectory: URL = ProjectStore.defaultRootDirectory()) {
        self.rootDirectory = rootDirectory
        try? FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
    }

    public static func defaultRootDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("Atelier/Projects", isDirectory: true)
    }

    public func projectDirectory(for projectId: UUID) -> URL {
        rootDirectory.appendingPathComponent(projectId.uuidString, isDirectory: true)
    }

    public func imagesDirectory(for projectId: UUID) -> URL {
        projectDirectory(for: projectId).appendingPathComponent("images", isDirectory: true)
    }

    public func referencesDirectory(for projectId: UUID) -> URL {
        projectDirectory(for: projectId).appendingPathComponent("references", isDirectory: true)
    }

    public func masksDirectory(for projectId: UUID) -> URL {
        projectDirectory(for: projectId).appendingPathComponent("masks", isDirectory: true)
    }

    public func manifestURL(for projectId: UUID) -> URL {
        projectDirectory(for: projectId).appendingPathComponent("project.json")
    }

    public func imageURL(for record: GenerationRecord) -> URL {
        imagesDirectory(for: record.projectId).appendingPathComponent(record.imageFilename)
    }

    public func referenceURL(projectId: UUID, filename: String) -> URL {
        referencesDirectory(for: projectId).appendingPathComponent(filename)
    }

    public func maskURL(projectId: UUID, filename: String) -> URL {
        masksDirectory(for: projectId).appendingPathComponent(filename)
    }

    public func ensureDirectories(for projectId: UUID) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: imagesDirectory(for: projectId), withIntermediateDirectories: true)
        try fm.createDirectory(at: referencesDirectory(for: projectId), withIntermediateDirectories: true)
        try fm.createDirectory(at: masksDirectory(for: projectId), withIntermediateDirectories: true)
    }

    public func loadAllProjects() throws -> [Project] {
        let fm = FileManager.default
        try fm.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        let dirs = try fm.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: [.isDirectoryKey])
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var projects: [Project] = []
        for dir in dirs {
            let manifest = dir.appendingPathComponent("project.json")
            guard fm.fileExists(atPath: manifest.path) else { continue }
            if let data = try? Data(contentsOf: manifest),
               let project = try? decoder.decode(Project.self, from: data) {
                projects.append(project)
            }
        }
        return projects.sorted { $0.updatedAt > $1.updatedAt }
    }

    public func save(_ project: Project) throws {
        try ensureDirectories(for: project.id)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(project)
        try data.write(to: manifestURL(for: project.id), options: .atomic)
    }

    public func deleteProject(id: UUID) throws {
        let dir = projectDirectory(for: id)
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
    }

    /// Saves a generated PNG image WITH the immutable GenerationRecipe embedded inside PNG tEXt chunks!
    public func saveGeneratedImage(
        pngData: Data,
        recipe: GenerationRecipe,
        projectId: UUID,
        recordId: UUID
    ) throws -> String {
        try ensureDirectories(for: projectId)
        let filename = "\(recordId.uuidString).png"
        let dest = imagesDirectory(for: projectId).appendingPathComponent(filename)
        let enrichedData = (try? PNGMetadataCodec.embed(recipe: recipe, into: pngData)) ?? pngData
        try enrichedData.write(to: dest, options: .atomic)
        return filename
    }

    /// Copies or writes a reference/moodboard image into the project's references folder.
    /// Transcodes non-PNG image inputs (JPEG, TIFF, etc.) to genuine PNG so `.png` files always contain valid PNG data.
    public func storeReferenceImage(
        data: Data,
        suggestedLabel: String,
        role: ReferenceImageRef.ReferenceRole,
        projectId: UUID
    ) throws -> ReferenceImageRef {
        try ensureDirectories(for: projectId)
        let id = UUID()
        let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        let isAlreadyPNG = data.count >= 8 && Array(data.prefix(8)) == pngSignature

        let finalData: Data
        let ext: String
        if isAlreadyPNG {
            finalData = data
            ext = "png"
        } else if let transcoded = Self.transcodeToPNG(data: data) {
            finalData = transcoded
            ext = "png"
        } else {
            finalData = data
            ext = Self.detectImageExtension(for: data)
        }

        let filename = "\(id.uuidString).\(ext)"
        let dest = referencesDirectory(for: projectId).appendingPathComponent(filename)
        try finalData.write(to: dest, options: .atomic)
        return ReferenceImageRef(id: id, filename: filename, label: suggestedLabel, role: role)
    }

    private static func transcodeToPNG(data: Data) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return nil
        }
        let mutable = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutable, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutable as Data
    }

    private static func detectImageExtension(for data: Data) -> String {
        let prefix = Array(data.prefix(4))
        if prefix.count >= 3 && prefix[0] == 0xFF && prefix[1] == 0xD8 && prefix[2] == 0xFF {
            return "jpg"
        }
        if prefix.count >= 4 && ((prefix[0] == 0x49 && prefix[1] == 0x49 && prefix[2] == 0x2A && prefix[3] == 0x00)
            || (prefix[0] == 0x4D && prefix[1] == 0x4D && prefix[2] == 0x00 && prefix[3] == 0x2A)) {
            return "tiff"
        }
        return "png"
    }

    /// Saves a binary mask PNG into the project's masks folder.
    public func storeMaskImage(data: Data, projectId: UUID, id: UUID = UUID()) throws -> String {
        try ensureDirectories(for: projectId)
        let filename = "mask-\(id.uuidString).png"
        let dest = masksDirectory(for: projectId).appendingPathComponent(filename)
        try data.write(to: dest, options: .atomic)
        return filename
    }

    /// Exports a full standalone PNG with embedded AtelierRecipe JSON to any user-chosen path.
    public func exportPNGWithRecipe(record: GenerationRecord, to destinationURL: URL) throws {
        let sourceData = try Data(contentsOf: imageURL(for: record))
        let enriched = try PNGMetadataCodec.embed(recipe: record.recipe, into: sourceData)
        try enriched.write(to: destinationURL, options: .atomic)
    }

    /// Exports a clean PNG with all embedded recipe / text metadata chunks stripped.
    public func exportCleanPNG(record: GenerationRecord, to destinationURL: URL) throws {
        let sourceData = try Data(contentsOf: imageURL(for: record))
        let stripped = try PNGMetadataCodec.stripTextChunks(from: sourceData)
        try stripped.write(to: destinationURL, options: .atomic)
    }

    /// Exports all thumbs-down / rejected generations across the supplied projects as newline-delimited JSON (JSONL)
    /// for systematic prompt-failure analysis.
    @discardableResult
    public func exportFailureLogJSONL(projects: [Project], to destinationURL: URL) throws -> Int {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        var lines: [String] = []
        for project in projects {
            for record in project.generations where record.annotation.isRejected {
                let entry = FailureAnalysisEntry(projectName: project.name, record: record)
                let data = try encoder.encode(entry)
                if let str = String(data: data, encoding: .utf8) {
                    lines.append(str)
                }
            }
        }
        let body = lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
        try body.write(to: destinationURL, atomically: true, encoding: .utf8)
        return lines.count
    }
}
