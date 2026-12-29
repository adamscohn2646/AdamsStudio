import AppKit
import StudioCore
import SwiftUI

/// In-app visual picker allowing the user to select ANY generated image from ANY project
/// and attach it straight to the active project's Moodboard or Canvas without touching Finder.
public struct StudioImagePickerSheet: View {
    @Bindable var vm: StudioViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var selectedProjectFilterId: UUID? = nil // nil = All Projects
    @State private var searchText: String = ""
    @State private var quickFilter: PickerQuickFilter = .hideRejected
    @State private var targetRole: ReferenceImageRef.ReferenceRole = .moodboard

    private enum PickerQuickFilter: String, CaseIterable, Identifiable {
        case hideRejected = "Hide 👎"
        case all = "All"
        case best = "Best"
        case favorites = "Fav"
        case rated = "Rated"
        var id: String { rawValue }
    }

    public init(vm: StudioViewModel) {
        self.vm = vm
    }

    private var matchingItems: [(project: Project, record: GenerationRecord)] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let projectsToSearch: [Project]
        if let pid = selectedProjectFilterId {
            projectsToSearch = ProjectHierarchy.subtreeProjects(rootedAt: pid, in: vm.projects)
        } else {
            projectsToSearch = ProjectHierarchy.allProjectsInTreeOrder(vm.projects)
        }

        var results: [(Project, GenerationRecord)] = []
        for proj in projectsToSearch {
            for rec in proj.generations {
                switch quickFilter {
                case .all: break
                case .hideRejected: if rec.annotation.isRejected { continue }
                case .best: if proj.currentBestGenerationId != rec.id { continue }
                case .favorites: if !rec.annotation.isFavorite { continue }
                case .rated: if rec.annotation.rating == 0 { continue }
                }
                if !query.isEmpty {
                    let hay = [
                        proj.name,
                        rec.sequenceCode,
                        rec.annotation.title,
                        rec.annotation.notes,
                        rec.recipe.prompt,
                        String(rec.recipe.seed)
                    ].joined(separator: " ").lowercased()
                    if !hay.contains(query) { continue }
                }
                results.append((proj, rec))
            }
        }
        return results
    }

    public var body: some View {
        VStack(spacing: 12) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        vm.studioImagePickerPurpose == .editSource
                        ? "Pick Studio Image to Edit"
                        : (vm.studioImagePickerPurpose == .editDonor
                           ? "Pick Donor Reference for Edit"
                           : "Pick Studio Image for References")
                    )
                        .font(.title3.weight(.semibold))
                    Text(
                        vm.studioImagePickerPurpose == .editSource
                        ? "Choose any generated image from any project to open in Edit Studio."
                        : (vm.studioImagePickerPurpose == .editDonor
                           ? "Choose an image to attach explicitly as a visible donor reference in this Edit session."
                           : "Choose any generated image from any project to attach directly to your Moodboard or Canvas.")
                    )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            // Controls bar
            HStack(spacing: 10) {
                Picker("Project", selection: $selectedProjectFilterId) {
                    Text("All Projects (\(vm.projects.count))").tag(Optional<UUID>.none)
                    Divider()
                    ForEach(ProjectHierarchy.flattenedTree(projects: vm.projects, collapsedIds: [])) { item in
                        let indent = String(repeating: "   ", count: item.depth)
                        Text("\(indent)\(item.project.name) (\(item.totalSubtreeGenerations))").tag(Optional(item.project.id))
                    }
                }
                .frame(maxWidth: 230)

                TextField("Search img00064, title, prompt...", text: $searchText)
                    .textFieldStyle(.roundedBorder)

                Picker("Filter", selection: $quickFilter) {
                    ForEach(PickerQuickFilter.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 245)
            }

            // Target Role bar (shown when picking for Reference Tray)
            HStack(spacing: 10) {
                if vm.studioImagePickerPurpose == .referenceTray {
                    Text("Attach as:")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Picker("Role", selection: $targetRole) {
                        Text("Moodboard (Qwen 2.1 Reference / Edit)").tag(ReferenceImageRef.ReferenceRole.moodboard)
                        Text("Canvas (img2img Base)").tag(ReferenceImageRef.ReferenceRole.canvas)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 380)
                } else if vm.studioImagePickerPurpose == .editDonor {
                    Label("Click any image below to attach it as an explicit Edit Donor reference", systemImage: "plus.square.on.square")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Label("Click any image below to load it as your Pre-Edit Source", systemImage: "pencil.and.outline")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()
                Text("\(matchingItems.count) image(s)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Divider()

            // Thumbnail Grid
            if matchingItems.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 32))
                        .foregroundStyle(.tertiary)
                    Text("No matching images found")
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 138, maximum: 170), spacing: 12)], spacing: 12) {
                        ForEach(matchingItems, id: \.record.id) { item in
                            Button {
                                switch vm.studioImagePickerPurpose {
                                case .editSource:
                                    vm.openInEditStudio(item.record)
                                case .editDonor:
                                    vm.addEditDonorReference(item.record)
                                case .referenceTray:
                                    vm.addGenerationToReferences(item.record, role: targetRole)
                                }
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    AsyncLocalThumbnail(
                                        url: vm.projectStore.imageURL(for: item.record),
                                        size: 132
                                    )
                                    .frame(maxWidth: .infinity)
                                    .clipShape(RoundedRectangle(cornerRadius: 7))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7)
                                            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                                    )

                                    HStack(spacing: 4) {
                                        Text(item.record.displayTitle)
                                            .font(.caption.weight(.semibold))
                                            .lineLimit(1)
                                        Spacer()
                                        if item.project.currentBestGenerationId == item.record.id {
                                            Image(systemName: "crown.fill")
                                                .font(.system(size: 9))
                                                .foregroundStyle(.yellow)
                                        }
                                        if item.record.annotation.isFavorite {
                                            Image(systemName: "heart.fill")
                                                .font(.system(size: 9))
                                                .foregroundStyle(.pink)
                                        }
                                        if item.record.annotation.rating > 0 {
                                            Text("★\(item.record.annotation.rating)")
                                                .font(.system(size: 9, weight: .semibold))
                                                .foregroundStyle(.orange)
                                        }
                                    }

                                    Text(vm.projectBreadcrumb(for: item.project.id))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .padding(7)
                                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(4)
                }
            }
        }
        .padding(16)
        .frame(width: 760, height: 560)
        .onAppear {
            targetRole = vm.isActiveModelKontextCapable ? .moodboard : .canvas
        }
    }
}
