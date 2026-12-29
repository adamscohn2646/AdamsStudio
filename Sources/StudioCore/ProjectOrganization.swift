import Foundation

// MARK: - Project Tree & Hierarchy Organization

public struct ProjectTreeItem: Equatable, Identifiable, Sendable {
    public var id: UUID { project.id }
    public let project: Project
    public let depth: Int
    public let hasChildren: Bool
    public let directChildCount: Int
    public let descendantCount: Int
    public let totalSubtreeGenerations: Int
    public let subtreeCurrentBestCount: Int

    public init(
        project: Project,
        depth: Int,
        hasChildren: Bool,
        directChildCount: Int,
        descendantCount: Int,
        totalSubtreeGenerations: Int,
        subtreeCurrentBestCount: Int
    ) {
        self.project = project
        self.depth = depth
        self.hasChildren = hasChildren
        self.directChildCount = directChildCount
        self.descendantCount = descendantCount
        self.totalSubtreeGenerations = totalSubtreeGenerations
        self.subtreeCurrentBestCount = subtreeCurrentBestCount
    }
}

public enum ProjectHierarchy {
    /// Returns true if `projectId` can safely be moved under `newParentId` without introducing a cycle.
    public static func canReparent(
        projectId: UUID,
        to newParentId: UUID?,
        in projects: [Project]
    ) -> Bool {
        guard projects.contains(where: { $0.id == projectId }) else { return false }
        guard let target = newParentId else { return true } // Moving to top-level is always valid
        guard target != projectId else { return false }
        guard projects.contains(where: { $0.id == target }) else { return false }

        // Walk ancestors from `target` upward; if we ever hit `projectId`, reparenting would form a cycle.
        let byId = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
        var cursor: UUID? = target
        var visited = Set<UUID>()
        while let current = cursor {
            if current == projectId { return false }
            if !visited.insert(current).inserted { break }
            cursor = byId[current]?.parentProjectId
        }
        return true
    }

