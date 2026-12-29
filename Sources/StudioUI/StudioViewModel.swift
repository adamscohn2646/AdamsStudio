import AppKit
import Foundation
import Observation
import StudioCore
import StudioEngine
import StudioExtensions
import UniformTypeIdentifiers

public enum CenterWorkspaceMode: String, CaseIterable, Identifiable {
    case canvas = "Canvas"
    case edit = "Edit"
    case compare = "Compare"
    case matrix = "Batch Matrix"

    public var id: String { rawValue }
    public var systemImage: String {
        switch self {
        case .canvas: return "photo.artframe"
        case .edit: return "pencil.and.outline"
        case .compare: return "rectangle.split.2x1"
        case .matrix: return "square.grid.3x3"
        }
    }
}

public enum EditStageDisplayMode: String, CaseIterable, Identifiable {
    case sideBySide = "Side-by-Side"
    case splitWipe = "Split Wipe"

    public var id: String { rawValue }
}

public enum StudioImagePickerPurpose: Equatable {
    case referenceTray
    case editSource
    case editDonor
}

public struct ProjectSplitSheetContext: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let sourceProjectId: UUID
    public let anchorGenerationId: UUID?

    public init(id: UUID = UUID(), sourceProjectId: UUID, anchorGenerationId: UUID? = nil) {
        self.id = id
        self.sourceProjectId = sourceProjectId
        self.anchorGenerationId = anchorGenerationId
    }
}

public enum InspectorTab: String, CaseIterable, Identifiable {
    case generate = "Generate"
    case inspect = "Inspect"
    case specVerify = "Spec"
    case poseStudio = "Pose"
    case layoutStudio = "Layout"

    public var id: String { rawValue }
    public var systemImage: String {
        switch self {
        case .generate: return "slider.horizontal.3"
        case .inspect: return "doc.text.magnifyingglass"
        case .specVerify: return "checklist.checked"
        case .poseStudio: return "figure.walk"
        case .layoutStudio: return "square.grid.2x2"
        }
    }
}

public enum GalleryFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case clean = "Hide 👎"
    case favorites = "Fav"
    case rated = "Rated"
    case rejected = "👎"

    public var id: String { rawValue }
}

@MainActor
@Observable
public final class StudioViewModel {
    // Core stores & services
    public let projectStore: ProjectStore
    public let backend: SwitchableGenerationBackend
    public let interrogationService: InterrogationService
    public let specVerificationService: SpecVerificationService
    public var extensionRegistry: ExtensionRegistry

    // Persistent data
    public var settings: AppSettings
    public var modelCatalog: LocalModelCatalog
    public var cachedVLMModels: [String] = []
    public var projects: [Project] = []
    public var activeProjectId: UUID?
    public var backendHealth: BackendHealthStatus?

    // UI navigation state
    public var centerMode: CenterWorkspaceMode = .canvas
    public var editDisplayMode: EditStageDisplayMode = .sideBySide
    public var inspectorTab: InspectorTab = .generate
    public var gallerySearchText: String = ""
    public var galleryFilter: GalleryFilter = .all
    public var showSettingsSheet: Bool = false
    public var showImportRecipeSheet: Bool = false
    public var showStudioImagePickerSheet: Bool = false
    public var showCraftReportSheet: Bool = false
    public var splitSheetContext: ProjectSplitSheetContext? = nil
    public var showExportBestSheet: Bool = false
    public var exportBestSheetRootProjectId: UUID? = nil
    public var collapsedProjectIds: Set<UUID> = []
    public var isAnalyzingCraftElements: Bool = false
    public var studioImagePickerPurpose: StudioImagePickerPurpose = .referenceTray
    public var statusBannerMessage: String?
    public var lastErrorMessage: String?

    // Generation execution state
    public var isGenerating: Bool = false
    public var currentProgress: GenerationProgress?
    public var livePreviewImage: NSImage?
    public var activeJobId: UUID?
    public var batchQueueRemaining: Int = 0
    private var generationTask: Task<Void, Never>?
    private var activeGeneratingProjectId: UUID?
    private var debouncedSaveTasks: [UUID: Task<Void, Never>] = [:]
    private var statusAutoDismissTask: Task<Void, Never>?

    // Interrogation state
    public var isInterrogating: Bool = false
    public var selectedInterrogationPresetId: String = InterrogationPreset.defaults[0].id
    public var customInterrogationPrompt: String = InterrogationPreset.defaults[0].prompt

    // Spec & Verification extension state
    public var isVerifyingSpec: Bool = false
    public var isExtractingSpec: Bool = false
    public var specNaturalLanguageInput: String = ""

    // Pose Studio extension state
    public var poseRenderStyle: PoseRenderStyle = .openPoseSkeleton
    public var poseOverlayOnSelectedImage: Bool = false

    // Layout Studio extension state
    public var isPolishingLayout: Bool = false

    // Batch Matrix UI state
    public var matrixSweepKind: MatrixSweepKind = .attribute
    public var matrixSeedCount: Int = 4
    public var matrixSweepAttribute: SweepableAttribute = .steps
    public var matrixAttrMinText: String = "4"
    public var matrixAttrMaxText: String = "16"
    public var matrixAttrStepText: String = "4"
    public var matrixSelectedSamplers: [SamplerOption] = [.dpmpp2mAys, .ddimTrailing, .eulerATrailing]
    public var matrixSelectedModelFiles: [String] = []
    public var matrixPreserveDraftDimensionsForModels: Bool = true
    public var matrixPlaceholderToken: String = "{{variant}}"
    public var matrixVariantValues: String = "John Berkey\nChris Foss\nLarry Elmore"
    public var selectedSweepRunId: UUID? = nil
    public var renderedFilmstripRunIds: Set<UUID> = []

    public init(
        projectStore: ProjectStore = ProjectStore(),
        settings: AppSettings = AppSettings.load()
    ) {
        self.projectStore = projectStore
        self.settings = settings
        self.modelCatalog = LocalModelCatalog.scan(directory: URL(fileURLWithPath: settings.modelsDirectoryPath))
        self.cachedVLMModels = AppSettings.discoverCachedVLMModels()
        self.backend = SwitchableGenerationBackend(settings: settings)
        self.interrogationService = InterrogationService()
        self.specVerificationService = SpecVerificationService(interrogationService: interrogationService)
        self.extensionRegistry = ExtensionRegistry()
        self.matrixSelectedModelFiles = MatrixSweepBuilder.defaultSelectedModelFiles(from: self.modelCatalog.models)

        if let savedCollapsed = UserDefaults.standard.stringArray(forKey: "AtelierCollapsedProjectIds") {
            self.collapsedProjectIds = Set(savedCollapsed.compactMap(UUID.init(uuidString:)))
        }

        loadProjects()
        Task {
            await refreshHealthAndServices()
        }
    }

    // MARK: - Active Project & Selection Accessors

    public var activeProjectIndex: Int? {
        guard let id = activeProjectId else { return nil }
        return projects.firstIndex(where: { $0.id == id })
    }

    public var activeProject: Project? {
        guard let idx = activeProjectIndex else { return nil }
        return projects[idx]
    }

    public var selectedGeneration: GenerationRecord? {
        guard let proj = activeProject, let selId = proj.draft.selectedGenerationId else { return nil }
        return proj.generations.first(where: { $0.id == selId })
    }

    public var currentBestGeneration: GenerationRecord? {
        activeProject?.currentBestGeneration
    }

    public var flattenedProjectTree: [ProjectTreeItem] {
        ProjectHierarchy.flattenedTree(projects: projects, collapsedIds: collapsedProjectIds)
    }

    public func projectBreadcrumb(for projectId: UUID, separator: String = " › ") -> String {
        ProjectHierarchy.breadcrumbString(for: projectId, in: projects, separator: separator)
    }

    public func canReparentProject(_ projectId: UUID, to parentId: UUID?) -> Bool {
        ProjectHierarchy.canReparent(projectId: projectId, to: parentId, in: projects)
    }

    public func validParentTargets(for projectId: UUID) -> [ProjectTreeItem] {
        ProjectHierarchy.flattenedTree(projects: projects, collapsedIds: []).filter { item in
            ProjectHierarchy.canReparent(projectId: projectId, to: item.project.id, in: projects)
        }
    }

    public func toggleProjectCollapsed(_ projectId: UUID) {
        if collapsedProjectIds.contains(projectId) {
            collapsedProjectIds.remove(projectId)
        } else {
            collapsedProjectIds.insert(projectId)
        }
        persistCollapsedProjects()
    }

    public func expandAncestors(of projectId: UUID) {
        let ancestors = ProjectHierarchy.breadcrumbProjects(for: projectId, in: projects).dropLast()
        var changed = false
        for anc in ancestors {
            if collapsedProjectIds.remove(anc.id) != nil {
                changed = true
            }
        }
        if changed {
            persistCollapsedProjects()
        }
    }

    private func persistCollapsedProjects() {
        UserDefaults.standard.set(collapsedProjectIds.map(\.uuidString), forKey: "AtelierCollapsedProjectIds")
    }

    public var baselineGeneration: GenerationRecord? {
        guard let proj = activeProject, let baseId = proj.draft.baselineGenerationId else { return nil }
        return proj.generations.first(where: { $0.id == baseId })
    }

    public var comparisonGeneration: GenerationRecord? {
        guard let proj = activeProject, let cmpId = proj.draft.comparisonGenerationId else {
            return selectedGeneration
        }
        return proj.generations.first(where: { $0.id == cmpId }) ?? selectedGeneration
    }

    public var preferredKontextModel: ModelDescriptor? {
        modelCatalog.models.first(where: { $0.file.lowercased().contains("qwen_image_2.1_turbo") })
            ?? modelCatalog.models.first(where: { $0.supportsReferenceEditing })
    }

    public var editSourceImageURL: URL? {
        guard let proj = activeProject,
              let filename = proj.draft.editSession.sourceFilename,
              !filename.isEmpty else { return nil }
        return projectStore.referenceURL(projectId: proj.id, filename: filename)
    }

    public var editResultGenerations: [GenerationRecord] {
        guard let proj = activeProject else { return [] }
        let byId = Dictionary(uniqueKeysWithValues: proj.generations.map { ($0.id, $0) })
        return proj.draft.editSession.resultGenerationIds.compactMap { byId[$0] }
    }

    public var selectedEditResultGeneration: GenerationRecord? {
        guard let proj = activeProject else { return nil }
        let session = proj.draft.editSession
        if let selId = session.selectedResultGenerationId,
           let rec = proj.generations.first(where: { $0.id == selId }) {
            return rec
        }
        if let firstId = session.resultGenerationIds.first,
           let rec = proj.generations.first(where: { $0.id == firstId }) {
            return rec
        }
        return nil
    }

