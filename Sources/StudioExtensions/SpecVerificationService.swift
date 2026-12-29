import Foundation
import StudioCore
import StudioEngine

/// Evaluates a generated image against a pre-build `ImageSpecDocument` using the configured VLM.
public struct SpecVerificationService: Sendable {
    private let interrogationService: InterrogationService

    public init(interrogationService: InterrogationService = InterrogationService()) {
        self.interrogationService = interrogationService
    }

    public func verify(
        imageURL: URL,
        spec: ImageSpecDocument,
        settings: AppSettings
    ) async throws -> SpecVerificationReport {
        let prompt = Self.buildVerificationPrompt(for: spec)
        let record = try await interrogationService.interrogate(
            imageURL: imageURL,
            prompt: prompt,
            settings: settings,
            maxTokens: 1200
        )
        return Self.parseReport(
            rawOutput: record.outputText,
            spec: spec,
            modelID: record.modelID
        )
    }

    /// Uses the configured local VLM/LLM (text-only mode) to turn free-form natural-language
    /// notes into structured `ImageSpecDocument` metadata and checkable `SpecRequirement` items.
    public func extractRequirementsFromText(
        _ naturalLanguageInput: String,
        existingSpec: ImageSpecDocument?,
        mergeMode: Bool,
        settings: AppSettings
    ) async throws -> ImageSpecDocument {
        let prompt = Self.buildSpecExtractionPrompt(from: naturalLanguageInput)
        let raw = try await interrogationService.generateText(
            prompt: prompt,
            settings: settings,
            maxTokens: 1200
        )
        return Self.parseExtractedSpec(
            rawOutput: raw,
            fallbackInput: naturalLanguageInput,
            existingSpec: existingSpec,
            mergeMode: mergeMode
        )
    }

    public static func buildSpecExtractionPrompt(from userText: String) -> String {
        """
        Convert the user's free-form image description or notes below into a structured visual specification and verifiable feature checklist for an AI image generator.

        User notes:
        \"\"\"
        \(userText)
        \"\"\"

        Rules:
        - Break every concrete visual detail into a crisp, verifiable single-sentence requirement.
        - Classify each requirement's category as one of: "Subject", "Pose & Action", "Attire & Props", "Setting & Environment", "Composition & Camera", "Lighting & Color", "Art Style & Medium", "Must Avoid".
        - Classify each priority as: "Critical", "Important", or "Nice to Have".
        - Set "avoid": true ONLY for things the user explicitly wants to avoid or exclude.
        - Respond ONLY with valid JSON matching this exact schema (no markdown fences, no prose outside JSON):
        {
          "title": "Short descriptive title",
          "brief": "1-2 sentence creative summary",
          "style_notes": "Art medium / rendering style notes (or empty string)",
          "composition_notes": "Framing / camera / layout notes (or empty string)",
          "lighting_notes": "Lighting / palette notes (or empty string)",
          "requirements": [
            {
              "category": "Subject",
              "priority": "Critical",
              "description": "Concise verifiable visual requirement",
              "avoid": false
            }
          ]
        }
        """
    }