    /// Returns all direct children of `parentId` (`nil` for root projects), treating orphaned parent links as roots.
    public static func children(of parentId: UUID?, in projects: [Project]) -> [Project] {
        let validIds = Set(projects.map(\.id))
        let matches: [Project]
        if let pid = parentId {
            matches = projects.filter { $0.parentProjectId == pid }
        } else {
            matches = projects.filter { proj in
                guard let pid = proj.parentProjectId else { return true }
                return !validIds.contains(pid) || pid == proj.id
            }
        }
        return matches.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    /// Returns all descendant project IDs of `rootId` in depth-first order (excluding `rootId` itself).
    public static func descendantIds(of rootId: UUID, in projects: [Project]) -> [UUID] {
        var result: [UUID] = []
        var visited = Set<UUID>([rootId])

        func walk(_ parentId: UUID) {
            for child in children(of: parentId, in: projects) {
                guard visited.insert(child.id).inserted else { continue }
                result.append(child.id)
                walk(child.id)
            }
        }
        walk(rootId)
        return result
    }

    /// Returns `rootId` followed by all of its descendants in deterministic tree order.
    public static func subtreeProjects(rootedAt rootId: UUID, in projects: [Project]) -> [Project] {
        guard let root = projects.first(where: { $0.id == rootId }) else { return [] }
        let byId = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
        var list: [Project] = [root]
        for descId in descendantIds(of: rootId, in: projects) {
            if let proj = byId[descId] {
                list.append(proj)
            }
        }
        return list
    }

    /// Returns all projects ordered in tree order (roots followed by their nested subtrees).
    public static func allProjectsInTreeOrder(_ projects: [Project]) -> [Project] {
        flattenedTree(projects: projects, collapsedIds: []).map(\.project)
    }

    /// Returns ancestor-to-self breadcrumb chain for a project (e.g., `["Intrastellar Images", "Medical Bay"]`).
    public static func breadcrumbProjects(for projectId: UUID, in projects: [Project]) -> [Project] {
        let byId = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
        var chain: [Project] = []
        var cursor: UUID? = projectId
        var visited = Set<UUID>()
        while let current = cursor, let proj = byId[current] {
            guard visited.insert(current).inserted else { break }
            chain.append(proj)
            cursor = proj.parentProjectId
        }
        return chain.reversed()
    }

    public static func breadcrumbString(for projectId: UUID, in projects: [Project], separator: String = " › ") -> String {
        breadcrumbProjects(for: projectId, in: projects).map(\.name).joined(separator: separator)
    }

    /// Flattens the project hierarchy into display rows with depth and subtree rollup counts.
    public static func flattenedTree(
        projects: [Project],
        collapsedIds: Set<UUID> = []
    ) -> [ProjectTreeItem] {
        var items: [ProjectTreeItem] = []
        var reached = Set<UUID>()

        // Precompute subtree rollups safely.
        func subtreeStats(for projectId: UUID) -> (descendants: Int, totalGens: Int, bestCount: Int) {
            let sub = subtreeProjects(rootedAt: projectId, in: projects)
            let totalGens = sub.reduce(0) { $0 + $1.generations.count }
            let bestCount = sub.filter { $0.currentBestGeneration != nil }.count
            return (max(0, sub.count - 1), totalGens, bestCount)
        }

        func markSubtreeReached(_ projectId: UUID) {
            for descId in descendantIds(of: projectId, in: projects) {
                reached.insert(descId)
            }
        }

        func visit(_ project: Project, depth: Int) {
            guard reached.insert(project.id).inserted else { return }
            let directChildren = children(of: project.id, in: projects).filter { !reached.contains($0.id) }
            let stats = subtreeStats(for: project.id)
            items.append(ProjectTreeItem(
                project: project,
                depth: depth,
                hasChildren: !directChildren.isEmpty,
                directChildCount: directChildren.count,
                descendantCount: stats.descendants,
                totalSubtreeGenerations: stats.totalGens,
                subtreeCurrentBestCount: stats.bestCount
            ))
            if collapsedIds.contains(project.id) {
                // Intentionally hidden while collapsed — mark descendants reached so the cycle safety net does not resurface them.
                markSubtreeReached(project.id)
            } else {
                for child in directChildren {
                    visit(child, depth: depth + 1)
                }
            }
        }

        let roots = children(of: nil, in: projects)
        for root in roots {
            visit(root, depth: 0)
        }

        // Cycle safety net: if malformed data created a closed parent cycle with no root, still surface those projects.
        for proj in projects where !reached.contains(proj.id) {
            visit(proj, depth: 0)
        }

        return items
    }

    /// Walks `parentGenerationId` backward from `generationId` to collect the exact ancestral lineage chain
    /// (including `generationId` itself) for focused branching / Craft Card isolation.
    public static func lineageGenerationIds(
        for generationId: UUID,
        in project: Project
    ) -> Set<UUID> {
        let byId = Dictionary(uniqueKeysWithValues: project.generations.map { ($0.id, $0) })
        var lineage = Set<UUID>()
        var cursor: UUID? = generationId
        while let current = cursor, let rec = byId[current] {
            guard lineage.insert(current).inserted else { break }
            cursor = rec.parentGenerationId
        }
        return lineage
    }

    /// Selects generations chronologically at or after `anchorId` (inclusive).
    public static func generationIdsFromPointOnward(
        anchorId: UUID,
        in project: Project
    ) -> Set<UUID> {
        let chronological = chronologicalGenerations(in: project)
        guard let anchorIdx = chronological.firstIndex(where: { $0.id == anchorId }) else {
            return []
        }
        return Set(chronological[anchorIdx...].map(\.id))
    }

    /// Selects generations chronologically up to and including `anchorId`.
    public static func generationIdsUpToPoint(
        anchorId: UUID,
        in project: Project
    ) -> Set<UUID> {
        let chronological = chronologicalGenerations(in: project)
        guard let anchorIdx = chronological.firstIndex(where: { $0.id == anchorId }) else {
            return []
        }
        return Set(chronological[...anchorIdx].map(\.id))
    }

    /// Returns generations ordered chronologically oldest-first (img00001 -> latest).
    public static func chronologicalGenerations(in project: Project) -> [GenerationRecord] {
        project.generations.sorted { lhs, rhs in
            let lSeq = lhs.sequenceNumber ?? Int.max
            let rSeq = rhs.sequenceNumber ?? Int.max
            if lSeq != rSeq { return lSeq < rSeq }
            return lhs.createdAt < rhs.createdAt
        }
    }

    /// Produces a safe filesystem component for filenames and folder names.
    public static func sanitizeFilenameComponent(_ raw: String, fallback: String = "Project") -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\\0*?\"<>|")
        let replaced = raw
            .components(separatedBy: forbidden)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return replaced.isEmpty ? fallback : replaced
    }
}

// MARK: - Project Splitting / Forking Models

