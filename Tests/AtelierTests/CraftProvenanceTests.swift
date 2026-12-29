import AppKit
import Foundation
import ImageIO
import StudioCore
import StudioEngine
import StudioExtensions
import StudioUI
import SwiftUI
import Testing
import UniformTypeIdentifiers

@Suite("Craft & Provenance Report Tests")
struct CraftProvenanceTests {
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

    @Test("Honest word-diff excludes seed re-rolls and never double-counts when switching between base & edit streams")
    func testHonestWordDiffAndSessionClustering() {
        let projId = UUID()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let basePrompt1 = "A pilot in a black flight suit sits inside a starship medical bay" // 13 words
        let basePrompt2 = "A pilot in a black flight suit with silver trim sits inside a starship medical bay" // +3 words ("with silver trim")
        let editPrompt1 = "Remove the red patch from the green jacket" // 8 words

        // 5 generations across 2 sessions (separated by 2 hours):
        // 1. Base 1 (13 words)
        // 2. Seed re-roll of Base 1 (0 new words!)
        // 3. Base 2 (+3 words)
        // 4. Edit 1 (+8 edit words, masked)
        // 5. Return to Base 2 (0 new words — MUST NOT re-count the 16-word base prompt!)
        let gens: [GenerationRecord] = [
            GenerationRecord(
                projectId: projId, createdAt: t0,
                recipe: GenerationRecipe(prompt: basePrompt1, seed: 1, modelDisplayName: "Krea 2"),
                imageFilename: "g1.png", durationSeconds: 30, sequenceNumber: 1
            ),
            GenerationRecord(
                projectId: projId, createdAt: t0.addingTimeInterval(60),
                recipe: GenerationRecipe(prompt: basePrompt1, seed: 2, modelDisplayName: "Krea 2"),
                imageFilename: "g2.png", durationSeconds: 30, sequenceNumber: 2
            ),
            GenerationRecord(
                projectId: projId, createdAt: t0.addingTimeInterval(150),
                recipe: GenerationRecipe(prompt: basePrompt2, seed: 3, modelDisplayName: "Krea 2"),
                imageFilename: "g3.png", durationSeconds: 30, sequenceNumber: 3,
                annotation: GenerationAnnotation(isFavorite: true)
            ),
            // 2-hour idle gap -> Session 2!
            GenerationRecord(
                projectId: projId, createdAt: t0.addingTimeInterval(7200),
                recipe: GenerationRecipe(
                    prompt: editPrompt1, seed: 4, modelDisplayName: "Qwen 2.1",
                    referenceImages: [ReferenceImageRef(filename: "g3.png", label: "Src", role: .canvas)],
                    hasMask: true
                ),
                imageFilename: "g4.png", durationSeconds: 35, sequenceNumber: 4
            ),
            GenerationRecord(
                projectId: projId, createdAt: t0.addingTimeInterval(7300),
                recipe: GenerationRecipe(prompt: basePrompt2, seed: 5, modelDisplayName: "Krea 2"),
                imageFilename: "g5.png", durationSeconds: 30, sequenceNumber: 5
            )
        ]

        let project = Project(id: projId, name: "Test Craft", generations: gens, nextSequenceNumber: 6)
        let summary = CraftProvenanceAnalyzer.computeSummary(for: project)

        #expect(summary.totalGenerations == 5)
        #expect(summary.baseCompositions == 4)
        #expect(summary.editPasses == 1)
        #expect(summary.maskedEditPasses == 1)
        #expect(summary.uniquePrompts == 3)
        #expect(summary.peakPromptWords == 16)
        // Exact diff: 13 + 0 + 3 + 8 + 0 = 24 words (NEVER 13+13+16+8+16 = 66!)
        #expect(summary.netWordsAuthored == 24)
        #expect(summary.sessionCount == 2)
        // Active time must exclude the 2-hour idle gap!
        #expect(summary.activeStudioSeconds < 1000)
        #expect(summary.calendarSpanSeconds == 7300)
        #expect(summary.gpuRenderSeconds == 155)
        #expect(summary.favoriteCount == 1)
    }

