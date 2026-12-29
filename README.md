<div align="center">

<img src="docs/images/app-logo.png" alt="Adam's Studio Logo" width="128" height="128" />

# Adam's Studio

**A native macOS image generation studio built for reproducibility, surgical local editing, controlled experiments, and verifiable creative provenance.**

*100% local on Apple Silicon Metal — powered by the open-source [`draw-things-community`](https://github.com/drawthingsai/draw-things-community) engine.*

[![macOS 15+](https://img.shields.io/badge/macOS-15%2B%20Sequoia-000000?style=flat-square&logo=apple&logoColor=white)](#requirements)
[![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-Metal%20Local-6E56CF?style=flat-square&logo=apple&logoColor=white)](#requirements)
[![Swift 6](https://img.shields.io/badge/Swift-6%20%7C%20SwiftUI%20%2B%20AppKit-F05138?style=flat-square&logo=swift&logoColor=white)](#architecture)
[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-E5B54F?style=flat-square)](LICENSE)

[Visual Tour](#visual-tour) • [Edit Studio](#visual-edit-studio) • [Batch Matrix](#batch-matrix--contact-sheets) • [Craft Provenance](#craft--provenance-process-cards) • [Quick Start](#quick-start-build-from-source) • [Architecture](#architecture)

</div>

<br />

![Adam's Studio Local Apple Silicon Showcase](docs/images/hero-showcase.jpg)

> *Every image above was generated and iteratively refined 100% locally on Apple Silicon inside Adam's Studio — with its exact model, concrete `UInt32` seed, sampler, LoRAs, and prompt frozen inside the PNG metadata.*

---

## Why Adam's Studio?

Most local diffusion frontends treat generation as disposable slot-machine pulls. **Adam's Studio** is designed like a real macOS art & darkroom workstation for artists who iterate deeply on multi-paragraph prompts, refine details without wrecking the rest of the frame, and want honest records of their work:

| Pillar | What It Solves |
| :--- | :--- |
| **Zero-Drift Reproducibility** | Resolves a concrete non-zero `UInt32` seed *before* dispatch and embeds the full immutable `GenerationRecipe` JSON into every PNG. Recreate exact results or diff any two generations side-by-side. |
| **Model-Aware Surgical Editing** | Respects real model architectures (`Krea 2` T2I vs `Qwen Image 2.1` VLM/Kontext vs mask-channel inpainters), shows every dispatched byte in a live `SENDING:` strip, and automatically zooms tight masks via **Crop & Stitch**. |
| **Controlled Batch Sweeps** | Compare models side-by-side with each model's own defaults, sweep `Steps` / `CFG` / `Shift` / `LoRA` ranges, or swap `{{variant}}` prompt tokens on a locked seed — then export labeled dark-gallery filmstrips in one click. |
| **Verifiable Creative Provenance** | Computes honest revision-diff word counts (seed re-rolls add 0 words), active studio hours, GPU compute time, First-to-Final evolution strips, and AI-extracted Design Elements into a shareable **Process Card PNG**. |

---

## Visual Tour

### Visual Edit Studio

Stop guessing what your editor is sending to the model — and stop watching local edits silently drift the rest of your painting.

- **`Lock Outside` (Automatic Crop & Stitch):** Draws a translucent purple mask on your clean unmodified source image, freezes 100% of outside pixels, and automatically zooms tight regions via Crop & Stitch for crisp local detail.
- **`Edit with Box`:** Draws crisp colored vector outlines (`red box` / `circle`) for VLM/Kontext instruction editing with Qwen Image 2.1.
- **Zero-Hidden-State `SENDING:` Strip:** Every image, donor reference, and mask going over the wire is displayed explicitly right above the edit command — no accidental leftover canvas references.
- **Live Side-by-Side & Split Wipe:** Draw on the Before pane on the left while live denoising previews stream into the After pane on the right, then promote any result to the next edit pass in one click.

![Visual Edit Studio — Lock Outside Automatic Crop and Stitch](docs/images/feature-edit-studio.jpg)

---

### Batch Matrix & Contact Sheets

Test hypotheses scientifically instead of eyeballing scattered files in Finder. Every sweep runs with locked seeds and renders into an interactive filmstrip or exportable high-resolution contact sheet PNG.

#### Compare Multiple Local Models on Their Own Defaults
Benchmark installed checkpoints (`Krea 2 Turbo`, `Krea 2 Raw`, `Qwen Image 2.1 Turbo`, `Qwen Image 2.1`, `MOSS Image SFT`, etc.) on the exact same prompt and seed — each automatically configured with its verified sampler, steps, CFG, shift, and compatible LoRAs:

![Batch Matrix — 5-Model Defaults Comparison Filmstrip](docs/images/feature-batch-matrix-models.jpg)

#### Controlled `{{variant}}` Prompt Token Swaps & Parameter Sweeps
Hold the seed, model, and composition completely constant while sweeping a single prompt token (`{{artist}}`, lighting, palette, camera) or numeric ranges (`Shift`, `CFG`, `Steps`, `Strength`, `LoRA Weight`, `Samplers`):

![Batch Matrix — Prompt Token Swap Filmstrip](docs/images/feature-batch-matrix-styles.jpg)

---

### Craft & Provenance Process Cards

When a finished piece takes 100+ passes, thousands of authored words, and dozens of masked local edits across multiple sessions, Adam's Studio turns your immutable generation ledger into a verifiable **Creative Provenance & Process Sheet** — exportable as a gallery-grade PNG or Markdown report.

- **Honest Accounting:** Word counts are calculated by word-level revision diffs (base and edit streams diffed separately), so re-rolling seeds or hopping models never inflates effort.
- **Automatic Evolution Filmstrip:** Traces key milestones from `img00001` through surgical refinement passes to your designated **Current Best**.
- **AI Design Elements Breakdown:** Optionally uses your local MLX VLM to break down authored words, prompt revisions, and edit passes per character, costume, vehicle, prop, weapon, and set.

![Craft and Provenance Process Card — BubbleGunnerInAction](docs/images/feature-craft-process-card.jpg)

---

## Full Workspace Capabilities

| Workspace Area | Highlights |
| :--- | :--- |
| **Nested Projects & Curation** | Multi-level parent/subproject tree with drag-and-drop reparenting, visual **Split / Fork Project** (move or branch from any generation or lineage), **Current Best** designation, one-click **Export Current Best** across subtrees, favorites, star ratings, failure tagging (`JSONL` export), and instant sequential search (`img00042`, seed, notes, prompt). |
| **Canvas & Prompt Darkroom** | Native AppKit `SafePromptTextView` designed for long-form multi-paragraph prompts, resizable split composer, automatic prompt revision history, concrete seed locking with clipboard paste, **auto-bump seed collision guard** (prevents same-model fixed-point lockup), and live denoising previews over warm-cache local gRPC. |
| **Compare & Recipe Diff** | Side-by-side and Split Wipe comparison between any Baseline (A) and Candidate (B) with a live structured table highlighting every parameter, LoRA, seed, and prompt difference. |
| **Layout & Pose Studios** | Aspect-ratio spatial region designer with 1–3 draggable **perspective vanishing points** (plus native MOSS-Image JSON bbox compilation and pinned composite rendering) alongside an articulated 2D **Pose Studio** mannequin & OpenPose reference exporter. |
| **Optional Local VLM Tools** | **Image Interrogation**, **Pre-Build Visual Spec & Post-Build Verification**, **Layout Prose Polish**, and **Craft Design Elements** analysis via local `mlx-vlm` or any OpenAI-compatible vision server (LM Studio, Ollama, vLLM). Zero VLM required for core generation & editing. |

---

## Requirements

- **Hardware:** Apple Silicon Mac (`M1` / `M2` / `M3` / `M4`)
- **OS:** macOS 15.0 (Sequoia) or newer
- **Build Tools:** Xcode 16+ (Swift 6 toolchain)

## Quick Start (Build from Source)

### 1. Build the Standalone Open-Source Engine

```bash
# Clones the tested pinned commit of draw-things-community and builds gRPCServerCLI + draw-things-cli
./scripts/sync-engine.sh
```

*(The first build compiles the upstream Metal/C++/Swift engine stack and takes several minutes; subsequent rebuilds are cached.)*

### 2. Build and Launch Adam's Studio

```bash
# Build release binary and package dist/Adam's Studio.app (bundles gRPCServerCLI + draw-things-cli)
./scripts/build-app.sh

# Launch the app
open "dist/Adam's Studio.app"
```

## Models Setup

Adam's Studio runs Draw Things-format `.ckpt` diffusion checkpoints (and optional `custom.json` / `custom_lora.json` / `custom_controlnet.json` metadata). It **does not** bundle model weights.

Configure your **Models Directory** in **Settings (`⌘,`)** using either option:

1. **Reuse an existing Draw Things macOS Models folder** — If you already have Draw Things installed, Adam's Studio automatically detects `~/Library/Containers/com.liuliu.draw-things/Data/Documents/Models`.
2. **Standalone Models folder** — Create `~/AtelierModels` and place compatible Draw Things `.ckpt` checkpoints (along with required text encoder / VAE `.ckpt` files and `custom.json` if using custom models) inside it.

## Optional Vision LLM (VLM) Setup

Core image generation, editing, layout, pose, and Batch Matrix sweeps work **with zero VLM dependencies**.

To enable **Image Interrogation**, **Spec Verification**, **Layout Polish**, and **Craft Design Elements** analysis, configure one of the following in **Settings (`⌘,`)**:

- **Local MLX VLM (`mlx-vlm` 0.7+):**
  ```bash
  uv tool install mlx-vlm
  # or: pip install mlx-vlm
  ```
  Adam's Studio auto-discovers `mlx_vlm.generate` on your `PATH` (and `/opt/homebrew/bin`, `~/.local/bin`) and scans `~/.cache/huggingface/hub` for cached MLX vision models.
- **OpenAI-Compatible Server:** Point Settings to any local OpenAI-compatible multimodal endpoint such as **LM Studio** (`http://127.0.0.1:1234/v1`), **Ollama** (`http://127.0.0.1:11434/v1`), or `mlx_vlm.server` (`http://127.0.0.1:8080/v1`).

## Architecture

Modular Swift Package Manager workspace ([`Package.swift`](Package.swift)):

- **`DrawThingsWire`**: Upstream-generated Swift gRPC (`imageService.pb.swift`, `imageService.grpc.swift`) and FlatBuffers (`config_generated.swift`) wire schemas from `draw-things-community`.
- **`StudioCore`**: Immutable `GenerationRecipe`, `GenerationRecord`, `EditMarkupModels`, `MatrixSweepModels`, `LayoutModels`, `CraftProvenanceModels`, `PNGMetadataCodec`, `LocalModelCatalog`, `AppSettings`, and folder-per-project persistence (`ProjectStore`).
- **`StudioEngine`**: `GenerationBackend` protocol, `SwitchableGenerationBackend`, `DrawThingsGRPCBackend` (managed local loopback `127.0.0.1` `gRPCServerCLI` with warm weights cache, live latent previews, and crash auto-restart), `DrawThingsSidecarBackend` (CLI fallback), `MaskCropStitcher`, and `InterrogationService`.
- **`StudioExtensions`**: `StudioExtension` plugin protocol, `SpecVerificationService`, `PoseEngine`, `LayoutEngine`, `EditMarkupRenderer`, and `CraftProvenanceAnalyzer`.
- **`StudioUI` & `AtelierApp`**: Three-column macOS workspace (`ProjectSidebarView`, `CanvasWorkspaceView`, `EditWorkspaceView`, `BatchMatrixView`, `InspectorPanelsView`, `ExtensionPanelsView`) with native AppKit `SafePromptTextView` and `MarkupCanvasNSView`.

## Testing

```bash
# Run all offline unit & UI responder tests
swift test

# Optional: run live empirical Metal integration tests against local gRPCServerCLI + installed models
ATELIER_RUN_GRPC_LIVE_TESTS=1 swift test --filter GRPCMigrationTests
```

## Keeping Up With Upstream `draw-things-community`

```bash
# Compare pinned tested commit, local synced build, and upstream HEAD
./scripts/sync-engine.sh --check

# Pull latest upstream main, refresh DrawThingsWire schemas, and rebuild engines
./scripts/sync-engine.sh --latest
./scripts/build-app.sh
```

## Documentation

- **[Image Generation & Model Integration Best Practices](docs/IMAGE_GENERATION_BEST_PRACTICES.md)** — Engineering guide covering model archetypes, upstream source auditing, tensor/mask invariants, and verification checklists.

## License & Attributions

Licensed under the **GNU General Public License v3.0** — see [LICENSE](LICENSE) and [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).