public enum ProjectSplitMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case copy = "Copy / Fork (Keep Original)"
    case move = "Move (Clean Up Original)"

    public var id: String { rawValue }
}

public enum ProjectSplitError: LocalizedError, Sendable {
    case noGenerationsSelected
    case invalidNewProjectName

    public var errorDescription: String? {
        switch self {
        case .noGenerationsSelected:
            return "Select at least one image to split or fork into the new project."
        case .invalidNewProjectName:
            return "Enter a name for the new project."
        }
    }
}

public struct ProjectSplitResult: Equatable, Sendable {
    public let updatedSource: Project
    public let newProject: Project
    public let transferredGenerationCount: Int
    public let copiedReferenceCount: Int
    public let copiedMaskCount: Int

    public init(
        updatedSource: Project,
        newProject: Project,
        transferredGenerationCount: Int,
        copiedReferenceCount: Int,
        copiedMaskCount: Int
    ) {
        self.updatedSource = updatedSource
        self.newProject = newProject
        self.transferredGenerationCount = transferredGenerationCount
        self.copiedReferenceCount = copiedReferenceCount
        self.copiedMaskCount = copiedMaskCount
    }
}

// MARK: - Current Best Batch Export Models

public enum CurrentBestExportFormat: String, Codable, CaseIterable, Sendable, Identifiable {
    case pngWithRecipe = "PNG with Embedded Recipe"
    case cleanPNG = "Clean PNG (No Metadata)"

    public var id: String { rawValue }
}

public struct CurrentBestExportItem: Equatable, Identifiable, Sendable {
    public var id: UUID { project.id }
    public let project: Project
    public let breadcrumb: [String]
    public let record: GenerationRecord

    public init(project: Project, breadcrumb: [String], record: GenerationRecord) {
        self.project = project
        self.breadcrumb = breadcrumb
        self.record = record
    }
}

public struct CurrentBestExportEntry: Equatable, Identifiable, Sendable {
    public var id: UUID { projectId }
    public let projectId: UUID
    public let projectName: String
    public let breadcrumb: [String]
    public let record: GenerationRecord
    public let destinationURL: URL

    public init(
        projectId: UUID,
        projectName: String,
        breadcrumb: [String],
        record: GenerationRecord,
        destinationURL: URL
    ) {
        self.projectId = projectId
        self.projectName = projectName
        self.breadcrumb = breadcrumb
        self.record = record
        self.destinationURL = destinationURL
    }
}

public struct CurrentBestExportResult: Equatable, Sendable {
    public let entries: [CurrentBestExportEntry]
    public let skippedProjectCount: Int

    public init(entries: [CurrentBestExportEntry], skippedProjectCount: Int) {
        self.entries = entries
        self.skippedProjectCount = skippedProjectCount
    }
}

// MARK: - ProjectStore Split/Fork & Current Best Export Operations

extension ProjectStore {
    /// Splits or forks a chosen subset of generations from `source` into a brand-new standalone `Project`.
    /// - In `.copy` mode: `source` stays completely untouched; images, referenced assets, and masks are copied.
    /// - In `.move` mode: saves the new project FIRST, then removes the moved generations and their PNGs from
    ///   `source` while repairing `selectedGenerationId`, `baselineGenerationId`, `currentBestGenerationId`,
    ///   `craftAnalysis.heroGenerationId`, `editSession`, and `layoutDocument` pointers cleanly.
    public func splitProject(
        source: Project,
        generationIds: Set<UUID>,
        newName: String,
        parentProjectId: UUID?,
        mode: ProjectSplitMode,
        renumberSequentially: Bool = false
    ) throws -> ProjectSplitResult {
        let trimmedName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw ProjectSplitError.invalidNewProjectName
        }

        let selectedRecords = source.generations.filter { generationIds.contains($0.id) }
        guard !selectedRecords.isEmpty else {
            throw ProjectSplitError.noGenerationsSelected
        }

        let fm = FileManager.default
        let newProjectId = UUID()
        try ensureDirectories(for: newProjectId)

        // Optional chronological renumbering map (img00001..img0000N)
        var renumberedMap: [UUID: Int] = [:]
        if renumberSequentially {
            let chronological = selectedRecords.sorted { lhs, rhs in
                let lSeq = lhs.sequenceNumber ?? Int.max
                let rSeq = rhs.sequenceNumber ?? Int.max
                if lSeq != rSeq { return lSeq < rSeq }
                return lhs.createdAt < rhs.createdAt
            }
            for (idx, rec) in chronological.enumerated() {
                renumberedMap[rec.id] = idx + 1
            }
        }

