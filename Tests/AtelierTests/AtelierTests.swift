import CoreGraphics
import Foundation
import ImageIO
import StudioCore
import StudioEngine
import StudioExtensions
import Testing

@Suite("Atelier Studio Core, Engine & Extensions Tests")
struct AtelierTests {

    @Test("SeedGenerator resolves concrete seeds and parses pasted seed strings")
    func testConcreteSeedResolution() {
        let locked = SeedGenerator.resolve(locked: true, currentSeed: 3030344171)
        #expect(locked == 3030344171)

        let lockedZeroFallback = SeedGenerator.resolve(locked: true, currentSeed: 0)
        #expect(lockedZeroFallback > 0)

        let randomA = SeedGenerator.resolve(locked: false, currentSeed: 42)
        let randomB = SeedGenerator.resolve(locked: false, currentSeed: 42)
        #expect(randomA > 0)
        #expect(randomB > 0)
        #expect(randomA != randomB)

        #expect(SeedGenerator.parseSeed(from: "3472955129") == 3472955129)
        #expect(SeedGenerator.parseSeed(from: "Seed: 3,472,955,129\n") == 3472955129)
        #expect(SeedGenerator.parseSeed(from: "  42  ") == 42)
        #expect(SeedGenerator.parseSeed(from: "not a seed") == nil)
    }

    @Test("GenerationRecipe JSON roundtrip, Draw Things config export, and diffing")
    func testRecipeSerializationAndDiff() throws {
        let recipe = GenerationRecipe(
            prompt: "Science Fiction oils on masonite.\n\nDouble barreled laser cannon.",
            negativePrompt: "blurry, plastic",
            seed: 987654321,
            seedMode: SeedModeOption.scaleAlike.rawValue,
            modelFile: "krea_2_turbo_i8x.ckpt",
            modelDisplayName: "Krea 2 Turbo (8-bit S)",
            loras: [LoRAConfig(file: "krea2_textfusion_refusal_reduction_lora_f16.ckpt", weight: 1.5, mode: "all", version: "krea_2")],
            sampler: SamplerOption.dpmpp2mAys.rawValue,
            steps: 8,
            width: 1024,
            height: 1024,
            guidanceScale: 1.0,
            guidanceEmbed: 3.5,
            shift: 3.0
        )

        let json = try recipe.toPrettyJSON()
        let decoded = try GenerationRecipe.fromJSON(json)
        #expect(decoded == recipe)

        let dtConfigData = try recipe.toDrawThingsConfigJSON()
        let dtObj = try JSONSerialization.jsonObject(with: dtConfigData) as? [String: Any]
        #expect(dtObj?["seed"] as? Int == 987654321)
        #expect(dtObj?["steps"] as? Int == 8)
        #expect(dtObj?["sampler"] as? Int == SamplerOption.dpmpp2mAys.drawThingsCode)
        #expect(dtObj?["seedMode"] as? Int == SeedModeOption.scaleAlike.drawThingsCode)
        // Without a mask, preserveOriginalAfterInpaint MUST be false so Qwen 2.1 edits aren't overwritten!
        #expect(dtObj?["preserveOriginalAfterInpaint"] as? Bool == false)

        var maskedRecipe = recipe
        maskedRecipe.hasMask = true
        let maskedObj = try JSONSerialization.jsonObject(with: try maskedRecipe.toDrawThingsConfigJSON()) as? [String: Any]
        #expect(maskedObj?["preserveOriginalAfterInpaint"] as? Bool == true)
        let loras = dtObj?["loras"] as? [[String: Any]]
        #expect(loras?.count == 1)
        #expect(loras?.first?["weight"] as? Double == 1.5)

        var modified = recipe
        modified.steps = 12
        modified.seed = 111111
        let diffs = recipe.diff(against: modified)
        #expect(diffs.count == 2)
        #expect(diffs.map(\.field).contains("Steps"))
        #expect(diffs.map(\.field).contains("Seed"))
    }

