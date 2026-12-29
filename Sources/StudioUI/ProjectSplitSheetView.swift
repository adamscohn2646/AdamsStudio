import AppKit
import StudioCore
import SwiftUI

/// Visual Split / Fork Project sheet allowing the user to branch from a specific generation
/// or split a crowded project (e.g., "Orange Jackets") into clean separate subprojects/projects
/// so each piece gets its own focused gallery and Craft Process Card.
public struct ProjectSplitSheetView: View {
    @Bindable var vm: StudioViewModel
    let context: ProjectSplitSheetContext
    @Environment(\.dismiss) private var dismiss

    @State private var newProjectName: String = ""
    @State private var splitMode: ProjectSplitMode = .move
    @State private var destinationParentId: UUID? = nil
    @State private var selectedIds: Set<UUID> = []
    @State private var renumberSequentially: Bool = false
    @State private var sortChronological: Bool = true
    @State private var didInitialize: Bool = false

    public init(vm: StudioViewModel, context: ProjectSplitSheetContext) {
        self.vm = vm
        self.context = context
    }

    private var sourceProject: Project? {
        vm.projects.first(where: { $0.id == context.sourceProjectId })
    }

    private var anchorRecord: GenerationRecord? {
        guard let proj = sourceProject, let anchorId = context.anchorGenerationId else { return nil }
        return proj.generations.first(where: { $0.id == anchorId })
    }

    private func displayedGenerations(in project: Project) -> [GenerationRecord] {
        let chronological = ProjectHierarchy.chronologicalGenerations(in: project)
        return sortChronological ? chronological : chronological.reversed()
    }