        var copiedRefFilenames = Set<String>()
        var copiedMaskFilenames = Set<String>()
        var newGenerations: [GenerationRecord] = []

        for rec in selectedRecords {
            // 1. Copy generation PNG
            let srcImage = imageURL(for: rec)
            let dstImage = imagesDirectory(for: newProjectId).appendingPathComponent(rec.imageFilename)
            if fm.fileExists(atPath: srcImage.path) {
                if fm.fileExists(atPath: dstImage.path) {
                    try fm.removeItem(at: dstImage)
                }
                try fm.copyItem(at: srcImage, to: dstImage)
            }

            // 2. Copy any reference images used in this generation's recipe
            for ref in rec.recipe.referenceImages {
                guard !copiedRefFilenames.contains(ref.filename) else { continue }
                let srcRef = referenceURL(projectId: source.id, filename: ref.filename)
                let dstRef = referenceURL(projectId: newProjectId, filename: ref.filename)
                if fm.fileExists(atPath: srcRef.path) {
                    if !fm.fileExists(atPath: dstRef.path) {
                        try fm.copyItem(at: srcRef, to: dstRef)
                    }
                    copiedRefFilenames.insert(ref.filename)
                }
            }

            // 3. Copy any mask PNG associated with this generation
            if let maskFn = rec.maskFilename, !maskFn.isEmpty, !copiedMaskFilenames.contains(maskFn) {
                let srcMask = maskURL(projectId: source.id, filename: maskFn)
                let dstMask = maskURL(projectId: newProjectId, filename: maskFn)
                if fm.fileExists(atPath: srcMask.path) {
                    if !fm.fileExists(atPath: dstMask.path) {
                        try fm.copyItem(at: srcMask, to: dstMask)
                    }
                    copiedMaskFilenames.insert(maskFn)
                }
            }

            let preservedParentId: UUID? = {
                guard let pid = rec.parentGenerationId, generationIds.contains(pid) else { return nil }
                return pid
            }()

            let seq = renumberSequentially ? renumberedMap[rec.id] : rec.sequenceNumber
            let transferred = GenerationRecord(
                id: rec.id,
                projectId: newProjectId,
                createdAt: rec.createdAt,
                recipe: rec.recipe,
                imageFilename: rec.imageFilename,
                durationSeconds: rec.durationSeconds,
                parentGenerationId: preservedParentId,
                maskFilename: rec.maskFilename,
                sequenceNumber: seq,
                annotation: rec.annotation,
                interrogations: rec.interrogations,
                verificationReports: rec.verificationReports
            )
            newGenerations.append(transferred)
        }

        // Determine newest & oldest transferred generation for clean draft initialization
        let chronologicalNew = newGenerations.sorted { lhs, rhs in
            let lSeq = lhs.sequenceNumber ?? Int.max
            let rSeq = rhs.sequenceNumber ?? Int.max
            if lSeq != rSeq { return lSeq < rSeq }
            return lhs.createdAt < rhs.createdAt
        }
        let newestNew = chronologicalNew.last ?? newGenerations.first
        let oldestNew = chronologicalNew.first ?? newGenerations.first

        // Carry over layout document while stripping placed image pointers not in the new project
        var newLayout = source.draft.layoutDocument
        for i in newLayout.regions.indices {
            if let placed = newLayout.regions[i].placedGenerationId, !generationIds.contains(placed) {
                newLayout.regions[i].placedGenerationId = nil
            }
        }

        // Seed the new project's draft recipe from the newest transferred generation so the user can
        // keep iterating immediately. Strip any reference files that were not copied into the new project.
        var initialRecipe = newestNew?.recipe ?? source.draft.recipe
        initialRecipe.referenceImages = initialRecipe.referenceImages.filter { ref in
            copiedRefFilenames.contains(ref.filename)
                || fm.fileExists(atPath: referenceURL(projectId: newProjectId, filename: ref.filename).path)
        }

        let newBestId: UUID? = {
            if let best = source.currentBestGenerationId, generationIds.contains(best) {
                return best
            }
            return nil
        }()