    @Test("PNGMetadataCodec embeds and extracts exact GenerationRecipe without corrupting PNG")
    func testPNGMetadataRoundtrip() throws {
        let pose = PoseEngine.presets[0].document
        let rawPNG = try #require(PoseEngine.renderPosePNG(pose: pose, width: 256, height: 256, style: .openPoseSkeleton))

        let recipe = GenerationRecipe(
            prompt: "Retro sci-fi gunner in clear glass bubble — warm impasto oils",
            seed: 42424242,
            modelFile: "krea_2_turbo_i8x.ckpt",
            steps: 4
        )

        let embedded = try PNGMetadataCodec.embed(recipe: recipe, into: rawPNG)
        // Verify PNG is still cleanly decodable as a CGImage
        let src = try #require(CGImageSourceCreateWithData(embedded as CFData, nil))
        let cgImg = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        #expect(cgImg.width == 256)
        #expect(cgImg.height == 256)

        // Verify exact recipe extraction
        let extracted = try #require(try PNGMetadataCodec.extractRecipe(from: embedded))
        #expect(extracted == recipe)

        // Verify human-readable parameters chunk also written
        let chunks = try PNGMetadataCodec.readTextChunks(from: embedded)
        #expect(chunks["parameters"]?.contains("Seed: 42424242") == true)

        // Verify stripTextChunks removes all embedded metadata cleanly while preserving valid PNG
        let stripped = try PNGMetadataCodec.stripTextChunks(from: embedded)
        #expect(try PNGMetadataCodec.extractRecipe(from: stripped) == nil)
        #expect(try PNGMetadataCodec.readTextChunks(from: stripped).isEmpty)
        let strippedSrc = try #require(CGImageSourceCreateWithData(stripped as CFData, nil))
        let strippedImg = try #require(CGImageSourceCreateImageAtIndex(strippedSrc, 0, nil))
        #expect(strippedImg.width == 256 && strippedImg.height == 256)
    }

    @Test("ProjectStore isolates annotations from immutable recipes and leaves zero .shm files")
    func testProjectStoreIsolationAndPersistence() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("atelier-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let store = ProjectStore(rootDirectory: tmpRoot)
        let recipe = GenerationRecipe(prompt: "Original frozen prompt", seed: 777777, steps: 4)
        let rawPNG = try #require(PoseEngine.renderPosePNG(pose: PoseDocument(), width: 128, height: 128))

        var project = Project(name: "Gunner Test", draft: ProjectDraftState(recipe: recipe, seedLocked: true))
        let recordId = UUID()
        let filename = try store.saveGeneratedImage(pngData: rawPNG, recipe: recipe, projectId: project.id, recordId: recordId)
        var record = GenerationRecord(id: recordId, projectId: project.id, recipe: recipe, imageFilename: filename, durationSeconds: 2.3)
        record.annotation.title = "Hero Candidate 1"
        record.annotation.notes = "Great face and lighting"
        record.annotation.rating = 5
        record.annotation.isFavorite = true
        record.annotation.tags = ["hero", "gunner"]
        project.generations.append(record)

        try store.save(project)

        let loaded = try store.loadAllProjects()
        #expect(loaded.count == 1)
        let loadedRec = try #require(loaded.first?.generations.first)
        #expect(loadedRec.recipe == recipe)
        #expect(loadedRec.annotation.title == "Hero Candidate 1")
        #expect(loadedRec.annotation.rating == 5)

        // Verify embedded PNG metadata matches stored record recipe
        let pngData = try Data(contentsOf: store.imageURL(for: loadedRec))
        let fromPNG = try #require(try PNGMetadataCodec.extractRecipe(from: pngData))
        #expect(fromPNG == recipe)

        // Verify zero SQLite -shm/-wal files created
        let allFiles = FileManager.default.enumerator(at: tmpRoot, includingPropertiesForKeys: nil)?
            .compactMap { ($0 as? URL)?.lastPathComponent } ?? []
        #expect(!allFiles.contains(where: { $0.hasSuffix("-shm") || $0.hasSuffix("-wal") }))
    }

