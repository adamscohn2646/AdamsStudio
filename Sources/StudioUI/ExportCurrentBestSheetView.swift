import AppKit
import StudioCore
import SwiftUI

/// Batch-exports every image labeled as "Current Best" from a chosen project (including all
/// nested subprojects) or across the entire Atelier studio.
public struct ExportCurrentBestSheetView: View {
    @Bindable var vm: StudioViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var selectedRootProjectId: UUID? = nil
    @State private var includeSubprojects: Bool = true
    @State private var exportFormat: CurrentBestExportFormat = .pngWithRecipe
    @State private var organizeIntoSubfolders: Bool = false
    @State private var lastExportedDirectoryURL: URL? = nil
    @State private var lastExportCount: Int = 0
    @State private var didInitialize: Bool = false

    public init(vm: StudioViewModel) {
        self.vm = vm
    }

    public var body: some View {
        let scopeOptions = ProjectHierarchy.flattenedTree(projects: vm.projects, collapsedIds: [])
        let collected = vm.projectStore.collectCurrentBestItems(
            rootedAt: selectedRootProjectId,
            in: vm.projects,
            includeSubprojects: includeSubprojects
        )
        let previewDirectory = URL(fileURLWithPath: "/Export", isDirectory: true)
        let plannedPaths = ProjectStore.plannedCurrentBestDestinationURLs(
            items: collected.items,
            rootProjectId: selectedRootProjectId,
            in: vm.projects,
            directoryURL: previewDirectory,
            organizeIntoSubfolders: organizeIntoSubfolders
        )
        let missingCount = max(0, collected.inspectedProjectCount - collected.items.count)

        VStack(spacing: 0) {
            // MARK: - Header
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Label("Export Current Best Images", systemImage: "crown.fill")
                        .font(.title3.weight(.semibold))
                    Text("Export every image marked as Current Best from a master project and its subprojects in one click.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            // MARK: - Scope & Format Options
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Text("Scope:")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 56, alignment: .leading)

                    Picker("Scope", selection: $selectedRootProjectId) {
                        Text("All Projects in Studio (\(vm.projects.count))").tag(Optional<UUID>.none)
                        Divider()
                        ForEach(scopeOptions) { item in
                            let indent = String(repeating: "   ", count: item.depth)
                            let bestNote = item.subtreeCurrentBestCount > 0 ? " (★ \(item.subtreeCurrentBestCount))" : ""
                            Text("\(indent)\(item.project.name)\(bestNote)").tag(Optional(item.project.id))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity)

                    if selectedRootProjectId != nil {
                        Toggle("Include Subprojects", isOn: $includeSubprojects)
                            .toggleStyle(.checkbox)
                            .font(.caption)
                    }
                }

                HStack(spacing: 12) {
                    Text("Format:")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 56, alignment: .leading)

                    Picker("Format", selection: $exportFormat) {
                        ForEach(CurrentBestExportFormat.allCases) { fmt in
                            Text(fmt.rawValue).tag(fmt)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 380)

                    Spacer()

                    Toggle("Mirror Subproject Folders", isOn: $organizeIntoSubfolders)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                        .help("When unchecked, exports all Current Best images flat into the chosen folder with descriptive project names")
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))

            Divider()

            // MARK: - Preview List of Images to Export
            if collected.items.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "crown")
                        .font(.system(size: 36))
                        .foregroundStyle(.tertiary)
                    Text("No Current Best images in this scope")
                        .font(.headline)
                    Text("Click the crown button (or right-click an image → \"Set as Current Best\") in any project to mark its best image for export.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(collected.items) { item in
                            let plannedURL = plannedPaths[item.project.id]
                            let relativeDisplay = plannedURL.map {
                                $0.path.replacingOccurrences(of: previewDirectory.path + "/", with: "")
                            } ?? "\(item.project.name) - \(item.record.sequenceCode).png"

                            HStack(spacing: 12) {
                                AsyncLocalThumbnail(
                                    url: vm.projectStore.imageURL(for: item.record),
                                    size: 56
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 7))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7)
                                        .stroke(Color.yellow.opacity(0.7), lineWidth: 1.5)
                                )

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Image(systemName: "crown.fill")
                                            .font(.caption2)
                                            .foregroundStyle(.yellow)
                                        Text(item.breadcrumb.joined(separator: " › "))
                                            .font(.subheadline.weight(.semibold))
                                            .lineLimit(1)
                                    }

                                    Text("\(item.record.displayTitle)  ·  Seed \(String(item.record.recipe.seed))  ·  \(item.record.recipe.width)×\(item.record.recipe.height)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)

                                    Text("→ \(relativeDisplay)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                }

                                Spacer()
                            }
                            .padding(8)
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .padding(14)
                }
            }

            Divider()

            // MARK: - Footer
            HStack(spacing: 12) {
                if let exportedDir = lastExportedDirectoryURL {
                    Label("Exported \(lastExportCount) image(s) to \(exportedDir.lastPathComponent)", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([exportedDir])
                    }
                    .controlSize(.small)
                } else {
                    Text(
                        missingCount > 0
                        ? "\(collected.items.count) ready to export · \(missingCount) project(s) in scope have no Current Best set."
                        : "\(collected.items.count) Current Best image(s) ready to export."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.canCreateDirectories = true
                    panel.prompt = "Export Here"
                    panel.message = "Choose destination folder for \(collected.items.count) Current Best image(s)"
                    if panel.runModal() == .OK, let dirURL = panel.url {
                        if let res = vm.exportCurrentBestImages(
                            rootProjectId: selectedRootProjectId,
                            to: dirURL,
                            includeSubprojects: includeSubprojects,
                            format: exportFormat,
                            organizeIntoSubfolders: organizeIntoSubfolders
                        ) {
                            lastExportedDirectoryURL = dirURL
                            lastExportCount = res.entries.count
                        }
                    }
                } label: {
                    Label(
                        "Export \(collected.items.count) Image\(collected.items.count == 1 ? "" : "s")…",
                        systemImage: "square.and.arrow.up"
                    )
                }
                .buttonStyle(.borderedProminent)
                .disabled(collected.items.isEmpty)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 640, idealWidth: 700, minHeight: 460, idealHeight: 540)
        .onAppear {
            guard !didInitialize else { return }
            didInitialize = true
            selectedRootProjectId = vm.exportBestSheetRootProjectId
        }
    }
}