        let newCraft = CraftAnalysisDocument(heroGenerationId: newBestId)
        let newDraft = ProjectDraftState(
            recipe: initialRecipe,
            seedLocked: false,
            selectedGenerationId: newestNew?.id,
            baselineGenerationId: oldestNew?.id,
            comparisonGenerationId: nil,
            promptHistory: source.draft.promptHistory,
            specDocument: source.draft.specDocument,
            poseDocument: source.draft.poseDocument,
            layoutDocument: newLayout,
            editSession: ImageEditSession(),
            craftAnalysis: newCraft
        )

        let maxSeq = newGenerations.compactMap(\.sequenceNumber).max() ?? newGenerations.count
        let now = Date()
        let newProject = Project(
            id: newProjectId,
            name: trimmedName,
            parentProjectId: parentProjectId,
            currentBestGenerationId: newBestId,
            createdAt: now,
            updatedAt: now,
            notes: source.notes,
            draft: newDraft,
            generations: newGenerations,
            nextSequenceNumber: max(1, maxSeq + 1)
        )

        // Crash safety: always persist the new project FIRST before modifying/deleting anything in source!
        try save(newProject)

        var updatedSource = source
        if mode == .move {
            updatedSource.generations.removeAll { generationIds.contains($0.id) }
            updatedSource.updatedAt = now

            if let best = updatedSource.currentBestGenerationId, generationIds.contains(best) {
                updatedSource.currentBestGenerationId = nil
            }
            if let sel = updatedSource.draft.selectedGenerationId, generationIds.contains(sel) {
                updatedSource.draft.selectedGenerationId = updatedSource.generations.first?.id
            }
            if let base = updatedSource.draft.baselineGenerationId, generationIds.contains(base) {
                updatedSource.draft.baselineGenerationId = updatedSource.generations.first?.id
            }
            if let cmp = updatedSource.draft.comparisonGenerationId, generationIds.contains(cmp) {
                updatedSource.draft.comparisonGenerationId = nil
            }
            if let hero = updatedSource.draft.craftAnalysis.heroGenerationId, generationIds.contains(hero) {
                updatedSource.draft.craftAnalysis.heroGenerationId = updatedSource.currentBestGenerationId
            }
            updatedSource.draft.editSession.resultGenerationIds.removeAll { generationIds.contains($0) }
            if let selEdit = updatedSource.draft.editSession.selectedResultGenerationId, generationIds.contains(selEdit) {
                updatedSource.draft.editSession.selectedResultGenerationId = updatedSource.draft.editSession.resultGenerationIds.first
            }
            if let srcEdit = updatedSource.draft.editSession.sourceGenerationId, generationIds.contains(srcEdit) {
                updatedSource.draft.editSession.sourceGenerationId = nil
            }
            for i in updatedSource.draft.layoutDocument.regions.indices {
                if let placed = updatedSource.draft.layoutDocument.regions[i].placedGenerationId, generationIds.contains(placed) {
                    updatedSource.draft.layoutDocument.regions[i].placedGenerationId = nil
                }
            }

            try save(updatedSource)

            // Remove moved image PNGs from source images/ directory after both manifests are safely written.
            for rec in selectedRecords {
                let srcImg = imageURL(for: rec)
                if fm.fileExists(atPath: srcImg.path) {
                    try? fm.removeItem(at: srcImg)
                }
            }
        }