    public var filteredGenerations: [GenerationRecord] {
        guard let proj = activeProject else { return [] }
        let query = gallerySearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return proj.generations.filter { rec in
            switch galleryFilter {
            case .all: break
            case .clean: if rec.annotation.isRejected { return false }
            case .favorites: if !rec.annotation.isFavorite { return false }
            case .rated: if rec.annotation.rating == 0 { return false }
            case .rejected: if !rec.annotation.isRejected { return false }
            }
            if query.isEmpty { return true }
            if rec.sequenceCode.lowercased().contains(query) { return true }
            if let seq = rec.sequenceNumber, String(seq) == query { return true }
            if rec.annotation.title.lowercased().contains(query) { return true }
            if rec.annotation.notes.lowercased().contains(query) { return true }
            if rec.annotation.rejectionReason.lowercased().contains(query) { return true }
            if rec.annotation.rejectionTags.contains(where: { $0.lowercased().contains(query) }) { return true }
            if rec.recipe.prompt.lowercased().contains(query) { return true }
            if rec.recipe.modelFile.lowercased().contains(query) { return true }
            if String(rec.recipe.seed).contains(query) { return true }
            if rec.annotation.tags.contains(where: { $0.lowercased().contains(query) }) { return true }
            return false
        }
    }

    // MARK: - Project Lifecycle & Instant Switching

    public func loadProjects() {
        do {
            projects = try projectStore.loadAllProjects()
        } catch {
            lastErrorMessage = "Failed to load projects: \(error.localizedDescription)"
            projects = []
        }

        if projects.isEmpty {
            let initial = makeDefaultProject(name: "First Studio Project")
            projects = [initial]
            activeProjectId = initial.id
            try? projectStore.save(initial)
        } else if activeProjectId == nil || !projects.contains(where: { $0.id == activeProjectId }) {
            activeProjectId = projects.first?.id
        }
    }

    public func makeDefaultProject(name: String) -> Project {
        var recipe = GenerationRecipe(seed: SeedGenerator.resolve(locked: false, currentSeed: 0))
        if let preferredModel = modelCatalog.models.first {
            let profile = settings.customModelProfiles[preferredModel.file]
                ?? LocalModelCatalog.recommendedProfile(for: preferredModel, availableLoRAs: modelCatalog.loras)
            profile.apply(to: &recipe, modelDisplayName: preferredModel.name)
        }
        let draft = ProjectDraftState(
            recipe: recipe,
            seedLocked: false,
            specDocument: SpecVerificationService.starterTemplate(),
            poseDocument: PoseEngine.presets.first?.document ?? PoseDocument(),
            layoutDocument: LayoutEngine.templates.first?.document ?? LayoutDocument()
        )
        return Project(name: name, draft: draft)
    }

