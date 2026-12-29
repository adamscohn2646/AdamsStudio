import AppKit
import StudioCore
import SwiftUI

public struct ProjectSidebarView: View {
    @Bindable var vm: StudioViewModel
    @State private var showNewProjectAlert = false
    @State private var newProjectParentId: UUID? = nil
    @State private var newProjectParentName: String? = nil
    @State private var newProjectName = ""
    @State private var renamingProject: Project?
    @State private var renameText = ""
    @State private var dropTargetProjectId: UUID? = nil
    @State private var isDropTargetRoot: Bool = false

    public init(vm: StudioViewModel) {
        self.vm = vm
    }

    public var body: some View {
        VStack(spacing: 0) {
            // MARK: - Projects Section (Nested Tree + Drag-and-Drop Re-parenting)
            HStack(spacing: 6) {
                Label("Projects", systemImage: "folder.fill")
                    .font(.headline)
                Spacer()
                Button {
                    vm.presentExportCurrentBestSheet(rootProjectId: vm.activeProjectId)
                } label: {
                    Image(systemName: "crown")
                        .foregroundStyle(vm.currentBestCount(inSubtreeOf: vm.activeProjectId) > 0 ? Color.yellow : Color.secondary)
                }
                .buttonStyle(.borderless)
                .help("Export Current Best images from active project & subprojects")

                Menu {
                    Button {
                        newProjectParentId = nil
                        newProjectParentName = nil
                        newProjectName = ""
                        showNewProjectAlert = true
                    } label: {
                        Label("New Top-Level Project…", systemImage: "folder.badge.plus")
                    }
                    if let active = vm.activeProject {
                        Button {
                            newProjectParentId = active.id
                            newProjectParentName = active.name
                            newProjectName = ""
                            showNewProjectAlert = true
                        } label: {
                            Label("New Subproject inside \"\(active.name)\"…", systemImage: "folder.fill.badge.plus")
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                } primaryAction: {
                    newProjectParentId = nil
                    newProjectParentName = nil
                    newProjectName = ""
                    showNewProjectAlert = true
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("New Project (or click arrow for Subproject)")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(isDropTargetRoot ? Color.accentColor.opacity(0.18) : Color.clear)
            .dropDestination(for: String.self) { items, _ in
                guard let raw = items.first, let draggedId = UUID(uuidString: raw) else { return false }
                return vm.reparentProject(id: draggedId, toParent: nil)
            } isTargeted: { targeted in
                isDropTargetRoot = targeted
            }

            let treeItems = vm.flattenedProjectTree
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(treeItems) { item in
                        let project = item.project
                        let isSelected = project.id == vm.activeProjectId
                        let isCollapsed = vm.collapsedProjectIds.contains(project.id)
                        let isDropTarget = dropTargetProjectId == project.id
                        let hasOwnBest = project.currentBestGeneration != nil

                        HStack(spacing: 5) {
                            if item.depth > 0 {
                                Spacer()
                                    .frame(width: CGFloat(item.depth) * 14)
                            }

                            if item.hasChildren {
                                Button {
                                    vm.toggleProjectCollapsed(project.id)
                                } label: {
                                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 14, height: 14)
                                }
                                .buttonStyle(.plain)
                                .help(isCollapsed ? "Expand subprojects" : "Collapse subprojects")
                            } else {
                                Color.clear.frame(width: 14, height: 14)
                            }

                            Image(systemName: projectIconName(item: item, isSelected: isSelected))
                                .font(.system(size: 12))
                                .foregroundStyle(isSelected ? Color.accentColor : (item.hasChildren ? .primary.opacity(0.8) : .secondary))

                            Text(project.name)
                                .lineLimit(1)
                                .font(.system(size: 12.5, weight: (isSelected || item.hasChildren) ? .semibold : .regular))

                            Spacer(minLength: 4)

                            if item.hasChildren && item.subtreeCurrentBestCount > 0 {
                                HStack(spacing: 2) {
                                    Image(systemName: "crown.fill")
                                        .font(.system(size: 8))
                                    Text("\(item.subtreeCurrentBestCount)")
                                        .font(.system(size: 9, weight: .semibold).monospacedDigit())
                                }
                                .foregroundStyle(.yellow)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.yellow.opacity(0.14), in: Capsule())
                                .help("\(item.subtreeCurrentBestCount) Current Best image(s) in this project & subprojects")
                            } else if hasOwnBest {
                                Image(systemName: "crown.fill")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.yellow)
                                    .help("Has Current Best image set")
                            }

                            let countText: String = {
                                if item.hasChildren && item.totalSubtreeGenerations != project.generations.count {
                                    return project.generations.isEmpty
                                        ? "\(item.totalSubtreeGenerations)"
                                        : "\(project.generations.count)/\(item.totalSubtreeGenerations)"
                                }
                                return "\(project.generations.count)"
                            }()
                            Text(countText)
                                .font(.caption2.monospacedDigit())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Color.secondary.opacity(0.15), in: Capsule())
                                .help(
                                    item.hasChildren
                                        ? "\(project.generations.count) image(s) directly here, \(item.totalSubtreeGenerations) total across \(item.descendantCount) subproject(s)"
                                        : "\(project.generations.count) image(s)"
                                )
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            isDropTarget
                                ? Color.accentColor.opacity(0.28)
                                : (isSelected ? Color.accentColor.opacity(0.18) : Color.clear),
                            in: RoundedRectangle(cornerRadius: 6)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(isDropTarget ? Color.accentColor : Color.clear, lineWidth: 1.5)
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            vm.selectProject(id: project.id)
                        }
                        .draggable(project.id.uuidString)
                        .dropDestination(for: String.self) { items, _ in
                            guard let raw = items.first, let draggedId = UUID(uuidString: raw) else { return false }
                            guard draggedId != project.id else { return false }
                            return vm.reparentProject(id: draggedId, toParent: project.id)
                        } isTargeted: { targeted in
                            if targeted {
                                dropTargetProjectId = project.id
                            } else if dropTargetProjectId == project.id {
                                dropTargetProjectId = nil
                            }
                        }
                        .contextMenu {
                            Button {
                                newProjectParentId = project.id
                                newProjectParentName = project.name
                                newProjectName = ""
                                showNewProjectAlert = true
                            } label: {
                                Label("New Subproject…", systemImage: "folder.badge.plus")
                            }

                            Button {
                                vm.presentSplitProjectSheet(sourceProjectId: project.id, anchorGenerationId: nil)
                            } label: {
                                Label("Split / Fork Project…", systemImage: "arrow.triangle.branch")
                            }
                            .disabled(project.generations.isEmpty)

                            let bestCount = item.subtreeCurrentBestCount
                            Button {
                                vm.presentExportCurrentBestSheet(rootProjectId: project.id)
                            } label: {
                                Label(
                                    bestCount > 0 ? "Export Current Best (\(bestCount))…" : "Export Current Best…",
                                    systemImage: "crown.fill"
                                )
                            }

                            Divider()

                            Menu("Move to…") {
                                Button {
                                    vm.reparentProject(id: project.id, toParent: nil)
                                } label: {
                                    if project.parentProjectId == nil {
                                        Label("Top Level (Master)", systemImage: "checkmark")
                                    } else {
                                        Text("Top Level (Master)")
                                    }
                                }
                                .disabled(project.parentProjectId == nil)

                                let validTargets = vm.validParentTargets(for: project.id)
                                if !validTargets.isEmpty {
                                    Divider()
                                    ForEach(validTargets) { target in
                                        let prefix = String(repeating: "   ", count: target.depth)
                                        Button {
                                            vm.reparentProject(id: project.id, toParent: target.project.id)
                                        } label: {
                                            if project.parentProjectId == target.project.id {
                                                Label("\(prefix)\(target.project.name)", systemImage: "checkmark")
                                            } else {
                                                Text("\(prefix)\(target.project.name)")
                                            }
                                        }
                                        .disabled(project.parentProjectId == target.project.id)
                                    }
                                }
                            }

                            Button("Rename Project…") {
                                renamingProject = project
                                renameText = project.name
                            }
                            Button("Reveal Project Folder in Finder") {
                                vm.revealProjectInFinder(projectId: project.id)
                            }
                            Divider()
                            Button(
                                item.hasChildren ? "Delete Project (Keep Subprojects)" : "Delete Project",
                                role: .destructive
                            ) {
                                vm.deleteProject(id: project.id)
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
            }
            .frame(minHeight: 130, maxHeight: 245)

            Divider()

            // MARK: - Project Generations Filmstrip & Search
            VStack(spacing: 6) {
                HStack {
                    Label("Generations", systemImage: "photo.stack")
                        .font(.headline)
                    Spacer()
                    Text("\(vm.filteredGenerations.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                if let best = vm.currentBestGeneration {
                    Button {
                        vm.selectGeneration(best)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "crown.fill")
                                .font(.caption2)
                                .foregroundStyle(.yellow)
                            Text("Current Best: \(best.displayTitle)")
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                            Spacer()
                            Text("Jump")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.yellow.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.yellow.opacity(0.4), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Click to jump directly to this project's Current Best image")
                }

                TextField("Search img00015, notes, failure, prompt, seed...", text: $vm.gallerySearchText)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)

                Picker("Filter", selection: $vm.galleryFilter) {
                    ForEach(GalleryFilter.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
            }
            .padding(10)

            if vm.filteredGenerations.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text("No generations yet")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("Write a prompt below and press ⌘↩")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(vm.filteredGenerations) { record in
                            GenerationFilmstripRow(
                                record: record,
                                imageURL: vm.projectStore.imageURL(for: record),
                                isSelected: record.id == vm.activeProject?.draft.selectedGenerationId,
                                isBaseline: record.id == vm.activeProject?.draft.baselineGenerationId,
                                isCurrentBest: record.id == vm.activeProject?.currentBestGenerationId,
                                onSelect: { vm.selectGeneration(record) },
                                onSetBaseline: { vm.setAsBaseline(record) },
                                onCompare: { vm.setForComparison(record) },
                                onRecreateExact: { vm.loadRecipe(record.recipe, lockSeed: true, sourceBaselineId: record.id) },
                                onRemixBaseline: { vm.loadRecipe(record.recipe, lockSeed: false, sourceBaselineId: record.id) },
                                onCopyRecipe: { vm.copyRecipeJSON(record.recipe) },
                                onCopySeed: { vm.copySeed(record.recipe.seed) },
                                onAddToMoodboard: { vm.addGenerationToReferences(record, role: .moodboard) },
                                onAddToCanvas: { vm.addGenerationToReferences(record, role: .canvas) },
                                onEditInStudio: { vm.openInEditStudio(record) },
                                onToggleCurrentBest: { vm.toggleCurrentBest(record) },
                                onSplitFromHere: {
                                    vm.presentSplitProjectSheet(
                                        sourceProjectId: record.projectId,
                                        anchorGenerationId: record.id
                                    )
                                },
                                onExportPNG: { vm.exportPNGWithRecipe(record: record) },
                                onExportCleanPNG: { vm.exportCleanPNG(record: record) },
                                onRevealInFinder: { vm.revealInFinder(record: record) },
                                onToggleFavorite: { vm.toggleFavorite(for: record.id) },
                                onToggleReject: { vm.toggleRejection(for: record.id) },
                                onUpdateRejection: { reason, tags in
                                    vm.updateAnnotation(for: record.id) { ann in
                                        ann.isRejected = true
                                        ann.isFavorite = false
                                        ann.rejectionReason = reason
                                        ann.rejectionTags = tags
                                    }
                                    if vm.activeProject?.currentBestGenerationId == record.id {
                                        vm.clearCurrentBest(in: record.projectId)
                                    }
                                },
                                onDelete: { vm.deleteGeneration(record) }
                            )
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 12)
                }
            }
        }
        .alert(
            newProjectParentName.map { "New Subproject in \"\($0)\"" } ?? "New Project",
            isPresented: $showNewProjectAlert
        ) {
            TextField("Project name", text: $newProjectName)
            Button("Cancel", role: .cancel) {
                newProjectParentId = nil
                newProjectParentName = nil
            }
            Button("Create") {
                vm.createProject(name: newProjectName, parentProjectId: newProjectParentId)
                newProjectParentId = nil
                newProjectParentName = nil
            }
        }
        .alert("Rename Project", isPresented: Binding(
            get: { renamingProject != nil },
            set: { if !$0 { renamingProject = nil } }
        )) {
            TextField("New name", text: $renameText)
            Button("Cancel", role: .cancel) { renamingProject = nil }
            Button("Save") {
                if let p = renamingProject {
                    vm.renameProject(id: p.id, newName: renameText)
                }
                renamingProject = nil
            }
        }
    }

    private func projectIconName(item: ProjectTreeItem, isSelected: Bool) -> String {
        if item.hasChildren {
            return isSelected ? "folder.fill" : "folder.fill"
        }
        if item.depth > 0 {
            return isSelected ? "photo.stack.fill" : "photo.stack"
        }
        return isSelected ? "folder.fill" : "folder"
    }
}

private struct GenerationFilmstripRow: View {
    let record: GenerationRecord
    let imageURL: URL
    let isSelected: Bool
    let isBaseline: Bool
    let isCurrentBest: Bool
    let onSelect: () -> Void
    let onSetBaseline: () -> Void
    let onCompare: () -> Void
    let onRecreateExact: () -> Void
    let onRemixBaseline: () -> Void
    let onCopyRecipe: () -> Void
    let onCopySeed: () -> Void
    let onAddToMoodboard: () -> Void
    let onAddToCanvas: () -> Void
    let onEditInStudio: () -> Void
    let onToggleCurrentBest: () -> Void
    let onSplitFromHere: () -> Void
    let onExportPNG: () -> Void
    let onExportCleanPNG: () -> Void
    let onRevealInFinder: () -> Void
    let onToggleFavorite: () -> Void
    let onToggleReject: () -> Void
    let onUpdateRejection: (String, [String]) -> Void
    let onDelete: () -> Void

    @State private var showRejectPopover = false
    @State private var draftReason = ""
    @State private var draftTags: [String] = []

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                AsyncLocalThumbnail(url: imageURL, size: 54)
                    .opacity(record.annotation.isRejected ? 0.55 : 1.0)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(
                                record.annotation.isRejected ? Color.red.opacity(0.8) :
                                    (isCurrentBest ? Color.yellow.opacity(0.95) :
                                        (isSelected ? Color.accentColor : Color.secondary.opacity(0.25))),
                                lineWidth: (isSelected || record.annotation.isRejected || isCurrentBest) ? 2 : 1
                            )
                    )
                if record.annotation.isRejected {
                    Image(systemName: "hand.thumbsdown.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(3)
                        .background(Color.red, in: Circle())
                        .offset(x: 2, y: 2)
                } else if isCurrentBest {
                    Image(systemName: "crown.fill")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(3)
                        .background(Color.yellow, in: Circle())
                        .offset(x: 2, y: 2)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(record.displayTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(record.annotation.isRejected ? .secondary : .primary)
                        .lineLimit(1)
                    Spacer()
                    if isCurrentBest {
                        Text("BEST")
                            .font(.system(size: 8.5, weight: .bold))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.yellow.opacity(0.26), in: RoundedRectangle(cornerRadius: 3))
                            .foregroundStyle(.yellow)
                    }
                    if isBaseline {
                        Text("BASE")
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.blue.opacity(0.22), in: RoundedRectangle(cornerRadius: 3))
                            .foregroundStyle(.blue)
                    }
                    Button(action: onToggleCurrentBest) {
                        Image(systemName: isCurrentBest ? "crown.fill" : "crown")
                            .font(.caption2)
                            .foregroundStyle(isCurrentBest ? .yellow : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(isCurrentBest ? "Current Best for this project — click to clear" : "Set as Current Best image for this project")

                    Button {
                        if record.annotation.isRejected {
                            onToggleReject()
                        } else {
                            draftReason = record.annotation.rejectionReason
                            draftTags = record.annotation.rejectionTags
                            onToggleReject()
                            showRejectPopover = true
                        }
                    } label: {
                        Image(systemName: record.annotation.isRejected ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                            .font(.caption2)
                            .foregroundStyle(record.annotation.isRejected ? .red : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(record.annotation.isRejected ? "Unacceptable — click to clear flag" : "Mark unacceptable (thumbs down) with quick reason")
                    .popover(isPresented: $showRejectPopover) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Label("Why is \(record.sequenceCode) unacceptable?", systemImage: "hand.thumbsdown.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.red)
                                Spacer()
                            }
                            TextField("Quick note (e.g. hair outside bubble, laser inside turret)...", text: $draftReason)
                                .textFieldStyle(.roundedBorder)
                                .font(.caption)
                                .onSubmit {
                                    onUpdateRejection(draftReason, draftTags)
                                    showRejectPopover = false
                                }
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 115))], alignment: .leading, spacing: 4) {
                                ForEach(GenerationAnnotation.commonRejectionTags, id: \.self) { tag in
                                    let active = draftTags.contains(tag)
                                    Button(tag) {
                                        if active {
                                            draftTags.removeAll { $0 == tag }
                                        } else {
                                            draftTags.append(tag)
                                        }
                                    }
                                    .font(.caption2)
                                    .buttonStyle(.bordered)
                                    .tint(active ? .red : .secondary)
                                    .controlSize(.mini)
                                }
                            }
                            HStack {
                                Spacer()
                                Button("Save Failure Note") {
                                    onUpdateRejection(draftReason, draftTags)
                                    showRejectPopover = false
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.red)
                                .controlSize(.small)
                            }
                        }
                        .padding(12)
                        .frame(width: 310)
                    }

                    Button(action: onToggleFavorite) {
                        Image(systemName: record.annotation.isFavorite ? "heart.fill" : "heart")
                            .font(.caption2)
                            .foregroundStyle(record.annotation.isFavorite ? .pink : .secondary)
                    }
                    .buttonStyle(.plain)
                }

