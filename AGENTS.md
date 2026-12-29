---
description: Mandatory engineering rules for Atelier image generation models, engine codecs, and editing workflows.
---

# Atelier Engineering Rules (Image Generation & Model Integration)

Before adding a new diffusion model, LoRA, ControlNet, editing mode, tensor/mask codec, or backend feature in this repository, you **MUST** read and follow:

- **`docs/IMAGE_GENERATION_BEST_PRACTICES.md`**

## Non-Negotiable Rules

1. **Source-First Model Profiling (Zero Guessing):** Never rely on blog posts, ComfyUI/A1111 folklore, or generic diffusion assumptions. Always verify `ModelVersion`, `ModelModifier`, prompt templates, `encodeImageCond`, mask handling, and latent preview matrices directly in `.engine-src/draw-things-community` (`ModelZoo.swift`, `LocalImageGenerator.swift`, `ImageConverter.swift`, `Samplers/*.swift`) before writing code or designing UI.
2. **Never Conflate Model Archetypes:**
   - **T2I-only models** (e.g., Krea 2) cannot see Moodboard images, red boxes, edit verbs, or mask channels—never silently pretend they support instruction editing or erase-and-fill inpainting.
   - **VLM / Kontext editors** (e.g., Qwen Image 2.1) see images via VLM + VAE reference latents, **never** see a mask channel inside the network, require action-verb edit commands, and require `strength = 1.0`.
   - **True mask-channel inpainters** (`modifier == .inpainting`, e.g., Flux.1 Fill, SDXL Inpaint) are the only models that support classic erase-and-fill `"Replace Area"` semantics.
3. **Never Paint Gray/Neutral Boxes onto VLM/Kontext Inputs:** In `Lock Outside` mode, always send the **clean unmodified source image** + protective mask. Painting flat boxes onto `<image1>` causes Qwen 2.1 to faithfully render flat boxes.
4. **Hard Wire & Tensor Invariants (`DrawThingsGRPCBackend` / `DrawThingsTensorCodec`):**
   - Canvas (`grpcReq.image`) **MUST always** be 3-channel `[1, H, W, 3]` RGB (`preserveAlpha: false`), even for transparent-capable models like Qwen 2.1 (sending 4-ch `[A, R, G, B]` causes `LocalImageGenerator.imageWithMask` to shift Alpha into Red, turning the unmasked image neon red).
   - Masks (`grpcReq.mask`) **MUST** be 2D `.NC(H, W)` `UInt8` bit-packed (`0` = retain, `2 | (keepBits & 0xf8)` = inpaint)—**never** raw `255` (`255 & 7 == 7`) or class `1` (ignored on transparent decoders).
   - **Never** send `preserveOriginalAfterInpaint = true` when `hasMask == false` (overwrites 100% of unmasked outputs with the input image).
   - Always send concrete pre-resolved non-zero `UInt32` seeds, bump seed on same-model/same-seed iterative chaining (prevents fixed-point collapse), and pass `MetadataOverride` (`custom.json`, `custom_lora.json`, `custom_controlnet.json`).
5. **Honest UX & Zero Hidden State:** Visual overlays and mode labels must literally match dispatched bytes. Edit Studio must never silently carry over hidden Canvas references; every dispatched image, role, and mask must appear in the visible `Sending:` strip.
6. **Empirical Model × Feature Proof Before Declaring Done:** Never test a feature on Model A and ship it on Model B, and never generalize from a single forgiving test (e.g., a giant mask over dark space). Verify every change on **real, detailed images** across **every applicable model archetype** with both pixel metrics (`outsideMAE < 1.0`, `insideMAE > 15.0`) and visual inspection of the generated PNGs, and lock fixes with permanent regression tests in `Tests/AtelierTests/`.
