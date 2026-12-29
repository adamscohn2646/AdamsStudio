import AppKit
import StudioCore
import StudioUI
import SwiftUI

@main
struct AtelierApp: App {
    @State private var viewModel = StudioViewModel()

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        if Bundle.main.bundlePath.hasSuffix(".app") == false,
           let logo = StudioBranding.loadLogoImage() {
            NSApplication.shared.applicationIconImage = logo
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        WindowGroup("Adam's Studio") {
            StudioRootView(vm: viewModel)
                .frame(minWidth: 1120, minHeight: 720)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    viewModel.saveAllPendingProjects()
                    viewModel.shutdownEngine()
                }
        }
        .defaultSize(width: 1440, height: 880)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Project") {
                    viewModel.createProject(name: "Project \(viewModel.projects.count + 1)")
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("New Subproject in Active Project") {
                    if let activeId = viewModel.activeProjectId {
                        viewModel.createProject(
                            name: "Subproject \(viewModel.projects.count + 1)",
                            parentProjectId: activeId
                        )
                    }
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(viewModel.activeProjectId == nil)
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings...") {
                    viewModel.showSettingsSheet = true
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandMenu("Studio") {
                Button("Generate Image") {
                    viewModel.generateSingle()
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(viewModel.isGenerating)

                Button("Cancel Generation") {
                    viewModel.cancelGeneration()
                }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(!viewModel.isGenerating)

                Divider()

                Button("Copy Selected Recipe JSON") {
                    if let rec = viewModel.selectedGeneration {
                        viewModel.copyRecipeJSON(rec.recipe)
                    }
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(viewModel.selectedGeneration == nil)

                Button("Reveal Selected Image in Finder") {
                    if let rec = viewModel.selectedGeneration {
                        viewModel.revealInFinder(record: rec)
                    }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(viewModel.selectedGeneration == nil)

                Button("Export PNG with Embedded Recipe...") {
                    if let rec = viewModel.selectedGeneration {
                        viewModel.exportPNGWithRecipe(record: rec)
                    }
                }
                .disabled(viewModel.selectedGeneration == nil)

                Button("Export Clean PNG (No Metadata)...") {
                    if let rec = viewModel.selectedGeneration {
                        viewModel.exportCleanPNG(record: rec)
                    }
                }
                .disabled(viewModel.selectedGeneration == nil)

                Button("Export Current Best Images...") {
                    viewModel.presentExportCurrentBestSheet(rootProjectId: viewModel.activeProjectId)
                }

                Button("Split / Fork Active Project...") {
                    if let activeId = viewModel.activeProjectId {
                        viewModel.presentSplitProjectSheet(
                            sourceProjectId: activeId,
                            anchorGenerationId: viewModel.selectedGeneration?.id
                        )
                    }
                }
                .disabled(viewModel.activeProject?.generations.isEmpty ?? true)

                Button("Export Prompt Failure Log (All Projects JSONL)...") {
                    viewModel.exportAllProjectFailuresJSONL()
                }

                Divider()

                Button("Verify Selected Image Against Spec") {
                    viewModel.inspectorTab = .specVerify
                    viewModel.verifySelectedImageAgainstSpec()
                }
                .keyboardShortcut("v", modifiers: [.command, .option])
                .disabled(viewModel.selectedGeneration == nil)
            }
        }
    }
}