                if record.annotation.isRejected && (!record.annotation.rejectionReason.isEmpty || !record.annotation.rejectionTags.isEmpty) {
                    let summary = [record.annotation.rejectionTags.joined(separator: ", "), record.annotation.rejectionReason]
                        .filter { !$0.isEmpty }
                        .joined(separator: " · ")
                    Text("👎 \(summary)")
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                } else {
                    Text(record.recipe.prompt)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                HStack(spacing: 6) {
                    Text("Seed \(String(record.recipe.seed))")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                    if record.annotation.rating > 0 {
                        Text(String(repeating: "★", count: record.annotation.rating))
                            .font(.system(size: 9))
                            .foregroundStyle(.orange)
                    }
                    if let lastReport = record.verificationReports.first {
                        Text("\(lastReport.passCount)/\(lastReport.verdicts.count)✓")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(lastReport.passCount == lastReport.verdicts.count ? .green : .orange)
                    }
                }
            }
        }
        .padding(7)
        .background(
            record.annotation.isRejected
                ? Color.red.opacity(isSelected ? 0.16 : 0.08)
                : (isCurrentBest
                   ? Color.yellow.opacity(isSelected ? 0.18 : 0.09)
                   : (isSelected ? Color.accentColor.opacity(0.14) : Color(nsColor: .controlBackgroundColor).opacity(0.5))),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .contextMenu {
            Button(isCurrentBest ? "Clear Current Best" : "Set as Current Best", action: onToggleCurrentBest)
            Button("Split / Fork Project from Here…", action: onSplitFromHere)
            Divider()
            Button("Recreate Exact Recipe (Lock Seed)", action: onRecreateExact)
            Button("Remix as New Baseline (Unlock Seed)", action: onRemixBaseline)
            Button("Set as Comparison Baseline", action: onSetBaseline)
            Button("Compare Against Baseline", action: onCompare)
            Divider()
            Button("Edit in Qwen Studio (Markup)...", action: onEditInStudio)
            Button("Add to Moodboard References", action: onAddToMoodboard)
            Button("Set as Canvas Reference", action: onAddToCanvas)
            Divider()
            Button(record.annotation.isRejected ? "Edit Failure Reason..." : "Mark Unacceptable (👎)...") {
                draftReason = record.annotation.rejectionReason
                draftTags = record.annotation.rejectionTags
                if !record.annotation.isRejected { onToggleReject() }
                showRejectPopover = true
            }
            if record.annotation.isRejected {
                Button("Clear Unacceptable Flag", action: onToggleReject)
            }
            Divider()
            Button("Copy Seed (\(String(record.recipe.seed)))", action: onCopySeed)
            Button("Copy Complete Recipe JSON", action: onCopyRecipe)
            Divider()
            Button("Export PNG with Embedded Recipe...", action: onExportPNG)
            Button("Export Clean PNG (No Metadata)...", action: onExportCleanPNG)
            Button("Reveal Image in Finder", action: onRevealInFinder)
            Divider()
            Button("Delete Generation", role: .destructive, action: onDelete)
        }
    }
}

public struct AsyncLocalThumbnail: View {
    let url: URL
    let size: CGFloat
    @State private var image: NSImage?

    public init(url: URL, size: CGFloat) {
        self.url = url
        self.size = size
    }

    public var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle()
                    .fill(Color.secondary.opacity(0.12))
                    .overlay(Image(systemName: "photo").foregroundStyle(.tertiary))
            }
        }
        .frame(width: size, height: size)
        .task(id: url) {
            image = await LocalImageCache.shared.loadThumbnail(url: url, maxPixelSize: size)
        }
    }
}