        return ProjectSplitResult(
            updatedSource: updatedSource,
            newProject: newProject,
            transferredGenerationCount: newGenerations.count,
            copiedReferenceCount: copiedRefFilenames.count,
            copiedMaskCount: copiedMaskFilenames.count
        )
    }

    /// Collects every "Current Best" image in the scope of `rootProjectId` (or across all projects when `nil`).
    public func collectCurrentBestItems(
        rootedAt rootProjectId: UUID?,
        in projects: [Project],
        includeSubprojects: Bool = true
    ) -> (items: [CurrentBestExportItem], inspectedProjectCount: Int) {
        let scopeProjects: [Project]
        if let rootId = rootProjectId {
            if includeSubprojects {
                scopeProjects = ProjectHierarchy.subtreeProjects(rootedAt: rootId, in: projects)
            } else if let root = projects.first(where: { $0.id == rootId }) {
                scopeProjects = [root]
            } else {
                scopeProjects = []
            }
        } else {
            scopeProjects = ProjectHierarchy.allProjectsInTreeOrder(projects)
        }

        var items: [CurrentBestExportItem] = []
        for proj in scopeProjects {
            guard let best = proj.currentBestGeneration else { continue }
            let crumb = ProjectHierarchy.breadcrumbProjects(for: proj.id, in: projects).map(\.name)
            items.append(CurrentBestExportItem(project: proj, breadcrumb: crumb, record: best))
        }
        return (items, scopeProjects.count)
    }

    /// Computes clean, collision-free destination URLs for a list of Current Best items.
    public static func plannedCurrentBestDestinationURLs(
        items: [CurrentBestExportItem],
        rootProjectId: UUID?,
        in projects: [Project],
        directoryURL: URL,
        organizeIntoSubfolders: Bool
    ) -> [UUID: URL] {
        let rootBreadcrumbCount: Int = {
            guard let rootId = rootProjectId else { return 0 }
            let rootCrumb = ProjectHierarchy.breadcrumbProjects(for: rootId, in: projects)
            // Keep root project name out of nested subfolders when exporting directly into a chosen folder
            return max(0, rootCrumb.count)
        }()

        var usedPaths = Set<String>()
        var mapping: [UUID: URL] = [:]

        for item in items {
            let safeProject = ProjectHierarchy.sanitizeFilenameComponent(item.project.name)
            let code = item.record.sequenceCode
            let titleTrimmed = item.record.annotation.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let titleSuffix = titleTrimmed.isEmpty
                ? ""
                : " - \(ProjectHierarchy.sanitizeFilenameComponent(titleTrimmed, fallback: ""))"

            let parentFolderURL: URL
            if organizeIntoSubfolders {
                // Mirror relative subproject folder hierarchy under directoryURL
                let relativeSegments: [String]
                if rootBreadcrumbCount > 0 && item.breadcrumb.count > rootBreadcrumbCount {
                    relativeSegments = Array(item.breadcrumb.dropFirst(rootBreadcrumbCount).dropLast())
                } else if rootBreadcrumbCount == 0 && item.breadcrumb.count > 1 {
                    relativeSegments = Array(item.breadcrumb.dropLast())
                } else {
                    relativeSegments = []
                }
                var folder = directoryURL
                for seg in relativeSegments {
                    folder = folder.appendingPathComponent(
                        ProjectHierarchy.sanitizeFilenameComponent(seg),
                        isDirectory: true
                    )
                }
                parentFolderURL = folder
            } else {
                parentFolderURL = directoryURL
            }

            let baseStem = "\(safeProject) - \(code)\(titleSuffix)"
            var candidate = parentFolderURL.appendingPathComponent("\(baseStem).png")
            var suffix = 2
            while usedPaths.contains(candidate.path.lowercased()) {
                candidate = parentFolderURL.appendingPathComponent("\(baseStem) (\(suffix)).png")
                suffix += 1
            }
            usedPaths.insert(candidate.path.lowercased())
            mapping[item.project.id] = candidate
        }
        return mapping
    }

    /// Exports every Current Best image in the specified project (and optionally all its nested subprojects)
    /// into `directoryURL` as PNG with embedded recipe or Clean PNG (no metadata).
    @discardableResult
    public func exportCurrentBestImages(
        rootedAt rootProjectId: UUID?,
        in projects: [Project],
        to directoryURL: URL,
        includeSubprojects: Bool = true,
        format: CurrentBestExportFormat = .pngWithRecipe,
        organizeIntoSubfolders: Bool = false
    ) throws -> CurrentBestExportResult {
        let collected = collectCurrentBestItems(
            rootedAt: rootProjectId,
            in: projects,
            includeSubprojects: includeSubprojects
        )
        let fm = FileManager.default
        try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        let planned = Self.plannedCurrentBestDestinationURLs(
            items: collected.items,
            rootProjectId: rootProjectId,
            in: projects,
            directoryURL: directoryURL,
            organizeIntoSubfolders: organizeIntoSubfolders
        )

        var entries: [CurrentBestExportEntry] = []
        for item in collected.items {
            guard let destURL = planned[item.project.id] else { continue }
            try fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            switch format {
            case .pngWithRecipe:
                try exportPNGWithRecipe(record: item.record, to: destURL)
            case .cleanPNG:
                try exportCleanPNG(record: item.record, to: destURL)
            }
            entries.append(CurrentBestExportEntry(
                projectId: item.project.id,
                projectName: item.project.name,
                breadcrumb: item.breadcrumb,
                record: item.record,
                destinationURL: destURL
            ))
        }

        let skipped = max(0, collected.inspectedProjectCount - entries.count)
        return CurrentBestExportResult(entries: entries, skippedProjectCount: skipped)
    }
}
