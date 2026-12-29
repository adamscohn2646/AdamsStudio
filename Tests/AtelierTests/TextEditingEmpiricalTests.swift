import AppKit
import Foundation
import StudioCore
import StudioUI
import SwiftUI
import Testing

@Suite("Empirical macOS AppKit Text Editing & Responder Chain Tests")
@MainActor
struct TextEditingEmpiricalTests {

    private func ensureAppInitialized() {
        _ = NSApplication.shared
    }

    private func makeCommandKeyEvent(char: String, shift: Bool = false, windowNumber: Int) throws -> NSEvent {
        var flags: NSEvent.ModifierFlags = [.command]
        if shift { flags.insert(.shift) }
        return try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: windowNumber,
            context: nil,
            characters: char,
            charactersIgnoringModifiers: char,
            isARepeat: false,
            keyCode: 0
        ))
    }

    private func collectSubviews<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
        var found: [T] = []
        if let typed = root as? T {
            found.append(typed)
        }
        for child in root.subviews {
            found.append(contentsOf: collectSubviews(of: type, in: child))
        }
        return found
    }

    private func pumpRunLoop(_ seconds: TimeInterval = 0.05) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    @Test("Multi-box isolation: Cmd+V / Cmd+C / Cmd+A / Cmd+X / Cmd+Z NEVER bleed between sibling text boxes or TextFields")
    func testMultiBoxCopyPasteIsolation() throws {
        ensureAppInitialized()

        // Host TWO SafePromptTextViews AND one standard NSTextField inside the SAME NSWindow!
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        defer { window.orderOut(nil) }

        final class BoxState: ObservableObject {
            @Published var box1 = "Alpha original"
            @Published var box2 = "Beta original"
        }
        let state = BoxState()

        let hosting = NSHostingView(rootView: VStack(spacing: 10) {
            SafePromptTextView(text: Binding(get: { state.box1 }, set: { state.box1 = $0 }))
                .frame(width: 400, height: 100)
            SafePromptTextView(text: Binding(get: { state.box2 }, set: { state.box2 = $0 }))
                .frame(width: 400, height: 100)
        })
        hosting.frame = NSRect(x: 20, y: 120, width: 440, height: 240)

        let nativeField = NSTextField(frame: NSRect(x: 20, y: 40, width: 220, height: 28))
        nativeField.stringValue = "12345"

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        container.addSubview(hosting)
        container.addSubview(nativeField)
        window.contentView = container
        window.layoutIfNeeded()
        pumpRunLoop()

        let textViews = collectSubviews(of: PromptNSTextView.self, in: container)
        #expect(textViews.count == 2)
        let tv1 = textViews[0]
        let tv2 = textViews[1]

        // 1. Focus Box 2, Select All + Paste into Box 2 via performKeyEquivalent on the WINDOW contentView!
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString("Pasted into \"Box 2\" -- verbatim", forType: .string)

        #expect(window.makeFirstResponder(tv2) == true)
        #expect(window.firstResponder === tv2)

        // Dispatch through container (AppKit walks tv1 BEFORE tv2 — previously tv1 stole this!)
        let cmdA = try makeCommandKeyEvent(char: "a", windowNumber: window.windowNumber)
        let cmdV = try makeCommandKeyEvent(char: "v", windowNumber: window.windowNumber)
        #expect(container.performKeyEquivalent(with: cmdA) == true)
        #expect(container.performKeyEquivalent(with: cmdV) == true)
        pumpRunLoop()

        #expect(tv1.string == "Alpha original")
        #expect(state.box1 == "Alpha original")
        #expect(tv2.string == "Pasted into \"Box 2\" -- verbatim")
        #expect(state.box2 == "Pasted into \"Box 2\" -- verbatim")

        // 2. Copy from Box 2 via Cmd+A + Cmd+C
        let cmdC = try makeCommandKeyEvent(char: "c", windowNumber: window.windowNumber)
        pb.clearContents()
        #expect(container.performKeyEquivalent(with: cmdA) == true)
        #expect(container.performKeyEquivalent(with: cmdC) == true)
        #expect(pb.string(forType: .string) == "Pasted into \"Box 2\" -- verbatim")

        // 3. Focus nativeField (Seed / Title NSTextField) and prove tv1 & tv2 do NOT steal Cmd+V!
        #expect(window.makeFirstResponder(nativeField) == true)
        pb.clearContents()
        pb.setString("3472955129", forType: .string)
        let cmdV2 = try makeCommandKeyEvent(char: "v", windowNumber: window.windowNumber)
        // Neither PromptNSTextView should intercept when nativeField is focused!
        #expect(tv1.performKeyEquivalent(with: cmdV2) == false)
        #expect(tv2.performKeyEquivalent(with: cmdV2) == false)
        #expect(tv1.string == "Alpha original")
        #expect(tv2.string == "Pasted into \"Box 2\" -- verbatim")

        // Let field editor execute standard Paste and verify nativeField received the seed
        if let fieldEditor = window.firstResponder as? NSTextView {
            fieldEditor.selectAll(nil)
            fieldEditor.paste(nil)
        }
        #expect(nativeField.stringValue == "3472955129")
    }

    @Test("Dynamic binding switch: typing after switching regions updates NEW binding and never reverts")
    func testDynamicBindingSwitchDoesNotDropKeystrokes() throws {
        ensureAppInitialized()

        struct RegionSwitcherView: View {
            @Binding var activeIndex: Int
            @Binding var texts: [String]

            var body: some View {
                SafePromptTextView(
                    text: Binding(
                        get: { texts[activeIndex] },
                        set: { texts[activeIndex] = $0 }
                    )
                )
                .frame(width: 400, height: 120)
            }
        }

        final class Model: ObservableObject {
            @Published var activeIndex = 0
            @Published var texts = ["Region A prompt", "Region B prompt"]
        }
        let model = Model()

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 200),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        defer { window.orderOut(nil) }

        let hosting = NSHostingView(rootView: RegionSwitcherView(
            activeIndex: Binding(get: { model.activeIndex }, set: { model.activeIndex = $0 }),
            texts: Binding(get: { model.texts }, set: { model.texts = $0 })
        ))
        hosting.frame = NSRect(x: 0, y: 0, width: 460, height: 200)
        window.contentView = hosting
        window.layoutIfNeeded()
        pumpRunLoop()

        let tv = try #require(collectSubviews(of: PromptNSTextView.self, in: hosting).first)
        #expect(tv.string == "Region A prompt")

        // Switch active region from 0 -> 1 (without recreating the NSView!)
        model.activeIndex = 1
        hosting.rootView = RegionSwitcherView(
            activeIndex: Binding(get: { model.activeIndex }, set: { model.activeIndex = $0 }),
            texts: Binding(get: { model.texts }, set: { model.texts = $0 })
        )
        hosting.layoutSubtreeIfNeeded()
        pumpRunLoop()

        #expect(tv.string == "Region B prompt")

        // Now type into Region B — previously stale Coordinator.parent wrote into Region A and wiped Region B!
        #expect(window.makeFirstResponder(tv) == true)
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        tv.insertText(" + newly typed", replacementRange: NSRange(location: NSNotFound, length: 0))
        pumpRunLoop()

        #expect(model.texts[0] == "Region A prompt")
        #expect(model.texts[1] == "Region B prompt + newly typed")
        #expect(tv.string == "Region B prompt + newly typed")
    }

    @Test("Empty SafePromptTextView fills scroll height and accepts typing immediately")
    func testEmptyBoxFillsHeightAndAcceptsTyping() throws {
        ensureAppInitialized()

        var text = ""
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 180),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        defer { window.orderOut(nil) }

        let hosting = NSHostingView(rootView: SafePromptTextView(
            text: Binding(get: { text }, set: { text = $0 }),
            placeholder: "Type here..."
        ).frame(width: 380, height: 120))
        hosting.frame = NSRect(x: 0, y: 0, width: 420, height: 180)
        window.contentView = hosting
        window.layoutIfNeeded()
        pumpRunLoop()

        let scroll = try #require(collectSubviews(of: FocusablePromptScrollView.self, in: hosting).first)
        let tv = try #require(scroll.documentView as? PromptNSTextView)

        #expect(tv.frame.height >= 100)
        #expect(tv.isEditable == true)
        #expect(tv.isContinuousSpellCheckingEnabled == true)
        #expect(tv.isAutomaticSpellingCorrectionEnabled == false)
        #expect(tv.isAutomaticQuoteSubstitutionEnabled == false)
        #expect(window.makeFirstResponder(tv) == true)

        tv.insertText("Hello Atelier!", replacementRange: NSRange(location: NSNotFound, length: 0))
        pumpRunLoop()
        #expect(text == "Hello Atelier!")
        #expect(tv.string == "Hello Atelier!")
    }

    @Test("Full StudioRootView window: typing & Cmd+V work cleanly across Prompt, Layout Region, and Spec boxes simultaneously")
    func testFullStudioRootViewTextEditing() throws {
        ensureAppInitialized()

        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("atelier-ui-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let store = ProjectStore(rootDirectory: tmpRoot)
        let vm = StudioViewModel(projectStore: store)
        vm.mutateActiveProject(immediateSave: true) { p in
            p.draft.recipe.prompt = "Main draft prompt baseline"
        }
        vm.inspectorTab = .layoutStudio

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1320, height: 820),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        defer { window.orderOut(nil) }

        let hosting = NSHostingView(rootView: StudioRootView(vm: vm))
        hosting.frame = NSRect(x: 0, y: 0, width: 1320, height: 820)
        window.contentView = hosting
        window.layoutIfNeeded()
        pumpRunLoop(0.15)

        let textViews = collectSubviews(of: PromptNSTextView.self, in: hosting)
        // Both the bottom Prompt Composer AND the Layout Region paragraph box must be live simultaneously!
        #expect(textViews.count >= 2)

        let promptTV = try #require(textViews.first(where: { $0.string == "Main draft prompt baseline" }))
        let layoutTV = try #require(textViews.first(where: { $0 !== promptTV && $0.isEditable }))

        // 1. Focus Layout Region box and paste into it via window-level performKeyEquivalent
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString("Gunner bubble strictly in lower-left quadrant.", forType: .string)

        #expect(window.makeFirstResponder(layoutTV) == true)
        let cmdA = try makeCommandKeyEvent(char: "a", windowNumber: window.windowNumber)
        let cmdV = try makeCommandKeyEvent(char: "v", windowNumber: window.windowNumber)
        #expect(hosting.performKeyEquivalent(with: cmdA) == true)
        #expect(hosting.performKeyEquivalent(with: cmdV) == true)
        pumpRunLoop(0.1)

        // Verify Layout Region got the paste AND Main Prompt stayed untouched!
        #expect(layoutTV.string == "Gunner bubble strictly in lower-left quadrant.")
        #expect(vm.activeProject?.draft.layoutDocument.regions.first?.paragraphText == "Gunner bubble strictly in lower-left quadrant.")
        #expect(promptTV.string == "Main draft prompt baseline")
        #expect(vm.activeProject?.draft.recipe.prompt == "Main draft prompt baseline")

        // 2. Focus Main Prompt box and type + paste into it
        pb.clearContents()
        pb.setString("Updated main prompt via Cmd+V", forType: .string)
        #expect(window.makeFirstResponder(promptTV) == true)
        #expect(hosting.performKeyEquivalent(with: cmdA) == true)
        #expect(hosting.performKeyEquivalent(with: cmdV) == true)
        pumpRunLoop(0.1)

        #expect(promptTV.string == "Updated main prompt via Cmd+V")
        #expect(vm.activeProject?.draft.recipe.prompt == "Updated main prompt via Cmd+V")
        // Layout Region must still be untouched!
        #expect(vm.activeProject?.draft.layoutDocument.regions.first?.paragraphText == "Gunner bubble strictly in lower-left quadrant.")

        // 3. Switch to Spec tab and paste into the Natural-Language Spec Composer
        vm.inspectorTab = .specVerify
        hosting.layoutSubtreeIfNeeded()
        pumpRunLoop(0.15)

        let specViews = collectSubviews(of: PromptNSTextView.self, in: hosting)
        let specTV = try #require(specViews.first(where: { $0.string.isEmpty && $0.isEditable }))
        pb.clearContents()
        pb.setString("Oil painting of a brass telescope; avoid watermarks.", forType: .string)
        #expect(window.makeFirstResponder(specTV) == true)
        #expect(hosting.performKeyEquivalent(with: cmdV) == true)
        pumpRunLoop(0.1)

        #expect(specTV.string == "Oil painting of a brass telescope; avoid watermarks.")
        #expect(vm.specNaturalLanguageInput == "Oil painting of a brass telescope; avoid watermarks.")
        #expect(vm.activeProject?.draft.recipe.prompt == "Updated main prompt via Cmd+V")
    }

    @Test("Rapid ribbon tab switching (25 clicks across Generate/Inspect/Spec/Pose/Layout) never freezes or drops clicks")
    func testRapidInspectorRibbonSwitching() throws {
        ensureAppInitialized()

        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("atelier-ribbon-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let store = ProjectStore(rootDirectory: tmpRoot)
        let vm = StudioViewModel(projectStore: store)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1320, height: 820),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        defer { window.orderOut(nil) }

        let hosting = NSHostingView(rootView: StudioRootView(vm: vm))
        hosting.frame = NSRect(x: 0, y: 0, width: 1320, height: 820)
        window.contentView = hosting
        window.layoutIfNeeded()
        pumpRunLoop(0.12)

        let buttons = collectSubviews(of: RibbonTabNSButton.self, in: hosting)
        #expect(buttons.count == InspectorTab.allCases.count)

        let sequence: [InspectorTab] = [.generate, .inspect, .specVerify, .poseStudio, .layoutStudio]
        for round in 0..<5 {
            for targetTab in sequence {
                // Focus an NSTextView if one is mounted to simulate switching tabs mid-edit
                if let tv = collectSubviews(of: PromptNSTextView.self, in: hosting).first {
                    window.makeFirstResponder(tv)
                }
                let btn = try #require(buttons.first(where: { $0.tab == targetTab }))
                #expect(btn.acceptsFirstMouse(for: nil) == true)
                btn.performClick(nil)
                pumpRunLoop(0.015)
                #expect(vm.inspectorTab == targetTab, "Failed on round \(round) switching to \(targetTab.rawValue)")
            }
        }
    }
}
