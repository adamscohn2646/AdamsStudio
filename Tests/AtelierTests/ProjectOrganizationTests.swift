import AppKit
import CoreGraphics
import Foundation
import ImageIO
import StudioCore
import StudioExtensions
import StudioUI
import SwiftUI
import Testing
import UniformTypeIdentifiers

@Suite("Project Nesting, Splitting & Current Best Tests")
struct ProjectOrganizationTests {
    private func makeSolidPNG(width: Int, height: Int, r: CGFloat, g: CGFloat, b: CGFloat) throws -> Data {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: r, green: g, blue: b, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let img = try #require(ctx.makeImage())
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, img, nil)
        #expect(CGImageDestinationFinalize(dest))
        return data as Data
    }

    private func makeGeneration(
        store: ProjectStore,
        projectId: UUID,
        seq: Int,
        prompt: String,
        seed: UInt32,
        r: CGFloat,
        g: CGFloat,
        b: CGFloat,
        parentGenerationId: UUID? = nil,
        referenceImages: [ReferenceImageRef] = [],
        maskFilename: String? = nil,
        title: String = "",
        createdAt: Date
    ) throws -> GenerationRecord {
        let id = UUID()
        let recipe = GenerationRecipe(
            prompt: prompt,
            seed: seed,
            modelFile: "krea_2_turbo_i8x.ckpt",
            modelDisplayName: "Krea 2 Turbo",
            referenceImages: referenceImages,
            hasMask: maskFilename != nil
        )
        let png = try makeSolidPNG(width: 96, height: 96, r: r, g: g, b: b)
        let fn = try store.saveGeneratedImage(pngData: png, recipe: recipe, projectId: projectId, recordId: id)
        return GenerationRecord(
            id: id,
            projectId: projectId,
            createdAt: createdAt,
            recipe: recipe,
            imageFilename: fn,
            durationSeconds: 12.0,
            parentGenerationId: parentGenerationId,
            maskFilename: maskFilename,
            sequenceNumber: seq,
            annotation: GenerationAnnotation(title: title)
        )
    }

    @Test("Nested master projects, tree rollups, collapse state, cycle prevention, and backward-compatible JSON decode")
    func testNestedProjectHierarchyAndCyclePrevention() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("atelier-nest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = ProjectStore(rootDirectory: tmp)

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let master = Project(name: "Intrastellar Images", createdAt: t0, updatedAt: t0.addingTimeInterval(40))
        let medBayId = UUID()
        let bubbleGunId = UUID()
        let planetViewId = UUID()
        let bubbleForkId = UUID()
        let testsMaster = Project(name: "Tests", createdAt: t0, updatedAt: t0.addingTimeInterval(10))

        let gMed = try makeGeneration(store: store, projectId: medBayId, seq: 1, prompt: "Medical bay interior", seed: 101, r: 0.2, g: 0.5, b: 0.8, createdAt: t0)
        let gBubble = try makeGeneration(store: store, projectId: bubbleGunId, seq: 1, prompt: "Bubble turret gunner", seed: 202, r: 0.8, g: 0.3, b: 0.2, createdAt: t0)
        let gPlanet = try makeGeneration(store: store, projectId: planetViewId, seq: 1, prompt: "Orbiting ringed planet", seed: 303, r: 0.3, g: 0.7, b: 0.4, createdAt: t0)
        let gFork = try makeGeneration(store: store, projectId: bubbleForkId, seq: 1, prompt: "Bubble gun close-up", seed: 404, r: 0.9, g: 0.6, b: 0.1, createdAt: t0)

        let medBay = Project(id: medBayId, name: "Medical Bay", parentProjectId: master.id, currentBestGenerationId: gMed.id, createdAt: t0, updatedAt: t0.addingTimeInterval(35), generations: [gMed], nextSequenceNumber: 2)
        let bubbleGun = Project(id: bubbleGunId, name: "Bubble Gun", parentProjectId: master.id, currentBestGenerationId: gBubble.id, createdAt: t0, updatedAt: t0.addingTimeInterval(30), generations: [gBubble], nextSequenceNumber: 2)
        let planetView = Project(id: planetViewId, name: "Planet View", parentProjectId: master.id, currentBestGenerationId: nil, createdAt: t0, updatedAt: t0.addingTimeInterval(25), generations: [gPlanet], nextSequenceNumber: 2)
        let bubbleFork = Project(id: bubbleForkId, name: "Bubble Gun — Close-up", parentProjectId: bubbleGunId, currentBestGenerationId: gFork.id, createdAt: t0, updatedAt: t0.addingTimeInterval(28), generations: [gFork], nextSequenceNumber: 2)

        for p in [master, medBay, bubbleGun, planetView, bubbleFork, testsMaster] {
            try store.save(p)
        }

        let reloaded = try store.loadAllProjects()
        #expect(reloaded.count == 6)

        // Full expanded tree check
        let flat = ProjectHierarchy.flattenedTree(projects: reloaded, collapsedIds: [])
        #expect(flat.count == 6)
        let masterItem = try #require(flat.first(where: { $0.project.id == master.id }))
        #expect(masterItem.depth == 0)
        #expect(masterItem.hasChildren == true)
        #expect(masterItem.directChildCount == 3)
        #expect(masterItem.descendantCount == 4)
        #expect(masterItem.totalSubtreeGenerations == 4)
        #expect(masterItem.subtreeCurrentBestCount == 3) // medBay + bubbleGun + bubbleFork

        let forkItem = try #require(flat.first(where: { $0.project.id == bubbleForkId }))
        #expect(forkItem.depth == 2)
        #expect(ProjectHierarchy.breadcrumbString(for: bubbleForkId, in: reloaded) == "Intrastellar Images › Bubble Gun › Bubble Gun — Close-up")

        // Collapsing master hides all 4 descendants
        let collapsed = ProjectHierarchy.flattenedTree(projects: reloaded, collapsedIds: [master.id])
        #expect(collapsed.count == 2) // Intrastellar Images + Tests

        // Cycle prevention checks
        #expect(ProjectHierarchy.canReparent(projectId: master.id, to: master.id, in: reloaded) == false)
        #expect(ProjectHierarchy.canReparent(projectId: master.id, to: bubbleGunId, in: reloaded) == false)
        #expect(ProjectHierarchy.canReparent(projectId: master.id, to: bubbleForkId, in: reloaded) == false)
        #expect(ProjectHierarchy.canReparent(projectId: bubbleForkId, to: master.id, in: reloaded) == true)
        #expect(ProjectHierarchy.canReparent(projectId: bubbleForkId, to: nil, in: reloaded) == true)

        // Legacy JSON without parentProjectId or currentBestGenerationId still decodes cleanly
        let legacyJSON = """
        {
          "id": "\(UUID().uuidString)",
          "name": "Legacy Project",
          "createdAt": "2026-01-01T00:00:00Z",
          "updatedAt": "2026-01-01T00:00:00Z",
          "notes": "",
          "generations": [],
          "nextSequenceNumber": 1
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decodedLegacy = try decoder.decode(Project.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.parentProjectId == nil)
        #expect(decodedLegacy.currentBestGenerationId == nil)
    }

    @Test("Splitting a project (Move mode) transfers PNGs/refs/masks, cleans up source, and yields isolated Craft Report")
    func testSplitProjectMoveAndIsolatedCraftCard() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("atelier-split-move-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = ProjectStore(rootDirectory: tmp)

        let sourceId = UUID()
        let t0 = Date(timeIntervalSince1970: 1_700_010_000)

        // Reference & mask stored in source project for the second scene inside "Orange Jackets"
        let refPNG = try makeSolidPNG(width: 64, height: 64, r: 0.9, g: 0.5, b: 0.1)
        let refA = try store.storeReferenceImage(data: refPNG, suggestedLabel: "Jacket Ref", role: .moodboard, projectId: sourceId)
        let maskFn = try store.storeMaskImage(data: refPNG, projectId: sourceId)

        // Scene A: img00001, img00002 (pilot standing)
        let g1 = try makeGeneration(store: store, projectId: sourceId, seq: 1, prompt: "Pilot in orange jacket standing in hangar", seed: 1001, r: 0.9, g: 0.4, b: 0.1, createdAt: t0)
        let g2 = try makeGeneration(store: store, projectId: sourceId, seq: 2, prompt: "Pilot in orange jacket standing in hangar with helmet", seed: 1002, r: 0.9, g: 0.45, b: 0.12, parentGenerationId: g1.id, createdAt: t0.addingTimeInterval(60))

        // Scene B: img00003, img00004 (duo walking on deck, with edit pass + mask + ref)
        let g3 = try makeGeneration(store: store, projectId: sourceId, seq: 3, prompt: "Two astronauts in orange jackets walking across deck", seed: 2001, r: 0.85, g: 0.35, b: 0.05, createdAt: t0.addingTimeInterval(3600))
        let g4 = try makeGeneration(store: store, projectId: sourceId, seq: 4, prompt: "Brighten the visor reflection on the left orange jacket astronaut", seed: 2002, r: 0.88, g: 0.38, b: 0.08, parentGenerationId: g3.id, referenceImages: [refA], maskFilename: maskFn, title: "Final Duo", createdAt: t0.addingTimeInterval(3720))

        let source = Project(
            id: sourceId,
            name: "Orange Jackets",
            currentBestGenerationId: g4.id,
            draft: ProjectDraftState(
                selectedGenerationId: g4.id,
                baselineGenerationId: g3.id,
                comparisonGenerationId: g4.id,
                craftAnalysis: CraftAnalysisDocument(heroGenerationId: g4.id)
            ),
            generations: [g4, g3, g2, g1],
            nextSequenceNumber: 5
        )
        try store.save(source)

        // Split from img00003 onward in MOVE mode into a subproject under "Orange Jackets"
        let moveIds = ProjectHierarchy.generationIdsFromPointOnward(anchorId: g3.id, in: source)
        #expect(moveIds == Set([g3.id, g4.id]))

        let result = try store.splitProject(
            source: source,
            generationIds: moveIds,
            newName: "Orange Jackets — Deck Duo",
            parentProjectId: source.id,
            mode: .move,
            renumberSequentially: true
        )

        #expect(result.transferredGenerationCount == 2)
        #expect(result.copiedReferenceCount == 1)
        #expect(result.copiedMaskCount == 1)

        // Verify source cleanup
        #expect(result.updatedSource.generations.count == 2)
        #expect(Set(result.updatedSource.generations.map(\.id)) == Set([g1.id, g2.id]))
        #expect(result.updatedSource.currentBestGenerationId == nil)
        #expect(result.updatedSource.draft.selectedGenerationId == g2.id)
        #expect(result.updatedSource.draft.comparisonGenerationId == nil)
        #expect(!FileManager.default.fileExists(atPath: store.imageURL(for: g3).path))
        #expect(!FileManager.default.fileExists(atPath: store.imageURL(for: g4).path))
        #expect(FileManager.default.fileExists(atPath: store.imageURL(for: g1).path))

        // Verify new project integrity, renumbering, files, and Current Best carryover
        let splitProj = result.newProject
        #expect(splitProj.parentProjectId == source.id)
        #expect(splitProj.generations.count == 2)
        #expect(splitProj.currentBestGenerationId == g4.id)
        #expect(splitProj.generations.allSatisfy { $0.projectId == splitProj.id })
        let movedG3 = try #require(splitProj.generations.first(where: { $0.id == g3.id }))
        let movedG4 = try #require(splitProj.generations.first(where: { $0.id == g4.id }))
        #expect(movedG3.sequenceCode == "img00001")
        #expect(movedG4.sequenceCode == "img00002")
        #expect(movedG4.parentGenerationId == g3.id)
        #expect(FileManager.default.fileExists(atPath: store.imageURL(for: movedG3).path))
        #expect(FileManager.default.fileExists(atPath: store.imageURL(for: movedG4).path))
        #expect(FileManager.default.fileExists(atPath: store.referenceURL(projectId: splitProj.id, filename: refA.filename).path))
        #expect(FileManager.default.fileExists(atPath: store.maskURL(projectId: splitProj.id, filename: maskFn).path))

        // Verify isolated Craft Report & Process Card PNG for ONLY the split piece
        let summary = CraftProvenanceAnalyzer.computeSummary(for: splitProj)
        #expect(summary.totalGenerations == 2)
        #expect(summary.baseCompositions == 1)
        #expect(summary.editPasses == 1)
        #expect(summary.heroGenerationId == g4.id)

        let frames = [
            CraftProcessCardRenderer.MilestoneFrame(label: movedG3.sequenceCode, badge: "Base", isEdit: false, isFinal: false, imageURL: store.imageURL(for: movedG3)),
            CraftProcessCardRenderer.MilestoneFrame(label: movedG4.sequenceCode, badge: "Final", isEdit: true, isFinal: true, imageURL: store.imageURL(for: movedG4))
        ]
        let cardData = try #require(CraftProcessCardRenderer.renderPNG(
            summary: summary,
            analysis: splitProj.draft.craftAnalysis,
            heroImageURL: store.imageURL(for: movedG4),
            heroCode: movedG4.sequenceCode,
            milestones: frames
        ))
        let srcImg = try #require(CGImageSourceCreateWithData(cardData as CFData, nil))
        let cg = try #require(CGImageSourceCreateImageAtIndex(srcImg, 0, nil))
        #expect(cg.width == 1800 && cg.height > 900)
    }

    @Test("Forking a project (Copy mode + Lineage selection) leaves original untouched")
    func testForkProjectCopyAndLineage() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("atelier-split-copy-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = ProjectStore(rootDirectory: tmp)

        let sourceId = UUID()
        let t0 = Date(timeIntervalSince1970: 1_700_020_000)
        let g1 = try makeGeneration(store: store, projectId: sourceId, seq: 1, prompt: "Base sketch", seed: 1, r: 0.2, g: 0.2, b: 0.2, createdAt: t0)
        let g2 = try makeGeneration(store: store, projectId: sourceId, seq: 2, prompt: "Side tangent", seed: 2, r: 0.5, g: 0.1, b: 0.1, createdAt: t0.addingTimeInterval(30))
        let g3 = try makeGeneration(store: store, projectId: sourceId, seq: 3, prompt: "Refined from g1", seed: 3, r: 0.2, g: 0.6, b: 0.3, parentGenerationId: g1.id, createdAt: t0.addingTimeInterval(60))
        let g4 = try makeGeneration(store: store, projectId: sourceId, seq: 4, prompt: "Final from g3", seed: 4, r: 0.2, g: 0.8, b: 0.5, parentGenerationId: g3.id, createdAt: t0.addingTimeInterval(90))

        let source = Project(id: sourceId, name: "Master Branch", generations: [g4, g3, g2, g1], nextSequenceNumber: 5)
        try store.save(source)

        // Lineage of g4 should be {g1, g3, g4}, excluding unrelated tangent g2!
        let lineage = ProjectHierarchy.lineageGenerationIds(for: g4.id, in: source)
        #expect(lineage == Set([g1.id, g3.id, g4.id]))
        #expect(!lineage.contains(g2.id))

        let fork = try store.splitProject(
            source: source,
            generationIds: lineage,
            newName: "Focused Branch",
            parentProjectId: source.id,
            mode: .copy,
            renumberSequentially: false
        )

        #expect(fork.newProject.generations.count == 3)
        #expect(fork.newProject.generations.first(where: { $0.id == g4.id })?.sequenceCode == "img00004")
        // Original untouched on disk and in struct
        #expect(fork.updatedSource.generations.count == 4)
        #expect(FileManager.default.fileExists(atPath: store.imageURL(for: g4).path))
        let reloaded = try store.loadAllProjects()
        #expect(reloaded.count == 2)
        #expect(reloaded.first(where: { $0.id == sourceId })?.generations.count == 4)
    }

    @Test("Batch exporting Current Best images from a master project exports all nested subprojects in both Recipe and Clean PNG formats")
    func testExportCurrentBestFromMasterSubtree() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("atelier-export-best-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = ProjectStore(rootDirectory: tmp.appendingPathComponent("Projects"))

        let t0 = Date(timeIntervalSince1970: 1_700_030_000)
        let master = Project(name: "Intrastellar Images", createdAt: t0, updatedAt: t0)
        let medId = UUID()
        let gunId = UUID()
        let planetId = UUID()
        let forkId = UUID()
        let outsideId = UUID()

        let gMed = try makeGeneration(store: store, projectId: medId, seq: 12, prompt: "Medical bay best", seed: 501, r: 0.1, g: 0.4, b: 0.7, title: "Hero MedBay", createdAt: t0)
        let gGun = try makeGeneration(store: store, projectId: gunId, seq: 7, prompt: "Bubble gun best", seed: 502, r: 0.8, g: 0.2, b: 0.2, createdAt: t0)
        let gPlanet = try makeGeneration(store: store, projectId: planetId, seq: 3, prompt: "Planet draft (not best)", seed: 503, r: 0.3, g: 0.6, b: 0.3, createdAt: t0)
        let gFork = try makeGeneration(store: store, projectId: forkId, seq: 2, prompt: "Bubble gun alt best", seed: 504, r: 0.9, g: 0.7, b: 0.1, createdAt: t0)
        let gOutside = try makeGeneration(store: store, projectId: outsideId, seq: 1, prompt: "Unrelated test best", seed: 999, r: 0.5, g: 0.5, b: 0.5, createdAt: t0)

        let med = Project(id: medId, name: "Medical Bay", parentProjectId: master.id, currentBestGenerationId: gMed.id, generations: [gMed], nextSequenceNumber: 13)
        let gun = Project(id: gunId, name: "Bubble Gun", parentProjectId: master.id, currentBestGenerationId: gGun.id, generations: [gGun], nextSequenceNumber: 8)
        let planet = Project(id: planetId, name: "Planet View", parentProjectId: master.id, currentBestGenerationId: nil, generations: [gPlanet], nextSequenceNumber: 4)
        // Intentionally give nested fork the same name as a sibling to verify collision-free flat export!
        let fork = Project(id: forkId, name: "Bubble Gun", parentProjectId: gunId, currentBestGenerationId: gFork.id, generations: [gFork], nextSequenceNumber: 3)
        let outside = Project(id: outsideId, name: "Tests", parentProjectId: nil, currentBestGenerationId: gOutside.id, generations: [gOutside], nextSequenceNumber: 2)

        let allProjects = [master, med, gun, planet, fork, outside]
        for p in allProjects { try store.save(p) }

        // 1. Flat export with Embedded Recipe scoped to "Intrastellar Images"
        let flatOut = tmp.appendingPathComponent("ExportFlatRecipe", isDirectory: true)
        let flatRes = try store.exportCurrentBestImages(
            rootedAt: master.id,
            in: allProjects,
            to: flatOut,
            includeSubprojects: true,
            format: .pngWithRecipe,
            organizeIntoSubfolders: false
        )
        #expect(flatRes.entries.count == 3) // med, gun, fork (excludes planet with nil best, and excludes outside "Tests")
        #expect(flatRes.skippedProjectCount == 2) // master itself + planet
        #expect(!flatRes.entries.contains(where: { $0.projectId == outsideId }))
        // Every exported file exists on disk with intact embedded recipe!
        for entry in flatRes.entries {
            let data = try Data(contentsOf: entry.destinationURL)
            let recipe = try #require(try PNGMetadataCodec.extractRecipe(from: data))
            #expect(recipe == entry.record.recipe)
        }
        // Distinct destination URLs even with duplicate project names
        #expect(Set(flatRes.entries.map(\.destinationURL)).count == 3)

        // 2. Subfolder-mirrored Clean PNG export (no metadata)
        let cleanOut = tmp.appendingPathComponent("ExportCleanFolders", isDirectory: true)
        let cleanRes = try store.exportCurrentBestImages(
            rootedAt: master.id,
            in: allProjects,
            to: cleanOut,
            includeSubprojects: true,
            format: .cleanPNG,
            organizeIntoSubfolders: true
        )
        #expect(cleanRes.entries.count == 3)
        let forkEntry = try #require(cleanRes.entries.first(where: { $0.projectId == forkId }))
        // Nested fork under Bubble Gun should live inside "Bubble Gun/" subfolder
        #expect(forkEntry.destinationURL.deletingLastPathComponent().lastPathComponent == "Bubble Gun")
        for entry in cleanRes.entries {
            let data = try Data(contentsOf: entry.destinationURL)
            #expect(try PNGMetadataCodec.extractRecipe(from: data) == nil)
            #expect(try PNGMetadataCodec.readTextChunks(from: data).isEmpty)
            let src = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let img = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
            #expect(img.width == 96 && img.height == 96)
        }
    }

    @MainActor
    @Test("StudioViewModel enforces single Current Best, safe parent deletion, split workflow, and SwiftUI views render cleanly")
    func testViewModelWorkflowsAndSwiftUIRendering() throws {
        _ = NSApplication.shared
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("atelier-vm-org-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = ProjectStore(rootDirectory: tmp.appendingPathComponent("Projects"))
        let vm = StudioViewModel(
            projectStore: store,
            settings: AppSettings(modelsDirectoryPath: tmp.path, engineBinaryPath: "/nonexistent")
        )

        // Create master project + nested subproject
        vm.createProject(name: "Intrastellar Images")
        let masterId = try #require(vm.activeProjectId)
        vm.createProject(name: "Medical Bay", parentProjectId: masterId)
        let medId = try #require(vm.activeProjectId)

        #expect(vm.projectBreadcrumb(for: medId) == "Intrastellar Images › Medical Bay")

        // Add two generations and test single Current Best enforcement + rejection clearing
        let t0 = Date()
        let g1 = try makeGeneration(store: store, projectId: medId, seq: 1, prompt: "Med bay v1", seed: 11, r: 0.2, g: 0.4, b: 0.6, createdAt: t0)
        let g2 = try makeGeneration(store: store, projectId: medId, seq: 2, prompt: "Med bay v2", seed: 22, r: 0.3, g: 0.6, b: 0.9, createdAt: t0.addingTimeInterval(30))
        vm.mutateProject(id: medId, immediateSave: true) { p in
            p.generations = [g2, g1]
            p.draft.selectedGenerationId = g2.id
            p.nextSequenceNumber = 3
        }

        vm.setCurrentBest(g1)
        #expect(vm.activeProject?.currentBestGenerationId == g1.id)
        vm.setCurrentBest(g2)
        // Strictly one Current Best per project
        #expect(vm.activeProject?.currentBestGenerationId == g2.id)
        #expect(vm.activeProject?.draft.craftAnalysis.heroGenerationId == g2.id)

        // Marking Current Best as Rejected clears Current Best cleanly
        vm.toggleRejection(for: g2.id)
        #expect(vm.activeProject?.currentBestGenerationId == nil)

        // Re-setting Current Best clears Rejected flag automatically
        vm.setCurrentBest(g2)
        #expect(vm.activeProject?.currentBestGenerationId == g2.id)
        #expect(vm.activeProject?.generations.first(where: { $0.id == g2.id })?.annotation.isRejected == false)

        // Split via ViewModel switches active project to the new branch
        let splitProj = try #require(vm.splitProject(
            sourceId: medId,
            generationIds: [g2.id],
            newName: "Medical Bay — Fork",
            parentProjectId: masterId,
            mode: .copy
        ))
        #expect(vm.activeProjectId == splitProj.id)
        #expect(splitProj.parentProjectId == masterId)
        #expect(vm.currentBestCount(inSubtreeOf: masterId) == 2) // Medical Bay + Fork

        // Render Sidebar, Split Sheet, and Export Best Sheet cleanly in NSWindows
        let splitCtx = ProjectSplitSheetContext(sourceProjectId: medId, anchorGenerationId: g2.id)
        let views: [AnyView] = [
            AnyView(ProjectSidebarView(vm: vm)),
            AnyView(ProjectSplitSheetView(vm: vm, context: splitCtx)),
            AnyView(ExportCurrentBestSheetView(vm: vm))
        ]
        for v in views {
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 620), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            win.contentView = NSHostingView(rootView: v)
            win.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            win.orderOut(nil)
        }

        // Deleting master project safely promotes its child subprojects instead of losing them!
        vm.deleteProject(id: masterId)
        #expect(!vm.projects.contains(where: { $0.id == masterId }))
        let preservedMed = try #require(vm.projects.first(where: { $0.id == medId }))
        let preservedFork = try #require(vm.projects.first(where: { $0.id == splitProj.id }))
        #expect(preservedMed.parentProjectId == nil)
        #expect(preservedFork.parentProjectId == nil)
    }
}
