import Foundation
import StudioCore
import StudioEngine

/// Computes strictly honest creative-effort & provenance metrics from a project's immutable
/// generation ledger, and optionally uses the configured local MLX LLM to break down distinct
/// Design Elements (Characters, Costumes, Robots, Weapons, Background, etc.) with grounded
/// word and edit counts.
public struct CraftProvenanceAnalyzer: Sendable {
    private let interrogationService: InterrogationService

    /// Idle gap threshold (20 minutes) separating distinct active studio working sessions.
    public static let sessionGapSeconds: TimeInterval = 20 * 60
    /// Conservative prompt-drafting buffer added once per working session (90 seconds).
    public static let sessionPrepBufferSeconds: TimeInterval = 90

    public init(interrogationService: InterrogationService = InterrogationService()) {
        self.interrogationService = interrogationService
    }

    // MARK: - Pure Deterministic Metrics

    /// Computes verifiable craft statistics directly from a project's recorded generations.
    public static func computeSummary(
        for project: Project,
        preferredHeroId: UUID? = nil
    ) -> ProjectCraftSummary {
        let chronological = project.generations.sorted { lhs, rhs in
            let lSeq = lhs.sequenceNumber ?? Int.max
            let rSeq = rhs.sequenceNumber ?? Int.max
            if lSeq != rSeq { return lSeq < rSeq }
            return lhs.createdAt < rhs.createdAt
        }

        var baseCount = 0
        var editCount = 0
        var maskedCount = 0
        var gpuSeconds = 0.0
        var peakWords = 0
        var uniquePromptSet = Set<String>()
        var modelStats: [String: (count: Int, gpu: Double)] = [:]
        var curatedCount = 0
        var favoriteCount = 0
        var rejectedCount = 0

        // Diff base-composition prompts and surgical edit prompts in separate streams so hopping
        // between Krea 2 (500-word brief) and Qwen 2.1 (10-word edit command) NEVER double-counts!
        var prevBaseWords: [String] = []
        var prevEditWords: [String] = []
        var netWordsAuthored = 0
        var wordsRemoved = 0

        for record in chronological {
            let r = record.recipe
            let isEdit = Self.isEditGeneration(record)
            if isEdit {
                editCount += 1
            } else {
                baseCount += 1
            }
            if r.hasMask {
                maskedCount += 1
            }

            let dur = max(0.0, record.durationSeconds)
            gpuSeconds += dur

            let modelName = r.modelDisplayName.isEmpty ? r.modelFile : r.modelDisplayName
            let existing = modelStats[modelName] ?? (0, 0.0)
            modelStats[modelName] = (existing.count + 1, existing.gpu + dur)

            let normalizedPrompt = r.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !normalizedPrompt.isEmpty {
                uniquePromptSet.insert(normalizedPrompt)
            }
            let tokens = Self.tokenizeWords(normalizedPrompt)
            peakWords = max(peakWords, tokens.count)

            let prev = isEdit ? prevEditWords : prevBaseWords
            let delta = Self.wordDiffCounts(from: prev, to: tokens)
            netWordsAuthored += delta.inserted
            wordsRemoved += delta.removed
            if isEdit {
                prevEditWords = tokens
            } else {
                prevBaseWords = tokens
            }

            let ann = record.annotation
            if ann.isFavorite { favoriteCount += 1 }
            if ann.isRejected { rejectedCount += 1 }
            if ann.isFavorite || ann.isRejected || ann.rating > 0
                || !ann.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !ann.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !ann.tags.isEmpty {
                curatedCount += 1
            }
        }

        // Cluster timestamps into active studio sessions.
        let sessions = Self.buildSessions(from: chronological)
        let activeSeconds = sessions.reduce(0.0) { $0 + $1.activeSeconds }
        let firstDate = chronological.first?.createdAt
        let lastDate = chronological.last?.createdAt
        let calendarSpan: Double = {
            guard let f = firstDate, let l = lastDate else { return 0 }
            return max(0, l.timeIntervalSince(f))
        }()

        let models = modelStats
            .map { CraftModelBreakdown(modelName: $0.key, runCount: $0.value.count, gpuSeconds: $0.value.gpu) }
            .sorted { lhs, rhs in
                if lhs.runCount != rhs.runCount { return lhs.runCount > rhs.runCount }
                return lhs.modelName < rhs.modelName
            }

        // Resolve Hero / Final artwork ID: explicit override -> saved craft hero -> Current Best -> selected -> latest fav -> latest non-rejected -> latest
        let byId = Dictionary(uniqueKeysWithValues: chronological.map { ($0.id, $0) })
        let heroId: UUID? = {
            if let pref = preferredHeroId, byId[pref] != nil { return pref }
            if let saved = project.draft.craftAnalysis.heroGenerationId, byId[saved] != nil { return saved }
            if let best = project.currentBestGenerationId, byId[best] != nil { return best }
            if let sel = project.draft.selectedGenerationId, byId[sel] != nil { return sel }
            if let latestFav = chronological.last(where: { $0.annotation.isFavorite }) { return latestFav.id }
            if let latestGood = chronological.last(where: { !$0.annotation.isRejected }) { return latestGood.id }
            return chronological.last?.id
        }()

        let milestones = Self.selectMilestones(from: chronological, heroId: heroId, maxCount: 6)

        return ProjectCraftSummary(
            projectId: project.id,
            projectName: project.name,
            totalGenerations: chronological.count,
            baseCompositions: baseCount,
            editPasses: editCount,
            maskedEditPasses: maskedCount,
            uniquePrompts: uniquePromptSet.count,
            peakPromptWords: peakWords,
            netWordsAuthored: netWordsAuthored,
            wordsRevisedOrRemoved: wordsRemoved,
            gpuRenderSeconds: gpuSeconds,
            activeStudioSeconds: activeSeconds,
            calendarSpanSeconds: calendarSpan,
            firstActivityDate: firstDate,
            lastActivityDate: lastDate,
            sessions: sessions,
            models: models,
            curatedCount: curatedCount,
            favoriteCount: favoriteCount,
            rejectedCount: rejectedCount,
            layoutRegionCount: project.draft.layoutDocument.regions.count,
            specRequirementCount: project.draft.specDocument.requirements.count,
            heroGenerationId: heroId,
            milestoneGenerationIds: milestones
        )
    }