    public static func parseExtractedSpec(
        rawOutput: String,
        fallbackInput: String,
        existingSpec: ImageSpecDocument?,
        mergeMode: Bool
    ) -> ImageSpecDocument {
        let jsonString = extractJSONObject(from: rawOutput)
        var doc = mergeMode ? (existingSpec ?? ImageSpecDocument()) : ImageSpecDocument()

        if let data = jsonString.data(using: .utf8),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let title = root["title"] as? String, !title.isEmpty, (!mergeMode || doc.title == "Untitled Visual Spec") {
                doc.title = title
            }
            if let brief = root["brief"] as? String, !brief.isEmpty {
                if !mergeMode || doc.brief.isEmpty {
                    doc.brief = brief
                }
            }
            if let style = root["style_notes"] as? String, !style.isEmpty {
                if !mergeMode || doc.styleNotes.isEmpty {
                    doc.styleNotes = style
                }
            }
            if let comp = root["composition_notes"] as? String, !comp.isEmpty {
                if !mergeMode || doc.compositionNotes.isEmpty {
                    doc.compositionNotes = comp
                }
            }
            if let light = root["lighting_notes"] as? String, !light.isEmpty {
                if !mergeMode || doc.lightingNotes.isEmpty {
                    doc.lightingNotes = light
                }
            }

            if let items = root["requirements"] as? [[String: Any]] {
                let parsed: [SpecRequirement] = items.compactMap { item in
                    guard let desc = (item["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !desc.isEmpty else { return nil }
                    let avoid = (item["avoid"] as? Bool) ?? false
                    let rawCat = (item["category"] as? String) ?? ""
                    let cat = avoid ? .avoid : (RequirementCategory.allCases.first {
                        $0.rawValue.caseInsensitiveCompare(rawCat) == .orderedSame
                    } ?? .subject)
                    let rawPri = (item["priority"] as? String) ?? ""
                    let pri = RequirementPriority.allCases.first {
                        $0.rawValue.caseInsensitiveCompare(rawPri) == .orderedSame
                    } ?? .important
                    return SpecRequirement(
                        category: cat,
                        priority: pri,
                        description: desc,
                        isNegativeConstraint: avoid
                    )
                }
                if mergeMode {
                    let existingLower = Set(doc.requirements.map { $0.description.lowercased() })
                    for req in parsed where !existingLower.contains(req.description.lowercased()) {
                        doc.requirements.append(req)
                    }
                } else {
                    doc.requirements = parsed
                }
            }
        }

        // Graceful fallback if model returned non-JSON: split sentences/lines into requirements.
        if doc.requirements.isEmpty {
            let lines = fallbackInput
                .components(separatedBy: CharacterSet.newlines.union(CharacterSet(charactersIn: ";")))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "-•*"))) }
                .filter { $0.count > 3 }
            doc.requirements = lines.map { line in
                let lower = line.lowercased()
                let isAvoid = lower.hasPrefix("avoid ") || lower.hasPrefix("no ") || lower.hasPrefix("don't ")
                return SpecRequirement(
                    category: isAvoid ? .avoid : .subject,
                    priority: .important,
                    description: line,
                    isNegativeConstraint: isAvoid
                )
            }
            if doc.brief.isEmpty {
                doc.brief = fallbackInput.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        doc.updatedAt = Date()
        return doc
    }

    public static func buildVerificationPrompt(for spec: ImageSpecDocument) -> String {
        var reqLines: [String] = []
        for (idx, req) in spec.requirements.enumerated() {
            let kind = req.isNegativeConstraint ? "MUST AVOID" : "MUST HAVE (\(req.priority.rawValue))"
            reqLines.append("\(idx + 1). [\(kind) | \(req.category.rawValue)] \(req.description)")
        }

        return """
        You are a strict visual QA reviewer checking a generated image against a pre-build design specification.
        Spec Title: \(spec.title)
        Brief: \(spec.brief)
        Style Notes: \(spec.styleNotes)

        Evaluate EVERY numbered requirement below against what is actually visible in the image.
        For a MUST AVOID requirement, status is "pass" ONLY if the unwanted artifact/element is absent, and "fail" if it appears.

        Requirements:
        \(reqLines.joined(separator: "\n"))

        Respond ONLY with valid JSON matching this exact schema (no markdown fences, no commentary outside JSON):
        {
          "summary": "1-2 sentence overall assessment",
          "items": [
            {
              "index": 1,
              "status": "pass" | "partial" | "fail",
              "observed": "concise factual description of what is seen in the image",
              "suggested_fix": "short prompt addition/edit to fix if not pass, else empty string"
            }
          ]
        }
        """
    }

    public static func parseReport(
        rawOutput: String,
        spec: ImageSpecDocument,
        modelID: String
    ) -> SpecVerificationReport {
        let jsonString = extractJSONObject(from: rawOutput)
        var summary = "Verification complete."
        var verdictsByIndex: [Int: (VerificationStatus, String, String)] = [:]

        if let data = jsonString.data(using: .utf8),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let s = root["summary"] as? String, !s.isEmpty {
                summary = s
            }
            if let items = root["items"] as? [[String: Any]] {
                for item in items {
                    guard let index = item["index"] as? Int else { continue }
                    let rawStatus = ((item["status"] as? String) ?? "uncertain").lowercased()
                    let status = VerificationStatus(rawValue: rawStatus) ?? .uncertain
                    let observed = (item["observed"] as? String) ?? ""
                    let fix = (item["suggested_fix"] as? String) ?? ""
                    verdictsByIndex[index] = (status, observed, fix)
                }
            }
        } else {
            summary = "Model returned unstructured text (see raw output)."
        }

        let verdicts: [RequirementVerdict] = spec.requirements.enumerated().map { idx, req in
            if let parsed = verdictsByIndex[idx + 1] {
                return RequirementVerdict(
                    requirementId: req.id,
                    requirementText: req.description,
                    priority: req.priority,
                    status: parsed.0,
                    observedEvidence: parsed.1,
                    suggestedPromptFix: parsed.2
                )
            }
            return RequirementVerdict(
                requirementId: req.id,
                requirementText: req.description,
                priority: req.priority,
                status: .uncertain,
                observedEvidence: "No structured verdict returned for item #\(idx + 1).",
                suggestedPromptFix: ""
            )
        }

        return SpecVerificationReport(
            specId: spec.id,
            specTitle: spec.title,
            modelID: modelID,
            summary: summary,
            verdicts: verdicts,
            rawModelOutput: rawOutput
        )
    }

    public static func extractJSONObject(from text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = trimmed.firstIndex(of: "{"),
           let end = trimmed.lastIndex(of: "}"),
           start <= end {
            return String(trimmed[start...end])
        }
        return trimmed
    }

    public static func starterTemplate() -> ImageSpecDocument {
        ImageSpecDocument(
            title: "Sci-Fi Action Scene Spec",
            brief: "Dramatic retro science-fiction book-cover illustration featuring a focal character in intense mechanical action.",
            styleNotes: "Science fiction oils on masonite, visible brushstrokes, warm underpainting, layered impasto glazing.",
            compositionNotes: "Dynamic diagonal composition with strong foreground-to-background depth.",
            lightingNotes: "Warm explosive rim light and glossy specular reflections on glass and metal.",
            requirements: [
                SpecRequirement(category: .subject, priority: .critical, description: "Clearly defined focal figure with expressive face and natural anatomy"),
                SpecRequirement(category: .pose, priority: .critical, description: "Asymmetric action pose with clear weight shift and gaze direction"),
                SpecRequirement(category: .style, priority: .important, description: "Hand-painted oil brushwork texture on masonite rather than smooth 3D CGI"),
                SpecRequirement(category: .avoid, priority: .important, description: "Extra limbs, distorted hands, or modern sterile plastic CGI sheen", isNegativeConstraint: true)
            ]
        )
    }
}

public struct ImageSpecVerificationExtension: StudioExtension {
    public let metadata = StudioExtensionMetadata(
        id: "spec-verification",
        name: "Image Spec & Verify",
        systemImage: "checklist.checked",
        summary: "Author structured visual specs before generation and verify key features afterward using your chosen Vision LLM."
    )

    public init() {}
}
