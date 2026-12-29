# Adam's Studio — Native macOS Image Generation Studio

A native macOS SwiftUI + AppKit image generation studio built for reproducibility, visual editing, prompt experimentation, and provenance tracking—running 100% locally on Apple Silicon Metal via the open-source [`drawthingsai/draw-things-community`](https://github.com/drawthingsai/draw-things-community) engine (`gRPCServerCLI` + `draw-things-cli` fallback).

## Key Features

- **Reproducible Recipes & Provenance:** Every generated PNG embeds its complete `GenerationRecipe` (pre-resolved `UInt32` seed, model, LoRAs, ControlNets, sampler, shift, reference roles/weights) in PNG metadata, with nested projects, Current Best curation, project splitting/forking, and Craft & Provenance Process Card export.
- **Visual Edit Studio:** Model-aware editing workflows (`Edit with Box` for VLM/Kontext editors like Qwen Image 2.1, `Lock Outside` with automatic Crop & Stitch for tight masks, and classic `Replace Area` inpainting for mask-channel models), plus Side-by-Side and Split Wipe comparisons.
- **Batch Matrix & Contact Sheets:** Sweep random seeds, step/CFG/shift/LoRA ranges, samplers, model defaults, or prompt `{{variant}}` tokens and export labeled filmstrip contact sheets.
- **Layout & Pose Studios:** Spatial layout region designer with vanishing-point perspective compilation (and MOSS-Image JSON bbox layout support) plus interactive pose mannequin / OpenPose hint rendering.
- **Optional Local VLM Tools:** Image Interrogation, Pre-Build Spec & Post-Build Verification, Layout Polish, and Craft Design Elements analysis via local `mlx-vlm` or any OpenAI-compatible vision server (LM Studio, Ollama, vLLM).

## Requirements

- **Hardware:** Apple Silicon Mac (M1 / M2 / M3 / M4)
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