    public var body: some View {
        if let project = sourceProject {
            let generations = displayedGenerations(in: project)
            let parentOptions = ProjectHierarchy.flattenedTree(projects: vm.projects, collapsedIds: [])

            VStack(spacing: 0) {
                // MARK: - Header
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Label("Split / Fork Project", systemImage: "arrow.triangle.branch")
                            .font(.title3.weight(.semibold))
                        Text("Extract or branch selected images from \"\(project.name)\" into a dedicated project with its own Craft Report & Process Card.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(Color(nsColor: .windowBackgroundColor))

                Divider()

                // MARK: - Configuration Controls
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("New Project Name")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            TextField("e.g. Orange Jackets — Scene 2", text: $newProjectName)
                                .textFieldStyle(.roundedBorder)
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text("Place New Project Under")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Picker("Placement", selection: $destinationParentId) {
                                Text("Top Level (Master Project)").tag(Optional<UUID>.none)
                                Divider()
                                ForEach(parentOptions) { item in
                                    let indent = String(repeating: "   ", count: item.depth)
                                    let marker = (item.project.id == project.id) ? " (Subproject of Source)" : ""
                                    Text("\(indent)\(item.project.name)\(marker)")
                                        .tag(Optional(item.project.id))
                                }
                            }
                            .labelsHidden()
                            .frame(minWidth: 235)
                        }
                    }

                    HStack(spacing: 16) {
                        Picker("Action", selection: $splitMode) {
                            ForEach(ProjectSplitMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(maxWidth: 420)

                        Toggle("Renumber from img00001", isOn: $renumberSequentially)
                            .toggleStyle(.checkbox)
                            .font(.caption)
                            .help("Unchecked preserves original img000XX numbers; checked renumbers chronologically from img00001")

                        Spacer()
                    }

                    // Quick Selection Presets
                    HStack(spacing: 6) {
                        Text("Quick Select:")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        if let anchor = anchorRecord {
                            Button("From \(anchor.sequenceCode) Onward") {
                                selectedIds = ProjectHierarchy.generationIdsFromPointOnward(anchorId: anchor.id, in: project)
                            }
                            .controlSize(.small)

                            Button("Up to \(anchor.sequenceCode)") {
                                selectedIds = ProjectHierarchy.generationIdsUpToPoint(anchorId: anchor.id, in: project)
                            }
                            .controlSize(.small)

                            let lineage = ProjectHierarchy.lineageGenerationIds(for: anchor.id, in: project)
                            if lineage.count > 1 {
                                Button("Lineage (\(lineage.count))") {
                                    selectedIds = lineage
                                }
                                .controlSize(.small)
                                .help("Select \(anchor.sequenceCode) plus its parent ancestor chain")
                            }

                            Button("Only \(anchor.sequenceCode)") {
                                selectedIds = [anchor.id]
                            }
                            .controlSize(.small)

                            Divider().frame(height: 14)
                        }

                        Button("Non-Rejected") {
                            selectedIds = Set(project.generations.filter { !$0.annotation.isRejected }.map(\.id))
                        }
                        .controlSize(.small)

                        Button("Favorites") {
                            selectedIds = Set(project.generations.filter { $0.annotation.isFavorite }.map(\.id))
                        }
                        .controlSize(.small)

                        Button("All") {
                            selectedIds = Set(project.generations.map(\.id))
                        }
                        .controlSize(.small)

                        Button("Clear") {
                            selectedIds.removeAll()
                        }
                        .controlSize(.small)

                        Spacer()

                        Button {
                            sortChronological.toggle()
                        } label: {
                            Label(sortChronological ? "Oldest First" : "Newest First", systemImage: "arrow.up.arrow.down")
                                .font(.caption2)
                        }
                        .controlSize(.mini)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))

                Divider()

                // MARK: - Selectable Thumbnail Grid
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 122, maximum: 148), spacing: 10)], spacing: 10) {
                        ForEach(generations) { rec in
                            let isPicked = selectedIds.contains(rec.id)
                            let isAnchor = (rec.id == context.anchorGenerationId)
                            let isBest = (rec.id == project.currentBestGenerationId)

                            Button {
                                if isPicked {
                                    selectedIds.remove(rec.id)
                                } else {
                                    selectedIds.insert(rec.id)
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    ZStack(alignment: .topLeading) {
                                        AsyncLocalThumbnail(
                                            url: vm.projectStore.imageURL(for: rec),
                                            size: 118
                                        )
                                        .frame(maxWidth: .infinity)
                                        .opacity(rec.annotation.isRejected ? 0.55 : 1.0)
                                        .clipShape(RoundedRectangle(cornerRadius: 6))

                                        Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 16, weight: .semibold))
                                            .foregroundStyle(isPicked ? Color.accentColor : Color.white.opacity(0.85))
                                            .shadow(color: .black.opacity(0.65), radius: 2)
                                            .padding(5)

                                        if isBest {
                                            HStack {
                                                Spacer()
                                                Image(systemName: "crown.fill")
                                                    .font(.system(size: 10, weight: .bold))
                                                    .foregroundStyle(.black)
                                                    .padding(4)
                                                    .background(Color.yellow, in: Circle())
                                                    .padding(5)
                                            }
                                        }
                                    }

                                    HStack(spacing: 4) {
                                        Text(rec.sequenceCode)
                                            .font(.caption2.monospaced().weight(.semibold))
                                        if isAnchor {
                                            Text("START")
                                                .font(.system(size: 8, weight: .bold))
                                                .padding(.horizontal, 4)
                                                .padding(.vertical, 1)
                                                .background(Color.accentColor.opacity(0.22), in: Capsule())
                                                .foregroundStyle(Color.accentColor)
                                        }
                                        Spacer()
                                        if rec.annotation.isFavorite {
                                            Image(systemName: "heart.fill")
                                                .font(.system(size: 8.5))
                                                .foregroundStyle(.pink)
                                        }
                                        if rec.annotation.isRejected {
                                            Image(systemName: "hand.thumbsdown.fill")
                                                .font(.system(size: 8.5))
                                                .foregroundStyle(.red)
                                        }
                                    }

                                    Text(rec.annotation.title.isEmpty ? rec.recipe.prompt : rec.annotation.title)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .padding(6)
                                .background(
                                    isPicked
                                        ? Color.accentColor.opacity(0.16)
                                        : Color(nsColor: .controlBackgroundColor).opacity(0.7),
                                    in: RoundedRectangle(cornerRadius: 8)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(
                                            isPicked ? Color.accentColor : Color.secondary.opacity(0.2),
                                            lineWidth: isPicked ? 2 : 1
                                        )
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(14)
                }

                Divider()

                // MARK: - Footer Summary & Action
                HStack(spacing: 12) {
                    let count = selectedIds.count
                    let remaining = max(0, project.generations.count - count)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(
                            splitMode == .move
                            ? "Moving \(count) of \(project.generations.count) image(s) — \(remaining) will remain in \"\(project.name)\"."
                            : "Copying \(count) of \(project.generations.count) image(s) into a new branch — \"\(project.name)\" stays unchanged."
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button("Cancel") { dismiss() }

                    Button {
                        let created = vm.splitProject(
                            sourceId: project.id,
                            generationIds: selectedIds,
                            newName: newProjectName,
                            parentProjectId: destinationParentId,
                            mode: splitMode,
                            renumberSequentially: renumberSequentially
                        )
                        if created != nil {
                            dismiss()
                        }
                    } label: {
                        Label(
                            splitMode == .move
                                ? "Move \(selectedIds.count) Image\(selectedIds.count == 1 ? "" : "s") to New Project"
                                : "Fork \(selectedIds.count) Image\(selectedIds.count == 1 ? "" : "s") to New Project",
                            systemImage: "arrow.triangle.branch"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selectedIds.isEmpty || newProjectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(Color(nsColor: .windowBackgroundColor))
            }
            .frame(minWidth: 740, idealWidth: 800, minHeight: 560, idealHeight: 640)
            .onAppear {
                guard !didInitialize else { return }
                didInitialize = true
                if let anchor = anchorRecord {
                    newProjectName = "\(project.name) — \(anchor.sequenceCode) Branch"
                    selectedIds = ProjectHierarchy.generationIdsFromPointOnward(anchorId: anchor.id, in: project)
                    // Default to Copy/Fork if anchored at a single final image, or Move if splitting mid-project
                    splitMode = (selectedIds.count == 1) ? .copy : .move
                } else {
                    newProjectName = "\(project.name) — Split"
                    selectedIds = []
                    splitMode = .move
                }
                // Default placement: same parent if already nested, otherwise subproject of source if cleaning up
                destinationParentId = project.parentProjectId
            }
        }
    }
}