    @Test("PoseEngine compiles anatomical pose prompt and renders valid PNG guides")
    func testPoseEngine() throws {
        let gunnerPose = try #require(PoseEngine.presets.first(where: { $0.id == "seated-gunner-action" })).document
        let compiled = PoseEngine.compilePoseDescription(from: gunnerPose)
        #expect(compiled.lowercased().contains("shoulder"))
        #expect(compiled.lowercased().contains("knee"))

        let skelPNG = try #require(PoseEngine.renderPosePNG(pose: gunnerPose, width: 512, height: 512, style: .openPoseSkeleton))
        let manPNG = try #require(PoseEngine.renderPosePNG(pose: gunnerPose, width: 512, height: 512, style: .mannequinSilhouette))
        #expect(skelPNG.count > 1000)
        #expect(manPNG.count > 1000)
    }

    @Test("SpecVerificationService synthesizes prompt and parses structured VLM verdicts")
    func testSpecVerificationParsing() {
        let spec = SpecVerificationService.starterTemplate()
        let drafted = spec.synthesizePromptDraft()
        #expect(drafted.contains("masonite"))
        #expect(drafted.contains("focal figure"))

        let mockVLMJSON = """
        ```json
        {
          "summary": "Strong painterly execution with minor hand issue.",
          "items": [
            {"index": 1, "status": "pass", "observed": "Clear expressive protagonist", "suggested_fix": ""},
            {"index": 2, "status": "partial", "observed": "Torso angled but gaze is forward", "suggested_fix": "head turned sharply over shoulder"},
            {"index": 3, "status": "pass", "observed": "Visible impasto oil brushstrokes", "suggested_fix": ""},
            {"index": 4, "status": "pass", "observed": "No extra limbs or plastic sheen", "suggested_fix": ""}
          ]
        }
        ```
        """
        let report = SpecVerificationService.parseReport(rawOutput: mockVLMJSON, spec: spec, modelID: "test-vlm")
        #expect(report.passCount == 3)
        #expect(report.verdicts.count == 4)
        #expect(report.verdicts[1].status == .partial)
        #expect(report.verdicts[1].suggestedPromptFix.contains("shoulder"))

        // Test natural-language LLM spec extraction JSON parsing & merging
        let mockExtractJSON = """
        {
          "title": "Gunner Bubble Illustration",
          "brief": "Sci-fi gunner inside a clear glass turret bubble.",
          "style_notes": "Oil painting on masonite with visible impasto.",
          "composition_notes": "Left-weighted wide composition.",
          "lighting_notes": "Warm laser reflections on glass.",
          "requirements": [
            {"category": "Subject", "priority": "Critical", "description": "Woman with freckles and a single side braid", "avoid": false},
            {"category": "Must Avoid", "priority": "Important", "description": "Sterile plastic CGI sheen", "avoid": true}
          ]
        }
        """
        let extracted = SpecVerificationService.parseExtractedSpec(
            rawOutput: mockExtractJSON,
            fallbackInput: "fallback",
            existingSpec: nil,
            mergeMode: false
        )
        #expect(extracted.title == "Gunner Bubble Illustration")
        #expect(extracted.requirements.count == 2)
        #expect(extracted.requirements[1].isNegativeConstraint == true)
    }

    @Test("MLXVLMProvider strips mlx_vlm banners, metrics, and thinking blocks")
    func testMLXVLMOutputCleaning() {
        let raw = """
        Files: ['/tmp/img.png']
        ==========
        <think>Let me examine the image carefully.</think>
        A retro sci-fi oil painting of a lone astronaut.
        ==========
        Prompt: 245 tokens, 420.1 tokens-per-sec
        Generation: 18 tokens, 62.5 tokens-per-sec
        Peak memory: 4.12 GB
        """
        let cleaned = MLXVLMProvider.extractAnswer(from: raw)
        #expect(cleaned == "A retro sci-fi oil painting of a lone astronaut.")
    }

