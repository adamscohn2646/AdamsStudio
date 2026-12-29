# Image Generation & Model Integration Best Practices

> **Living Engineering Reference for Atelier (and Local Diffusion Tooling)**
>
> Use this document **before** adding a new diffusion model, editing workflow, ControlNet, LoRA, or backend feature. Every rule below was learned the hard way—through real missteps, empirical GPU experiments, and direct audits of upstream `draw-things-community` source code.

---

## 1. Why Well-Meaning AI Models Repeatedly Go Off the Rails

Building local image generation tools is uniquely vulnerable to subtle misinformation. Even careful engineers and AI coding assistants repeatedly hit the same seven failure modes:

1. **Conflating Incompatible Model Paradigms Under One Generic UI**
   - Most online tutorials, blog posts, and LLM training priors assume every diffusion model behaves like **SD 1.5 / SDXL Inpaint** or **Flux.1 Fill** (models trained with an explicit mask input channel that expect `"erase hole + describe bare object noun"`).
   - Modern models split into fundamentally different architectures (text-only DiT, VLM/Kontext instruction editors, true mask-channel inpainters, spatial ControlNet models). Forcing them into one generic `"Replace Area"` or `"Pose Guide"` UI silently breaks multiple models at once.
2. **Trusting Web Summaries, ComfyUI Folklore, or API Guesses Over Engine Source Code**
   - Web docs frequently conflate AUTOMATIC1111 REST endpoints, ComfyUI custom nodes (e.g., third-party Krea 2 ControlNets), Diffusers flags, and Draw Things' own engine internals.
   - In Draw Things, **the only ground truth is `.engine-src/draw-things-community`**.
3. **Copying Invariants Across Execution Paths Without Tracing Downstream Consumers**
   - A rule that is safe in one entry point can be catastrophic in another. For example, copying `preserveAlpha: version == .qwenImage2_1` from `DrawThingsCLI.swift` (where `mask` is hardcoded to `nil`) into `gRPCServerCLI` (where `LocalImageGenerator.imageWithMask` unconditionally expects 3-channel RGB) caused opaque alpha (`1.0`) to shift into the Red channel—turning the entire unmasked image neon red.
4. **Overfitting to One Forgiving Test ("The Giant Duck Illusion")**
   - When an edit fails, it is tempting to invent a clever pre-processing hack (like painting a neutral gray box inside a mask) and ship it because it happened to work on one large, forgiving test case (a huge 37% mask over dark outer space).
   - On a real, smaller, detailed region (a helmet inside a cockpit), the exact same hack caused Qwen 2.1 to faithfully paint a solid flat gray rectangle over the subject.