    public static func isEditGeneration(_ record: GenerationRecord) -> Bool {
        record.recipe.hasMask || !record.recipe.referenceImages.isEmpty
    }

    public static func tokenizeWords(_ text: String) -> [String] {
        text
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    public static func wordDiffCounts(from old: [String], to new: [String]) -> (inserted: Int, removed: Int) {
        if old.isEmpty { return (new.count, 0) }
        if old == new { return (0, 0) }
        let diff = new.difference(from: old)
        return (diff.insertions.count, diff.removals.count)
    }

    private static func buildSessions(from chronological: [GenerationRecord]) -> [CraftSessionSlice] {
        guard let first = chronological.first else { return [] }
        var slices: [CraftSessionSlice] = []

        var start = first.createdAt
        var end = first.createdAt
        var base = 0
        var edit = 0
        var gpu = 0.0

        func flush() {
            let span = max(0.0, end.timeIntervalSince(start))
            // Active time is at least the actual GPU time + prompt prep buffer, or span + prep buffer.
            let active = max(span + sessionPrepBufferSeconds, gpu + sessionPrepBufferSeconds)
            slices.append(CraftSessionSlice(
                id: slices.count + 1,
                start: start,
                end: end,
                baseCount: base,
                editCount: edit,
                activeSeconds: active,
                gpuSeconds: gpu
            ))
        }

        for rec in chronological {
            if rec.createdAt.timeIntervalSince(end) > sessionGapSeconds && (base + edit) > 0 {
                flush()
                start = rec.createdAt
                end = rec.createdAt
                base = 0
                edit = 0
                gpu = 0.0
            }
            if isEditGeneration(rec) { edit += 1 } else { base += 1 }
            gpu += max(0.0, rec.durationSeconds)
            if rec.createdAt > end { end = rec.createdAt }
        }
        if (base + edit) > 0 { flush() }
        return slices
    }

    /// Selects up to `maxCount` chronological visual milestones telling the creation story:
    /// first run -> key intermediate favorites / phase transition -> final hero.
    public static func selectMilestones(
        from chronological: [GenerationRecord],
        heroId: UUID?,
        maxCount: Int = 6
    ) -> [UUID] {
        guard !chronological.isEmpty else { return [] }
        if chronological.count <= maxCount {
            return chronological.map(\.id)
        }

        let heroIndex = chronological.firstIndex(where: { $0.id == heroId }) ?? (chronological.count - 1)
        let pool = Array(chronological[0...heroIndex])
        if pool.count <= maxCount {
            return pool.map(\.id)
        }

        var chosenIndices = Set<Int>([0, pool.count - 1])

        // Prefer including the phase transition (last base composition before edits started), if any.
        if let firstEditIdx = pool.firstIndex(where: { isEditGeneration($0) }), firstEditIdx > 1 {
            chosenIndices.insert(firstEditIdx - 1)
        }

        // Fill remaining slots evenly across the timeline, nudging toward favorites when nearby.
        let targetSlots = maxCount - chosenIndices.count
        if targetSlots > 0 {
            let favoriteIndices = pool.indices.filter { pool[$0].annotation.isFavorite && !chosenIndices.contains($0) }
            for slot in 1...targetSlots {
                let ideal = Int((Double(slot) / Double(targetSlots + 1)) * Double(pool.count - 1))
                // Pick nearest favorite within 12% of timeline, else pick closest non-rejected index.
                let window = max(2, pool.count / 8)
                if let fav = favoriteIndices
                    .filter({ !chosenIndices.contains($0) && abs($0 - ideal) <= window })
                    .min(by: { abs($0 - ideal) < abs($1 - ideal) }) {
                    chosenIndices.insert(fav)
                } else {
                    // Find nearest non-rejected unused index around `ideal`
                    var best: Int? = nil
                    for offset in 0..<pool.count {
                        for cand in [ideal + offset, ideal - offset] where cand > 0 && cand < pool.count - 1 {
                            if !chosenIndices.contains(cand) && !pool[cand].annotation.isRejected {
                                best = cand
                                break
                            }
                        }
                        if best != nil { break }
                    }
                    if let b = best {
                        chosenIndices.insert(b)
                    } else if !chosenIndices.contains(ideal) {
                        chosenIndices.insert(ideal)
                    }
                }
            }
        }

        return chosenIndices.sorted().prefix(maxCount).map { pool[$0].id }
    }

    // MARK: - Local LLM Design Element Analyzer

    /// Uses the configured local MLX LLM to extract distinct designed elements (Characters, Costumes,
    /// Robots, Weapons, Props, Background, etc.) from the project's prompt & edit history, then grounds
    /// each element's word count, prompt revisions, and edit passes deterministically against the real ledger!
    public func analyzeDesignElements(
        project: Project,
        settings: AppSettings
    ) async throws -> CraftAnalysisDocument {
        let prompt = Self.buildDesignElementExtractionPrompt(for: project)
        // Use 4096 max tokens so reasoning models (e.g. Qwen3.5-35B) can complete <think> and emit full JSON.
        let raw = try await interrogationService.generateText(
            prompt: prompt,
            settings: settings,
            maxTokens: 4096
        )
        let parsed = Self.parseAndGroundDesignElements(rawOutput: raw, project: project)
        return CraftAnalysisDocument(
            elements: parsed,
            analyzedAt: Date(),
            analyzedGenerationCount: project.generations.count,
            analyzerModelID: settings.vlmModelID,
            artistNote: project.draft.craftAnalysis.artistNote,
            heroGenerationId: project.draft.craftAnalysis.heroGenerationId
        )
    }

    /// Builds a compact, high-signal digest of the project's master prompts and edit commands for local LLM analysis.
    public static func buildDesignElementExtractionPrompt(for project: Project) -> String {
        let chronological = project.generations.sorted { ($0.sequenceNumber ?? 0) < ($1.sequenceNumber ?? 0) }
        let basePrompts = chronological.filter { !isEditGeneration($0) }.map { $0.recipe.prompt.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let editPrompts = chronological.filter { isEditGeneration($0) }.map { $0.recipe.prompt.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }

        let longestBase = basePrompts.max(by: { $0.count < $1.count }) ?? ""
        var uniqueEdits: [String] = []
        var seenEdits = Set<String>()
        for ep in editPrompts {
            let key = ep.lowercased()
            if !seenEdits.contains(key) {
                seenEdits.insert(key)
                uniqueEdits.append(ep)
            }
        }
        let editsBlock = uniqueEdits.prefix(35).enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")

        return """
        /no_think
        Extract the distinct designed visual elements from this digital artwork project ("\(project.name)") into JSON.

        Separate distinct elements cleanly:
        - Each distinct person -> separate "Character" entry
        - Each distinct outfit / suit / jacket / uniform / helmet -> separate "Costume" entry
        - Each distinct robot / drone / vehicle -> separate "Robot / Vehicle" entry
        - Each distinct weapon / rifle / cannon -> separate "Weapon / Gear" entry
        - Notable standalone props -> "Prop"
        - The room / setting / environment -> "Background / Set"
        - Art medium / lighting style -> "Lighting & Style"

        Master scene prompt:
        \"\"\"
        \(String(longestBase.prefix(3800)))
        \"\"\"

        Surgical edit instructions (\(uniqueEdits.count) distinct edits):
        \"\"\"
        \(String(editsBlock.prefix(2000)))
        \"\"\"

        Return ONLY valid JSON (no markdown fences, no commentary). Keep summaries under 12 words and provide 3-6 specific lowercase noun/phrase keywords per element (NO generic words like "with", "from", "wearing", "side"):
        {"elements":[{"name":"Short Name","category":"Character","summary":"Concise summary","keywords":["phrase one","noun"],"words_in_master":40,"edit_passes":2}]}

        Valid categories ONLY: "Character", "Costume", "Robot / Vehicle", "Weapon / Gear", "Prop", "Background / Set", "Lighting & Style", "Other".
        """
    }

    /// Parses LLM JSON output and grounds each element's `wordsAuthored`, `promptRevisions`, and `editPasses`
    /// deterministically against the project's actual prompt paragraphs and surgical edit ledger!
    public static func parseAndGroundDesignElements(
        rawOutput: String,
        project: Project
    ) -> [DesignElementCraftEntry] {
        let jsonString = SpecVerificationService.extractJSONObject(from: rawOutput)
        guard let data = jsonString.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawItems = root["elements"] as? [[String: Any]],
              !rawItems.isEmpty else {
            return analyzeDesignElementsHeuristically(for: project)
        }

        var entries: [DesignElementCraftEntry] = []
        for item in rawItems {
            let name = (item["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let category = DesignElementCategory.parse(item["category"] as? String ?? "Other")
            let summary = (item["summary"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let keywords = ((item["keywords"] as? [String]) ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { $0.count >= 3 }
            let llmWords = max(0, (item["words_in_master"] as? Int) ?? Int(item["words_in_master"] as? Double ?? 0))
            let llmEdits = max(0, (item["edit_passes"] as? Int) ?? Int(item["edit_passes"] as? Double ?? 0))

            entries.append(DesignElementCraftEntry(
                name: name,
                category: category,
                summary: summary,
                wordsAuthored: llmWords,
                promptRevisions: 0,
                editPasses: llmEdits,
                keywords: keywords
            ))
        }

        guard !entries.isEmpty else {
            return analyzeDesignElementsHeuristically(for: project)
        }

        return groundElementMetrics(entries: entries, in: project)
    }

    /// Deterministically counts real prompt revisions, authored words, and surgical edit passes for each
    /// element using its keywords against the actual `project.generations` ledger.
    public static func groundElementMetrics(
        entries: [DesignElementCraftEntry],
        in project: Project
    ) -> [DesignElementCraftEntry] {
        let chronological = project.generations.sorted { ($0.sequenceNumber ?? 0) < ($1.sequenceNumber ?? 0) }
        let baseRecords = chronological.filter { !isEditGeneration($0) }
        let editRecords = chronological.filter { isEditGeneration($0) }

        // Build per-element sentence/clause attribution across base prompts & edit passes.
        var results = entries

        // 1. Attribute each edit pass (line-by-line for multi-mask prompts) to the single best-matching element
        //    so edit counts never inflate above actual surgical passes.
        var editCounts = [Int](repeating: 0, count: results.count)
        var editWords = [Int](repeating: 0, count: results.count)
        var lastEditPrompt = ""
        for rec in editRecords {
            let text = rec.recipe.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            let lowerFull = text.lowercased()
            let isNewPrompt = (lowerFull != lastEditPrompt)
            lastEditPrompt = lowerFull

            let editLines = text
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let chunks = editLines.isEmpty ? [text] : editLines
            var matchedForRecord = Set<Int>()

            for chunk in chunks {
                let lower = chunk.lowercased()
                let tokens = tokenizeWords(chunk)
                var bestIdx: Int? = nil
                var bestScore = 0
                for (idx, el) in results.enumerated() {
                    let s = keywordMatchScore(textLower: lower, keywords: el.keywords, fallbackName: el.name)
                    if s > bestScore {
                        bestScore = s
                        bestIdx = idx
                    }
                }
                if let idx = bestIdx, bestScore > 0 {
                    if !matchedForRecord.contains(idx) {
                        editCounts[idx] += 1
                        matchedForRecord.insert(idx)
                    }
                    if isNewPrompt {
                        editWords[idx] += tokens.count
                    }
                }
            }
        }

        // 2. Attribute sentence-level word additions across chronological base prompt revisions.
        var prevSentencesByElement = [[String]](repeating: [], count: results.count)
        var baseWords = [Int](repeating: 0, count: results.count)
        var baseRevisions = [Int](repeating: 0, count: results.count)

        for rec in baseRecords {
            let sentences = splitIntoClauses(rec.recipe.prompt)
            var currentByEl = [[String]](repeating: [], count: results.count)

            for sentence in sentences {
                let lower = sentence.lowercased()
                var bestIdx: Int? = nil
                var bestScore = 0
                for (idx, el) in results.enumerated() {
                    let s = keywordMatchScore(textLower: lower, keywords: el.keywords, fallbackName: el.name)
                    if s > bestScore {
                        bestScore = s
                        bestIdx = idx
                    }
                }
                if let idx = bestIdx, bestScore > 0 {
                    currentByEl[idx].append(sentence)
                }
            }

            for idx in results.indices {
                let prevTokens = tokenizeWords(prevSentencesByElement[idx].joined(separator: " "))
                let curTokens = tokenizeWords(currentByEl[idx].joined(separator: " "))
                if curTokens != prevTokens && !curTokens.isEmpty {
                    let diff = wordDiffCounts(from: prevTokens, to: curTokens)
                    if diff.inserted > 0 || diff.removed > 0 {
                        baseWords[idx] += diff.inserted
                        baseRevisions[idx] += 1
                    }
                    prevSentencesByElement[idx] = currentByEl[idx]
                }
            }
        }

        for idx in results.indices {
            let groundedWords = baseWords[idx] + editWords[idx]
            if groundedWords > 0 {
                results[idx].wordsAuthored = groundedWords
            }
            if baseRevisions[idx] > 0 {
                results[idx].promptRevisions = baseRevisions[idx]
            } else if results[idx].wordsAuthored > 0 {
                results[idx].promptRevisions = max(1, results[idx].promptRevisions)
            }
            if editCounts[idx] > 0 {
                results[idx].editPasses = editCounts[idx]
            }
        }

        return results.sorted { lhs, rhs in
            let lEffort = lhs.wordsAuthored + lhs.editPasses * 25
            let rEffort = rhs.wordsAuthored + rhs.editPasses * 25
            if lEffort != rEffort { return lEffort > rEffort }
            return lhs.name < rhs.name
        }
    }

    /// Fast zero-LLM fallback that splits the project's richest prompt by paragraphs into editable elements.
    public static func analyzeDesignElementsHeuristically(for project: Project) -> [DesignElementCraftEntry] {
        let chronological = project.generations.sorted { ($0.sequenceNumber ?? 0) < ($1.sequenceNumber ?? 0) }
        let basePrompts = chronological.filter { !isEditGeneration($0) }.map(\.recipe.prompt)
        guard let master = basePrompts.max(by: { $0.count < $1.count }), !master.isEmpty else {
            return []
        }
        let paragraphs = master
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count > 20 }

        var rawEntries: [DesignElementCraftEntry] = []
        for (idx, para) in paragraphs.prefix(12).enumerated() {
            let words = tokenizeWords(para)
            let lower = para.lowercased()
            let category: DesignElementCategory
            if lower.contains("robot") || lower.contains("droid") || lower.contains("machine") {
                category = .robot
            } else if lower.contains("rifle") || lower.contains("gun") || lower.contains("weapon") || lower.contains("cannon") {
                category = .weapon
            } else if lower.contains("jacket") || lower.contains("suit") || lower.contains("helmet") || lower.contains("uniform") || lower.contains("boots") {
                category = .costume
            } else if lower.contains("room") || lower.contains("wall") || lower.contains("background") || lower.contains("bay") || lower.contains("lighting") {
                category = .background
            } else if lower.contains("man") || lower.contains("woman") || lower.contains("doctor") || lower.contains("nurse") || lower.contains("character") {
                category = .character
            } else {
                category = .prop
            }
            let titleWords = para.split(separator: " ").prefix(5).joined(separator: " ")
            let keywords = Array(Set(words.filter { $0.count >= 4 })).prefix(6).map { $0 }
            rawEntries.append(DesignElementCraftEntry(
                name: "Element \(idx + 1): \(titleWords)…",
                category: category,
                summary: String(para.prefix(120)),
                wordsAuthored: words.count,
                promptRevisions: 1,
                editPasses: 0,
                keywords: keywords
            ))
        }
        return groundElementMetrics(entries: rawEntries, in: project)
    }

    private static let keywordStopwords: Set<String> = [
        "with", "from", "that", "this", "have", "into", "next", "over", "other", "side", "only",
        "look", "looks", "like", "wears", "wearing", "about", "above", "below", "under", "front",
        "back", "left", "right", "small", "large", "short", "long", "black", "white", "green",
        "there", "their", "them", "they", "been", "were", "some", "several", "around", "near",
        "remove", "replace", "change", "make", "mask", "area", "region", "image", "element"
    ]

    private static func keywordMatchScore(textLower: String, keywords: [String], fallbackName: String) -> Int {
        var score = 0
        let list = keywords.isEmpty ? tokenizeWords(fallbackName).filter { $0.count >= 4 } : keywords
        for kw in list where !kw.isEmpty {
            if !kw.contains(" ") && keywordStopwords.contains(kw) { continue }
            if textLower.contains(kw) {
                // Multi-word exact phrases carry stronger attribution signal than single words.
                score += kw.contains(" ") ? 4 : 2
            }
        }
        return score
    }

    private static func splitIntoClauses(_ prompt: String) -> [String] {
        let lines = prompt.components(separatedBy: .newlines)
        var clauses: [String] = []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.components(separatedBy: ". ")
            for p in parts {
                let c = p.trimmingCharacters(in: .whitespacesAndNewlines)
                if !c.isEmpty { clauses.append(c) }
            }
        }
        return clauses
    }

    // MARK: - Markdown Export

    public static func renderMarkdownReport(
        summary: ProjectCraftSummary,
        analysis: CraftAnalysisDocument
    ) -> String {
        var lines: [String] = []
        lines.append("# \(summary.projectName) — Craft & Provenance Report")
        if !analysis.artistNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("> \(analysis.artistNote.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        lines.append("")
        lines.append("## Creative Effort Summary")
        lines.append("- **Total Generations:** \(summary.totalGenerations) (\(summary.baseCompositions) base compositions, \(summary.editPasses) surgical edits, \(summary.maskedEditPasses) masked)")
        lines.append("- **Net Words Written / Edited:** \(summary.netWordsAuthored) across \(summary.uniquePrompts) unique prompt revisions (peak brief: \(summary.peakPromptWords) words)")
        lines.append("- **Active Studio Time:** \(ProjectCraftSummary.formatDuration(summary.activeStudioSeconds)) across \(summary.sessionCount) working sessions")
        lines.append("- **GPU Render Time:** \(ProjectCraftSummary.formatDuration(summary.gpuRenderSeconds))")
        lines.append("- **Calendar Span:** \(ProjectCraftSummary.formatDuration(summary.calendarSpanSeconds))")
        if !summary.models.isEmpty {
            let modelList = summary.models.map { "\($0.modelName) (\($0.runCount))" }.joined(separator: ", ")
            lines.append("- **Models Used:** \(modelList)")
        }
        if !analysis.elements.isEmpty {
            lines.append("")
            lines.append("## Design Elements Breakdown (\(analysis.elements.count))")
            lines.append("| Element | Category | Words Authored | Revisions | Edit Passes |")
            lines.append("|---|---|---:|---:|---:|")
            for el in analysis.elements {
                lines.append("| \(el.name) | \(el.category.rawValue) | \(el.wordsAuthored) | \(el.promptRevisions) | \(el.editPasses) |")
            }
        }
        return lines.joined(separator: "\n")
    }
}