    public func createProject(name: String, parentProjectId: UUID? = nil) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? "Project \(projects.count + 1)" : trimmed
        saveActiveProject()
        var project = makeDefaultProject(name: finalName)
        if let pid = parentProjectId, projects.contains(where: { $0.id == pid }) {
            project.parentProjectId = pid
            collapsedProjectIds.remove(pid)
            persistCollapsedProjects()
        }
        projects.insert(project, at: 0)
        activeProjectId = project.id
        try? projectStore.save(project)
        if let pid = project.parentProjectId, let parent = projects.first(where: { $0.id == pid }) {
            showStatus("Created subproject \"\(finalName)\" inside \"\(parent.name)\"")
        } else {
            showStatus("Created project \"\(finalName)\"")
        }
    }

    @discardableResult
    public func reparentProject(id: UUID, toParent parentId: UUID?) -> Bool {
        guard let idx = projects.firstIndex(where: { $0.id == id }) else { return false }
        if projects[idx].parentProjectId == parentId { return true }
        guard ProjectHierarchy.canReparent(projectId: id, to: parentId, in: projects) else {
            lastErrorMessage = "Cannot move a project inside itself or one of its own subprojects."
            return false
        }
        projects[idx].parentProjectId = parentId
        projects[idx].updatedAt = Date()
        try? projectStore.save(projects[idx])
        if let pid = parentId {
            collapsedProjectIds.remove(pid)
            expandAncestors(of: pid)
            persistCollapsedProjects()
            let parentName = projects.first(where: { $0.id == pid })?.name ?? "parent"
            showStatus("Moved \"\(projects[idx].name)\" into \"\(parentName)\"")
        } else {
            showStatus("Moved \"\(projects[idx].name)\" to top level")
        }
        return true
    }

    public func selectProject(id: UUID) {
        guard id != activeProjectId else { return }
        saveActiveProject()
        activeProjectId = id
        expandAncestors(of: id)
    }

    public func renameProject(id: UUID, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = projects.firstIndex(where: { $0.id == id }) else { return }
        projects[idx].name = trimmed
        projects[idx].updatedAt = Date()
        try? projectStore.save(projects[idx])
    }

    public func deleteProject(id: UUID) {
        guard projects.count > 1 else {
            lastErrorMessage = "Keep at least one project in the studio."
            return
        }
        guard let targetIdx = projects.firstIndex(where: { $0.id == id }) else { return }
        let inheritedParentId = projects[targetIdx].parentProjectId

        // Safely promote any direct child subprojects so deleting a master container never loses subprojects.
        var promotedCount = 0
        for i in projects.indices where projects[i].parentProjectId == id {
            projects[i].parentProjectId = inheritedParentId
            projects[i].updatedAt = Date()
            try? projectStore.save(projects[i])
            promotedCount += 1
        }

        debouncedSaveTasks[id]?.cancel()
        debouncedSaveTasks.removeValue(forKey: id)
        if collapsedProjectIds.remove(id) != nil {
            persistCollapsedProjects()
        }
        if activeGeneratingProjectId == id {
            cancelGeneration()
        }
        try? projectStore.deleteProject(id: id)
        projects.removeAll { $0.id == id }
        if activeProjectId == id {
            activeProjectId = flattenedProjectTree.first?.project.id ?? projects.first?.id
        }
        if promotedCount > 0 {
            showStatus("Deleted project and preserved \(promotedCount) subproject(s)")
        }
    }

    /// Safely mutates any project by ID without holding an exclusive inout access to `self.projects`
    /// during `body` (preventing Swift exclusivity runtime traps if `body` reads view-model properties).
    public func mutateProject(id: UUID, immediateSave: Bool = false, _ body: (inout Project) -> Void) {
        guard let idx = projects.firstIndex(where: { $0.id == id }) else { return }
        var updated = projects[idx]
        body(&updated)
        updated.updatedAt = Date()
        guard let currentIdx = projects.firstIndex(where: { $0.id == id }) else { return }
        projects[currentIdx] = updated
        if immediateSave {
            debouncedSaveTasks[id]?.cancel()
            debouncedSaveTasks.removeValue(forKey: id)
            try? projectStore.save(projects[currentIdx])
        } else {
            scheduleDebouncedSave(projectId: id)
        }
    }

    public func mutateActiveProject(immediateSave: Bool = false, _ body: (inout Project) -> Void) {
        guard let id = activeProjectId else { return }
        mutateProject(id: id, immediateSave: immediateSave, body)
    }

    private func scheduleDebouncedSave(projectId: UUID) {
        debouncedSaveTasks[projectId]?.cancel()
        debouncedSaveTasks[projectId] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            self.debouncedSaveTasks.removeValue(forKey: projectId)
            if let idx = self.projects.firstIndex(where: { $0.id == projectId }) {
                try? self.projectStore.save(self.projects[idx])
            }
        }
    }

    public func saveActiveProject() {
        guard let id = activeProjectId else { return }
        debouncedSaveTasks[id]?.cancel()
        debouncedSaveTasks.removeValue(forKey: id)
        guard let idx = projects.firstIndex(where: { $0.id == id }) else { return }
        try? projectStore.save(projects[idx])
    }

    public func saveAllPendingProjects() {
        var idsToSave = Set(debouncedSaveTasks.keys)
        if let activeId = activeProjectId {
            idsToSave.insert(activeId)
        }
        for (_, task) in debouncedSaveTasks {
            task.cancel()
        }
        debouncedSaveTasks.removeAll()
        for id in idsToSave {
            if let idx = projects.firstIndex(where: { $0.id == id }) {
                try? projectStore.save(projects[idx])
            }
        }
    }

    // MARK: - Settings & Health

    public func refreshHealthAndServices() async {
        modelCatalog = LocalModelCatalog.scan(directory: URL(fileURLWithPath: settings.modelsDirectoryPath))
        let installedFiles = Set(modelCatalog.models.map(\.file))
        matrixSelectedModelFiles = matrixSelectedModelFiles.filter { installedFiles.contains($0) }
        if matrixSelectedModelFiles.isEmpty {
            matrixSelectedModelFiles = MatrixSweepBuilder.defaultSelectedModelFiles(from: modelCatalog.models)
        }
        cachedVLMModels = AppSettings.discoverCachedVLMModels()
        await backend.updateConfiguration(settings: settings)
        backendHealth = await backend.healthCheck()
    }

    public func restartEngineServer() {
        Task { [weak self] in
            guard let self else { return }
            do {
                let ep = try await self.backend.restartGRPCServer()
                self.backendHealth = await self.backend.healthCheck()
                self.showStatus("Restarted local gRPC engine (127.0.0.1:\(ep.port), PID \(ep.pid))")
            } catch {
                self.lastErrorMessage = error.localizedDescription
            }
        }
    }

    public func shutdownEngine() {
        let b = backend
        let sem = DispatchSemaphore(value: 0)
        Task.detached {
            await b.shutdown()
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 2.5)
    }

    public func saveSettings() {
        do {
            try settings.save()
            Task { await refreshHealthAndServices() }
            showStatus("Settings saved")
        } catch {
            lastErrorMessage = "Could not save settings: \(error.localizedDescription)"
        }
    }

    public func selectModel(_ model: ModelDescriptor, applyProfileDefaults: Bool = true) {
        mutateActiveProject { project in
            if applyProfileDefaults {
                let profile = settings.customModelProfiles[model.file]
                    ?? LocalModelCatalog.recommendedProfile(for: model, availableLoRAs: modelCatalog.loras)
                profile.apply(to: &project.draft.recipe, modelDisplayName: model.name)
            } else {
                project.draft.recipe.modelFile = model.file
                project.draft.recipe.modelDisplayName = model.name
            }
        }
    }

    public func saveCurrentSettingsAsModelDefault() {
        guard let recipe = activeProject?.draft.recipe else { return }
        let profile = ModelProfile(
            modelFile: recipe.modelFile,
            sampler: recipe.sampler,
            steps: recipe.steps,
            width: recipe.width,
            height: recipe.height,
            guidanceScale: recipe.guidanceScale,
            guidanceEmbed: recipe.guidanceEmbed,
            speedUpWithGuidanceEmbed: recipe.speedUpWithGuidanceEmbed,
            shift: recipe.shift,
            resolutionDependentShift: recipe.resolutionDependentShift,
            defaultLoRAs: recipe.loras
        )
        settings.customModelProfiles[recipe.modelFile] = profile
        try? settings.save()
        showStatus("Saved sticky defaults for \(recipe.modelDisplayName)")
    }

    /// Returns a human-readable label if the currently locked seed matches a reference image (or Edit source)
    /// that was generated by the exact same model—which can cause fixed-point collapse in distilled models like Qwen 2.1 Turbo.
    public var selfSeedCollisionSourceLabel: String? {
        guard let project = activeProject, project.draft.seedLocked else { return nil }
        let currentModel = project.draft.recipe.modelFile
        let currentSeed = project.draft.recipe.seed

        if centerMode == .edit,
           let srcId = project.draft.editSession.sourceGenerationId,
           let srcRec = project.generations.first(where: { $0.id == srcId }),
           srcRec.recipe.modelFile == currentModel,
           srcRec.recipe.seed == currentSeed {
            return srcRec.displayTitle
        }

        for ref in project.draft.recipe.referenceImages {
            if ref.sourceModelFile == currentModel && ref.sourceSeed == currentSeed {
                return ref.label
            }
        }
        return nil
    }

    public func bumpSeed() {
        mutateActiveProject { p in
            let next: UInt32 = (p.draft.recipe.seed == UInt32.max) ? 1 : (p.draft.recipe.seed + 1)
            p.draft.recipe.seed = next
        }
        if let seed = activeProject?.draft.recipe.seed {
            showStatus("Bumped seed to \(seed)")
        }
    }

    // MARK: - Generation (Guaranteed Immutable Recipe & Concrete Pre-Dispatch Seed)

    public func generateSingle() {
        guard let project = activeProject else { return }
        let prompt = project.draft.recipe.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else {
            lastErrorMessage = "Enter a prompt before generating."
            return
        }
        guard !isGenerating else { return }

        // Resolve concrete UInt32 seed BEFORE dispatch so it can NEVER be lost or misreported.
        var concreteSeed = SeedGenerator.resolve(
            locked: project.draft.seedLocked,
            currentSeed: project.draft.recipe.seed
        )
        if settings.autoBumpSeedOnSelfCollision, let colliding = selfSeedCollisionSourceLabel {
            concreteSeed = (concreteSeed == UInt32.max) ? 1 : (concreteSeed + 1)
            showStatus("Auto-bumped seed to \(concreteSeed) (avoided same-model seed collision with \(colliding))")
        }

        var frozenRecipe = project.draft.recipe
        frozenRecipe.seed = concreteSeed
        frozenRecipe.engineIdentifier = settings.engineBackendMode == .grpcServer ? "draw-things-grpc" : "draw-things-cli"
        frozenRecipe.engineVersion = backendHealth?.engineVersion ?? "dev"

        let isEditJob: Bool
        let editSourceGenerationId: UUID?
        var editMaskURL: URL? = nil
        if centerMode == .edit && project.draft.editSession.hasSource {
            if project.draft.editSession.editMode == .lockOutside && project.draft.editSession.shapes.isEmpty {
                lastErrorMessage = "Draw a shaded mask region on the Before image to lock outside pixels (or switch to Edit with Box for an unmasked edit)."
                return
            }
            do {
                editMaskURL = try prepareEditRecipe(for: project, recipe: &frozenRecipe)
                isEditJob = true
                editSourceGenerationId = project.draft.editSession.sourceGenerationId
            } catch {
                lastErrorMessage = "Could not prepare edit image: \(error.localizedDescription)"
                return
            }
        } else {
            isEditJob = false
            editSourceGenerationId = nil
        }

        // Record prompt revision & update displayed seed immediately.
        mutateActiveProject { p in
            p.draft.recipe.seed = concreteSeed
            if isEditJob && self.isActiveModelKontextCapable && !frozenRecipe.hasMask && p.draft.recipe.strength < 0.99 {
                p.draft.recipe.strength = 1.0
            }
            if p.draft.promptHistory.first?.prompt != frozenRecipe.prompt {
                p.draft.promptHistory.insert(
                    PromptRevision(prompt: frozenRecipe.prompt, negativePrompt: frozenRecipe.negativePrompt),
                    at: 0
                )
                if p.draft.promptHistory.count > 100 {
                    p.draft.promptHistory = Array(p.draft.promptHistory.prefix(100))
                }
            }
        }

        let projectId = project.id
        let parentId = editSourceGenerationId ?? project.draft.baselineGenerationId
        runGenerationQueue(
            projectId: projectId,
            recipes: [(frozenRecipe, nil)],
            parentId: parentId,
            isEditJob: isEditJob,
            editSourceGenerationId: editSourceGenerationId,
            maskImageURL: editMaskURL
        )
    }

    public func selectMatrixAttribute(_ attr: SweepableAttribute) {
        matrixSweepAttribute = attr
        resetMatrixAttributeDefaults(for: attr)
    }

    public func resetMatrixAttributeDefaults(for attr: SweepableAttribute? = nil) {
        let target = attr ?? matrixSweepAttribute
        if target.isInteger {
            matrixAttrMinText = "\(Int(target.defaultMin.rounded()))"
            matrixAttrMaxText = "\(Int(target.defaultMax.rounded()))"
            matrixAttrStepText = "\(Int(target.defaultStep.rounded()))"
        } else {
            matrixAttrMinText = String(format: "%g", target.defaultMin)
            matrixAttrMaxText = String(format: "%g", target.defaultMax)
            matrixAttrStepText = String(format: "%g", target.defaultStep)
        }
    }

    public func toggleMatrixModelSelection(_ modelFile: String) {
        if let idx = matrixSelectedModelFiles.firstIndex(of: modelFile) {
            matrixSelectedModelFiles.remove(at: idx)
        } else {
            // Preserve catalog display order
            var next = Set(matrixSelectedModelFiles)
            next.insert(modelFile)
            matrixSelectedModelFiles = modelCatalog.models.map(\.file).filter { next.contains($0) }
        }
    }

    public func selectKeyMatrixModels() {
        matrixSelectedModelFiles = MatrixSweepBuilder.defaultSelectedModelFiles(from: modelCatalog.models)
    }

    public func selectAllMatrixModels() {
        matrixSelectedModelFiles = modelCatalog.models.map(\.file)
    }

    public func clearMatrixModels() {
        matrixSelectedModelFiles = []
    }

    public func toggleMatrixSamplerSelection(_ sampler: SamplerOption) {
        if let idx = matrixSelectedSamplers.firstIndex(of: sampler) {
            matrixSelectedSamplers.remove(at: idx)
        } else {
            var next = Set(matrixSelectedSamplers)
            next.insert(sampler)
            matrixSelectedSamplers = SamplerOption.allCases.filter { next.contains($0) }
        }
    }

    public func buildCurrentMatrixPlan() -> Result<MatrixSweepPlan, MatrixSweepValidationError> {
        guard let project = activeProject else {
            return .failure(.emptyPrompt)
        }
        let baseRecipe = project.draft.recipe
        switch matrixSweepKind {
        case .randomSeeds:
            return MatrixSweepBuilder.buildRandomSeedsPlan(
                baseRecipe: baseRecipe,
                count: matrixSeedCount
            )
        case .attribute:
            if matrixSweepAttribute.isDiscrete {
                return MatrixSweepBuilder.buildSamplerPlan(
                    baseRecipe: baseRecipe,
                    samplers: matrixSelectedSamplers
                )
            }
            guard let minVal = Double(matrixAttrMinText.trimmingCharacters(in: .whitespaces)),
                  let maxVal = Double(matrixAttrMaxText.trimmingCharacters(in: .whitespaces)),
                  let stepVal = Double(matrixAttrStepText.trimmingCharacters(in: .whitespaces)) else {
                return .failure(.invalidRange("Enter valid numeric values for Min, Max, and Step."))
            }
            return MatrixSweepBuilder.buildNumericAttributePlan(
                baseRecipe: baseRecipe,
                attribute: matrixSweepAttribute,
                min: minVal,
                max: maxVal,
                step: stepVal
            )
        case .modelDefaults:
            let selectedSet = Set(matrixSelectedModelFiles)
            let orderedModels = modelCatalog.models.filter { selectedSet.contains($0.file) }
            return MatrixSweepBuilder.buildModelDefaultsPlan(
                baseRecipe: baseRecipe,
                models: orderedModels,
                customProfiles: settings.customModelProfiles,
                availableLoRAs: modelCatalog.loras,
                preserveDraftDimensions: matrixPreserveDraftDimensionsForModels
            )
        case .promptVariants:
            let variants = matrixVariantValues.components(separatedBy: .newlines)
            return MatrixSweepBuilder.buildPromptSwapPlan(
                baseRecipe: baseRecipe,
                placeholder: matrixPlaceholderToken,
                variants: variants
            )
        }
    }

    public func runMatrixSweep() {
        guard let project = activeProject else { return }
        guard !isGenerating else { return }

        switch buildCurrentMatrixPlan() {
        case .failure(let err):
            lastErrorMessage = err.localizedDescription
            return
        case .success(let plan):
            let run = plan.run
            mutateProject(id: project.id, immediateSave: true) { p in
                p.draft.sweepRuns.insert(run, at: 0)
                if p.draft.sweepRuns.count > 50 {
                    p.draft.sweepRuns = Array(p.draft.sweepRuns.prefix(50))
                }
            }
            selectedSweepRunId = run.id
            renderedFilmstripRunIds.insert(run.id)

            let queueItems: [QueueRecipeItem] = plan.jobs.map { job in
                QueueRecipeItem(
                    recipe: job.recipe,
                    suggestedTitle: job.suggestedTitle,
                    sweepRunId: run.id,
                    sweepSettingLabel: job.settingLabel,
                    sweepDetailSubtitle: job.detailSubtitle
                )
            }
            runGenerationQueue(
                projectId: project.id,
                items: queueItems,
                parentId: project.draft.baselineGenerationId
            )
        }
    }

    public var activeSweepRuns: [MatrixSweepRun] {
        activeProject?.draft.sweepRuns ?? []
    }

    public var selectedSweepRun: MatrixSweepRun? {
        let runs = activeSweepRuns
        if let selId = selectedSweepRunId, let found = runs.first(where: { $0.id == selId }) {
            return found
        }
        return runs.first
    }

    public func resolvedSweepFrames(for run: MatrixSweepRun) -> [(item: MatrixSweepItem, record: GenerationRecord)] {
        guard let proj = activeProject else { return [] }
        let byId = Dictionary(uniqueKeysWithValues: proj.generations.map { ($0.id, $0) })
        return run.items.compactMap { item in
            guard let rec = byId[item.generationId] else { return nil }
            return (item, rec)
        }
    }

    public func renderSweepFilmstripPNG(for run: MatrixSweepRun) -> Data? {
        let resolved = resolvedSweepFrames(for: run)
        guard !resolved.isEmpty else { return nil }
        let frames = resolved.map { pair in
            SweepFilmstripRenderer.Frame(
                sequenceCode: pair.record.sequenceCode,
                settingLabel: pair.item.settingLabel,
                detailSubtitle: pair.item.detailSubtitle,
                durationSeconds: pair.record.durationSeconds,
                imageURL: projectStore.imageURL(for: pair.record)
            )
        }
        return SweepFilmstripRenderer.renderPNG(run: run, frames: frames)
    }

    public func exportSweepFilmstripPNG(for run: MatrixSweepRun) {
        guard let pngData = renderSweepFilmstripPNG(for: run) else {
            lastErrorMessage = "No completed images available to render filmstrip."
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        let slug = run.title
            .lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        panel.nameFieldStringValue = "filmstrip-\(slug.isEmpty ? "sweep" : slug).png"
        if panel.runModal() == .OK, let dest = panel.url {
            do {
                try pngData.write(to: dest, options: .atomic)
                showStatus("Exported sweep filmstrip PNG to \(dest.lastPathComponent)")
            } catch {
                lastErrorMessage = "Could not export filmstrip PNG: \(error.localizedDescription)"
            }
        }
    }

    public func deleteSweepRun(id: UUID) {
        mutateActiveProject(immediateSave: true) { p in
            p.draft.sweepRuns.removeAll { $0.id == id }
        }
        renderedFilmstripRunIds.remove(id)
        if selectedSweepRunId == id {
            selectedSweepRunId = activeSweepRuns.first?.id
        }
    }

    private struct QueueRecipeItem {
        let recipe: GenerationRecipe
        let suggestedTitle: String?
        let sweepRunId: UUID?
        let sweepSettingLabel: String?
        let sweepDetailSubtitle: String?
    }

    private func runGenerationQueue(
        projectId: UUID,
        recipes: [(GenerationRecipe, String?)],
        parentId: UUID?,
        isEditJob: Bool = false,
        editSourceGenerationId: UUID? = nil,
        maskImageURL: URL? = nil
    ) {
        let items = recipes.map {
            QueueRecipeItem(
                recipe: $0.0,
                suggestedTitle: $0.1,
                sweepRunId: nil,
                sweepSettingLabel: nil,
                sweepDetailSubtitle: nil
            )
        }
        runGenerationQueue(
            projectId: projectId,
            items: items,
            parentId: parentId,
            isEditJob: isEditJob,
            editSourceGenerationId: editSourceGenerationId,
            maskImageURL: maskImageURL
        )
    }

    private func runGenerationQueue(
        projectId: UUID,
        items: [QueueRecipeItem],
        parentId: UUID?,
        isEditJob: Bool = false,
        editSourceGenerationId: UUID? = nil,
        maskImageURL: URL? = nil
    ) {
        isGenerating = true
        activeGeneratingProjectId = projectId
        lastErrorMessage = nil
        livePreviewImage = nil
        batchQueueRemaining = items.count

        generationTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isGenerating = false
                self.activeGeneratingProjectId = nil
                self.currentProgress = nil
                self.livePreviewImage = nil
                self.activeJobId = nil
                self.batchQueueRemaining = 0
            }

            // Run extension pre-generate hooks once before batch.
            if let firstRecipe = items.first?.recipe {
                for ext in self.extensionRegistry.extensions {
                    if let note = await ext.beforeGenerate(recipe: firstRecipe, settings: self.settings) {
                        self.showStatus(note)
                    }
                }
            }

            for (index, item) in items.enumerated() {
                if Task.isCancelled { break }
                guard self.projects.contains(where: { $0.id == projectId }) else { break }
                self.batchQueueRemaining = items.count - index
                let recipe = item.recipe
                let suggestedTitle = item.suggestedTitle ?? ""

                let jobId = UUID()
                self.activeJobId = jobId

                // Resolve reference image URLs using the canonical Canvas-first ordering shared with UI.
                let orderedRefs = recipe.orderedReferenceImages
                let refURLs = orderedRefs.map {
                    self.projectStore.referenceURL(projectId: projectId, filename: $0.filename)
                }

                let request = GenerationRequest(
                    jobId: jobId,
                    recipe: recipe,
                    referenceImageURLs: refURLs,
                    maskImageURL: maskImageURL
                )

                do {
                    let output = try await self.backend.generate(request: request) { [weak self] progress in
                        Task { @MainActor [weak self] in
                            guard let self, self.isGenerating, self.activeJobId == jobId else { return }
                            self.currentProgress = progress
                            if let previewData = progress.previewPNGData, let img = NSImage(data: previewData) {
                                self.livePreviewImage = img
                            }
                        }
                    }

                    guard self.projects.contains(where: { $0.id == projectId }) else { break }

                    let recordId = UUID()
                    var finalRecipe = recipe
                    finalRecipe.engineIdentifier = await self.backend.activeBackendIdentifier()
                    finalRecipe.engineVersion = output.engineVersion

                    let imageFilename = try self.projectStore.saveGeneratedImage(
                        pngData: output.pngData,
                        recipe: finalRecipe,
                        projectId: projectId,
                        recordId: recordId
                    )

                    var allocatedSeq: Int?
                    if let idx = self.projects.firstIndex(where: { $0.id == projectId }) {
                        allocatedSeq = self.projects[idx].allocateSequenceNumber()
                    }

                    let record = GenerationRecord(
                        id: recordId,
                        projectId: projectId,
                        recipe: finalRecipe,
                        imageFilename: imageFilename,
                        durationSeconds: output.durationSeconds,
                        parentGenerationId: parentId,
                        sequenceNumber: allocatedSeq,
                        annotation: GenerationAnnotation(title: suggestedTitle)
                    )

                    self.mutateProject(id: projectId, immediateSave: true) { p in
                        p.generations.insert(record, at: 0)
                        p.draft.selectedGenerationId = record.id
                        if p.draft.baselineGenerationId == nil {
                            p.draft.baselineGenerationId = record.id
                        }
                        if let sweepRunId = item.sweepRunId,
                           let runIdx = p.draft.sweepRuns.firstIndex(where: { $0.id == sweepRunId }) {
                            p.draft.sweepRuns[runIdx].items.append(
                                MatrixSweepItem(
                                    generationId: record.id,
                                    settingLabel: item.sweepSettingLabel ?? suggestedTitle,
                                    detailSubtitle: item.sweepDetailSubtitle ?? ""
                                )
                            )
                        }
                        if isEditJob {
                            p.draft.editSession.resultGenerationIds.insert(record.id, at: 0)
                            p.draft.editSession.selectedResultGenerationId = record.id
                            if let srcGenId = editSourceGenerationId {
                                p.draft.baselineGenerationId = srcGenId
                                p.draft.comparisonGenerationId = record.id
                            }
                        }
                    }

                    if isEditJob && self.activeProjectId == projectId && self.centerMode == .edit {
                        self.editDisplayMode = .sideBySide
                    }

                    let imgURL = self.projectStore.imageURL(for: record)
                    for ext in self.extensionRegistry.extensions {
                        _ = await ext.afterGenerate(record: record, imageURL: imgURL, settings: self.settings)
                    }

                    self.showStatus(String(format: "Generated %@ (Seed %u) in %.1fs", record.sequenceCode, finalRecipe.seed, output.durationSeconds))
                } catch {
                    if case EngineError.cancelled = error {
                        self.showStatus("Generation cancelled")
                    } else {
                        self.lastErrorMessage = error.localizedDescription
                    }
                    break
                }
            }
        }
    }

    public func cancelGeneration() {
        generationTask?.cancel()
        if let jobId = activeJobId {
            Task { await backend.cancel(jobId: jobId) }
        }
    }

    // MARK: - Reproducibility, Baseline & Annotation Helpers

    public func selectGeneration(_ record: GenerationRecord) {
        mutateActiveProject { p in
            p.draft.selectedGenerationId = record.id
        }
    }

    public func setAsBaseline(_ record: GenerationRecord) {
        mutateActiveProject { p in
            p.draft.baselineGenerationId = record.id
        }
        showStatus("Baseline set to \"\(record.displayTitle)\" (Seed \(record.recipe.seed))")
    }

    public func setForComparison(_ record: GenerationRecord) {
        mutateActiveProject { p in
            p.draft.comparisonGenerationId = record.id
        }
        centerMode = .compare
    }

    /// Loads an exact frozen recipe back into the workspace (either locked to recreate identically,
    /// or unlocked as a new remix baseline).
    public func loadRecipe(_ recipe: GenerationRecipe, lockSeed: Bool, sourceBaselineId: UUID? = nil) {
        mutateActiveProject { p in
            p.draft.recipe = recipe
            p.draft.seedLocked = lockSeed
            if let base = sourceBaselineId {
                p.draft.baselineGenerationId = base
            }
        }
        showStatus(lockSeed
            ? "Loaded exact recipe (Seed \(recipe.seed) locked)"
            : "Loaded recipe as remix baseline (Seed unlocked)")
    }

    public func updateAnnotation(for recordId: UUID, _ mutate: (inout GenerationAnnotation) -> Void) {
        mutateActiveProject { p in
            guard let idx = p.generations.firstIndex(where: { $0.id == recordId }) else { return }
            mutate(&p.generations[idx].annotation)
        }
    }

    public func deleteGeneration(_ record: GenerationRecord) {
        let imgURL = projectStore.imageURL(for: record)
        LocalImageCache.shared.invalidate(url: imgURL)
        try? FileManager.default.removeItem(at: imgURL)
        mutateProject(id: record.projectId, immediateSave: true) { p in
            p.generations.removeAll { $0.id == record.id }
            if p.currentBestGenerationId == record.id {
                p.currentBestGenerationId = nil
            }
            if p.draft.craftAnalysis.heroGenerationId == record.id {
                p.draft.craftAnalysis.heroGenerationId = p.currentBestGenerationId
            }
            if p.draft.selectedGenerationId == record.id {
                p.draft.selectedGenerationId = p.generations.first?.id
            }
            if p.draft.baselineGenerationId == record.id {
                p.draft.baselineGenerationId = p.generations.first?.id
            }
            if p.draft.comparisonGenerationId == record.id {
                p.draft.comparisonGenerationId = nil
            }
            for i in p.draft.layoutDocument.regions.indices {
                if p.draft.layoutDocument.regions[i].placedGenerationId == record.id {
                    p.draft.layoutDocument.regions[i].placedGenerationId = nil
                }
            }
            p.draft.editSession.resultGenerationIds.removeAll { $0 == record.id }
            if p.draft.editSession.selectedResultGenerationId == record.id {
                p.draft.editSession.selectedResultGenerationId = p.draft.editSession.resultGenerationIds.first
            }
            if p.draft.editSession.sourceGenerationId == record.id {
                p.draft.editSession.sourceGenerationId = nil
            }
            for i in p.draft.sweepRuns.indices {
                p.draft.sweepRuns[i].items.removeAll { $0.generationId == record.id }
            }
            p.draft.sweepRuns.removeAll { $0.items.isEmpty }
        }
    }

    public func copyRecipeJSON(_ recipe: GenerationRecipe) {
        do {
            let json = try recipe.toPrettyJSON()
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(json, forType: .string)
            showStatus("Copied complete Recipe JSON (Seed \(recipe.seed)) to clipboard")
        } catch {
            lastErrorMessage = "Failed to copy recipe: \(error.localizedDescription)"
        }
    }

    public func importRecipeJSON(_ json: String) {
        do {
            let recipe = try GenerationRecipe.fromJSON(json)
            loadRecipe(recipe, lockSeed: true)
            showStatus("Imported Recipe JSON (Seed \(recipe.seed))")
        } catch {
            lastErrorMessage = "Invalid Recipe JSON: \(error.localizedDescription)"
        }
    }

    public func importRecipeFromPNG(url: URL) {
        do {
            let data = try Data(contentsOf: url)
            guard let recipe = try PNGMetadataCodec.extractRecipe(from: data) else {
                lastErrorMessage = "No embedded Adam's Studio recipe found in \(url.lastPathComponent)."
                return
            }
            loadRecipe(recipe, lockSeed: true)
            showStatus("Loaded embedded recipe from \(url.lastPathComponent)")
        } catch {
            lastErrorMessage = "Failed reading PNG recipe: \(error.localizedDescription)"
        }
    }

    public func exportPNGWithRecipe(record: GenerationRecord) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        let safeTitle = record.sequenceCode
        panel.nameFieldStringValue = "\(safeTitle)-seed-\(String(record.recipe.seed)).png"
        if panel.runModal() == .OK, let dest = panel.url {
            do {
                try projectStore.exportPNGWithRecipe(record: record, to: dest)
                showStatus("Exported PNG with embedded Recipe metadata")
            } catch {
                lastErrorMessage = "Export failed: \(error.localizedDescription)"
            }
        }
    }

    public func exportCleanPNG(record: GenerationRecord) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "\(record.sequenceCode)-clean.png"
        if panel.runModal() == .OK, let dest = panel.url {
            do {
                try projectStore.exportCleanPNG(record: record, to: dest)
                showStatus("Exported clean PNG (all metadata stripped)")
            } catch {
                lastErrorMessage = "Clean export failed: \(error.localizedDescription)"
            }
        }
    }

    public func toggleRejection(for recordId: UUID) {
        mutateActiveProject { p in
            guard let idx = p.generations.firstIndex(where: { $0.id == recordId }) else { return }
            p.generations[idx].annotation.isRejected.toggle()
            if p.generations[idx].annotation.isRejected {
                p.generations[idx].annotation.isFavorite = false
                if p.currentBestGenerationId == recordId {
                    p.currentBestGenerationId = nil
                }
            }
        }
    }

    public func toggleFavorite(for recordId: UUID) {
        updateAnnotation(for: recordId) { ann in
            ann.isFavorite.toggle()
            if ann.isFavorite {
                ann.isRejected = false
            }
        }
    }

    // MARK: - Current Best Image Designation, Splitting & Batch Export

    public func setCurrentBest(_ record: GenerationRecord) {
        mutateProject(id: record.projectId, immediateSave: true) { p in
            guard let idx = p.generations.firstIndex(where: { $0.id == record.id }) else { return }
            p.currentBestGenerationId = record.id
            p.draft.craftAnalysis.heroGenerationId = record.id
            if p.generations[idx].annotation.isRejected {
                p.generations[idx].annotation.isRejected = false
            }
        }
        showStatus("Marked \(record.displayTitle) as Current Best")
    }

    public func clearCurrentBest(in projectId: UUID? = nil) {
        guard let pid = projectId ?? activeProjectId else { return }
        mutateProject(id: pid, immediateSave: true) { p in
            if p.draft.craftAnalysis.heroGenerationId == p.currentBestGenerationId {
                p.draft.craftAnalysis.heroGenerationId = nil
            }
            p.currentBestGenerationId = nil
        }
        showStatus("Cleared Current Best designation")
    }

    public func toggleCurrentBest(_ record: GenerationRecord) {
        guard let proj = projects.first(where: { $0.id == record.projectId }) else { return }
        if proj.currentBestGenerationId == record.id {
            clearCurrentBest(in: proj.id)
        } else {
            setCurrentBest(record)
        }
    }

    public func presentSplitProjectSheet(sourceProjectId: UUID, anchorGenerationId: UUID? = nil) {
        guard let proj = projects.first(where: { $0.id == sourceProjectId }) else { return }
        guard !proj.generations.isEmpty else {
            lastErrorMessage = "\"\(proj.name)\" has no images to split or fork yet."
            return
        }
        splitSheetContext = ProjectSplitSheetContext(
            sourceProjectId: sourceProjectId,
            anchorGenerationId: anchorGenerationId
        )
    }

    @discardableResult
    public func splitProject(
        sourceId: UUID,
        generationIds: Set<UUID>,
        newName: String,
        parentProjectId: UUID?,
        mode: ProjectSplitMode,
        renumberSequentially: Bool = false
    ) -> Project? {
        guard let sourceIdx = projects.firstIndex(where: { $0.id == sourceId }) else { return nil }
        saveAllPendingProjects()
        let source = projects[sourceIdx]
        let validParent: UUID? = {
            guard let pid = parentProjectId, projects.contains(where: { $0.id == pid }) else { return nil }
            return pid
        }()

        do {
            let result = try projectStore.splitProject(
                source: source,
                generationIds: generationIds,
                newName: newName,
                parentProjectId: validParent,
                mode: mode,
                renumberSequentially: renumberSequentially
            )

            if mode == .move {
                for rec in source.generations where generationIds.contains(rec.id) {
                    LocalImageCache.shared.invalidate(url: projectStore.imageURL(for: rec))
                }
                if let currentIdx = projects.firstIndex(where: { $0.id == sourceId }) {
                    projects[currentIdx] = result.updatedSource
                }
            }

            projects.insert(result.newProject, at: 0)
            if let pid = result.newProject.parentProjectId {
                collapsedProjectIds.remove(pid)
                expandAncestors(of: pid)
                persistCollapsedProjects()
            }
            activeProjectId = result.newProject.id
            let verb = (mode == .move) ? "Moved" : "Forked"
            showStatus("\(verb) \(result.transferredGenerationCount) image(s) into \"\(result.newProject.name)\"")
            return result.newProject
        } catch {
            lastErrorMessage = "Could not split project: \(error.localizedDescription)"
            return nil
        }
    }

    public func presentExportCurrentBestSheet(rootProjectId: UUID?) {
        exportBestSheetRootProjectId = rootProjectId
        showExportBestSheet = true
    }

    public func currentBestCount(inSubtreeOf projectId: UUID?, includeSubprojects: Bool = true) -> Int {
        projectStore.collectCurrentBestItems(
            rootedAt: projectId,
            in: projects,
            includeSubprojects: includeSubprojects
        ).items.count
    }

    @discardableResult
    public func exportCurrentBestImages(
        rootProjectId: UUID?,
        to directoryURL: URL,
        includeSubprojects: Bool = true,
        format: CurrentBestExportFormat = .pngWithRecipe,
        organizeIntoSubfolders: Bool = false
    ) -> CurrentBestExportResult? {
        do {
            let result = try projectStore.exportCurrentBestImages(
                rootedAt: rootProjectId,
                in: projects,
                to: directoryURL,
                includeSubprojects: includeSubprojects,
                format: format,
                organizeIntoSubfolders: organizeIntoSubfolders
            )
            if result.entries.isEmpty {
                lastErrorMessage = "No images labeled as Current Best were found in that scope."
            } else {
                showStatus("Exported \(result.entries.count) Current Best image(s) to \(directoryURL.lastPathComponent)")
            }
            return result
        } catch {
            lastErrorMessage = "Current Best export failed: \(error.localizedDescription)"
            return nil
        }
    }

    public func exportAllProjectFailuresJSONL() {
        let totalRejected = projects.reduce(0) { sum, p in
            sum + p.generations.filter { $0.annotation.isRejected }.count
        }
        guard totalRejected > 0 else {
            lastErrorMessage = "No thumbs-down (rejected) generations across your projects yet."
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "atelier-prompt-failures.jsonl"
        if panel.runModal() == .OK, let dest = panel.url {
            do {
                let count = try projectStore.exportFailureLogJSONL(projects: projects, to: dest)
                showStatus("Exported \(count) rejected generation(s) across all projects to JSONL")
            } catch {
                lastErrorMessage = "Failure log export failed: \(error.localizedDescription)"
            }
        }
    }

    public func revealInFinder(record: GenerationRecord) {
        let url = projectStore.imageURL(for: record)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            lastErrorMessage = "Image file not found on disk at \(url.path)"
        }
    }

    public func revealProjectInFinder(projectId: UUID) {
        let dir = projectStore.projectDirectory(for: projectId)
        try? projectStore.ensureDirectories(for: projectId)
        NSWorkspace.shared.activateFileViewerSelecting([dir])
    }

    public func copySeed(_ seed: UInt32) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(String(seed), forType: .string)
        showStatus("Copied seed \(String(seed)) to clipboard")
    }

    @discardableResult
    public func applySeedText(_ rawText: String, autoLock: Bool = true) -> Bool {
        guard let parsed = SeedGenerator.parseSeed(from: rawText) else {
            return false
        }
        mutateActiveProject { p in
            p.draft.recipe.seed = parsed
            if autoLock {
                p.draft.seedLocked = true
            }
        }
        return true
    }

    public func pasteSeedFromClipboard() {
        guard let raw = NSPasteboard.general.string(forType: .string) else {
            lastErrorMessage = "Clipboard does not contain text."
            return
        }
        if applySeedText(raw, autoLock: true), let seed = activeProject?.draft.recipe.seed {
            showStatus("Pasted & locked seed \(String(seed))")
        } else {
            lastErrorMessage = "Could not parse a valid numeric seed from clipboard."
        }
    }

    public var isActiveModelKontextCapable: Bool {
        guard let modelFile = activeProject?.draft.recipe.modelFile else { return false }
        if let desc = modelCatalog.models.first(where: { $0.file == modelFile }) {
            return desc.supportsReferenceEditing
        }
        return modelFile.lowercased().contains("qwen")
    }

    public var isActiveModelMOSSJSONCapable: Bool {
        guard let modelFile = activeProject?.draft.recipe.modelFile else { return false }
        if let desc = modelCatalog.models.first(where: { $0.file == modelFile }) {
            return desc.supportsJSONBBoxLayout
        }
        return modelFile.lowercased().contains("moss_image")
    }

    public var preferredMOSSModel: ModelDescriptor? {
        modelCatalog.models.first(where: { $0.file.lowercased().contains("moss_image_sft") })
            ?? modelCatalog.models.first(where: { $0.supportsJSONBBoxLayout })
    }

    public func switchToMOSSModelForLayout() {
        guard let moss = preferredMOSSModel else {
            lastErrorMessage = "No MOSS-Image checkpoint found in your models folder."
            return
        }
        selectModel(moss, applyProfileDefaults: true)
        showStatus("Switched to \(moss.name) (native JSON BBox layout ready)")
    }

    public func toggleReferenceRole(id: UUID) {
        mutateActiveProject { p in
            guard let idx = p.draft.recipe.referenceImages.firstIndex(where: { $0.id == id }) else { return }
            let current = p.draft.recipe.referenceImages[idx].role
            p.draft.recipe.referenceImages[idx].role = (current == .canvas) ? .moodboard : .canvas
        }
    }

    public func setReferenceRole(id: UUID, role: ReferenceImageRef.ReferenceRole) {
        mutateActiveProject { p in
            guard let idx = p.draft.recipe.referenceImages.firstIndex(where: { $0.id == id }) else { return }
            p.draft.recipe.referenceImages[idx].role = role
        }
    }

    public func setReferenceWeight(id: UUID, weight: Double) {
        mutateActiveProject { p in
            guard let idx = p.draft.recipe.referenceImages.firstIndex(where: { $0.id == id }) else { return }
            p.draft.recipe.referenceImages[idx].weight = max(0.0, min(2.0, weight))
        }
    }

    // MARK: - Natural-Language LLM Spec Builder

    public func extractSpecFromNaturalLanguage(merge: Bool) {
        guard let project = activeProject else { return }
        let input = specNaturalLanguageInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else {
            lastErrorMessage = "Type or paste what you want the image to look like first."
            return
        }
        guard !isExtractingSpec else { return }

        let targetProjectId = project.id
        let existing = project.draft.specDocument
        let currentSettings = settings
        isExtractingSpec = true
        lastErrorMessage = nil

        Task { [weak self] in
            guard let self else { return }
            defer { self.isExtractingSpec = false }
            do {
                let updated = try await self.specVerificationService.extractRequirementsFromText(
                    input,
                    existingSpec: existing,
                    mergeMode: merge,
                    settings: currentSettings
                )
                self.mutateProject(id: targetProjectId, immediateSave: true) { p in
                    p.draft.specDocument = updated
                }
                if self.activeProjectId == targetProjectId {
                    self.specNaturalLanguageInput = ""
                }
                self.showStatus(merge
                    ? "Merged requirements into spec (\(updated.requirements.count) total)"
                    : "Built spec with \(updated.requirements.count) requirements using \(currentSettings.vlmModelID.components(separatedBy: "/").last ?? currentSettings.vlmModelID)")
            } catch {
                self.lastErrorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Reference Images & Moodboard

    public func addReferenceImage(
        from url: URL,
        role: ReferenceImageRef.ReferenceRole = .moodboard,
        customLabel: String? = nil,
        sourceModelFile: String? = nil,
        sourceSeed: UInt32? = nil
    ) {
        guard let project = activeProject else { return }
        let isKontext = isActiveModelKontextCapable
        let targetProjectId = project.id
        do {
            let data = try Data(contentsOf: url)
            let label = customLabel ?? url.deletingPathExtension().lastPathComponent
            var ref = try projectStore.storeReferenceImage(
                data: data,
                suggestedLabel: label,
                role: role,
                projectId: targetProjectId
            )
            ref.sourceModelFile = sourceModelFile
            ref.sourceSeed = sourceSeed
            mutateProject(id: targetProjectId) { p in
                p.draft.recipe.referenceImages.append(ref)
                if isKontext && role == .moodboard && p.draft.recipe.strength < 0.99 {
                    p.draft.recipe.strength = 1.0
                }
            }
            showStatus("Added \(ref.label) to \(role.rawValue)")
        } catch {
            lastErrorMessage = "Could not import reference image: \(error.localizedDescription)"
        }
    }

    public func moveReferenceImage(id: UUID, direction: Int) {
        mutateActiveProject { p in
            var refs = GenerationRecipe.canonicalOrderedReferences(p.draft.recipe.referenceImages)
            guard let idx = refs.firstIndex(where: { $0.id == id }) else { return }
            let target = idx + direction
            guard target >= 0 && target < refs.count else { return }
            let movingIsCanvas = (refs[idx].role == .canvas)
            let targetIsCanvas = (refs[target].role == .canvas)
            if movingIsCanvas != targetIsCanvas {
                let movingRole = refs[idx].role
                refs[idx].role = refs[target].role
                refs[target].role = movingRole
            }
            refs.swapAt(idx, target)
            p.draft.recipe.referenceImages = GenerationRecipe.canonicalOrderedReferences(refs)
        }
    }

    /// Attaches ANY in-app generated image (from the current or any other project) straight to References.
    public func addGenerationToReferences(_ record: GenerationRecord, role: ReferenceImageRef.ReferenceRole) {
        let url = projectStore.imageURL(for: record)
        addReferenceImage(
            from: url,
            role: role,
            customLabel: record.displayTitle,
            sourceModelFile: record.recipe.modelFile,
            sourceSeed: record.recipe.seed
        )
    }

    public func removeReferenceImage(id: UUID) {
        mutateActiveProject { p in
            p.draft.recipe.referenceImages.removeAll { $0.id == id }
        }
    }

    public func sendSelectedGenerationToReferences(role: ReferenceImageRef.ReferenceRole) {
        guard let record = selectedGeneration else { return }
        addGenerationToReferences(record, role: role)
    }

    // MARK: - Qwen 2.1 Visual Edit Studio (Source Viewer, Red-Box/Circle Markup & Before/After Compare)

    /// Opens any generated image (from the current or another project) as the active Edit Source
    /// while preserving a clean unmodified copy for Before/After comparison and markup rendering.
    public func openInEditStudio(_ record: GenerationRecord, switchToQwenIfAvailable: Bool = false) {
        guard let project = activeProject else { return }
        let targetProjectId = project.id
        let sourceURL = projectStore.imageURL(for: record)
        do {
            let data = try Data(contentsOf: sourceURL)
            let ref = try projectStore.storeReferenceImage(
                data: data,
                suggestedLabel: "Edit Source: \(record.displayTitle)",
                role: .moodboard,
                projectId: targetProjectId
            )
            let defaultMode: EditApplicationMode = (switchToQwenIfAvailable || isActiveModelKontextCapable || self.settings.engineBackendMode != .grpcServer)
                ? .editWithBox
                : .lockOutside
            mutateProject(id: targetProjectId, immediateSave: true) { p in
                p.draft.editSession = ImageEditSession(
                    sourceGenerationId: (record.projectId == targetProjectId) ? record.id : nil,
                    sourceFilename: ref.filename,
                    sourceLabel: record.displayTitle,
                    shapes: [],
                    editMode: defaultMode,
                    invertMask: false,
                    applyMarkupOnGenerate: true,
                    donorReferences: [],
                    resultGenerationIds: [],
                    selectedResultGenerationId: nil
                )
            }
            if switchToQwenIfAvailable && !isActiveModelKontextCapable {
                switchToKontextModelForEditing()
            }
            centerMode = .edit
            editDisplayMode = .sideBySide
            showStatus("Loaded \(record.displayTitle) into Edit Studio")
        } catch {
            lastErrorMessage = "Could not open image for editing: \(error.localizedDescription)"
        }
    }

    /// Loads an external image file (PNG/JPEG/TIFF) as the Edit Source.
    public func loadEditSource(from url: URL, customLabel: String? = nil) {
        guard let project = activeProject else { return }
        let targetProjectId = project.id
        do {
            let data = try Data(contentsOf: url)
            let label = customLabel ?? url.deletingPathExtension().lastPathComponent
            let ref = try projectStore.storeReferenceImage(
                data: data,
                suggestedLabel: "Edit Source: \(label)",
                role: .moodboard,
                projectId: targetProjectId
            )
            let defaultMode: EditApplicationMode = (isActiveModelKontextCapable || self.settings.engineBackendMode != .grpcServer)
                ? .editWithBox
                : .lockOutside
            mutateProject(id: targetProjectId, immediateSave: true) { p in
                p.draft.editSession = ImageEditSession(
                    sourceGenerationId: nil,
                    sourceFilename: ref.filename,
                    sourceLabel: label,
                    shapes: [],
                    editMode: defaultMode,
                    invertMask: false,
                    applyMarkupOnGenerate: true,
                    donorReferences: [],
                    resultGenerationIds: [],
                    selectedResultGenerationId: nil
                )
            }
            centerMode = .edit
            editDisplayMode = .sideBySide
            showStatus("Loaded \(label) into Edit Studio")
        } catch {
            lastErrorMessage = "Could not load edit source image: \(error.localizedDescription)"
        }
    }

    /// Explicitly adds a visible donor reference image to the current Edit Session (zero hidden state).
    public func addEditDonorReference(_ record: GenerationRecord) {
        guard let targetProjectId = activeProjectId else { return }
        do {
            let data = try Data(contentsOf: projectStore.imageURL(for: record))
            let ref = try projectStore.storeReferenceImage(
                data: data,
                suggestedLabel: record.displayTitle,
                role: .moodboard,
                projectId: targetProjectId
            )
            mutateProject(id: targetProjectId, immediateSave: true) { p in
                p.draft.editSession.donorReferences.append(ref)
            }
            showStatus("Added donor reference \(record.displayTitle)")
        } catch {
            lastErrorMessage = "Could not add donor reference: \(error.localizedDescription)"
        }
    }

    /// Explicitly adds a donor reference image from disk to the current Edit Session.
    public func addEditDonorReference(from url: URL) {
        guard let targetProjectId = activeProjectId else { return }
        do {
            let data = try Data(contentsOf: url)
            let label = url.deletingPathExtension().lastPathComponent
            let ref = try projectStore.storeReferenceImage(
                data: data,
                suggestedLabel: label,
                role: .moodboard,
                projectId: targetProjectId
            )
            mutateProject(id: targetProjectId, immediateSave: true) { p in
                p.draft.editSession.donorReferences.append(ref)
            }
            showStatus("Added donor reference \(label)")
        } catch {
            lastErrorMessage = "Could not add donor reference: \(error.localizedDescription)"
        }
    }

    public func removeEditDonorReference(id: UUID) {
        mutateActiveProject(immediateSave: true) { p in
            p.draft.editSession.donorReferences.removeAll { $0.id == id }
        }
    }

    /// Native pixel dimensions of the current Edit Source image, if loaded.
    public var editSourcePixelDimensions: (width: Int, height: Int)? {
        guard let url = editSourceImageURL,
              let img = LocalImageCache.shared.fullImage(for: url) else { return nil }
        let w = img.representations.first?.pixelsWide ?? Int(img.size.width)
        let h = img.representations.first?.pixelsHigh ?? Int(img.size.height)
        guard w > 0, h > 0 else { return nil }
        return (w, h)
    }

    /// Promotes a post-edit result into the new pre-edit source for Qwen chained multi-step editing.
    public func promoteEditResultToSource(_ record: GenerationRecord) {
        openInEditStudio(record, switchToQwenIfAvailable: false)
        showStatus("Chained \(record.displayTitle) as new Edit Source — draw fresh markups to refine")
    }

    public func switchToKontextModelForEditing() {
        guard let qwen = preferredKontextModel else {
            lastErrorMessage = "No Qwen 2.1 / Kontext editing model found in your models folder."
            return
        }
        selectModel(qwen, applyProfileDefaults: true)
        mutateActiveProject { $0.draft.recipe.strength = 1.0 }
        showStatus("Switched to \(qwen.name) (Strength 1.00)")
    }

    public func matchRecipeSizeToEditSource() {
        guard let url = editSourceImageURL,
              let img = LocalImageCache.shared.fullImage(for: url) else { return }
        let pixelW = img.representations.first?.pixelsWide ?? Int(img.size.width)
        let pixelH = img.representations.first?.pixelsHigh ?? Int(img.size.height)
        guard pixelW > 0, pixelH > 0 else { return }
        // Round to nearest multiple of 64 clamped to supported diffusion range
        let w = max(256, min(2048, ((pixelW + 32) / 64) * 64))
        let h = max(256, min(2048, ((pixelH + 32) / 64) * 64))
        mutateActiveProject { p in
            p.draft.recipe.width = w
            p.draft.recipe.height = h
        }
        showStatus("Matched output size to \(w)×\(h)")
    }

    public func addEditMarkupShape(_ shape: EditMarkupShape) {
        mutateActiveProject { p in
            p.draft.editSession.shapes.append(shape)
        }
    }

    public func updateEditMarkupShape(id: UUID, _ mutate: (inout EditMarkupShape) -> Void) {
        mutateActiveProject { p in
            if let idx = p.draft.editSession.shapes.firstIndex(where: { $0.id == id }) {
                mutate(&p.draft.editSession.shapes[idx])
            }
        }
    }

    public func removeEditMarkupShape(id: UUID) {
        mutateActiveProject { p in
            p.draft.editSession.shapes.removeAll { $0.id == id }
        }
    }

    public func undoLastEditMarkupShape() {
        mutateActiveProject { p in
            guard !p.draft.editSession.shapes.isEmpty else { return }
            p.draft.editSession.shapes.removeLast()
        }
    }

    public func clearEditMarkupShapes() {
        mutateActiveProject { p in
            p.draft.editSession.shapes.removeAll()
        }
    }

    public func insertEditPromptSnippet(_ snippet: String) {
        let trimmed = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        mutateActiveProject { p in
            let current = p.draft.recipe.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if current.isEmpty {
                p.draft.recipe.prompt = trimmed
            } else {
                p.draft.recipe.prompt = current + " " + trimmed
            }
        }
    }

    public func insertSynthesizedMarkupPrompt() {
        guard let shapes = activeProject?.draft.editSession.shapes else { return }
        let template = EditMarkupRenderer.synthesizeEditPromptTemplate(from: shapes)
        mutateActiveProject { p in
            let current = p.draft.recipe.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if current.isEmpty {
                p.draft.recipe.prompt = template
            } else {
                p.draft.recipe.prompt = current + "\n\n" + template
            }
        }
        showStatus("Inserted Qwen markup edit prompt template")
    }

    /// Prepares the frozen `GenerationRecipe` for an edit dispatched from Edit Studio with ZERO hidden state:
    /// - ONLY sends `session.sourceFilename` + explicit `session.donorReferences` (never stale Canvas references!).
    /// - In `.editWithBox` mode: sends the real image (with optional crisp colored outlines burned onto a copy so
    ///   Qwen 2.1's vision encoder knows exactly what region you are pointing at) + no mask.
    /// - In `.lockOutside` mode: ALWAYS sends the CLEAN unmodified real image (never a painted gray square!) as
    ///   Canvas + renders a protective pixel mask PNG stored in `masks/` so 100% of pixels outside the shaded area
    ///   stay frozen while Qwen 2.1 executes your edit command on the real scene.
    @discardableResult
    public func prepareEditRecipe(for project: Project, recipe: inout GenerationRecipe) throws -> URL? {
        let session = project.draft.editSession
        guard let sourceFilename = session.sourceFilename, !sourceFilename.isEmpty else { return nil }
        let sourceURL = projectStore.referenceURL(projectId: project.id, filename: sourceFilename)
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw CocoaError(.fileNoSuchFile)
        }

        let isKontext: Bool = {
            if let desc = modelCatalog.models.first(where: { $0.file == recipe.modelFile }) {
                return desc.supportsReferenceEditing
            }
            return recipe.modelFile.lowercased().contains("qwen")
        }()

        // Explicit donor references added inside Edit Studio (always Moodboard, never hidden Canvas leftovers).
        let donorRefs: [ReferenceImageRef] = session.donorReferences.map { ref in
            var copy = ref
            copy.role = .moodboard
            return copy
        }

        switch session.editMode {
        case .lockOutside:
            guard !session.shapes.isEmpty else {
                recipe.hasMask = false
                let cleanRef = ReferenceImageRef(
                    filename: sourceFilename,
                    label: "Edit Source: \(session.sourceLabel)",
                    role: isKontext ? .moodboard : .canvas
                )
                recipe.referenceImages = [cleanRef] + donorRefs
                return nil
            }

            guard let maskPNG = EditMarkupRenderer.renderInpaintMaskPNG(
                width: recipe.width,
                height: recipe.height,
                shapes: session.shapes,
                invert: session.invertMask
            ) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let maskFilename = try projectStore.storeMaskImage(data: maskPNG, projectId: project.id)
            let renderedMaskURL = projectStore.maskURL(projectId: project.id, filename: maskFilename)
            recipe.hasMask = true

            // Always send the CLEAN unmodified original image so Qwen 2.1 sees the real scene and executes
            // the edit command naturally while the mask locks 100% of pixels outside the shaded area.
            let cleanCanvasRef = ReferenceImageRef(
                filename: sourceFilename,
                label: "Edit Source: \(session.sourceLabel)",
                role: .canvas
            )
            recipe.referenceImages = [cleanCanvasRef] + donorRefs
            return renderedMaskURL

        case .editWithBox:
            recipe.hasMask = false
            let primaryRole: ReferenceImageRef.ReferenceRole = isKontext ? .moodboard : .canvas
            let primaryRef: ReferenceImageRef
            if !session.shapes.isEmpty && session.applyMarkupOnGenerate {
                guard let annotatedPNG = EditMarkupRenderer.renderAnnotatedPNG(
                    sourceImageURL: sourceURL,
                    shapes: session.shapes
                ) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                primaryRef = try projectStore.storeReferenceImage(
                    data: annotatedPNG,
                    suggestedLabel: "Edit Markup: \(session.sourceLabel)",
                    role: primaryRole,
                    projectId: project.id
                )
            } else {
                primaryRef = ReferenceImageRef(
                    filename: sourceFilename,
                    label: "Edit Source: \(session.sourceLabel)",
                    role: primaryRole
                )
            }

            recipe.referenceImages = [primaryRef] + donorRefs
            if isKontext && recipe.strength < 0.99 {
                recipe.strength = 1.0
            }
            return nil
        }
    }

    // MARK: - Image Interrogation (Pluggable VLM — Requirement 1g)

    public func interrogateSelected() {
        guard let record = selectedGeneration else {
            lastErrorMessage = "Select a generated image first to interrogate it."
            return
        }
        guard !isInterrogating else { return }
        let imageURL = projectStore.imageURL(for: record)
        let prompt = customInterrogationPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? settings.defaultInterrogationPrompt
            : customInterrogationPrompt
        let currentSettings = settings
        let recordId = record.id
        let targetProjectId = record.projectId

        isInterrogating = true
        lastErrorMessage = nil

        Task { [weak self] in
            guard let self else { return }
            defer { self.isInterrogating = false }
            do {
                let result = try await self.interrogationService.interrogate(
                    imageURL: imageURL,
                    prompt: prompt,
                    settings: currentSettings
                )
                self.mutateProject(id: targetProjectId, immediateSave: true) { p in
                    if let idx = p.generations.firstIndex(where: { $0.id == recordId }) {
                        p.generations[idx].interrogations.insert(result, at: 0)
                    }
                }
                self.showStatus(String(format: "Interrogated with %@ in %.1fs", result.modelID, result.durationSeconds))
            } catch {
                self.lastErrorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Extension 1: Spec & Post-Build Verification (Requirement 1i)

    public func draftPromptFromSpec() {
        guard let spec = activeProject?.draft.specDocument else { return }
        let synthesized = spec.synthesizePromptDraft()
        guard !synthesized.isEmpty else { return }
        mutateActiveProject { p in
            p.draft.recipe.prompt = synthesized
        }
        showStatus("Drafted prompt from \"\(spec.title)\"")
    }

    public func verifySelectedImageAgainstSpec() {
        guard let project = activeProject, let record = selectedGeneration else {
            lastErrorMessage = "Select a generated image to verify against your spec."
            return
        }
        let spec = project.draft.specDocument
        guard !spec.requirements.isEmpty else {
            lastErrorMessage = "Add at least one requirement to your Image Spec first."
            return
        }
        guard !isVerifyingSpec else { return }

        let imageURL = projectStore.imageURL(for: record)
        let currentSettings = settings
        let recordId = record.id
        let targetProjectId = record.projectId

        isVerifyingSpec = true
        lastErrorMessage = nil

        Task { [weak self] in
            guard let self else { return }
            defer { self.isVerifyingSpec = false }
            do {
                let report = try await self.specVerificationService.verify(
                    imageURL: imageURL,
                    spec: spec,
                    settings: currentSettings
                )
                self.mutateProject(id: targetProjectId, immediateSave: true) { p in
                    if let idx = p.generations.firstIndex(where: { $0.id == recordId }) {
                        p.generations[idx].verificationReports.insert(report, at: 0)
                    }
                }
                self.showStatus("Spec check: \(report.passCount)/\(report.verdicts.count) requirements passed")
            } catch {
                self.lastErrorMessage = error.localizedDescription
            }
        }
    }

    public func appendVerificationFixesToPrompt(_ report: SpecVerificationReport) {
        let fixes = report.verdicts
            .filter { $0.status != .pass }
            .map { $0.suggestedPromptFix.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !fixes.isEmpty else { return }
        mutateActiveProject { p in
            let addition = fixes.joined(separator: " ")
            if p.draft.recipe.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                p.draft.recipe.prompt = addition
            } else {
                p.draft.recipe.prompt += "\n\n" + addition
            }
        }
        showStatus("Appended \(fixes.count) verification fix(es) to prompt")
    }

    // MARK: - Extension 3: Pose Control Studio (Requirement 1j)

    public func insertPoseDescriptionIntoPrompt() {
        guard let project = activeProject else { return }
        let desc = PoseEngine.compilePoseDescription(from: project.draft.poseDocument)
        guard !desc.isEmpty else { return }
        let trimmedPrompt = project.draft.recipe.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedPrompt.hasPrefix("{") && trimmedPrompt.hasSuffix("}") {
            lastErrorMessage = "Your prompt currently contains a MOSS JSON layout. Use \"Send Pose to Layout Box\" so the pose is placed cleanly inside an item's caption without breaking the JSON."
            return
        }
        mutateActiveProject { p in
            if p.draft.recipe.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                p.draft.recipe.prompt = desc
            } else {
                p.draft.recipe.prompt += "\n\n" + desc
            }
        }
        showStatus("Inserted pose description into draft prompt")
    }

    public func insertPoseDescriptionIntoLayoutRegion(id: UUID) {
        guard let project = activeProject else { return }
        let desc = PoseEngine.compilePoseDescription(from: project.draft.poseDocument)
        guard !desc.isEmpty else { return }
        var targetLabel = "Layout Box"
        mutateActiveProject { p in
            guard let idx = p.draft.layoutDocument.regions.firstIndex(where: { $0.id == id }) else { return }
            targetLabel = p.draft.layoutDocument.regions[idx].label
            let existing = p.draft.layoutDocument.regions[idx].paragraphText.trimmingCharacters(in: .whitespacesAndNewlines)
            p.draft.layoutDocument.regions[idx].paragraphText = existing.isEmpty ? desc : "\(existing) \(desc)"
        }
        if isActiveModelMOSSJSONCapable {
            applyCompiledLayoutToPrompt(target: .mossJSONLayout)
            showStatus("Added pose into \"\(targetLabel)\" and updated MOSS JSON prompt")
        } else {
            showStatus("Added pose into layout box \"\(targetLabel)\"")
        }
    }

    public func exportPoseGuideToReferences() {
        guard let project = activeProject else { return }
        let width = project.draft.recipe.width
        let height = project.draft.recipe.height
        guard let pngData = PoseEngine.renderPosePNG(
            pose: project.draft.poseDocument,
            width: width,
            height: height,
            style: poseRenderStyle
        ) else {
            lastErrorMessage = "Failed to render pose guide PNG."
            return
        }
        do {
            let ref = try projectStore.storeReferenceImage(
                data: pngData,
                suggestedLabel: "Pose: \(project.draft.poseDocument.name)",
                role: .poseGuide,
                projectId: project.id
            )
            mutateActiveProject { p in
                p.draft.recipe.referenceImages.removeAll { $0.role == .poseGuide }
                p.draft.recipe.referenceImages.append(ref)
            }
            showStatus("Added \(poseRenderStyle.rawValue) (\(width)×\(height)) to reference tray")
        } catch {
            lastErrorMessage = "Could not save pose guide: \(error.localizedDescription)"
        }
    }

    // MARK: - Extension 4: Layout Studio (Spatial Grid Compiler + Composite Canvas)

    public func importDraftPromptIntoLayout() {
        guard let project = activeProject else { return }
        let prompt = project.draft.recipe.prompt
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            lastErrorMessage = "Enter a prompt first to split its paragraphs into the layout grid."
            return
        }
        let mode = project.draft.layoutDocument.gridMode
        let existingVPs = project.draft.layoutDocument.vanishingPoints
        var imported = LayoutEngine.importFromDraftPrompt(prompt, existingMode: mode)
        imported.vanishingPoints = existingVPs
        mutateActiveProject { $0.draft.layoutDocument = imported }
        showStatus("Split draft prompt into \(imported.regions.count) placeable layout box(es)")
    }

    public func applyCompiledLayoutToPrompt(target: LayoutPromptTarget? = nil) {
        guard let project = activeProject else { return }
        let layout = project.draft.layoutDocument
        let effectiveTarget = target ?? (isActiveModelMOSSJSONCapable ? .mossJSONLayout : .kreaSpatialProse)
        let compiled: String
        switch effectiveTarget {
        case .kreaSpatialProse:
            compiled = LayoutEngine.compileKreaPrompt(from: layout)
        case .mossJSONLayout:
            compiled = LayoutEngine.compileMOSSJSONPrompt(
                from: layout,
                canvasWidth: project.draft.recipe.width,
                canvasHeight: project.draft.recipe.height
            )
        }
        guard !compiled.isEmpty else { return }
        mutateActiveProject { $0.draft.recipe.prompt = compiled }
        let label = effectiveTarget == .mossJSONLayout
            ? "MOSS-Image JSON BBox layout (\(project.draft.recipe.width)×\(project.draft.recipe.height))"
            : "compiled Krea spatial layout prompt"
        showStatus("Applied \(label)")
    }

    public func polishLayoutPromptWithLLM() {
        guard let project = activeProject else { return }
        let targetProjectId = project.id
        let layout = project.draft.layoutDocument
        guard !isPolishingLayout else { return }
        let currentSettings = settings
        isPolishingLayout = true
        lastErrorMessage = nil

        Task { [weak self] in
            guard let self else { return }
            defer { self.isPolishingLayout = false }
            do {
                let polished = try await LayoutEngine.polishWithLLM(
                    layout: layout,
                    settings: currentSettings,
                    interrogationService: self.interrogationService
                )
                self.mutateProject(id: targetProjectId, immediateSave: true) { $0.draft.recipe.prompt = polished }
                self.showStatus("Polished spatial layout prompt with \(currentSettings.vlmModelID.components(separatedBy: "/").last ?? currentSettings.vlmModelID)")
            } catch {
                self.lastErrorMessage = error.localizedDescription
            }
        }
    }

    public func renderPlacedLayoutCompositeToReferences() {
        guard let project = activeProject else { return }
        let width = project.draft.recipe.width
        let height = project.draft.recipe.height
        let layout = project.draft.layoutDocument

        guard let pngData = LayoutEngine.renderCompositeCanvasPNG(
            layout: layout,
            width: width,
            height: height,
            imageURLForGeneration: { genId in
                guard let rec = project.generations.first(where: { $0.id == genId }) else { return nil }
                return projectStore.imageURL(for: rec)
            }
        ) else {
            lastErrorMessage = "Pin at least one existing image into a layout box before rendering a composite."
            return
        }

        do {
            let role: ReferenceImageRef.ReferenceRole = isActiveModelKontextCapable ? .moodboard : .canvas
            let ref = try projectStore.storeReferenceImage(
                data: pngData,
                suggestedLabel: "Layout Composite (\(width)×\(height))",
                role: role,
                projectId: project.id
            )
            mutateActiveProject { p in
                p.draft.recipe.referenceImages.removeAll { $0.label.hasPrefix("Layout Composite") }
                p.draft.recipe.referenceImages.append(ref)
                if role == .canvas && p.draft.recipe.strength >= 0.99 {
                    p.draft.recipe.strength = 0.78
                }
            }
            showStatus("Sent \(width)×\(height) feathered layout composite to References (\(role.rawValue))")
        } catch {
            lastErrorMessage = "Could not save layout composite: \(error.localizedDescription)"
        }
    }

    // MARK: - Craft & Provenance Report

    public func analyzeProjectCraftElements() {
        guard let project = activeProject, !project.generations.isEmpty else { return }
        guard !isAnalyzingCraftElements else { return }
        let targetProjectId = project.id
        let currentSettings = settings
        let service = CraftProvenanceAnalyzer(interrogationService: interrogationService)

        isAnalyzingCraftElements = true
        lastErrorMessage = nil

        Task { [weak self] in
            guard let self else { return }
            defer { self.isAnalyzingCraftElements = false }
            do {
                let doc = try await service.analyzeDesignElements(project: project, settings: currentSettings)
                self.mutateProject(id: targetProjectId, immediateSave: true) { p in
                    // Keep any user-edited hero/artistNote while refreshing extracted elements.
                    var merged = doc
                    merged.artistNote = p.draft.craftAnalysis.artistNote
                    merged.heroGenerationId = p.draft.craftAnalysis.heroGenerationId
                    p.draft.craftAnalysis = merged
                }
                self.showStatus("Extracted \(doc.elements.count) design elements from \(project.generations.count) iterations")
            } catch {
                // Graceful offline fallback if MLX binary/model isn't configured yet.
                let fallback = CraftProvenanceAnalyzer.analyzeDesignElementsHeuristically(for: project)
                if !fallback.isEmpty {
                    self.mutateProject(id: targetProjectId, immediateSave: true) { p in
                        p.draft.craftAnalysis.elements = fallback
                        p.draft.craftAnalysis.analyzedAt = Date()
                        p.draft.craftAnalysis.analyzedGenerationCount = project.generations.count
                        p.draft.craftAnalysis.analyzerModelID = "heuristic-fallback"
                    }
                    self.showStatus("Local LLM unavailable (\(error.localizedDescription)); generated editable breakdown from prompt paragraphs")
                } else {
                    self.lastErrorMessage = "Could not analyze design elements: \(error.localizedDescription)"
                }
            }
        }
    }

    public func showStatus(_ message: String, autoDismissAfter seconds: TimeInterval = 4.5) {
        statusBannerMessage = message
        statusAutoDismissTask?.cancel()
        guard seconds > 0 else { return }
        statusAutoDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.statusBannerMessage == message else { return }
            self.statusBannerMessage = nil
        }
    }
}
