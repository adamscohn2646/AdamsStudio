import AppKit
import CoreGraphics
import Foundation
import ImageIO
import StudioCore
import StudioEngine
import StudioExtensions
import StudioUI
import SwiftUI
import Testing
import UniformTypeIdentifiers

@Suite("Empirical Bug Audit & Regression Proof Suite")
struct AuditEmpiricalBugTests {

    // MARK: - Helpers

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeTestPNG(width: Int = 64, height: Int = 64) throws -> Data {
        try #require(PoseEngine.renderPosePNG(pose: PoseDocument(), width: width, height: height, style: .openPoseSkeleton))
    }

    private func makeTestJPEG(width: Int = 64, height: Int = 64) throws -> Data {
        let pngData = try makeTestPNG(width: width, height: height)
        let src = try #require(CGImageSourceCreateWithData(pngData as CFData, nil))
        let cgImg = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImg, nil)
        #expect(CGImageDestinationFinalize(dest))
        return out as Data
    }

    private func makeExecutableScript(in dir: URL, name: String, body: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try body.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    // MARK: - Bug #1: Swift Exclusivity Crash (SIGABRT) in addReferenceImage

    @MainActor
    @Test("Bug #1 (SIGABRT Crash): addReferenceImage must not violate Swift exclusivity by reading self.projects inside mutateActiveProject")
    func testBug1_AddReferenceImageExclusivityCrash() throws {
        let tmp = try makeTempDir("atelier-bug1")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let pngURL = tmp.appendingPathComponent("ref.png")
        try makeTestPNG().write(to: pngURL)

        let store = ProjectStore(rootDirectory: tmp.appendingPathComponent("Projects"))
        let settings = AppSettings(modelsDirectoryPath: tmp.path, engineBinaryPath: "/nonexistent")
        let vm = StudioViewModel(projectStore: store, settings: settings)
        vm.mutateActiveProject(immediateSave: true) { p in
            p.draft.recipe.modelFile = "qwen_image_2.1_turbo_i8x.ckpt"
            p.draft.recipe.strength = 0.75
        }

        // Before fix: crashes immediately with SIGABRT (simultaneous access to StudioViewModel.projects).
        vm.addReferenceImage(from: pngURL, role: .moodboard, customLabel: "Test Ref")

        #expect(vm.activeProject?.draft.recipe.referenceImages.count == 1)
        #expect(vm.activeProject?.draft.recipe.strength == 1.0)
    }

    // MARK: - Bug #2: Fatal Range Crash in SpecVerificationService.extractJSONObject

    @Test("Bug #2 (Fatal Crash): extractJSONObject must not crash when '}' precedes '{' in malformed VLM output")
    func testBug2_ExtractJSONObjectReversedBracesCrash() {
        let malformed = "Model error: unexpected token } before {"
        // Before fix: Fatal error: Range requires lowerBound <= upperBound
        let extracted = SpecVerificationService.extractJSONObject(from: malformed)
        #expect(!extracted.isEmpty)

        let spec = SpecVerificationService.starterTemplate()
        let report = SpecVerificationService.parseReport(rawOutput: malformed, spec: spec, modelID: "test-vlm")
        #expect(report.verdicts.count == spec.requirements.count)
        #expect(report.verdicts.allSatisfy { $0.status == .uncertain })
    }

    // MARK: - Bug #3: Non-Transitive Sort Comparator in LayoutEngine.compileKreaPrompt

    @Test("Bug #3 (Strict Weak Ordering Violation): LayoutEngine.compileKreaPrompt must produce identical ordering for all input permutations")
    func testBug3_LayoutEngineSortStrictWeakOrdering() {
        // Three foreground regions where |A.x - B.x| = 0.05 <= 0.08, |B.x - C.x| = 0.05 <= 0.08,
        // but |A.x - C.x| = 0.10 > 0.08 — previously created cycle C < B < A < C!
        let regA = LayoutRegion(
            label: "A", paragraphText: "Alpha subject.",
            x: 0.10, y: 0.10, width: 0.20, height: 0.20, depth: .foreground
        ) // centerX = 0.20, centerY = 0.20
        let regB = LayoutRegion(
            label: "B", paragraphText: "Beta subject.",
            x: 0.15, y: 0.40, width: 0.20, height: 0.20, depth: .foreground
        ) // centerX = 0.25, centerY = 0.50
        let regC = LayoutRegion(
            label: "C", paragraphText: "Gamma subject.",
            x: 0.20, y: 0.70, width: 0.20, height: 0.20, depth: .foreground
        ) // centerX = 0.30, centerY = 0.80

        let permutations: [[LayoutRegion]] = [
            [regA, regB, regC],
            [regA, regC, regB],
            [regB, regA, regC],
            [regB, regC, regA],
            [regC, regA, regB],
            [regC, regB, regA]
        ]

        let compiledOutputs = permutations.map { regs in
            LayoutEngine.compileKreaPrompt(from: LayoutDocument(
                cameraFraming: "wide shot",
                globalStyleParagraph: "oil painting",
                regions: regs
            ))
        }

        // Strict weak ordering guarantees every permutation compiles to the exact same deterministic prompt!
        let uniqueOutputs = Set(compiledOutputs)
        #expect(uniqueOutputs.count == 1, "Comparator produced \(uniqueOutputs.count) different orders across permutations of the same 3 regions!")
    }

    // MARK: - Bug #4: 64KB Unix Pipe Deadlock in MLXVLMProvider

    @Test("Bug #4 (Pipe Deadlock Hang): MLXVLMProvider must drain >64KB stdout/stderr without deadlocking")
    func testBug4_MLXVLMProviderPipeDeadlock() async throws {
        let tmp = try makeTempDir("atelier-bug4")
        defer { try? FileManager.default.removeItem(at: tmp) }

        // Emits ~120KB of banner/warning noise to stdout AND ~80KB to stderr before the answer —
        // exceeds macOS's 64KB kernel pipe buffer and deadlocks any Process that waits before reading!
        let script = try makeExecutableScript(in: tmp, name: "mock_mlx_vlm.sh", body: """
        #!/bin/sh
        python3 -c '
        import sys
        sys.stderr.write("WARN " * 20000 + "\\n")
        sys.stderr.flush()
        sys.stdout.write("NOISE " * 20000 + "\\n")
        sys.stdout.write("==========\\n")
        sys.stdout.write("Clean VLM response after heavy output.\\n")
        sys.stdout.write("==========\\n")
        sys.stdout.flush()
        '
        """)

        let provider = MLXVLMProvider(binaryPath: script.path, modelID: "mock-model", offlineOnly: true)

        enum RaceOutcome: Sendable {
            case answer(String)
            case timedOut
        }

        let outcome: RaceOutcome = try await withThrowingTaskGroup(of: RaceOutcome.self) { group in
            group.addTask {
                let ans = try await provider.queryText(prompt: "hello", maxTokens: 100)
                return .answer(ans)
            }
            group.addTask {
                try await Task.sleep(for: .seconds(3))
                return .timedOut
            }
            let first = try await group.next()!
            group.cancelAll()
            return first
        }

        guard case .answer(let text) = outcome else {
            Issue.record("MLXVLMProvider DEADLOCKED when subprocess wrote >64KB to stdout/stderr pipes!")
            return
        }
        #expect(text == "Clean VLM response after heavy output.")
    }

    // MARK: - Bug #5: Broken Reference Reordering with Mixed Roles

    @MainActor
    @Test("Bug #5 (Broken Reference Reordering): moveReferenceImage must reorder references consistently with Canvas-first display order")
    func testBug5_ReferenceReorderingWithMixedRoles() throws {
        let tmp = try makeTempDir("atelier-bug5")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = ProjectStore(rootDirectory: tmp.appendingPathComponent("Projects"))
        let settings = AppSettings(modelsDirectoryPath: tmp.path, engineBinaryPath: "/nonexistent")
        let vm = StudioViewModel(projectStore: store, settings: settings)

        let refA = ReferenceImageRef(filename: "a.png", label: "Moodboard A", role: .moodboard)
        let refB = ReferenceImageRef(filename: "b.png", label: "Canvas B", role: .canvas)
        let refC = ReferenceImageRef(filename: "c.png", label: "Moodboard C", role: .moodboard)

        vm.mutateActiveProject(immediateSave: true) { p in
            p.draft.recipe.referenceImages = [refA, refB, refC]
        }

        // Displayed / dispatched Canvas-first order is: [Canvas B (Img 1), Moodboard A (Img 2), Moodboard C (Img 3)].
        // Clicking "<" (direction: -1) on Moodboard C MUST move C ahead of A -> [Canvas B, Moodboard C, Moodboard A]!
        vm.moveReferenceImage(id: refC.id, direction: -1)

        let afterMove = vm.activeProject?.draft.recipe.referenceImages ?? []
        let canonicalAfter = afterMove.sorted { ($0.role == .canvas ? 0 : 1) < ($1.role == .canvas ? 0 : 1) }
        #expect(canonicalAfter.map(\.id) == [refB.id, refC.id, refA.id],
                "Expected [Canvas B, Moodboard C, Moodboard A], got \(canonicalAfter.map(\.label))")
    }

    // MARK: - Bug #6: Async Project-Switch Cross-Project Corruption & Data Loss

    @MainActor
    @Test("Bug #6a (Cross-Project Corruption): switching projects during async spec extraction must write to originating project, not new active project")
    func testBug6_AsyncProjectSwitchCorruption() async throws {
        let tmp = try makeTempDir("atelier-bug6")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let script = try makeExecutableScript(in: tmp, name: "slow_mock_vlm.sh", body: """
        #!/bin/sh
        sleep 0.35
        cat <<'EOF'
        ==========
        {"title":"Project A Extracted Spec","brief":"Brief for A","style_notes":"Oil","composition_notes":"","lighting_notes":"","requirements":[{"category":"Subject","priority":"Critical","description":"Red rocket","avoid":false}]}
        ==========
        EOF
        """)

        let store = ProjectStore(rootDirectory: tmp.appendingPathComponent("Projects"))
        let settings = AppSettings(
            modelsDirectoryPath: tmp.path,
            engineBinaryPath: "/nonexistent",
            vlmProviderKind: .mlxVLM,
            vlmModelID: "mock-vlm",
            vlmBinaryPath: script.path
        )
        let vm = StudioViewModel(projectStore: store, settings: settings)
        let projectAId = try #require(vm.activeProjectId)
        vm.mutateActiveProject(immediateSave: true) { p in
            p.name = "Project A"
            p.draft.specDocument = ImageSpecDocument(title: "Original A Spec")
        }

        vm.createProject(name: "Project B")
        let projectBId = try #require(vm.activeProjectId)
        vm.mutateActiveProject(immediateSave: true) { p in
            p.draft.specDocument = ImageSpecDocument(title: "Original B Spec")
        }

        // Switch back to Project A and kick off async spec extraction
        vm.selectProject(id: projectAId)
        vm.specNaturalLanguageInput = "Red rocket in oil paint"
        vm.extractSpecFromNaturalLanguage(merge: false)

        // Immediately switch to Project B while the LLM subprocess is running!
        vm.selectProject(id: projectBId)

        // Wait for async extraction to finish
        for _ in 0..<40 {
            if !vm.isExtractingSpec { break }
            try await Task.sleep(for: .milliseconds(50))
        }

        let projA = try #require(vm.projects.first(where: { $0.id == projectAId }))
        let projB = try #require(vm.projects.first(where: { $0.id == projectBId }))

        #expect(projA.draft.specDocument.title == "Project A Extracted Spec",
                "Project A lost its extracted spec! Got: \(projA.draft.specDocument.title)")
        #expect(projB.draft.specDocument.title == "Original B Spec",
                "Project B was corrupted with Project A's spec! Got: \(projB.draft.specDocument.title)")
    }

    @MainActor
    @Test("Bug #6b (Data Loss): switching projects during async interrogation must still attach result to originating generation")
    func testBug6b_AsyncInterrogationProjectSwitchLoss() async throws {
        let tmp = try makeTempDir("atelier-bug6b")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let script = try makeExecutableScript(in: tmp, name: "slow_interrogate.sh", body: """
        #!/bin/sh
        sleep 0.35
        echo "=========="
        echo "Observed a glowing brass lantern."
        echo "=========="
        """)

        let store = ProjectStore(rootDirectory: tmp.appendingPathComponent("Projects"))
        let settings = AppSettings(
            modelsDirectoryPath: tmp.path,
            engineBinaryPath: "/nonexistent",
            vlmProviderKind: .mlxVLM,
            vlmModelID: "mock-vlm",
            vlmBinaryPath: script.path
        )
        let vm = StudioViewModel(projectStore: store, settings: settings)
        let projectAId = try #require(vm.activeProjectId)

        let recId = UUID()
        let filename = try store.saveGeneratedImage(
            pngData: try makeTestPNG(),
            recipe: GenerationRecipe(prompt: "Lantern"),
            projectId: projectAId,
            recordId: recId
        )
        let record = GenerationRecord(
            id: recId,
            projectId: projectAId,
            recipe: GenerationRecipe(prompt: "Lantern"),
            imageFilename: filename,
            durationSeconds: 1.0,
            sequenceNumber: 1
        )
        vm.mutateActiveProject(immediateSave: true) { p in
            p.generations = [record]
            p.draft.selectedGenerationId = recId
        }

        vm.createProject(name: "Project B")
        let projectBId = try #require(vm.activeProjectId)
        vm.selectProject(id: projectAId)

        vm.interrogateSelected()
        // Immediately switch to Project B while interrogation runs
        vm.selectProject(id: projectBId)

        for _ in 0..<40 {
            if !vm.isInterrogating { break }
            try await Task.sleep(for: .milliseconds(50))
        }

        let projA = try #require(vm.projects.first(where: { $0.id == projectAId }))
        let updatedRec = try #require(projA.generations.first(where: { $0.id == recId }))
        #expect(updatedRec.interrogations.count == 1, "Interrogation result was silently dropped when user switched projects!")
        #expect(updatedRec.interrogations.first?.outputText == "Observed a glowing brass lantern.")
    }

    // MARK: - Bug #8: Data Integrity & Validation Bugs

    @Test("Bug #8a: SeedGenerator.parseSeed must never return 0 or silently truncate values > UInt32.max")
    func testBug8a_SeedOverflowReturnsZero() {
        // 4294967296 == UInt32.max + 1; UInt32(truncatingIfNeeded: 4294967296) returned 0!
        let parsed = SeedGenerator.parseSeed(from: "4294967296")
        #expect(parsed == nil, "Expected nil for >UInt32.max overflow, got \(String(describing: parsed))")
    }

    @Test("Bug #8b: ProjectStore.storeReferenceImage must not save raw JPEG bytes under a .png filename")
    func testBug8b_StoreReferenceImageJPEGExtensionMismatch() throws {
        let tmp = try makeTempDir("atelier-bug8b")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = ProjectStore(rootDirectory: tmp)
        let projectId = UUID()
        let jpegData = try makeTestJPEG()
        let ref = try store.storeReferenceImage(
            data: jpegData,
            suggestedLabel: "Photo",
            role: .moodboard,
            projectId: projectId
        )

        let savedURL = store.referenceURL(projectId: projectId, filename: ref.filename)
        let savedBytes = try Data(contentsOf: savedURL)
        let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47]
        if ref.filename.lowercased().hasSuffix(".png") {
            #expect(Array(savedBytes.prefix(4)) == pngMagic,
                    "File \(ref.filename) claims to be .png but contains non-PNG header bytes \(Array(savedBytes.prefix(4)))!")
        }
    }

    @MainActor
    @Test("Bug #8c: deleteGeneration must clear dangling placedGenerationId in layoutDocument.regions")
    func testBug8c_DeleteGenerationCleansDanglingLayoutPins() throws {
        let tmp = try makeTempDir("atelier-bug8c")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = ProjectStore(rootDirectory: tmp.appendingPathComponent("Projects"))
        let settings = AppSettings(modelsDirectoryPath: tmp.path, engineBinaryPath: "/nonexistent")
        let vm = StudioViewModel(projectStore: store, settings: settings)
        let projectId = try #require(vm.activeProjectId)

        let recId = UUID()
        let filename = try store.saveGeneratedImage(
            pngData: try makeTestPNG(),
            recipe: GenerationRecipe(prompt: "Pinned"),
            projectId: projectId,
            recordId: recId
        )
        let record = GenerationRecord(
            id: recId, projectId: projectId,
            recipe: GenerationRecipe(prompt: "Pinned"),
            imageFilename: filename, durationSeconds: 1.0, sequenceNumber: 1
        )
        vm.mutateActiveProject(immediateSave: true) { p in
            p.generations = [record]
            p.draft.selectedGenerationId = recId
            p.draft.layoutDocument.regions = [
                LayoutRegion(label: "Hero", paragraphText: "Hero", placedGenerationId: recId)
            ]
        }

        vm.deleteGeneration(record)

        let pinnedId = vm.activeProject?.draft.layoutDocument.regions.first?.placedGenerationId
        #expect(pinnedId == nil, "Dangling placedGenerationId remained in layoutDocument after generation was deleted!")
    }

    @MainActor
    @Test("Bug #8d: runMatrixSweep(.attribute / .loraWeight) must reject sweep when no LoRAs are attached")
    func testBug8d_LoRAWeightSweepWithNoLoRAs() throws {
        let tmp = try makeTempDir("atelier-bug8d")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = ProjectStore(rootDirectory: tmp.appendingPathComponent("Projects"))
        let settings = AppSettings(modelsDirectoryPath: tmp.path, engineBinaryPath: "/nonexistent")
        let vm = StudioViewModel(projectStore: store, settings: settings)
        vm.mutateActiveProject(immediateSave: true) { p in
            p.draft.recipe.prompt = "A brass telescope"
            p.draft.recipe.loras = []
        }
        vm.matrixSweepKind = .attribute
        vm.selectMatrixAttribute(.loraWeight)

        vm.runMatrixSweep()

        // Should refuse to start and report an actionable error instead of running identical no-LoRA jobs!
        #expect(vm.isGenerating == false, "Started a LoRA weight sweep even though 0 LoRAs are attached!")
        #expect(vm.lastErrorMessage?.lowercased().contains("lora") == true)
    }

    @Test("Bug #8e: GenerationRecipe & AppSettings decode cleanly from legacy/partial JSON without wiping data")
    func testBug8e_BackwardCompatibleJSONDecoding() throws {
        let partialRecipeJSON = """
        {
          "prompt": "Legacy prompt from v0",
          "seed": 12345,
          "modelFile": "krea_2_turbo_i8x.ckpt"
        }
        """
        let decodedRecipe = try GenerationRecipe.fromJSON(partialRecipeJSON)
        #expect(decodedRecipe.prompt == "Legacy prompt from v0")
        #expect(decodedRecipe.seed == 12345)

        let partialSettingsJSON = """
        {
          "modelsDirectoryPath": "/custom/models"
        }
        """
        let decodedSettings = try JSONDecoder().decode(AppSettings.self, from: Data(partialSettingsJSON.utf8))
        #expect(decodedSettings.modelsDirectoryPath == "/custom/models")
    }

    @Test("Bug #8f: PoseEngine and LayoutEngine guard non-positive dimensions without crashing")
    func testBug8f_NonPositiveImageDimensionsGuard() {
        #expect(PoseEngine.renderPosePNG(pose: PoseDocument(), width: 0, height: 512) == nil)
        #expect(PoseEngine.renderPosePNG(pose: PoseDocument(), width: -64, height: 512) == nil)
        #expect(LayoutEngine.renderCompositeCanvasPNG(
            layout: LayoutDocument(regions: [LayoutRegion(label: "A", paragraphText: "A", placedGenerationId: UUID())]),
            width: 0,
            height: 256,
            imageURLForGeneration: { _ in nil }
        ) == nil)
    }

    // MARK: - Bug #7: LayoutStudioPanel Negative colorIndex Crash & Stale Region Selection on Project Switch

    @MainActor
    @Test("Bug #7 (UI Crash & Stale Region): LayoutStudioPanel must survive negative colorIndex and show active region after project switch")
    func testBug7_LayoutStudioNegativeColorIndexAndProjectSwitch() throws {
        _ = NSApplication.shared
        let tmp = try makeTempDir("atelier-bug7")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = ProjectStore(rootDirectory: tmp.appendingPathComponent("Projects"))
        let settings = AppSettings(modelsDirectoryPath: tmp.path, engineBinaryPath: "/nonexistent")
        let vm = StudioViewModel(projectStore: store, settings: settings)
        let projectAId = try #require(vm.activeProjectId)
        vm.mutateActiveProject(immediateSave: true) { p in
            p.draft.layoutDocument = LayoutDocument(regions: [
                LayoutRegion(label: "NegColorRegion", paragraphText: "Project A Region Text", colorIndex: -3)
            ])
        }

        vm.createProject(name: "Project B")
        let projectBId = try #require(vm.activeProjectId)
        vm.mutateActiveProject(immediateSave: true) { p in
            p.draft.layoutDocument = LayoutDocument(regions: [
                LayoutRegion(label: "ProjectBRegion", paragraphText: "Project B Region Text", colorIndex: 0)
            ])
        }

        vm.selectProject(id: projectAId)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 780),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        defer { window.orderOut(nil) }

        let hosting = NSHostingView(rootView: LayoutStudioPanel(vm: vm))
        hosting.frame = NSRect(x: 0, y: 0, width: 420, height: 780)
        window.contentView = hosting
        // Before fix: negative colorIndex (-3 % 6 == -3) crashes with Index out of range!
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))

        // Switch to Project B and verify a region paragraph PromptNSTextView is still rendered with Project B's text
        vm.selectProject(id: projectBId)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))

        func findPromptViews(in root: NSView) -> [PromptNSTextView] {
            var res: [PromptNSTextView] = []
            if let tv = root as? PromptNSTextView { res.append(tv) }
            for sub in root.subviews { res.append(contentsOf: findPromptViews(in: sub)) }
            return res
        }
        let tvs = findPromptViews(in: hosting)
        #expect(tvs.contains(where: { $0.string == "Project B Region Text" }),
                "Expected Project B's region editor to be visible after switching projects!")
    }

    // MARK: - Bug #4b: DrawThingsSidecarBackend Split-Chunk Progress Parsing & Large Output

    @Test("Bug #4b (Chunk Splitting): DrawThingsSidecarBackend must buffer partial lines across pipe reads so progress isn't dropped")
    func testBug4b_DrawThingsBackendChunkedProgressLine() async throws {
        let tmp = try makeTempDir("atelier-bug4b")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let samplePNG = try makeTestPNG(width: 64, height: 64)
        let samplePNGPath = tmp.appendingPathComponent("sample.png")
        try samplePNG.write(to: samplePNGPath)

        // Mock draw-things-cli that writes "Sampling 3" then pauses, then writes "/8\n",
        // and copies sample.png to the --output path.
        let script = try makeExecutableScript(in: tmp, name: "mock_dt_cli.sh", body: """
        #!/bin/sh
        if [ "$1" = "--version" ]; then
          echo "mock-1.0"
          exit 0
        fi
        OUT=""
        while [ $# -gt 0 ]; do
          if [ "$1" = "--output" ]; then
            OUT="$2"
            shift 2
          else
            shift 1
          fi
        done
        python3 -c '
        import sys, time
        sys.stdout.write("Sampling 3")
        sys.stdout.flush()
        time.sleep(0.08)
        sys.stdout.write("/8\\n")
        sys.stdout.flush()
        '
        cp "\(samplePNGPath.path)" "$OUT"
        """)

        let backend = DrawThingsSidecarBackend(binaryPath: script.path, modelsDirectoryPath: tmp.path)
        let seenSteps = LockedArray<Int>()
        let output = try await backend.generate(
            request: GenerationRequest(recipe: GenerationRecipe(prompt: "test", seed: 42, steps: 8))
        ) { prog in
            if let s = prog.currentStep {
                seenSteps.append(s)
            }
        }

        #expect(output.pngData.count == samplePNG.count)
        #expect(seenSteps.snapshot().contains(3),
                "Split chunk 'Sampling 3' + '/8\\n' lost step 3 progress! Seen steps: \(seenSteps.snapshot())")
    }

    // MARK: - Bug #9: LocalImageCache Downsampling & Caching

    @Test("Bug #9 (Memory / Main-Thread I/O): LocalImageCache downsamples thumbnails and caches full images without re-decoding")
    func testBug9_LocalImageCacheDownsamplingAndCaching() async throws {
        let tmp = try makeTempDir("atelier-bug9")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let largePNG = try makeTestPNG(width: 512, height: 512)
        let imgURL = tmp.appendingPathComponent("large.png")
        try largePNG.write(to: imgURL)

        let cache = LocalImageCache()
        let full1 = try #require(cache.fullImage(for: imgURL))
        let full2 = try #require(cache.fullImage(for: imgURL))
        #expect(full1 === full2, "Expected cached NSImage instance reuse instead of re-reading from disk")

        let thumb = try #require(await cache.loadThumbnail(url: imgURL, maxPixelSize: 54))
        #expect(thumb.size.width <= 128 && thumb.size.height <= 128,
                "Expected downsampled thumbnail <= 128px, got \(thumb.size)")
    }
}

private final class LockedArray<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []
    func append(_ item: T) {
        lock.lock()
        items.append(item)
        lock.unlock()
    }
    func snapshot() -> [T] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}