    @Test("LLM Design Element parser extracts categories and grounds word & edit counts deterministically")
    func testDesignElementParsingAndGrounding() {
        let projId = UUID()
        let basePrompt = """
        An injured pilot sits on a medical bench wearing a tight black glossy flight suit.
        A standing male doctor in a white jacket holds a tablet.
        A wheeled medical robot with glowing eyes stands near a laser rifle.
        """
        let gens: [GenerationRecord] = [
            GenerationRecord(
                projectId: projId,
                recipe: GenerationRecipe(prompt: basePrompt, seed: 1),
                imageFilename: "g1.png", durationSeconds: 20, sequenceNumber: 1
            ),
            GenerationRecord(
                projectId: projId,
                recipe: GenerationRecipe(
                    prompt: "Remove the extra dark mark above the male doctor's eyebrow",
                    seed: 2,
                    referenceImages: [ReferenceImageRef(filename: "g1.png", label: "Src", role: .canvas)],
                    hasMask: true
                ),
                imageFilename: "g2.png", durationSeconds: 25, sequenceNumber: 2
            ),
            GenerationRecord(
                projectId: projId,
                recipe: GenerationRecipe(
                    prompt: "Add a mechanical arm to the wheeled medical robot",
                    seed: 3,
                    referenceImages: [ReferenceImageRef(filename: "g2.png", label: "Src", role: .canvas)],
                    hasMask: true
                ),
                imageFilename: "g3.png", durationSeconds: 25, sequenceNumber: 3
            )
        ]
        let project = Project(id: projId, name: "MedTest", generations: gens, nextSequenceNumber: 4)

        let mockLLMOutput = """
        ```json
        {
          "elements": [
            {"name": "Injured Pilot", "category": "Character", "summary": "Pilot seated on medical bench", "keywords": ["injured pilot", "bench", "black glossy flight suit"], "words_in_master": 14, "edit_passes": 0},
            {"name": "Standing Male Doctor", "category": "Character", "summary": "Doctor in white jacket with tablet", "keywords": ["male doctor", "white jacket", "tablet", "eyebrow"], "words_in_master": 11, "edit_passes": 1},
            {"name": "Wheeled Medical Robot", "category": "Robot / Vehicle", "summary": "Medical robot with glowing eyes", "keywords": ["medical robot", "glowing eyes", "mechanical arm"], "words_in_master": 10, "edit_passes": 1}
          ]
        }
        ```
        """

        let elements = CraftProvenanceAnalyzer.parseAndGroundDesignElements(rawOutput: mockLLMOutput, project: project)
        #expect(elements.count == 3)
        let doctor = elements.first(where: { $0.name == "Standing Male Doctor" })
        let robot = elements.first(where: { $0.name == "Wheeled Medical Robot" })
        #expect(doctor?.category == .character)
        #expect(doctor?.editPasses == 1)
        #expect((doctor?.wordsAuthored ?? 0) > 10)
        #expect(robot?.category == .robot)
        #expect(robot?.editPasses == 1)
    }

    @MainActor
    @Test("CraftProcessCardRenderer exports valid 1800px editorial PNG and CraftReportSheetView renders cleanly")
    func testProcessCardPNGRenderAndSheetUI() throws {
        _ = NSApplication.shared
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("atelier-craft-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = ProjectStore(rootDirectory: tmp.appendingPathComponent("Projects"))
        let vm = StudioViewModel(projectStore: store, settings: AppSettings(modelsDirectoryPath: tmp.path, engineBinaryPath: "/nonexistent"))
        let projectId = try #require(vm.activeProjectId)

        let png1 = try makeSolidPNG(width: 256, height: 256, r: 0.2, g: 0.5, b: 0.7)
        let png2 = try makeSolidPNG(width: 256, height: 256, r: 0.7, g: 0.3, b: 0.4)
        let id1 = UUID(), id2 = UUID()
        let fn1 = try store.saveGeneratedImage(pngData: png1, recipe: GenerationRecipe(prompt: "Base pilot"), projectId: projectId, recordId: id1)
        let fn2 = try store.saveGeneratedImage(pngData: png2, recipe: GenerationRecipe(prompt: "Edit jacket", hasMask: true), projectId: projectId, recordId: id2)

        let rec1 = GenerationRecord(id: id1, projectId: projectId, createdAt: Date().addingTimeInterval(-300), recipe: GenerationRecipe(prompt: "A pilot in a green metallic jacket inside a medical bay", modelDisplayName: "Krea 2 Turbo"), imageFilename: fn1, durationSeconds: 28, sequenceNumber: 1)
        let rec2 = GenerationRecord(id: id2, projectId: projectId, createdAt: Date(), recipe: GenerationRecipe(prompt: "Remove the red patch from the green jacket", modelDisplayName: "Qwen 2.1 Turbo", referenceImages: [ReferenceImageRef(filename: fn1, label: "Src", role: .canvas)], hasMask: true), imageFilename: fn2, durationSeconds: 32, sequenceNumber: 2)

        vm.mutateActiveProject(immediateSave: true) { p in
            p.generations = [rec2, rec1]
            p.draft.selectedGenerationId = id2
            p.draft.craftAnalysis = CraftAnalysisDocument(
                elements: [
                    DesignElementCraftEntry(name: "Pilot", category: .character, summary: "Main character", wordsAuthored: 42, promptRevisions: 3, editPasses: 1),
                    DesignElementCraftEntry(name: "Green Metallic Jacket", category: .costume, summary: "Flight jacket", wordsAuthored: 36, promptRevisions: 2, editPasses: 2)
                ],
                analyzedAt: Date(),
                analyzedGenerationCount: 2,
                artistNote: "Sci-fi graphic novel keyframe developed iteratively."
            )
        }

        let project = try #require(vm.activeProject)
        let summary = CraftProvenanceAnalyzer.computeSummary(for: project)
        let frames = [
            CraftProcessCardRenderer.MilestoneFrame(label: "img00001", badge: "Base", isEdit: false, isFinal: false, imageURL: store.imageURL(for: rec1)),
            CraftProcessCardRenderer.MilestoneFrame(label: "img00002", badge: "Final", isEdit: true, isFinal: true, imageURL: store.imageURL(for: rec2))
        ]
        let cardPNG = try #require(CraftProcessCardRenderer.renderPNG(
            summary: summary,
            analysis: project.draft.craftAnalysis,
            heroImageURL: store.imageURL(for: rec2),
            heroCode: rec2.sequenceCode,
            milestones: frames
        ))
        let src = try #require(CGImageSourceCreateWithData(cardPNG as CFData, nil))
        let cg = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        #expect(cg.width == 1800)
        #expect(cg.height > 900)