5. **Incomplete Model × Feature Test Matrices**
   - Testing Feature X on Model A and Feature Y on Model B—then shipping both features as defaults on both models—guarantees production bugs. (We tested masked inpainting only on Krea 2 and Moodboard only on Qwen 2.1 in v0.2.0; the user's very first Qwen 2.1 masked edit turned bright red.)
6. **Hidden Mutable State & Silent Engine Fallbacks**
   - Leaving stale reference images attached in hidden UI trays, letting a CLI silently demote mismatched-aspect Canvas images to Moodboard, or sending `preserveOriginalAfterInpaint: true` when no mask exists leads to hours of mystifying "it clones the original / ignores my prompt" debugging.
7. **Trusting Synthetic Unit Tests & Mock Backends Over Visual Empirical Proof**
   - Unit tests with solid-color PNGs and shell mocks cannot catch latent fixed-point collapse, schedule truncation, channel shifts in upstream C/Metal code, SwiftUI gesture hit-testing bugs, or visual semantic failures.

> **Golden Rule:** Never guess what a model sees, accepts, or outputs—and never iterate 100 times on bad assumptions. **Read the upstream engine source code first, map the exact bytes sent in and expected out, then verify empirically on real images across every supported model archetype.**

---

## 2. The Four Model Archetypes (Never Mix Them Up)

Before designing any feature or UI control, classify the target model into its **actual neural architecture**—not what you wish it could do:

| Archetype | Example Models | What the Neural Network Actually Sees | Prompting Style | What Masks Actually Do |
|---|---|---|---|---|
| **A. Text-to-Image Only** (No vision input, no mask channel) | `Krea 2 Turbo`, `Krea 2 Raw`, base `SDXL`, base `Flux.1` | Text embeddings only (plus optional noisy Canvas latent when `strength < 1.0`). **Ignores Moodboard / reference images completely.** | Pure visual scene description (framing, subject, lighting, style). **Never** understands edit verbs (`"replace X with Y"`) or `"red box"`. | **External Repaint only** (`x = qSample .* negMask + x .* mask`). At `strength = 1.0` with a small mask and bare object noun, produces a zoomed-in full-frame peephole. Useful mainly for full-scene descriptions or lower-strength (`0.45–0.75`) restyling. |
| **B. VLM / Kontext Instruction Editors** (Sees images, **NO mask channel**) | `Qwen Image 2.1 Turbo / Base`, `Flux.1 Kontext`, `Qwen Image Edit Plus / 2511` | Vision-Language tokens + VAE reference latents from Canvas & Moodboard images (`<image1>`, `<image2>`, ...). **Never sees a mask tensor inside the network.** | **Action-verb edit commands** referencing what is in the image (`"Inside the red box, replace the purple helmet with..."` or `"Replace the purple helmet with..."`). | **Protective stencil only** (`Lock Outside`). Send the **clean unmodified real image** (never a gray-filled box!) so the VLM sees the real scene; the engine freezes 100% of pixels outside the mask during sampling & post-compositing. |
| **C. True Mask-Channel Inpainters** (Trained with mask input channels) | `Flux.1 Fill`, `SDXL Inpaint`, `SD 1.5 Inpaint` (`modifier == .inpainting`) | Concatenated masked image latents **plus** explicit mask channel inside the UNet/DiT itself. | Scene/object description for the masked region (classic `"erase & fill"`). | True context-aware generative inpainting inside the hole without zoom-in peepholes or clinging to erased content. |
| **D. Spatial Control / Conditioning Models** | Models with matching `ControlNet` checkpoints (`custom_controlnet.json`) or native `modifier == .depth / .canny` | Dedicated spatial hint tensors (`pose`, `depth`, `canny`, `scribble`, `tile`, `custom`) routed through ControlNet adapters or specialized model channels. | Standard text prompt guided geometrically by the spatial map. | Orthogonal to masks; requires a compatible ControlNet checkpoint matching the base model's `version` and latent geometry. |

### Architectural Implications for Atelier's UI
- **Never** present a `"Replace Area / Fill Shaded Area"` erase-and-fill UX unless an **Archetype C** (`modifier == .inpainting`) model is actually active.
- **Never** silently accept a Pose/Depth/Moodboard reference image on an **Archetype A** model (like Krea 2) without a compatible ControlNet—show an honest capability banner with a one-click switch to a capable model (e.g., Qwen 2.1) or guide the user to a text/2-stage workflow.
- **Always** drive UI modes, defaults, warnings, and prompt hints from **explicit model capability metadata**, never fragile ad-hoc UI assumptions.

---

## 3. Mandatory Source-First Audit When Adding Any New Model

Whenever you add a new model family or checkpoint to Atelier, answer **all 8 questions** by inspecting `.engine-src/draw-things-community` **before writing any code**:

### Question 1: Exact `ModelVersion` and `ModelModifier`
- **Inspect:** `.engine-src/draw-things-community/Libraries/ModelZoo/Sources/ModelZoo.swift` and the local `custom.json` entry.
- **Record:** Exact `version` string, `modifier` (`none`, `inpainting`, `kontext`, `kontextKv`, `qwenimageEditPlus`, `qwenimageEdit2511`, `qwenimageLayered`, `editing`, `depth`, `canny`, etc.), required auxiliary files (text encoders, VLMs, VAE), and `default_scale`.

### Question 2: Text / Vision Encoder & Prompt Template
- **Inspect:** `LocalImageGenerator.swift` tokenization switch (around lines `1675–1880`).
- **Check:**
  - Does it run a VLM (e.g., `Qwen 3 VL 8B` for Qwen 2.1) or text-only encoder (e.g., `Qwen 3 4B` for Krea 2)?
  - What exact image placeholder syntax does the template inject?
    - `.qwenImage2_1` → `<image1><|vision_start|><|image_pad|><|vision_end|>`
    - `.qwenImage` (`.qwenimageEditPlus` / `.qwenimageEdit2511`) → `Picture 1: <|vision_start|><|image_pad|><|vision_end|>`
    - `.minimaxH3` → `<Picture 1>: <|vision_start|><|image_pad|><|vision_end|>`
  - Does the system prompt expect descriptive captions or editing instructions?

### Question 3: Image Conditioning Path (`encodeImageCond` & `textImages`)
- **Inspect:** `LocalImageGenerator.swift` `encodeImageCond` (around lines `3685–3780`) and `textImages` assembly (around lines `7540–7560`).
- **Check:**
  - Does it consume `image` (Canvas), `shuffles` (Moodboard hints with `weight > 0`), both, or **neither** (returns `[]`)?
  - Does a modifier restrict inputs (e.g., `.qwenimageLayered` takes *only* Canvas and ignores shuffles)?
  - How are reference images resized/cropped internally (e.g., `QwenImage2_1ReferenceSize` 1024×1024 area budget in multiples of 32; `minimaxH3Image` short edge clamped to `[1024, 2048]` cropped to 32px patches)?
  - How does `Img 1` vs `Img 2+` ordering affect anchoring?

### Question 4: Mask Pipeline & Transparent Decoder Behavior
- **Inspect:** `LocalImageGenerator.swift` `generateImageWithMask` (`L6538–6960`), `imageWithMask` (`L6538–6634`), and `Libraries/SwiftDiffusion/Sources/Samplers/*.swift` (`DDIMSampler.swift`, `EulerASampler.swift`, `DPMPP2MSampler.swift`).
- **Check:**
  - Does the model check `modifier == .inpainting` (true mask channel) or only apply external latent Repaint (`x = qSample .* negMask + x .* mask`)?
  - Does the model enable `alternativeDecoderVersion == .transparent` (e.g., `.qwenImage2_1`, `.qwenimageLayered`)? If so, mask class `1` is disabled and **if `!exists2`, masking is silently skipped** (`L6912`)!
  - Does `preserveOriginalAfterInpaint` call `imageWithMask`? Remember: `imageWithMask` **unconditionally assumes `original` (`grpcReq.image`) is 3-channel RGB**.

### Question 5: VAE Latent Channels & Live Preview Matrix
- **Inspect:** `LocalImageGenerator.swift` (`firstPassChannels`, `firstPassScaleFactor`) and `Libraries/LocalImageGenerator/Sources/ImageConverter.swift` (`L1395–1760`).
- **Update:** `Sources/StudioEngine/DrawThingsTensorCodec.swift` (`decodePreviewLatentToPNG`) if the new model introduces a new latent channel count or linear RGB projection matrix:
  - `4ch`: SD 1.5 / SDXL
  - `16ch`: Krea 2 / Qwen Image 1 / Flux 1 (note: Flux 1 uses a different matrix than Krea 2!)
  - `24ch`: Minimax H3 Image
  - `32ch`: Flux 2 / Flux 3 / Ernie Image
  - `64ch`: Qwen Image 2.1

### Question 6: Tensor Wire Format & Normalization Invariants
- **Inspect:** `Sources/StudioEngine/DrawThingsTensorCodec.swift` and `Sources/StudioEngine/DrawThingsGRPCBackend.swift`.
- **Invariants (NEVER violate):**
  1. **Raw CCV 68-byte header** (`identifier = 0` with `gRPCServerCLI --no-response-compression`, `type = 0x1` CPU, `format = 0x02` NHWC, `datatype = 0x20000` Float16 / `0x01000` UInt8 / `0x04000` Float32, `reserved = 0`, `12 × Int32` zero-terminated dims).
  2. **Canvas (`grpcReq.image`) MUST ALWAYS be 3-channel `[1, H, W, 3]` RGB (`preserveAlpha: false`)** normalized to `[-1, 1]` — even for transparent-capable models like Qwen 2.1! (`FirstStage.encode` automatically pads opaque `alpha = 1.0`.)
  3. **Moodboard (`shuffle` hint)** uses `cropToFit: false` (preserves full composition/aspect ratio) and may set `preserveAlpha: true` (`[1, H, W, 4]` alpha-first `[A in 0..1, R, G, B in -1..1]`) only for transparent-aware models like Qwen 2.1.
  4. **Spatial ControlNet hints (`pose`, `depth`, `canny`, `scribble`, `custom`)** use `cropToFit: true, preserveAlpha: false` to match canvas geometry.
  5. **Inpaint Mask (`grpcReq.mask`)** MUST be 2D `.NC(H, W)` `UInt8` bit-packed using Draw Things' low-3-bit class convention:
     - `0` = retain original
     - `2 | (keepBits & 0xf8)` = **explicit inpaint/edit region** (pure white `255` maps to `2`)
     - **NEVER pass raw `255`** (`255 & 7 == 7`, not `2`—completely broken!).
  6. **Content-addressable SHA-256 blobs:** `grpcReq.image`, `grpcReq.mask`, and `grpcReq.hints[].tensors[].tensor` hold 32-byte SHA-256 hashes indexing into `grpcReq.contents`.
  7. **Metadata overrides:** Always send local `custom.json`, `custom_lora.json`, and `custom_controlnet.json` in `grpcReq.override` (`MetadataOverride`) so custom checkpoints resolve cleanly.

### Question 7: Sampling Schedule, Guidance, Shift & Strength Rules
- **Inspect:** `custom.json` notes, `ModelZoo.swift` defaults, and `Sources/StudioCore/ModelCatalog.swift` (`recommendedProfile`).
- **Check:**
  - Exact sampler enum code (`config.fbs` / `SamplerOption.drawThingsCode`) — remember `draw-things-cli --config-file` requires integer enum codes, NOT display strings!
  - Distilled/Turbo vs Base step count, `guidanceScale` (CFG), `guidanceEmbed`, `speedUpWithGuidanceEmbed`, `shift`, `resolutionDependentShift`.
  - **Strength traps:** On high-shift distilled Rectified Flow models (like Qwen 2.1 Turbo: `8 steps`, `shift = 6.5`), setting `strength < 1.0` truncates the schedule (e.g., `strength = 0.8` runs only 4 late steps) and causes the model to clone the input image!
  - **`preserveOriginalAfterInpaint` trap:** NEVER send `preserveOriginalAfterInpaint = true` when `hasMask == false` (forces 100% original-image overwrite on unmasked edits). Always gate: `recipe.hasMask ? recipe.preserveOriginalAfterInpaint : false`.

### Question 8: LoRA & ControlNet Compatibility
- **Check:** Match `version` between base model and LoRA/ControlNet descriptors. Never silently attach a Krea 2 LoRA when switching to Qwen 2.1 (handled via sticky per-model `ModelProfile` defaults).

---

## 4. Verified Model Reference Profiles (Installed Models)

| Model Checkpoint | Archetype | Verified Defaults (`ModelCatalog.swift`) | Verified Rules & Pitfalls |
|---|---|---|---|
| **`krea_2_turbo_i8x.ckpt`** | **A** (T2I Only, `Qwen 3 4B`, 16ch VAE) | `DPM++ 2M AYS` (`12`), `8` steps (`4–8`), `CFG 1.0`, `guidanceEmbed 3.5`, `speedUpWithGuidanceEmbed: true`, `shift 3.0`, `resDepShift: false`, `Scale Alike` (`2`), Refusal-Reduction LoRA @ `1.5` (`all`). | Bit-exact seed reproducibility (`0.0000` diff). Ignores Moodboard refs & red boxes. Canvas img2img needs `strength < 1.0` (e.g., `0.55–0.75`) and `--crop` on CLI when aspect differs. Small-box `strength = 1.0` masked inpaint with a bare object noun causes zoom-in peephole. Responds strongly to spatial shot-briefs and 1/2/3-point perspective language. |
| **`krea_2_raw_q8p.ckpt`** | **A** (T2I Base, `Qwen 3 4B`, 16ch VAE) | `DPM++ 2M AYS` (`12`), `40–52` steps, `CFG 3.5`, `speedUpWithGuidanceEmbed: false`, `shift 3.0`, LoRA @ `1.0`. | Same T2I-only architecture as Turbo; higher steps + full CFG. |
| **`qwen_image_2.1_turbo_i8x.ckpt`** | **B** (VLM Kontext Editor, `Qwen 3 VL 8B`, 64ch 16× VAE, transparent decoder) | `DDIM Trailing` (`16`), `8` steps, `CFG 1.0`, `speedUpWithGuidanceEmbed: false`, `shift 6.5`, `resDepShift: false`, **`strength 1.0`**, no Krea LoRA. | **1.** Keep `strength = 1.0` (`0.8` clones Image 1). **2.** Canvas `grpcReq.image` MUST be 3-ch RGB (4-ch causes neon-red tint). **3.** `preserveOriginalAfterInpaint` MUST be `false` when unmasked. **4.** Never paint a gray box on `<image1>`—send either **Edit with Box** (red outline on Moodboard, no mask) or **Lock Outside** (clean unmodified image on Canvas + `0`/`2` protective mask), both with action-verb edit commands. **5.** Never chain Qwen output back into Qwen on the exact same locked seed (bump seed `+1` to avoid fixed-point collapse). |
| **`qwen_image_2.1_q8p.ckpt`** | **B** (VLM Kontext Editor, Base) | `DDIM Trailing` (`16`), `40` steps, `CFG 1.0`, `shift 1.0`, `resDepShift: true`, **`strength 1.0`**. | Same Kontext editing rules as Qwen 2.1 Turbo at 40 steps with resolution-dependent shift. |
| **`moss_image_sft_i8x.ckpt`** | **A** (T2I + Native JSON BBox Layout, `Qwen 3.5 9B`, 32ch `flux_2_vae_f16`) | Native default: **`DDIM Trailing` (`16`), `25` steps (20–50 range), `CFG 3.0`, `shift 5.0`**, no LoRA (~75s @ 20 steps, full painterly fidelity). Optional fast draft: add `moss_image_sft_8_step_dmd_latest_lora_f16.ckpt` @ `0.70`, `8` steps, `CFG 1.0` (~18s, smoother/less painterly). | Supports natural language, tag lists, and native OpenMOSS JSON bounding-box layouts (`bbox_format: "yxyx"`, `bbox_coord_space: "abs_centralized"`, `object` + `text` items). Avoid unrequested `summary.meta: ["poster"]` (can cause hallucinated filler subtitles). Never auto-attach DMD LoRA by default—it flattens impasto/painterly texture into smooth digital rendering. T2I-only in Draw Things (`encodeImageCond` returns `[]`). |

---

## 5. Post-Mortem Catalog of Every Real Misstep & Fix

Keep this catalog as a regression checklist so we never repeat a solved mistake.

### A. Engine, Wire Protocol & Backend Missteps

| # | Symptom Observed | False Assumption / Trap | Actual Root Cause (Verified) | Permanent Fix & Guard |
|---|---|---|---|---|
| **1** | **Unmasked Qwen 2.1 edits returned pixel-for-pixel clones** (`QwenTest`) | Assumed `sampler: 16` or aspect-ratio Canvas routing broke Qwen. | `toDrawThingsConfigJSON()` unconditionally emitted `"preserveOriginalAfterInpaint": true` even when `hasMask == false`, compositing 100% of the input over the output. | Always gate `preserveOriginalAfterInpaint = hasMask ? recipe.preserveOriginalAfterInpaint : false` in both FlatBuffer & JSON configs. |
| **2** | **Masked Qwen 2.1 turned everything outside the mask neon red** (`outsideMAE = 70.93`, `mean R = 255.0`) | Copied `preserveAlpha: version == .qwenImage2_1` from `DrawThingsCLI.swift` (which hardcodes `mask: nil`). | `LocalImageGenerator.imageWithMask` reads channels `0, 1, 2` of `original` as `R, G, B`. Sending 4-ch `[A, R, G, B]` shifted Alpha (`1.0`) → Red, Red → Green, Green → Blue. | Always encode `grpcReq.image` with `preserveAlpha: false` (3-ch RGB). Regression test in `GRPCMigrationTests.swift` asserts `dimensions == [1, H, W, 3]` and live `outsideMAE < 1.0`. |
| **3** | **Masks silently ignored or inverted on transparent decoders** | Assumed grayscale PNG masks use standard `0` = keep, `255` = edit. | Draw Things checks `byteMask & 7`: `0` = retain, `2` = explicit inpaint, `1` = empty fill (ignored on Qwen 2.1 transparent decoder!). `255 & 7 == 7` fails. | `DrawThingsTensorCodec.encodeMaskTensor` encodes `.NC(H, W)` `UInt8` with `0` (retain) and `2 \| (keepBits & 0xf8)` (inpaint). |
| **4** | **`draw-things-cli` rejected config JSON (`Failed to parse configuration override JSON`)** | Copied human-readable string names (`"DPM++ 2M AYS"`, `"Scale Alike"`) from HTTP API `GET /`. | `JSGenerationConfiguration` strictly expects integer enum codes (`sampler: 12`, `seedMode: 2`). | Keep human-readable names in `GenerationRecipe`; map to integer enum codes in `SamplerOption`/`SeedModeOption` and pre-check with `--estimate`. |
| **5** | **Krea 2 `2048×1024` img2img ignored `1024×1024` Canvas (`0.00` pixel diff)** | Assumed `--image` always acts as img2img Canvas. | Without `--crop`, `draw-things-cli` silently demotes mismatched-aspect `--image` inputs to Moodboard—which Krea 2 ignores. | Pass `--crop` on CLI when `hasCanvasRole`; use `gRPCServerCLI` by default for explicit Canvas vs `shuffle` Moodboard separation. |
| **6** | **CLI lacked masks, ControlNets, live previews, and warm cache** | Tried to stretch one-shot `draw-things-cli` (`mask: nil` hardcoded at `DrawThingsCLI.swift:2324`) to power full editing. | Full open-source engine capabilities live in `gRPCServerCLI` (managed locally on `127.0.0.1` with `--no-tls --no-response-compression`). | Migrated default backend to managed `DrawThingsGRPCBackend` (2.6× warm speedup, true masks, live latent previews, crash auto-restart). |
| **7** | **Transient `SIGABRT` (exit 6) + raw ANSI garbage `[1A[K` in UI** | Assumed invalid prompt/config; also wrote `#"\u{001B}"#` inside a Swift raw string (not interpreted!). | Upstream `ccv_nnc_mps.m` `mpmemmap` omits a `MAP_FAILED` check under GPU memory pressure. Raw string regex needed `#"\x1B..."#`. | Auto-retry once on pre-sampling crash/abort; strip ANSI with `#"\x1B\[[0-9;?]*[A-Za-z]"#`; prefer persistent `gRPCServerCLI` with crash recovery. |
| **8** | **Draw Things HTTP API discovery returned 0 bytes** | Trusted web summaries claiming full AUTOMATIC1111 `/sdapi/v1/sd-models` and `/loras` endpoints. | Draw Things HTTP API only reliably serves active UI state on `GET /`; actual catalogs live in `custom.json`, `custom_lora.json`, and `custom_controlnet.json`. | Scan local models directory + JSON sidecars directly via `LocalModelCatalog.scan` with zero reliance on the closed-source Draw Things app. |

### B. Model Behavior & Editing Workflow Missteps

| # | Symptom Observed | False Assumption / Trap | Actual Root Cause (Verified) | Permanent Fix & Guard |
|---|---|---|---|---|
| **9** | **Qwen 2.1 rendered a solid flat gray square over the helmet (`img00093`)** | Built `renderMaskedInteriorClearedPNG` gray-box clearing hack after it coincidentally worked on a huge dark-space "Giant Duck" test. | Qwen 2.1 **never sees the mask**. Painting a gray rectangle onto `<image1>` + bare noun prompt told Qwen to faithfully preserve a gray square. | **Deleted `renderMaskedInteriorClearedPNG`.** `Lock Outside` always sends the **clean unmodified image** + protective mask + action-verb edit command (`outsideMAE = 0.0000` verified on real helmet test). |
| **10** | **Krea 2 `Replace Area` rendered a zoomed-in green cheek/peephole (`img00092`)** | Exposed generic `"Replace Area"` + `"Fill Shaded Area"` for Krea 2 as if it were Flux Fill / SDXL Inpaint. | Krea 2 is T2I-only with no mask channel; at `strength = 1.0`, Repaint denoises a full-1024×1024 helmet and crops out the 220×220 mask window. | Show explicit orange capability banner in Edit Studio when a T2I-only model is active with 1-click **"Switch to Qwen 2.1"**. |
| **11** | **Krea 2 Pose Stick-Figure had zero effect (`0.00` pixel diff)** | Assumed passing an OpenPose skeleton via `--image` guides pose in Krea 2. | Base Krea 2 has no Pose ControlNet in Draw Things, and `strength = 1.0` adds 100% noise, erasing `--image`. | Use Pose-to-Text prompt compilation for Krea 2, or 2-stage handoff (Qwen 2.1 / ControlNet → Krea 2 Canvas at `strength 0.55–0.75`). |
| **12** | **Qwen 2.1 Turbo cloned Image 1 whenever `strength < 1.0`** | Treated Qwen 2.1 like classic img2img (lowering `strength` to `0.8` to preserve identity). | At `steps = 8, shift = 6.5`, `strength = 0.8` skips half the Rectified Flow schedule (only 4 late steps) and decodes Image 1 straight back out. | Auto-set `strength = 1.0` for Qwen 2.1 edits and warn with 1-click fix if lowered. |
| **13** | **Chaining Qwen 2.1 → Qwen 2.1 locked output to original (`BubbleGun` `img00029 → img00033`)** | Suspected reference routing bug. | **Self-Seed Fixed-Point Collapse:** feeding a Qwen 2.1 output back into Qwen 2.1 at identical resolution and identical locked seed collapses back to the input latent. | Track `sourceModelFile` + `sourceSeed` on `ReferenceImageRef`; warn and auto-bump seed `+1` on same-model/same-seed collision. |
| **14** | **Leftover hidden reference (`img00034`) & wrong `Img 1` vs `Img 2` order sabotaged edits** | Hid Reference Tray in Edit Studio while still merging `recipe.referenceImages`; didn't expose `--image` order. | Stale Canvas refs were secretly appended on every edit; `Img 1` anchors as Base Canvas when aspect matches. | **Zero hidden state:** Edit Studio builds its payload exclusively from visible Edit Source + explicit Edit Donor refs, displayed in an always-visible `Sending:` strip with `Img 1` / `Img 2` badges. |
| **14b** | **Wide `Lock Outside` mask sliced spaceship hull in half along mask border (`Spaceship Designs` `img00072 → img00073`)** | Let `MaskCropStitcher` intercept **all** Qwen 2.1 masked requests—even wide/full-frame masks where `isZoomCropped == false`—stripping `grpcReq.mask`, running Qwen 100% unmasked full-frame, and pasting the masked rectangle back with a 1.5 px blur. | Without Draw Things' per-step latent clamping (`x = qSample .* negMask + x .* mask`), an unmasked full-frame Qwen 2.1 edit like *"Reduce the size of the gas giant"* zoomed the camera out and shifted the entire spaceship downward ~150 px; cutting the 79%×46% rectangle out of the shifted output guillotined the hull across the mask border. | `DrawThingsGRPCBackend.prepareCropAndStitchPlanIfApplicable` now returns a plan **only when `plan.isZoomCropped == true`** (small focused masks where zoomed crop is active). Wide, multi-region spanning, and inverted masks automatically route through Draw Things' **native per-step latent mask (`grpcReq.mask` + `preserveOriginalAfterInpaint = true`)**, keeping subjects seamlessly aligned across the mask boundary (`outsideMAE = 0.0000`, `insideMAE = 50.80`). Edit Studio's `SENDING:` chip calls `MaskCropStitcher.willZoomCrop` so it honestly displays `Zoom Crop & Stitch` vs `Native Per-Step Mask`. |

### C. Reproducibility, Metadata & Native macOS UI Missteps

| # | Misstep | Root Cause | Permanent Best Practice |
|---|---|---|---|
| **15** | **Seeds corrupted (`18,446,744,072,887,539,449`) or lost on paste** | SwiftUI `Text("Seed \(uint32)")` sign-extended `UInt32 > Int32.max` via `LocalizedStringKey`; numeric `TextField` broke `⌘V`. | Always pre-resolve concrete non-zero `UInt32` before dispatch (`SeedGenerator.resolve`); format with `String(seed)`; use string-backed seed field + `SeedGenerator.parseSeed` that auto-locks on paste. |
| **16** | **Prompt corruption & global `⌘A/C/V/X/Z` hijacking** | `PromptNSTextView.performKeyEquivalent` ran without checking `window?.firstResponder === self`; `Coordinator.parent` went stale across project/region switches; smart quotes mutated prompts. | Guard `window.firstResponder === self`; refresh `coordinator.parent = self` in `updateNSView`; disable smart quotes/dashes; always dispatch prompts via UTF-8 `--prompt-file` or gRPC string (never shell-escaped args). |
| **17** | **Unclickable / unmovable markup shapes & shifted overlays** | SwiftUI nested `DragGesture` + `.contentShape` before `.offset()` + mismatched aspect-fit coordinate frames. | Use native AppKit `MarkupCanvasNSView` (`isFlipped = true`) with shared `EditMarkupRenderer.aspectFitRect` math; verify with synthetic `NSEvent` mouse tests. |
| **18** | **Local `mlx-vlm` hangs on image interrogation** | `mlx-vlm 0.5.0` + `mlx 0.32` kills the generation thread; missing offline flag stalls on HuggingFace hub lookups. | Use `mlx-vlm 0.7.x` or newer (e.g. via `uv tool install mlx-vlm` or a dedicated venv) and set `HF_HUB_OFFLINE=1` for cached models. |

---

## 6. Pre-Flight Checklist: Adding a New Model or Feature

Use this 5-phase checklist as a gate before writing code or shipping a release.

### Phase 1 — Upstream Source Verification (Zero Guessing)
- [ ] Checked `ModelZoo.swift` and `custom.json` for exact `version`, `modifier`, auxiliary checkpoints, and default parameters.
- [ ] Traced `LocalImageGenerator.swift` tokenization, `encodeImageCond`, `textImages`, and `generateImageWithMask` for this exact `version` + `modifier`.
- [ ] Classified the model into **Archetype A, B, C, or D** (Section 2).
- [ ] Verified latent channel count and preview RGB projection matrix in `ImageConverter.swift` → updated `DrawThingsTensorCodec.swift` if needed.
- [ ] Verified whether `alternativeDecoderVersion == .transparent` applies.

### Phase 2 — Explicit Capability & Profile Registration
- [ ] Added a verified `recommendedProfile(for:availableLoRAs:)` entry in `Sources/StudioCore/ModelCatalog.swift` (sampler, steps, CFG, `guidanceEmbed`, `speedUpWithGuidanceEmbed`, `shift`, `resolutionDependentShift`, `strength`, compatible LoRAs only).
- [ ] Represented model capabilities explicitly on `ModelDescriptor` (never scatter `file.contains("...")` heuristics across UI views as more models are added):
  - `supportsReferenceEditing` (Archetype B)
  - `supportsNativeInpaintingMask` (Archetype C — `modifier == .inpainting`)
  - `supportsMoodboard` / `supportsControlNet`
  - `requiresFullStrengthForEdits`
- [ ] Verified `DrawThingsFlatBufferConfig.swift` and `GenerationRecipe.toDrawThingsConfigJSON()` map every new parameter accurately (integer enum codes, `preserveOriginalAfterInpaint` gated on `hasMask`).

### Phase 3 — Wire & Tensor Invariant Check
- [ ] Canvas (`grpcReq.image`) encoded as **3-channel RGB** (`preserveAlpha: false`).
- [ ] Moodboard (`shuffle`) encoded with `cropToFit: false` (and `preserveAlpha` only if the model uses alpha on references).
- [ ] Mask (`grpcReq.mask`) encoded as 2D `.NC(H, W)` `UInt8` with `0` (retain) and `2 | keepBits` (inpaint).
- [ ] `MetadataOverride` includes `custom.json`, `custom_lora.json`, and `custom_controlnet.json`.
- [ ] Pre-resolved concrete non-zero `UInt32` seed frozen into immutable `GenerationRecipe` before dispatch.

### Phase 4 — Honest UX & Zero Hidden State
- [ ] UI mode labels, visual overlays (red outline vs purple mask), and prompt examples literally match what bytes are sent and how the active model interprets them.
- [ ] Unsupported model + workflow combinations display a clear plain-English banner with a 1-click fix (never silently no-op or produce garbage).
- [ ] The `Sending:` strip (or equivalent payload preview) displays **100%** of images, roles, masks, and ControlNets actually dispatched—no hidden carried-over state.
- [ ] Self-seed collision guard and strength guard cover the new model if it supports iterative editing.

### Phase 5 — Empirical Matrix Proof (Before Declaring Done)
- [ ] **Unit & Wire Tests:** Round-trip tests for FlatBuffer config, tensor headers/channels, mask bit-packing, and preview decoding pass (`swift test`).
- [ ] **Full Model × Feature Live Matrix:** Every new feature is tested live on real Metal GPU against **every applicable model archetype**—never test on Model A and assume Model B behaves identically.
- [ ] **Real-Image Stress Test (Anti-"Giant Duck" Rule):** Test edits on a real, detailed image with a **small, non-trivial region** (e.g., ~20% box over a cluttered subject, non-square aspect ratio, and chained multi-pass edit)—not just synthetic solid colors or dark outer space.
- [ ] **Quantitative + Visual Verification:**
  - Verify `outsideMAE < 1.0` for masked preservation (`preserveOriginalAfterInpaint = true`) and `insideMAE > 15.0` for real content change.
  - Verify `0.0000` pixel diff on same-seed deterministic T2I reproduction.
  - **Visually inspect every generated output PNG** before reporting success.
- [ ] **Permanent Regression Test:** Add a regression assertion in `Tests/AtelierTests/` covering any bug discovered during bring-up.

---

## 7. Quick Map of Key Files

### Atelier Codebase
- **Model Catalog & Profiles:** `Sources/StudioCore/ModelCatalog.swift`
- **Immutable Recipe, Enums & Seed Guard:** `Sources/StudioCore/GenerationRecipe.swift`
- **Edit Session & Mode Definitions:** `Sources/StudioCore/EditMarkupModels.swift`
- **gRPC Request Builder & Role Routing:** `Sources/StudioEngine/DrawThingsGRPCBackend.swift`
- **CCV Tensor, Mask & Preview Codecs:** `Sources/StudioEngine/DrawThingsTensorCodec.swift`
- **FlatBuffer Config Serialization:** `Sources/StudioEngine/DrawThingsFlatBufferConfig.swift`
- **Managed Local Server Lifecycle:** `Sources/StudioEngine/GRPCServerProcessManager.swift`
- **Markup & Mask Renderer:** `Sources/StudioExtensions/EditMarkupRenderer.swift`
- **Edit Studio Dispatch & Guards:** `Sources/StudioUI/StudioViewModel.swift` (`prepareEditRecipe`), `Sources/StudioUI/EditWorkspaceView.swift`
- **Empirical & Regression Test Suites:** `Tests/AtelierTests/GRPCMigrationTests.swift`, `Tests/AtelierTests/EditStudioTests.swift`, `Tests/AtelierTests/LiveIntegrationTests.swift`, `Tests/AtelierTests/TextEditingEmpiricalTests.swift`

### Upstream Ground Truth (`.engine-src/draw-things-community`)
- **Model Definitions & Versions:** `Libraries/ModelZoo/Sources/ModelZoo.swift`
- **Pipeline, Tokenization, Conditioning & Masking:** `Libraries/LocalImageGenerator/Sources/LocalImageGenerator.swift`
- **Latent Preview Projections & Mask Bit-Packing:** `Libraries/LocalImageGenerator/Sources/ImageConverter.swift`
- **Sampler Repaint Mask Loops:** `Libraries/SwiftDiffusion/Sources/Samplers/{DDIMSampler,EulerASampler,DPMPP2MSampler}.swift`
- **gRPC Server Implementation:** `Libraries/GRPC/Server/Sources/ImageGenerationServiceImpl.swift`
- **CLI Entry Point (Reference Only—`mask: nil`):** `Apps/DrawThingsCLI/DrawThingsCLI.swift`