    @Test("DrawThingsSidecarBackend parses step and percentage progress lines")
    func testEngineProgressParsing() {
        let stepProg = DrawThingsSidecarBackend.parseProgress(from: "Sampling 3/8 ...", fallbackTotalSteps: 8)
        #expect(stepProg.currentStep == 3)
        #expect(stepProg.totalSteps == 8)

        let pctProg = DrawThingsSidecarBackend.parseProgress(from: "Progress: 50%", fallbackTotalSteps: 8)
        #expect(pctProg.fraction == 0.5)

        let ansiRaw = "\u{001B}[1A\u{001B}[KStarting... [] 0 %"
        #expect(DrawThingsSidecarBackend.stripANSIEscapes(ansiRaw) == "Starting... [] 0 %")
    }

    @Test("DrawThingsSidecarBackend auto-retries once on transient SIGABRT (exit code 6) during model load")
    func testEngineAutoRetryOnTransientSIGABRT() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("atelier-retry6-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let samplePNG = try #require(PoseEngine.renderPosePNG(pose: PoseDocument(), width: 64, height: 64))
        let samplePNGPath = tmp.appendingPathComponent("sample.png")
        try samplePNG.write(to: samplePNGPath)
        let counterFile = tmp.appendingPathComponent("attempts.txt")

        let script = tmp.appendingPathComponent("mock_flaky_cli.sh")
        try """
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
        if [ ! -f "\(counterFile.path)" ]; then
          echo "1" > "\(counterFile.path)"
          printf '\\033[1A\\033[KStarting... [] 0 %%\\n'
          exit 6
        fi
        cp "\(samplePNGPath.path)" "$OUT"
        exit 0
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let backend = DrawThingsSidecarBackend(binaryPath: script.path, modelsDirectoryPath: tmp.path)
        let output = try await backend.generate(
            request: GenerationRequest(recipe: GenerationRecipe(prompt: "test", seed: 42, steps: 4))
        ) { _ in }
        #expect(output.pngData.count == samplePNG.count)
    }

    @Test("LayoutEngine splits prompt paragraphs, compiles Krea spatial shot-brief, and renders feathered composite PNG")
    func testLayoutEngine() throws {
        let samplePrompt = """
        Science fiction oils on masonite, visible brushstrokes, warm impasto glazing.

        A gunner woman inside a clear glass bubble dome.

        Enormous double-barreled metal laser cannons firing beams.

        Distant tiny starfighters battling across a dark starry void.
        """
        let imported = LayoutEngine.importFromDraftPrompt(samplePrompt)
        #expect(imported.globalStyleParagraph.contains("masonite"))
        #expect(imported.regions.count == 3)

        let template = try #require(LayoutEngine.templates.first).document
        let compiled = LayoutEngine.compileKreaPrompt(from: template)
        #expect(compiled.lowercased().contains("lower-left"))
        #expect(compiled.lowercased().contains("lower-right"))
        #expect(compiled.lowercased().contains("negative space"))
        #expect(compiled.lowercased().contains("masonite"))

        // Verify composite canvas PNG rendering with a placed image in lower-left quadrant
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("atelier-layout-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let genId = UUID()
        let imgURL = tmpDir.appendingPathComponent("hero.png")
        let srcPNG = try #require(PoseEngine.renderPosePNG(pose: PoseDocument(), width: 256, height: 256))
        try srcPNG.write(to: imgURL)

        var layoutWithPin = template
        layoutWithPin.regions[0].placedGenerationId = genId
        let compositeData = try #require(LayoutEngine.renderCompositeCanvasPNG(
            layout: layoutWithPin,
            width: 512,
            height: 256,
            imageURLForGeneration: { id in id == genId ? imgURL : nil }
        ))
        let src = try #require(CGImageSourceCreateWithData(compositeData as CFData, nil))
        let cg = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        #expect(cg.width == 512 && cg.height == 256)
    }

    @Test("Sequential img00001 numbering backfills legacy projects chronologically and never reuses deleted numbers")
    func testSequentialNumberingAndBackfill() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("atelier-seq-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let store = ProjectStore(rootDirectory: tmpRoot)
        let projectId = UUID()
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_000_100)
        let recOld = GenerationRecord(projectId: projectId, createdAt: t1, recipe: GenerationRecipe(seed: 10), imageFilename: "a.png", durationSeconds: 1.0, sequenceNumber: nil)
        let recNew = GenerationRecord(projectId: projectId, createdAt: t2, recipe: GenerationRecipe(seed: 20), imageFilename: "b.png", durationSeconds: 1.0, sequenceNumber: nil, annotation: GenerationAnnotation(title: "Style Pivot"))

        // Stored newest-first (matching app order) with nil sequenceNumbers (simulating legacy project.json)
        let legacyProject = Project(id: projectId, name: "Legacy", generations: [recNew, recOld])
        try store.save(legacyProject)

        var loaded = try #require(try store.loadAllProjects().first)
        // Oldest should become img00001, newer should become img00002
        let loadedNew = try #require(loaded.generations.first(where: { $0.id == recNew.id }))
        let loadedOld = try #require(loaded.generations.first(where: { $0.id == recOld.id }))
        #expect(loadedOld.sequenceCode == "img00001")
        #expect(loadedOld.displayTitle == "img00001")
        #expect(loadedNew.sequenceCode == "img00002")
        #expect(loadedNew.displayTitle == "img00002 · Style Pivot")

        // Next allocated sequence number must be 3 (even if img00002 is removed)
        loaded.generations.removeAll { $0.id == recNew.id }
        let nextNum = loaded.allocateSequenceNumber()
        #expect(nextNum == 3)
    }

    @Test("Thumbs-down rejection annotations export cleanly across multiple projects to JSONL")
    func testCrossProjectFailureLogJSONL() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("atelier-fail-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let store = ProjectStore(rootDirectory: tmpRoot)
        let p1 = Project(
            name: "Gunner",
            generations: [
                GenerationRecord(
                    projectId: UUID(),
                    recipe: GenerationRecipe(prompt: "Gunner in glass bubble", seed: 111),
                    imageFilename: "1.png",
                    durationSeconds: 3.0,
                    sequenceNumber: 15,
                    annotation: GenerationAnnotation(
                        isRejected: true,
                        rejectionReason: "Hair clipping outside the glass bubble",
                        rejectionTags: ["Clipping / Boundary"]
                    )
                ),
                GenerationRecord(
                    projectId: UUID(),
                    recipe: GenerationRecipe(prompt: "Good gunner", seed: 222),
                    imageFilename: "2.png",
                    durationSeconds: 3.0,
                    sequenceNumber: 16,
                    annotation: GenerationAnnotation(isFavorite: true)
                )
            ]
        )
        let p2 = Project(
            name: "SpaceBattle",
            generations: [
                GenerationRecord(
                    projectId: UUID(),
                    recipe: GenerationRecipe(prompt: "Laser turret firing", seed: 333),
                    imageFilename: "3.png",
                    durationSeconds: 3.0,
                    sequenceNumber: 4,
                    annotation: GenerationAnnotation(
                        isRejected: true,
                        rejectionReason: "Laser shooting out of the glass bubble instead of barrel",
                        rejectionTags: ["Floating / Physics", "Clipping / Boundary"]
                    )
                )
            ]
        )

        let jsonlURL = tmpRoot.appendingPathComponent("failures.jsonl")
        let exportedCount = try store.exportFailureLogJSONL(projects: [p1, p2], to: jsonlURL)
        #expect(exportedCount == 2)

        let raw = try String(contentsOf: jsonlURL, encoding: .utf8)
        let lines = raw.split(separator: "\n")
        #expect(lines.count == 2)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let e1 = try decoder.decode(FailureAnalysisEntry.self, from: Data(lines[0].utf8))
        let e2 = try decoder.decode(FailureAnalysisEntry.self, from: Data(lines[1].utf8))
        #expect(e1.sequenceCode == "img00015")
        #expect(e1.rejectionReason.contains("glass bubble"))
        #expect(e2.projectName == "SpaceBattle")
        #expect(e2.rejectionTags.contains("Floating / Physics"))
    }

    @Test("LayoutEngine vanishing points compile cleanly for 0, 1, 2 (level & Dutch tilt), and 3 (worm's-eye & bird's-eye) VPs")
    func testVanishingPointPerspectiveCompiler() {
        // 0 VPs -> nil (default leaves prompt untouched)
        #expect(LayoutEngine.compilePerspectivePhrase(from: []) == nil)

        // 1 VP -> One-point perspective
        let onePt = LayoutEngine.compilePerspectivePhrase(from: [VanishingPoint(x: 0.78, y: 0.22)]) ?? ""
        #expect(onePt.lowercased().contains("one-point"))
        #expect(onePt.lowercased().contains("high horizon"))
        #expect(onePt.lowercased().contains("upper-right"))

        // 2 VPs with Dutch tilt -> Two-point + Dutch-angle
        let twoPtDutch = LayoutEngine.compilePerspectivePhrase(from: [
            VanishingPoint(x: 0.08, y: 0.70),
            VanishingPoint(x: 0.92, y: 0.30)
        ]) ?? ""
        #expect(twoPtDutch.lowercased().contains("two-point"))
        #expect(twoPtDutch.lowercased().contains("dutch-angle"))

        // 3 VPs Worm's-Eye -> zenith VP above low horizon
        let threePtWorms = LayoutEngine.compilePerspectivePhrase(from: [
            VanishingPoint(x: 0.06, y: 0.80),
            VanishingPoint(x: 0.94, y: 0.80),
            VanishingPoint(x: 0.50, y: 0.06)
        ]) ?? ""
        #expect(threePtWorms.lowercased().contains("three-point worm's-eye"))
        #expect(threePtWorms.lowercased().contains("zenith"))

        // 3 VPs Bird's-Eye -> nadir VP below high horizon
        let threePtBirds = LayoutEngine.compilePerspectivePhrase(from: [
            VanishingPoint(x: 0.06, y: 0.18),
            VanishingPoint(x: 0.94, y: 0.18),
            VanishingPoint(x: 0.50, y: 0.94)
        ]) ?? ""
        #expect(threePtBirds.lowercased().contains("three-point bird's-eye"))
        #expect(threePtBirds.lowercased().contains("nadir"))
    }

    @Test("AppSettings heals stale moved/renamed .app engine binary paths while preserving valid custom binaries")
    func testAppSettingsHealsStaleBundleBinaryPaths() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("adams-studio-settings-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let fallbackBin = tmp.appendingPathComponent("fallback-grpc")
        try "#!/bin/sh\nexit 0\n".write(to: fallbackBin, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fallbackBin.path)

        let customBin = tmp.appendingPathComponent("custom-grpc")
        try "#!/bin/sh\nexit 0\n".write(to: customBin, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: customBin.path)

        // Stale path inside a renamed/deleted Atelier.app must heal to the working fallback
        let stalePath = "/nonexistent/dist/Atelier.app/Contents/Resources/Engine/gRPCServerCLI"
        let healed = AppSettings.resolveEngineBinaryPath(
            savedPath: stalePath,
            bundledSubpath: "Engine/gRPCServerCLI",
            fallback: { fallbackBin.path }
        )
        #expect(healed == fallbackBin.path)

        // Valid custom external executable must be preserved
        let preserved = AppSettings.resolveEngineBinaryPath(
            savedPath: customBin.path,
            bundledSubpath: "Engine/gRPCServerCLI",
            fallback: { fallbackBin.path }
        )
        #expect(preserved == customBin.path)
    }
}