        // Render SwiftUI CraftReportSheetView cleanly in an NSWindow
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 740), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        window.contentView = NSHostingView(rootView: CraftReportSheetView(vm: vm))
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }

    @Test("Live Proof: Analyze Medical bay with real local MLX LLM and render real 1800px Process Card PNG")
    func testLiveMedicalBayProcessCardExport() async throws {
        guard ProcessInfo.processInfo.environment["ATELIER_RENDER_MEDBAY_CARD"] == "1" else { return }

        let store = ProjectStore()
        let projects = try store.loadAllProjects()
        let medbay = try #require(projects.first(where: { $0.name == "Medical bay" }))
        let settings = AppSettings.load()

        let analyzer = CraftProvenanceAnalyzer()
        let analysis = try await analyzer.analyzeDesignElements(project: medbay, settings: settings)
        let summary = CraftProvenanceAnalyzer.computeSummary(for: medbay)

        print("[MEDBAY-CRAFT] gens=\(summary.totalGenerations) base=\(summary.baseCompositions) edits=\(summary.editPasses) words=\(summary.netWordsAuthored) active=\(ProjectCraftSummary.formatDuration(summary.activeStudioSeconds)) span=\(ProjectCraftSummary.formatDuration(summary.calendarSpanSeconds))")
        print("[MEDBAY-CRAFT] Extracted \(analysis.elements.count) design elements:")
        for el in analysis.elements {
            print("  - [\(el.category.rawValue)] \(el.name): \(el.wordsAuthored)w, \(el.promptRevisions) rev, \(el.editPasses) edits")
        }
        #expect(analysis.elements.count >= 5)

        let byId = Dictionary(uniqueKeysWithValues: medbay.generations.map { ($0.id, $0) })
        let hero = summary.heroGenerationId.flatMap { byId[$0] }
        let frames: [CraftProcessCardRenderer.MilestoneFrame] = summary.milestoneGenerationIds.compactMap { id in
            guard let rec = byId[id] else { return nil }
            let isFinal = (rec.id == hero?.id)
            let isEdit = CraftProvenanceAnalyzer.isEditGeneration(rec)
            return CraftProcessCardRenderer.MilestoneFrame(
                label: rec.sequenceCode,
                badge: isFinal ? "Final" : (isEdit ? "Edit" : "Base"),
                isEdit: isEdit,
                isFinal: isFinal,
                imageURL: store.imageURL(for: rec)
            )
        }

        let png = try #require(CraftProcessCardRenderer.renderPNG(
            summary: summary,
            analysis: analysis,
            heroImageURL: hero.map { store.imageURL(for: $0) },
            heroCode: hero?.sequenceCode ?? "img00000",
            milestones: frames
        ))
        let outDir = ProcessInfo.processInfo.environment["ATELIER_TEST_OUTPUT_DIR"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let outURL = outDir.appendingPathComponent("process_card_live.png")
        try png.write(to: outURL, options: .atomic)
        print("[MEDBAY-CRAFT] Rendered real Process Card PNG to \(outURL.path) (\(png.count) bytes)")
    }
}
