import AppKit
import StudioCore
import StudioEngine
import SwiftUI
import UniformTypeIdentifiers

public enum StudioBranding {
    public static let appName = "Adam's Studio"

    public static func loadLogoImage() -> NSImage? {
        if let url = Bundle.main.url(forResource: "AppLogo", withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            return image
        }
        if let url = Bundle.module.url(forResource: "AppLogo", withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            return image
        }
        return nil
    }
}

public struct StudioRootView: View {
    @Bindable var vm: StudioViewModel
    @State private var showLaunchSplash = true
    @State private var minimumSplashElapsed = false

    public init(vm: StudioViewModel) {
        self.vm = vm
    }

    public var body: some View {
        ZStack {
            VStack(spacing: 0) {
                NavigationSplitView {
                    ProjectSidebarView(vm: vm)
                        .navigationSplitViewColumnWidth(min: 245, ideal: 275, max: 350)
                } content: {
                    CanvasWorkspaceView(vm: vm)
                        .navigationSplitViewColumnWidth(min: 480, ideal: 700)
                } detail: {
                    InspectorPanelsView(vm: vm)
                        .navigationSplitViewColumnWidth(min: 310, ideal: 365, max: 480)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Divider()

                StudioStatusFooterBar(vm: vm)
            }

            if showLaunchSplash {
                StudioLaunchSplashView(backendHealth: vm.backendHealth) {
                    dismissSplash()
                }
                .transition(.opacity)
                .zIndex(10)
            }
        }
        .navigationTitle(vm.activeProjectId.map { vm.projectBreadcrumb(for: $0) } ?? StudioBranding.appName)
        .task {
            try? await Task.sleep(for: .milliseconds(900))
            minimumSplashElapsed = true
            if vm.backendHealth != nil {
                dismissSplash()
                return
            }
            try? await Task.sleep(for: .milliseconds(1300))
            dismissSplash()
        }
        .onChange(of: vm.backendHealth != nil) { _, isReady in
            if isReady && minimumSplashElapsed {
                dismissSplash()
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                Button {
                    vm.showCraftReportSheet = true
                } label: {
                    Label("Craft Report", systemImage: "chart.bar.doc.horizontal")
                }
                .disabled((vm.activeProject?.generations.isEmpty ?? true))
                .help("View creative effort, provenance timeline, design elements breakdown, and export a shareable Process Card PNG")

                Button {
                    vm.presentExportCurrentBestSheet(rootProjectId: vm.activeProjectId)
                } label: {
                    Label("Export Best", systemImage: "crown")
                }
                .help("Export all Current Best images from this project and its subprojects")

                Button {
                    vm.showImportRecipeSheet = true
                } label: {
                    Label("Import Recipe", systemImage: "square.and.arrow.down")
                }
                .help("Paste Recipe JSON or load embedded recipe from an exported PNG")

                if let selected = vm.selectedGeneration {
                    Button {
                        vm.copyRecipeJSON(selected.recipe)
                    } label: {
                        Label("Copy Recipe", systemImage: "doc.on.doc")
                    }
                    .help("Copy complete reproducible Recipe JSON for selected image")
                }

                Button {
                    vm.showSettingsSheet = true
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
                .help("Engine, Models & VLM Interrogation Settings")
            }
        }
        .sheet(isPresented: $vm.showSettingsSheet) {
            SettingsSheetView(vm: vm)
        }
        .sheet(isPresented: $vm.showImportRecipeSheet) {
            ImportRecipeSheetView(vm: vm)
        }
        .sheet(isPresented: $vm.showStudioImagePickerSheet) {
            StudioImagePickerSheet(vm: vm)
        }
        .sheet(isPresented: $vm.showCraftReportSheet) {
            CraftReportSheetView(vm: vm)
        }
        .sheet(item: $vm.splitSheetContext) { ctx in
            ProjectSplitSheetView(vm: vm, context: ctx)
        }
        .sheet(isPresented: $vm.showExportBestSheet) {
            ExportCurrentBestSheetView(vm: vm)
        }
    }

    private func dismissSplash() {
        guard showLaunchSplash else { return }
        withAnimation(.easeOut(duration: 0.35)) {
            showLaunchSplash = false
        }
    }
}

private struct StudioLaunchSplashView: View {
    let backendHealth: BackendHealthStatus?
    let onDismiss: () -> Void
    private let logoImage = StudioBranding.loadLogoImage()

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .overlay(Color.black.opacity(0.28))
                .ignoresSafeArea()

            VStack(spacing: 18) {
                if let logoImage {
                    Image(nsImage: logoImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 240, height: 240)
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 22, style: .continuous)
                                .stroke(Color.white.opacity(0.28), lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(0.32), radius: 18, y: 10)
                }

                VStack(spacing: 6) {
                    Text(StudioBranding.appName)
                        .font(.system(size: 26, weight: .semibold, design: .serif))
                        .foregroundStyle(.primary)

                    HStack(spacing: 8) {
                        if let health = backendHealth {
                            Image(systemName: health.isReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(health.isReady ? .green : .orange)
                            Text(health.isReady ? "Engine Ready" : health.message)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else {
                            ProgressView()
                                .controlSize(.small)
                            Text("Starting Studio Engine…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .padding(.horizontal, 34)
            .padding(.vertical, 28)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .stroke(Color.white.opacity(0.18), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.38), radius: 30, y: 14)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            onDismiss()
        }
    }
}

public struct StudioStatusFooterBar: View {
    @Bindable var vm: StudioViewModel
    @State private var showErrorDetailsPopover = false

    public init(vm: StudioViewModel) {
        self.vm = vm
    }

    public var body: some View {
        HStack(spacing: 10) {
            if let err = vm.lastErrorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Text(err)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(err)

                    Button("Details") {
                        showErrorDetailsPopover.toggle()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .popover(isPresented: $showErrorDetailsPopover, arrowEdge: .top) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Label("Error Details", systemImage: "exclamationmark.triangle.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.orange)
                                Spacer()
                                Button("Copy") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(err, forType: .string)
                                }
                                .controlSize(.mini)
                            }
                            Text(err)
                                .font(.caption)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(12)
                        .frame(width: 420)
                    }

                    Button {
                        vm.lastErrorMessage = nil
                        showErrorDetailsPopover = false
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("Dismiss error")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
            } else if let status = vm.statusBannerMessage {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(.green)
                    Text(status)
                        .font(.caption2)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .transition(.opacity)
            } else if let health = vm.backendHealth {
                HStack(spacing: 5) {
                    Circle()
                        .fill(health.isReady ? Color.green : Color.orange)
                        .frame(width: 6, height: 6)
                    Text(health.isReady ? "Engine Ready (\(vm.settings.engineBackendMode == .grpcServer ? "gRPC" : "CLI"))" : health.message)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } else {
                Text("Ready")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 12)

            if vm.isGenerating {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text(vm.currentProgress?.stage ?? "Generating…")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if vm.batchQueueRemaining > 1 {
                        Text("(\(vm.batchQueueRemaining) left)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
            }

            if let proj = vm.activeProject {
                HStack(spacing: 8) {
                    Text(proj.draft.recipe.modelDisplayName)
                        .lineLimit(1)
                    Text("·")
                        .foregroundStyle(.quaternary)
                    Text("\(proj.generations.count) image\(proj.generations.count == 1 ? "" : "s")")
                        .monospacedDigit()
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 26)
        .frame(maxWidth: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

public struct SettingsSheetView: View {
    @Bindable var vm: StudioViewModel
    @Environment(\.dismiss) private var dismiss

    public init(vm: StudioViewModel) {
        self.vm = vm
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Adam's Studio Settings")
                    .font(.title2.weight(.semibold))
                Spacer()
                Button("Done") {
                    vm.saveSettings()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }

            Form {
                Section("Standalone Open-Source Engine (draw-things-community)") {
                    Picker("Engine Mode", selection: $vm.settings.engineBackendMode) {
                        ForEach(EngineBackendMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }

                    if vm.settings.engineBackendMode == .grpcServer {
                        HStack {
                            TextField("gRPC Server Binary", text: $vm.settings.grpcServerBinaryPath)
                            Button("Browse...") {
                                let panel = NSOpenPanel()
                                panel.canChooseFiles = true
                                panel.canChooseDirectories = false
                                if panel.runModal() == .OK, let url = panel.url {
                                    vm.settings.grpcServerBinaryPath = url.path
                                }
                            }
                        }

                        Stepper(
                            "GPU Weights Cache: \(vm.settings.weightsCacheGB) GiB",
                            value: $vm.settings.weightsCacheGB,
                            in: 0...32,
                            step: 2
                        )
                    } else {
                        HStack {
                            TextField("Legacy CLI Binary", text: $vm.settings.engineBinaryPath)
                            Button("Browse...") {
                                let panel = NSOpenPanel()
                                panel.canChooseFiles = true
                                panel.canChooseDirectories = false
                                if panel.runModal() == .OK, let url = panel.url {
                                    vm.settings.engineBinaryPath = url.path
                                }
                            }
                        }
                    }

                    HStack {
                        TextField("Models Directory", text: $vm.settings.modelsDirectoryPath)
                        Button("Browse...") {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = false
                            panel.canChooseDirectories = true
                            if panel.runModal() == .OK, let url = panel.url {
                                vm.settings.modelsDirectoryPath = url.path
                            }
                        }
                    }

                    if vm.modelCatalog.models.isEmpty {
                        Text("No .ckpt models found in this folder yet. Point Models Directory to an existing Draw Things Models folder or place Draw Things-format .ckpt checkpoints (and optional custom.json) into ~/AtelierModels.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    Toggle(
                        "Auto-bump locked seed when chaining a reference on the same model",
                        isOn: $vm.settings.autoBumpSeedOnSelfCollision
                    )

                    if let health = vm.backendHealth {
                        LabeledContent("Status") {
                            Text(health.message)
                                .foregroundStyle(health.isReady ? .green : .orange)
                        }
                        if let commit = health.upstreamCommit {
                            LabeledContent("Upstream Sync") {
                                Text("\(commit.prefix(12)) · \(health.lastSyncedAt ?? "")")
                                    .font(.caption.monospaced())
                            }
                        }
                    }

                    if vm.settings.engineBackendMode == .grpcServer {
                        HStack {
                            Button("Restart Local Engine Server") {
                                vm.saveSettings()
                                vm.restartEngineServer()
                            }
                            .controlSize(.small)
                            Spacer()
                        }
                    }

                    Text("Keep up with upstream draw-things-community by running ./scripts/sync-engine.sh in this repo.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Image Interrogation & Spec Verification (Vision LLM)") {
                    Picker("VLM Provider", selection: $vm.settings.vlmProviderKind) {
                        ForEach(VLMProviderKind.allCases) { kind in
                            Text(kind.rawValue).tag(kind)
                        }
                    }

                    let cached = vm.cachedVLMModels
                    TextField("Model ID", text: $vm.settings.vlmModelID)
                    if !cached.isEmpty {
                        HStack {
                            Text("Cached local VLMs:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ForEach(cached.prefix(3), id: \.self) { m in
                                Button(m.components(separatedBy: "/").last ?? m) {
                                    vm.settings.vlmModelID = m
                                }
                                .controlSize(.mini)
                            }
                        }
                    }

                    if vm.settings.vlmProviderKind == .mlxVLM {
                        TextField("mlx_vlm.generate Path", text: $vm.settings.vlmBinaryPath)
                        Toggle("Offline Mode (HF_HUB_OFFLINE=1 — instant load from cache)", isOn: $vm.settings.vlmOfflineOnly)
                    } else {
                        TextField("OpenAI-Compatible Base URL", text: $vm.settings.vlmEndpointURL)
                        SecureField("API Key (optional)", text: $vm.settings.vlmAPIKey)
                    }
                }
            }
            .formStyle(.grouped)
        }
        .padding(18)
        .frame(width: 640, height: 540)
    }
}

public struct ImportRecipeSheetView: View {
    @Bindable var vm: StudioViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var recipeJSONText = ""

    public init(vm: StudioViewModel) {
        self.vm = vm
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import Generation Recipe")
                .font(.title3.weight(.semibold))
            Text("Paste Adam's Studio Recipe JSON below, or load an exported PNG containing embedded recipe metadata.")
                .font(.caption)
                .foregroundStyle(.secondary)

            SafePromptTextView(
                text: $recipeJSONText,
                placeholder: "Paste Recipe JSON here...",
                font: .monospacedSystemFont(ofSize: 12, weight: .regular),
                isSpellCheckingEnabled: false
            )
            .frame(height: 240)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))

            HStack {
                Button("Load from PNG File...") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.png]
                    if panel.runModal() == .OK, let url = panel.url {
                        vm.importRecipeFromPNG(url: url)
                        dismiss()
                    }
                }
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Import JSON") {
                    vm.importRecipeJSON(recipeJSONText)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(recipeJSONText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 540)
    }
}
