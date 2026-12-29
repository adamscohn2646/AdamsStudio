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

@Suite("Qwen 2.1 Visual Edit Studio Tests")
struct EditStudioTests {

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSolidPNG(width: Int, height: Int, r: CGFloat, g: CGFloat, b: CGFloat) throws -> Data {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4, space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: r, green: g, blue: b, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let img = try #require(ctx.makeImage())
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, img, nil)
        #expect(CGImageDestinationFinalize(dest))
        return out as Data
    }

    private func readRGBA(from pngData: Data) throws -> (width: Int, height: Int, bytes: [UInt8]) {
        let src = try #require(CGImageSourceCreateWithData(pngData as CFData, nil))
        let img = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        let w = img.width, h = img.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        buf.withUnsafeMutableBytes { ptr in
            if let ctx = CGContext(
                data: ptr.baseAddress, width: w, height: h,
                bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
        }
        return (w, h, buf)
    }

    private func pixel(in img: (width: Int, height: Int, bytes: [UInt8]), x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
        // CGContext bitmap buffer is top-to-bottom row order!
        let idx = (y * img.width + x) * 4
        return (img.bytes[idx], img.bytes[idx + 1], img.bytes[idx + 2])
    }

    @Test("EditMarkupRenderer draws pixel-accurate red square and red circle in non-square PNG without modifying source")
    func testPixelAccurateRedSquareAndCircleRendering() throws {
        let tmp = try makeTempDir("atelier-edit-render")
        defer { try? FileManager.default.removeItem(at: tmp) }

        // 400x200 solid navy blue source image
        let sourceData = try makeSolidPNG(width: 400, height: 200, r: 0.08, g: 0.12, b: 0.65)
        let sourceURL = tmp.appendingPathComponent("source.png")
        try sourceData.write(to: sourceURL)

        let redBox = EditMarkupShape(
            kind: .rectangle,
            color: .red,
            x: 0.10, y: 0.10, width: 0.30, height: 0.40,
            strokeWidthFraction: 0.02
        )
        let redCircle = EditMarkupShape(
            kind: .ellipse,
            color: .red,
            x: 0.60, y: 0.50, width: 0.30, height: 0.40,
            strokeWidthFraction: 0.02
        )

        let renderedData = try #require(EditMarkupRenderer.renderAnnotatedPNG(
            sourceImageURL: sourceURL,
            shapes: [redBox, redCircle]
        ))

        let decoded = try readRGBA(from: renderedData)
        #expect(decoded.width == 400)
        #expect(decoded.height == 200)

        // 1. Top-left red box spans x=[40..160], y=[20..100] (top-left origin).
        // Verify top border near (x=100, y=22) is bright red!
        let boxTop = pixel(in: decoded, x: 100, y: 22)
        #expect(boxTop.r > 200 && boxTop.g < 70 && boxTop.b < 70, "Expected red pixel on top edge of red box, got \(boxTop)")

        // Center of box (x=100, y=60) must remain untouched navy blue (stroke-only, not filled!)
        let boxCenter = pixel(in: decoded, x: 100, y: 60)
        #expect(boxCenter.b > 140 && boxCenter.r < 40, "Expected untouched navy blue inside red box, got \(boxCenter)")

        // 2. Bottom-right red circle spans x=[240..360], y=[100..180] (center 300, 140).
        // Top of ellipse at (x=300, y=102) must be red!
        let circleTop = pixel(in: decoded, x: 300, y: 102)
        #expect(circleTop.r > 200 && circleTop.g < 70 && circleTop.b < 70, "Expected red pixel on top arc of red circle, got \(circleTop)")

        // Bounding-box corner of ellipse at (x=242, y=102) must remain navy blue (proving it's an ellipse, not a box!)
        let circleCorner = pixel(in: decoded, x: 242, y: 102)
        #expect(circleCorner.b > 140 && circleCorner.r < 40, "Expected navy blue outside ellipse corner, got \(circleCorner)")

        // 3. Original source file on disk must be byte-for-byte unchanged
        let diskBytes = try Data(contentsOf: sourceURL)
        #expect(diskBytes == sourceData)
    }

    @Test("EditMarkupRenderer aspectFitRect computes exact letterbox bounds for landscape & portrait images")
    func testAspectFitRectMapping() {
        let landscape = EditMarkupRenderer.aspectFitRect(
            imageSize: CGSize(width: 1000, height: 500),
            containerSize: CGSize(width: 400, height: 400)
        )
        #expect(abs(landscape.width - 400) < 0.01)
        #expect(abs(landscape.height - 200) < 0.01)
        #expect(abs(landscape.origin.y - 100) < 0.01)

        let portrait = EditMarkupRenderer.aspectFitRect(
            imageSize: CGSize(width: 500, height: 1000),
            containerSize: CGSize(width: 600, height: 400)
        )
        #expect(abs(portrait.height - 400) < 0.01)
        #expect(abs(portrait.width - 200) < 0.01)
        #expect(abs(portrait.origin.x - 200) < 0.01)
    }

    @Test("EditMarkupRenderer synthesizes Qwen-idiomatic edit clauses with preservation & outline removal instructions")
    func testSynthesizeQwenEditPromptTemplate() {
        let shapes = [
            EditMarkupShape(kind: .rectangle, color: .red, x: 0.1, y: 0.1, width: 0.2, height: 0.2, note: "replace the helmet with a glass visor"),
            EditMarkupShape(kind: .ellipse, color: .blue, x: 0.5, y: 0.5, width: 0.2, height: 0.2)
        ]
        let prompt = EditMarkupRenderer.synthesizeEditPromptTemplate(from: shapes)
        #expect(prompt.contains("Inside the red box, replace the helmet with a glass visor."))
        #expect(prompt.contains("Inside the blue circle,"))
        #expect(prompt.lowercased().contains("completely unchanged"))
        #expect(prompt.lowercased().contains("remove the drawn"))
    }

    @MainActor
    @Test("End-to-end Qwen Edit Studio: load source, draw red markup, generate edit, auto-link Before/After compare, and chain edit")
    func testEndToEndQwenEditWorkflowAndCompare() async throws {
        let tmp = try makeTempDir("atelier-edit-e2e")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let preEditPNG = try makeSolidPNG(width: 256, height: 256, r: 0.10, g: 0.20, b: 0.60)
        let postEditPNG = try makeSolidPNG(width: 256, height: 256, r: 0.15, g: 0.70, b: 0.25)
        let postEditTemplateURL = tmp.appendingPathComponent("post_edit_result.png")
        try postEditPNG.write(to: postEditTemplateURL)

        // Mock draw-things-cli that records passed --image paths and outputs postEditPNG
        let capturedArgsFile = tmp.appendingPathComponent("captured_args.txt")
        let mockCLI = tmp.appendingPathComponent("mock_draw_things.sh")
        try """
        #!/bin/sh
        if [ "$1" = "--version" ]; then
          echo "mock-qwen-2.1"
          exit 0
        fi
        printf "%s\\n" "$@" > "\(capturedArgsFile.path)"
        OUT=""
        while [ $# -gt 0 ]; do
          if [ "$1" = "--output" ]; then
            OUT="$2"
            shift 2
          else
            shift 1
          fi
        done
        cp "\(postEditTemplateURL.path)" "$OUT"
        """.write(to: mockCLI, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockCLI.path)

        let store = ProjectStore(rootDirectory: tmp.appendingPathComponent("Projects"))
        let settings = AppSettings(
            modelsDirectoryPath: tmp.path,
            engineBackendMode: .legacyCLI,
            engineBinaryPath: mockCLI.path
        )
        let vm = StudioViewModel(projectStore: store, settings: settings)
        let projectId = try #require(vm.activeProjectId)

        // Create an existing pre-edit generation + an extra donor Moodboard reference
        let srcGenId = UUID()
        let srcFile = try store.saveGeneratedImage(
            pngData: preEditPNG,
            recipe: GenerationRecipe(prompt: "Original scene", seed: 1001),
            projectId: projectId,
            recordId: srcGenId
        )
        // Attach a STALE Canvas reference to prove Edit Studio NEVER secretly carries over hidden references!
        let staleCanvasRef = try store.storeReferenceImage(
            data: try makeSolidPNG(width: 64, height: 64, r: 0.9, g: 0.1, b: 0.9),
            suggestedLabel: "Stale Hidden Canvas",
            role: .canvas,
            projectId: projectId
        )
        let donorURL = tmp.appendingPathComponent("JacketDonor.png")
        try makeSolidPNG(width: 64, height: 64, r: 0.9, g: 0.9, b: 0.1).write(to: donorURL)
        let preRecord = GenerationRecord(
            id: srcGenId,
            projectId: projectId,
            recipe: GenerationRecipe(prompt: "Original scene", seed: 1001),
            imageFilename: srcFile,
            durationSeconds: 1.5,
            sequenceNumber: 1
        )
        vm.mutateActiveProject(immediateSave: true) { p in
            p.generations = [preRecord]
            p.draft.selectedGenerationId = srcGenId
            p.draft.recipe.modelFile = "qwen_image_2.1_turbo_i8x.ckpt"
            p.draft.recipe.modelDisplayName = "Qwen Image 2.1 Turbo"
            p.draft.recipe.strength = 0.70 // intentionally < 1.0 to prove Edit Mode auto-fixes Qwen strength to 1.0!
            p.draft.recipe.referenceImages = [staleCanvasRef]
        }

        // 1. Open in Edit Studio (opens directly into permanent Side-by-Side with zero hidden refs!)
        vm.openInEditStudio(preRecord)
        #expect(vm.centerMode == .edit)
        #expect(vm.editDisplayMode == .sideBySide)
        #expect(vm.editSourceImageURL != nil)
        #expect(vm.activeProject?.draft.editSession.editMode == .editWithBox)
        #expect(vm.activeProject?.draft.editSession.donorReferences.isEmpty == true)

        // Explicitly add JacketDonor via Edit Studio's visible donor control
        vm.addEditDonorReference(from: donorURL)
        #expect(vm.activeProject?.draft.editSession.donorReferences.count == 1)

        vm.addEditMarkupShape(EditMarkupShape(
            kind: .rectangle,
            color: .red,
            x: 0.2, y: 0.2, width: 0.5, height: 0.5,
            strokeWidthFraction: 0.02
        ))
        vm.mutateActiveProject { p in
            p.draft.recipe.prompt = "Inside the red box, change the blue wall to emerald green. Remove the red box and keep outside unchanged."
        }

        // 2. Generate Edit directly from Edit Mode!
        vm.generateSingle()
        for _ in 0..<60 {
            if !vm.isGenerating { break }
            try await Task.sleep(for: .milliseconds(50))
        }

        // Verify mock CLI received the flattened annotated PNG as Img 1 AND preserved Jacket Donor as Img 2!
        let argsRaw = try String(contentsOf: capturedArgsFile, encoding: .utf8)
        let args = argsRaw.components(separatedBy: .newlines)
        var imageArgs: [String] = []
        for i in 0..<(args.count - 1) where args[i] == "--image" {
            imageArgs.append(args[i + 1])
        }
        #expect(imageArgs.count == 2, "Expected Img 1 (annotated edit markup) + Img 2 (donor ref), got \(imageArgs)")

        // Verify Img 1 actually contains our rendered red box pixels!
        let dispatchedImg1Data = try Data(contentsOf: URL(fileURLWithPath: imageArgs[0]))
        let decodedImg1 = try readRGBA(from: dispatchedImg1Data)
        // Top edge of box at x=128, y=53 (0.2*256 = 51.2)
        let edgePx = pixel(in: decodedImg1, x: 128, y: 53)
        #expect(edgePx.r > 200 && edgePx.g < 70 && edgePx.b < 70, "Dispatched Img 1 missing red markup pixels: \(edgePx)")

        // Verify Qwen strength was normalized to 1.0
        let postRecord = try #require(vm.selectedEditResultGeneration)
        #expect(postRecord.id != preRecord.id)
        #expect(postRecord.recipe.strength == 1.0)

        // Verify Before/After comparison state is auto-linked (both inside Edit Mode AND in Compare Mode!)
        #expect(vm.editDisplayMode == .sideBySide)
        #expect(vm.editResultGenerations.count == 1)
        #expect(vm.baselineGeneration?.id == preRecord.id)
        #expect(vm.comparisonGeneration?.id == postRecord.id)

        // Verify persistence of editSession across disk reload
        let reloadedProjects = try store.loadAllProjects()
        let reloaded = try #require(reloadedProjects.first(where: { $0.id == projectId }))
        #expect(reloaded.draft.editSession.shapes.count == 1)
        #expect(reloaded.draft.editSession.resultGenerationIds.contains(postRecord.id))

        // 3. Test Chained Edit: promote post-edit result to become the new pre-edit source (stays in Side-by-Side!)
        vm.promoteEditResultToSource(postRecord)
        #expect(vm.editDisplayMode == .sideBySide)
        #expect(vm.activeProject?.draft.editSession.sourceGenerationId == postRecord.id)
        #expect(vm.activeProject?.draft.editSession.shapes.isEmpty == true)
        #expect(vm.activeProject?.draft.editSession.donorReferences.isEmpty == true)
        #expect(vm.activeProject?.draft.editSession.resultGenerationIds.isEmpty == true)
    }

    @Test("EditApplicationMode decodes all legacy persisted mode strings cleanly")
    func testLegacyEditModeDecoding() throws {
        let legacyInpaint = try JSONDecoder().decode(EditApplicationMode.self, from: Data("\"Inpaint Mask\"".utf8))
        let legacyReplace = try JSONDecoder().decode(EditApplicationMode.self, from: Data("\"Replace Area\"".utf8))
        let legacyBoth = try JSONDecoder().decode(EditApplicationMode.self, from: Data("\"Mask + Markup\"".utf8))
        let legacyVisual = try JSONDecoder().decode(EditApplicationMode.self, from: Data("\"Visual Markup\"".utf8))
        let legacyTransform = try JSONDecoder().decode(EditApplicationMode.self, from: Data("\"Edit / Transform\"".utf8))
        #expect(legacyInpaint == .lockOutside)
        #expect(legacyReplace == .lockOutside)
        #expect(legacyBoth == .lockOutside)
        #expect(legacyVisual == .editWithBox)
        #expect(legacyTransform == .editWithBox)
    }

    @MainActor
    @Test("EditWorkspaceView renders cleanly across Markup, Before/After, and Split Wipe modes alongside Prompt Composer")
    func testEditWorkspaceViewRendersAllModes() throws {
        _ = NSApplication.shared
        let tmp = try makeTempDir("atelier-edit-ui")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = ProjectStore(rootDirectory: tmp.appendingPathComponent("Projects"))
        let settings = AppSettings(modelsDirectoryPath: tmp.path, engineBinaryPath: "/nonexistent")
        let vm = StudioViewModel(projectStore: store, settings: settings)
        let projectId = try #require(vm.activeProjectId)

        let png = try makeSolidPNG(width: 128, height: 128, r: 0.2, g: 0.3, b: 0.5)
        let recId = UUID()
        let fname = try store.saveGeneratedImage(pngData: png, recipe: GenerationRecipe(prompt: "Base"), projectId: projectId, recordId: recId)
        let rec = GenerationRecord(id: recId, projectId: projectId, recipe: GenerationRecipe(prompt: "Base"), imageFilename: fname, durationSeconds: 1.0, sequenceNumber: 1)

        vm.mutateActiveProject(immediateSave: true) { p in
            p.generations = [rec]
            p.draft.selectedGenerationId = recId
        }
        vm.openInEditStudio(rec)
        vm.addEditMarkupShape(EditMarkupShape(kind: .ellipse, color: .red, x: 0.25, y: 0.25, width: 0.5, height: 0.5))
        vm.mutateActiveProject { p in
            p.draft.editSession.resultGenerationIds = [recId]
            p.draft.editSession.selectedResultGenerationId = recId
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        defer { window.orderOut(nil) }

        let hosting = NSHostingView(rootView: StudioRootView(vm: vm))
        hosting.frame = NSRect(x: 0, y: 0, width: 1280, height: 820)
        window.contentView = hosting

        for mode in EditStageDisplayMode.allCases {
            vm.editDisplayMode = mode
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        }

        // Verify the Prompt Composer PromptNSTextView remains live while viewing Edit Studio!
        func findPromptViews(in view: NSView) -> [PromptNSTextView] {
            var res: [PromptNSTextView] = []
            if let tv = view as? PromptNSTextView { res.append(tv) }
            for sub in view.subviews { res.append(contentsOf: findPromptViews(in: sub)) }
            return res
        }
        #expect(!findPromptViews(in: hosting).isEmpty, "Prompt composer must stay visible while in Edit Studio!")
    }

    @MainActor
    @Test("Empirical mouse interaction: MarkupCanvasNSView supports draw, immediate move, 4-corner resize, Select tool move, and Delete key")
    func testMarkupCanvasMouseDrawSelectMoveResizeDelete() throws {
        _ = NSApplication.shared

        let png = try makeSolidPNG(width: 400, height: 400, r: 0.1, g: 0.2, b: 0.4)
        let nsImg = try #require(NSImage(data: png))

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 428, height: 428),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        defer { window.orderOut(nil) }

        var committedShapes: [EditMarkupShape] = []
        var selectedId: UUID? = nil

        let canvas = MarkupCanvasNSView(frame: NSRect(x: 0, y: 0, width: 428, height: 428))
        canvas.sourceImage = nsImg
        canvas.activeTool = .rectangle
        canvas.activeColor = .red
        canvas.onSelectShape = { selectedId = $0 }
        canvas.onAddShape = { committedShapes.append($0) }
        canvas.onUpdateShape = { updated in
            if let idx = committedShapes.firstIndex(where: { $0.id == updated.id }) {
                committedShapes[idx] = updated
            }
        }
        canvas.onDeleteShape = { id in
            committedShapes.removeAll { $0.id == id }
        }

        window.contentView = canvas
        window.layoutIfNeeded()

        let imgRect = canvas.fittedImageRect
        #expect(abs(imgRect.width - 412) < 1.0)
        #expect(abs(imgRect.height - 412) < 1.0)

        // Helper converting normalized image (nx, ny) [top-left] to NSWindow coordinates (bottom-left).
        func windowPoint(nx: CGFloat, ny: CGFloat) -> NSPoint {
            let viewPt = NSPoint(x: imgRect.minX + nx * imgRect.width, y: imgRect.minY + ny * imgRect.height)
            return canvas.convert(viewPt, to: nil)
        }

        func makeMouse(_ type: NSEvent.EventType, at pt: NSPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type,
                location: pt,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1.0
            ))
        }

        // 1. Draw a red square from (0.10, 0.10) -> (0.40, 0.40)
        canvas.mouseDown(with: try makeMouse(.leftMouseDown, at: windowPoint(nx: 0.10, ny: 0.10)))
        canvas.mouseDragged(with: try makeMouse(.leftMouseDragged, at: windowPoint(nx: 0.40, ny: 0.40)))
        canvas.mouseUp(with: try makeMouse(.leftMouseUp, at: windowPoint(nx: 0.40, ny: 0.40)))

        #expect(committedShapes.count == 1)
        let sq1 = try #require(committedShapes.first)
        #expect(sq1.kind == .rectangle)
        #expect(sq1.color == .red)
        #expect(selectedId == sq1.id)
        #expect(abs(sq1.x - 0.10) < 0.01 && abs(sq1.y - 0.10) < 0.01)
        #expect(abs(sq1.width - 0.30) < 0.01 && abs(sq1.height - 0.30) < 0.01)

        // 2. Immediately drag inside the newly drawn square (0.25, 0.25) -> (0.45, 0.35) WITHOUT switching tools!
        canvas.mouseDown(with: try makeMouse(.leftMouseDown, at: windowPoint(nx: 0.25, ny: 0.25)))
        canvas.mouseDragged(with: try makeMouse(.leftMouseDragged, at: windowPoint(nx: 0.45, ny: 0.35)))
        canvas.mouseUp(with: try makeMouse(.leftMouseUp, at: windowPoint(nx: 0.45, ny: 0.35)))

        let movedSq1 = try #require(committedShapes.first)
        #expect(abs(movedSq1.x - 0.30) < 0.01, "Expected moved x ≈ 0.30, got \(movedSq1.x)")
        #expect(abs(movedSq1.y - 0.20) < 0.01, "Expected moved y ≈ 0.20, got \(movedSq1.y)")

        // 3. Resize via bottom-right corner handle from (0.60, 0.50) -> (0.75, 0.65)
        canvas.mouseDown(with: try makeMouse(.leftMouseDown, at: windowPoint(nx: 0.60, ny: 0.50)))
        canvas.mouseDragged(with: try makeMouse(.leftMouseDragged, at: windowPoint(nx: 0.75, ny: 0.65)))
        canvas.mouseUp(with: try makeMouse(.leftMouseUp, at: windowPoint(nx: 0.75, ny: 0.65)))

        let resizedSq1 = try #require(committedShapes.first)
        #expect(abs(resizedSq1.width - 0.45) < 0.01, "Expected resized width ≈ 0.45, got \(resizedSq1.width)")
        #expect(abs(resizedSq1.height - 0.45) < 0.01, "Expected resized height ≈ 0.45, got \(resizedSq1.height)")

        // 4. Switch to Circle tool and draw a second shape outside the first at (0.05, 0.70) -> (0.25, 0.90)
        canvas.activeTool = .ellipse
        canvas.mouseDown(with: try makeMouse(.leftMouseDown, at: windowPoint(nx: 0.05, ny: 0.70)))
        canvas.mouseDragged(with: try makeMouse(.leftMouseDragged, at: windowPoint(nx: 0.25, ny: 0.90)))
        canvas.mouseUp(with: try makeMouse(.leftMouseUp, at: windowPoint(nx: 0.25, ny: 0.90)))

        #expect(committedShapes.count == 2)
        #expect(committedShapes[1].kind == .ellipse)
        #expect(selectedId == committedShapes[1].id)

        // 5. Switch to Select tool, click first square to select & drag it
        canvas.activeTool = .select
        canvas.mouseDown(with: try makeMouse(.leftMouseDown, at: windowPoint(nx: 0.50, ny: 0.40)))
        canvas.mouseDragged(with: try makeMouse(.leftMouseDragged, at: windowPoint(nx: 0.40, ny: 0.30)))
        canvas.mouseUp(with: try makeMouse(.leftMouseUp, at: windowPoint(nx: 0.40, ny: 0.30)))

        #expect(selectedId == sq1.id)
        #expect(abs(committedShapes[0].x - 0.20) < 0.01)
        #expect(abs(committedShapes[0].y - 0.10) < 0.01)

        // 6. Press Delete key to delete selected shape
        let delEvent = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "\u{7f}",
            charactersIgnoringModifiers: "\u{7f}",
            isARepeat: false,
            keyCode: 51
        ))
        canvas.keyDown(with: delEvent)
        #expect(committedShapes.count == 1)
        #expect(selectedId == nil)
    }

    @Test("MaskCropStitcher geometry zooms focused masks, clamps corners, keeps aspect ratio, and keeps wide/inverted masks full-frame")
    func testMaskCropStitcherGeometrySmallCornerWideAndAspect() {
        // 1. Focused eyebrow-sized mask (125x91 @ (641, 80) on 1024x1024)
        let browMask = CGRect(x: 641, y: 80, width: 125, height: 91)
        let (browCrop, browZoomed) = MaskCropStitcher.computeCropRect(
            maskBounds: browMask,
            canvasWidth: 1024,
            canvasHeight: 1024
        )
        #expect(browZoomed == true)
        #expect(browCrop.width == browCrop.height)
        #expect(browCrop.width >= 256 && browCrop.width <= 360)
        #expect(browCrop.contains(browMask))
        #expect(browCrop.minX >= 0 && browCrop.minY >= 0 && browCrop.maxX <= 1024 && browCrop.maxY <= 1024)

        // 2. Corner-hugging tiny mask (40x40 @ (5, 5)) clamps cleanly inside canvas
        let cornerMask = CGRect(x: 5, y: 5, width: 40, height: 40)
        let (cornerCrop, cornerZoomed) = MaskCropStitcher.computeCropRect(
            maskBounds: cornerMask,
            canvasWidth: 1024,
            canvasHeight: 1024
        )
        #expect(cornerZoomed == true)
        #expect(cornerCrop.minX == 0 && cornerCrop.minY == 0)
        #expect(cornerCrop.contains(cornerMask))

        // 3. Wide / inverted mask (> 55% of canvas) stays full-frame (no zoom crop)
        let wideMask = CGRect(x: 100, y: 100, width: 700, height: 700)
        let (wideCrop, wideZoomed) = MaskCropStitcher.computeCropRect(
            maskBounds: wideMask,
            canvasWidth: 1024,
            canvasHeight: 1024
        )
        #expect(wideZoomed == false)
        #expect(wideCrop == CGRect(x: 0, y: 0, width: 1024, height: 1024))

        // 4. Non-square 4:3 canvas preserves 4:3 crop aspect ratio
        let aspectMask = CGRect(x: 400, y: 300, width: 100, height: 80)
        let (aspectCrop, aspectZoomed) = MaskCropStitcher.computeCropRect(
            maskBounds: aspectMask,
            canvasWidth: 1024,
            canvasHeight: 768
        )
        #expect(aspectZoomed == true)
        let cropAspect = Double(aspectCrop.width) / Double(aspectCrop.height)
        #expect(abs(cropAspect - (1024.0 / 768.0)) < 0.03)
        #expect(aspectCrop.contains(aspectMask))
    }

    @Test("MaskCropStitcher round-trip stitch preserves 100.000% of unmasked pixels, maps top-left Y accurately, and respects maskOutset")
    func testMaskCropStitcherRoundTripExactOutsidePreservationAndOutset() throws {
        // Create a gradient source image (256x256) so Y-flips or color shifts are immediately obvious.
        let w = 256, h = 256
        var srcBytes = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let p = (y * w + x) * 4
                srcBytes[p] = UInt8((x * 200) / w)         // R increases left -> right
                srcBytes[p + 1] = UInt8((y * 200) / h)     // G increases top -> bottom
                srcBytes[p + 2] = 60                       // B constant
            }
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let srcCtx = try #require(CGContext(data: &srcBytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: colorSpace, bitmapInfo: bitmapInfo))
        let srcCG = try #require(srcCtx.makeImage())
        let srcData = NSMutableData()
        let srcDest = try #require(CGImageDestinationCreateWithData(srcData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(srcDest, srcCG, nil)
        #expect(CGImageDestinationFinalize(srcDest))

        // Place a small mask strictly in the TOP-RIGHT quadrant (normalized x: 0.65..0.85, y: 0.10..0.30).
        let shape = EditMarkupShape(kind: .rectangle, color: .red, x: 0.65, y: 0.10, width: 0.20, height: 0.20)
        let maskPNG = try #require(EditMarkupRenderer.renderInpaintMaskPNG(width: w, height: h, shapes: [shape]))

        let plan = try #require(try MaskCropStitcher.preparePlan(
            sourceImageData: srcData as Data,
            maskImageData: maskPNG,
            targetWidth: w,
            targetHeight: h,
            maskBlur: 1.5,
            maskOutset: 0,
            preserveOriginalOutside: true
        ))
        #expect(plan.isZoomCropped == true)
        #expect(plan.cropRect.minX > 80 && plan.cropRect.minY == 0)

        // Simulate Qwen returning a solid bright magenta (255, 0, 255) edited crop.
        let editedCropPNG = try makeSolidPNG(width: w, height: h, r: 1.0, g: 0.0, b: 1.0)
        let stitchedPNG = try MaskCropStitcher.stitch(generatedPNGData: editedCropPNG, plan: plan)

        let outSrc = try #require(CGImageSourceCreateWithData(stitchedPNG as CFData, nil))
        let outCG = try #require(CGImageSourceCreateImageAtIndex(outSrc, 0, nil))
        var outBytes = [UInt8](repeating: 0, count: w * h * 4)
        let outCtx = try #require(CGContext(data: &outBytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: colorSpace, bitmapInfo: bitmapInfo))
        outCtx.draw(outCG, in: CGRect(x: 0, y: 0, width: w, height: h))

        // Inside the top-right mask center (x=192, y=51): must be bright magenta (255, 0, 255)!
        let inP = (51 * w + 192) * 4
        #expect(outBytes[inP] >= 250 && outBytes[inP + 1] <= 5 && outBytes[inP + 2] >= 250, "Top-right mask center must reflect edited magenta (no Y-flip!)")

        // Mirror point in bottom-right (x=192, y=205) and bottom-left (x=40, y=200): MUST be 100.000% identical!
        var maxOutsideDiff = 0
        for y in 0..<h {
            for x in 0..<w {
                // Strictly outside mask + 8px feather band
                if x < 156 || x > 228 || y < 16 || y > 88 {
                    let p = (y * w + x) * 4
                    maxOutsideDiff = max(maxOutsideDiff, abs(Int(outBytes[p]) - Int(srcBytes[p])))
                    maxOutsideDiff = max(maxOutsideDiff, abs(Int(outBytes[p + 1]) - Int(srcBytes[p + 1])))
                    maxOutsideDiff = max(maxOutsideDiff, abs(Int(outBytes[p + 2]) - Int(srcBytes[p + 2])))
                }
            }
        }
        #expect(maxOutsideDiff == 0, "Expected 0 max pixel diff outside feathered mask, got \(maxOutsideDiff)")

        // Verify maskOutset = 8 expands active mask pixel count cleanly.
        let outsetPlan = try #require(try MaskCropStitcher.preparePlan(
            sourceImageData: srcData as Data,
            maskImageData: maskPNG,
            targetWidth: w,
            targetHeight: h,
            maskBlur: 1.5,
            maskOutset: 8,
            preserveOriginalOutside: true
        ))
        #expect(outsetPlan.maskPixelCount > plan.maskPixelCount)
    }

    @Test("Crop & Stitch routes ONLY to VLM/Kontext models (never T2I or true mask-channel inpainters) and preserves 3-channel RGB wire invariant")
    func testCropAndStitchModelRoutingAndWireInvariants() async throws {
        let tmp = try makeTempDir("atelier-cropstitch-routing")
        defer { try? FileManager.default.removeItem(at: tmp) }

        // Write a mock custom.json with all 3 archetypes: Qwen 2.1 (kontext), Krea 2 (T2I), Flux Fill (inpainting).
        let customJSON = """
        [
          {"file": "qwen_image_2.1_turbo_i8x.ckpt", "name": "Qwen 2.1 Turbo", "version": "qwen_image_2.1", "modifier": "kontext"},
          {"file": "krea_2_turbo_i8x.ckpt", "name": "Krea 2 Turbo", "version": "krea2"},
          {"file": "flux_1_fill_q8p.ckpt", "name": "Flux.1 Fill", "version": "flux1", "modifier": "inpainting"}
        ]
        """
        try customJSON.write(to: tmp.appendingPathComponent("custom.json"), atomically: true, encoding: .utf8)
        for f in ["qwen_image_2.1_turbo_i8x.ckpt", "krea_2_turbo_i8x.ckpt", "flux_1_fill_q8p.ckpt"] {
            try Data([0]).write(to: tmp.appendingPathComponent(f))
        }

        #expect(DrawThingsGRPCBackend.shouldUseCropAndStitch(modelFile: "qwen_image_2.1_turbo_i8x.ckpt", modelsDirectory: tmp) == true)
        #expect(DrawThingsGRPCBackend.shouldUseCropAndStitch(modelFile: "krea_2_turbo_i8x.ckpt", modelsDirectory: tmp) == false)
        #expect(DrawThingsGRPCBackend.shouldUseCropAndStitch(modelFile: "flux_1_fill_q8p.ckpt", modelsDirectory: tmp) == false)

        // Verify gRPC request built with cropStitchOverride omits mask tensor, enforces 3-ch RGB canvas, strength=1.0, preserveOriginal=false.
        let srcPNG = try makeSolidPNG(width: 256, height: 256, r: 0.2, g: 0.5, b: 0.8)
        let shape = EditMarkupShape(kind: .rectangle, color: .red, x: 0.6, y: 0.1, width: 0.15, height: 0.15)
        let maskPNG = try #require(EditMarkupRenderer.renderInpaintMaskPNG(width: 256, height: 256, shapes: [shape]))

        let srcURL = tmp.appendingPathComponent("src.png")
        let maskURL = tmp.appendingPathComponent("mask.png")
        try srcPNG.write(to: srcURL)
        try maskPNG.write(to: maskURL)

        let recipe = GenerationRecipe(
            prompt: "Remove the mark",
            seed: 42,
            modelFile: "qwen_image_2.1_turbo_i8x.ckpt",
            width: 256,
            height: 256,
            strength: 0.75,
            preserveOriginalAfterInpaint: true,
            referenceImages: [ReferenceImageRef(filename: "src.png", label: "Src", role: .canvas)],
            hasMask: true
        )
        let req = GenerationRequest(recipe: recipe, referenceImageURLs: [srcURL], maskImageURL: maskURL)
        let backend = DrawThingsGRPCBackend(binaryPath: "/nonexistent", modelsDirectoryPath: tmp.path)
        let plan = try #require(try await backend.prepareCropAndStitchPlanIfApplicable(for: req, modelsDirectory: tmp))
        #expect(plan.isZoomCropped == true)

        let grpcReq = try await backend.buildGRPCRequest(from: req, modelsDirectory: tmp, cropStitchOverride: plan)
        #expect(grpcReq.mask.isEmpty, "Crop & Stitch must run Qwen natively unmasked (no per-step latent mask)")
        #expect(!grpcReq.image.isEmpty, "Zoomed crop must be attached as Canvas image")
        let imgBlob = try #require(grpcReq.contents.first)
        let header = try DrawThingsTensorCodec.parseHeader(from: imgBlob)
        #expect(header.dimensions == [1, 256, 256, 3], "Canvas tensor must ALWAYS stay 3-channel RGB!")

        // Wide masks (like Spaceship Designs 79% x 46%) and inverted masks MUST return nil from
        // prepareCropAndStitchPlanIfApplicable so DrawThingsGRPCBackend dispatches Draw Things'
        // native per-step latent mask instead of running full-frame unmasked Qwen and post-cutting.
        let wideShape = EditMarkupShape(
            kind: .rectangle,
            color: .red,
            x: 0.0024,
            y: 0.0179,
            width: 0.7901,
            height: 0.4608
        )
        #expect(MaskCropStitcher.willZoomCrop(shapes: [shape], invertMask: false, canvasWidth: 1024, canvasHeight: 1024) == true)
        #expect(MaskCropStitcher.willZoomCrop(shapes: [wideShape], invertMask: false, canvasWidth: 1024, canvasHeight: 1024) == false)
        #expect(MaskCropStitcher.willZoomCrop(shapes: [shape], invertMask: true, canvasWidth: 1024, canvasHeight: 1024) == false)

        let wideMaskPNG = try #require(EditMarkupRenderer.renderInpaintMaskPNG(width: 256, height: 256, shapes: [wideShape]))
        let wideMaskURL = tmp.appendingPathComponent("wide_mask.png")
        try wideMaskPNG.write(to: wideMaskURL)
        let wideReq = GenerationRequest(recipe: recipe, referenceImageURLs: [srcURL], maskImageURL: wideMaskURL)
        let widePlan = try await backend.prepareCropAndStitchPlanIfApplicable(for: wideReq, modelsDirectory: tmp)
        #expect(widePlan == nil, "Wide masks must bypass Crop & Stitch and use Draw Things native per-step mask")

        let wideGRPC = try await backend.buildGRPCRequest(from: wideReq, modelsDirectory: tmp, cropStitchOverride: widePlan)
        #expect(!wideGRPC.mask.isEmpty, "Wide mask must dispatch native bit-packed grpcReq.mask")
        #expect(!wideGRPC.image.isEmpty, "Wide mask must attach clean 3-ch RGB Canvas")
        let maskBlob = try #require(wideGRPC.contents.first(where: { (try? DrawThingsTensorCodec.parseHeader(from: $0).dimensions) == [256, 256] }))
        let maskHeader = try DrawThingsTensorCodec.parseHeader(from: maskBlob)
        #expect(maskHeader.dimensions == [256, 256])

        let invertedMaskPNG = try #require(EditMarkupRenderer.renderInpaintMaskPNG(width: 256, height: 256, shapes: [shape], invert: true))
        let invertedMaskURL = tmp.appendingPathComponent("inverted_mask.png")
        try invertedMaskPNG.write(to: invertedMaskURL)
        let invertedReq = GenerationRequest(recipe: recipe, referenceImageURLs: [srcURL], maskImageURL: invertedMaskURL)
        let invertedPlan = try await backend.prepareCropAndStitchPlanIfApplicable(for: invertedReq, modelsDirectory: tmp)
        #expect(invertedPlan == nil, "Inverted masks cover the full frame and must use Draw Things native per-step mask")
    }

    @MainActor
    @Test("Zoomed MarkupCanvasNSView inside NSScrollView maps tight-box mouse drags 1-to-1 to normalized coordinates")
    func testZoomedMarkupCanvasTightBoxDrawing() throws {
        _ = NSApplication.shared
        let png = try makeSolidPNG(width: 400, height: 400, r: 0.2, g: 0.2, b: 0.3)
        let nsImg = try #require(NSImage(data: png))

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        // Simulate 3x zoom (1216 x 1216 document view inside 400 x 400 viewport)
        let canvas = MarkupCanvasNSView(frame: NSRect(x: 0, y: 0, width: 1216, height: 1216))
        canvas.sourceImage = nsImg
        canvas.activeTool = .rectangle
        var added: [EditMarkupShape] = []
        canvas.onAddShape = { added.append($0) }
        scroll.documentView = canvas
        // Scroll to top-right region
        canvas.scroll(NSPoint(x: 700, y: 50))

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 400),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        defer { window.orderOut(nil) }
        window.contentView = scroll
        window.layoutIfNeeded()

        let imgRect = canvas.fittedImageRect
        #expect(abs(imgRect.width - 1200) < 1.0)

        func winPt(nx: CGFloat, ny: CGFloat) -> NSPoint {
            let viewPt = NSPoint(x: imgRect.minX + nx * imgRect.width, y: imgRect.minY + ny * imgRect.height)
            return canvas.convert(viewPt, to: nil)
        }
        func mouse(_ type: NSEvent.EventType, at pt: NSPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: pt, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1.0
            ))
        }

        // Draw a razor-tight 1.5% x 1.5% box at (0.68, 0.10) -> (0.695, 0.115) while scrolled & zoomed 3x!
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: winPt(nx: 0.68, ny: 0.10)))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: winPt(nx: 0.695, ny: 0.115)))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: winPt(nx: 0.695, ny: 0.115)))

        let tight = try #require(added.first)
        #expect(abs(tight.x - 0.68) < 0.005)
        #expect(abs(tight.y - 0.10) < 0.005)
        #expect(abs(tight.width - 0.015) < 0.005)
        #expect(abs(tight.height - 0.015) < 0.005)
    }
}
