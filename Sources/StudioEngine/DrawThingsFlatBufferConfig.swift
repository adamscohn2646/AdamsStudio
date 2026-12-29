import DrawThingsWire
import FlatBuffers
import Foundation
import StudioCore

/// Serializes an Atelier `GenerationRecipe` into the exact FlatBuffer `GenerationConfiguration`
/// binary payload expected by `draw-things-community`'s `gRPCServerCLI` (`ImageGenerationRequest.configuration`).
public enum DrawThingsFlatBufferConfig {
    public static func encode(recipe: GenerationRecipe) -> Data {
        var fbb = FlatBufferBuilder(initialSize: 1024)

        let modelOffset = fbb.create(string: recipe.modelFile)

        let loraOffsets: [Offset] = recipe.loras.map { lora in
            let fileOffset = fbb.create(string: lora.file)
            let mode: zzz_DflatGen_LoRAMode
            switch lora.mode.lowercased() {
            case "base": mode = .base
            case "refiner": mode = .refiner
            default: mode = .all
            }
            return zzz_DflatGen_LoRA.createLoRA(
                &fbb,
                fileOffset: fileOffset,
                weight: Float32(lora.weight),
                mode: mode
            )
        }
        let lorasVector = fbb.createVector(ofOffsets: loraOffsets)

        let controlOffsets: [Offset] = recipe.controls.map { ctrl in
            let fileOffset = fbb.create(string: ctrl.file)
            let controlMode: zzz_DflatGen_ControlMode
            switch ctrl.controlMode.lowercased() {
            case "prompt": controlMode = .prompt
            case "control": controlMode = .control
            default: controlMode = .balanced
            }
            let inputOverride = mapControlInputType(ctrl.inputOverride)
            return zzz_DflatGen_Control.createControl(
                &fbb,
                fileOffset: fileOffset,
                weight: Float32(ctrl.weight),
                guidanceStart: Float32(ctrl.guidanceStart),
                guidanceEnd: Float32(ctrl.guidanceEnd),
                controlMode: controlMode,
                inputOverride: inputOverride
            )
        }
        let controlsVector = fbb.createVector(ofOffsets: controlOffsets)

        let samplerRaw = Int8(clamping: SamplerOption.drawThingsCode(for: recipe.sampler))
        let sampler = zzz_DflatGen_SamplerType(rawValue: samplerRaw) ?? .dpmpp2mays

        let seedModeRaw = Int8(clamping: SeedModeOption.drawThingsCode(for: recipe.seedMode))
        let seedMode = zzz_DflatGen_SeedMode(rawValue: seedModeRaw) ?? .scalealike

        // Width & height in Draw Things FlatBuffer are encoded in 64px units (`startWidth * 64`).
        let startWidth = UInt16(max(1, (recipe.width + 32) / 64))
        let startHeight = UInt16(max(1, (recipe.height + 32) / 64))

        // Only preserve original pixels when an actual inpaint mask is active.
        let preserveOriginal = recipe.hasMask ? recipe.preserveOriginalAfterInpaint : false

        let root = zzz_DflatGen_GenerationConfiguration.createGenerationConfiguration(
            &fbb,
            id: 0,
            startWidth: startWidth,
            startHeight: startHeight,
            seed: recipe.seed,
            steps: UInt32(max(1, recipe.steps)),
            guidanceScale: Float32(recipe.guidanceScale),
            strength: Float32(recipe.strength),
            modelOffset: modelOffset,
            sampler: sampler,
            batchCount: 1,
            batchSize: 1,
            seedMode: seedMode,
            clipSkip: UInt32(max(1, recipe.clipSkip)),
            controlsVectorOffset: controlsVector,
            lorasVectorOffset: lorasVector,
            maskBlur: recipe.hasMask ? Float32(recipe.maskBlur) : 0.0,
            maskBlurOutset: recipe.hasMask ? Int32(recipe.maskBlurOutset) : 0,
            shift: Float32(recipe.shift),
            preserveOriginalAfterInpaint: preserveOriginal,
            speedUpWithGuidanceEmbed: recipe.speedUpWithGuidanceEmbed,
            guidanceEmbed: Float32(recipe.guidanceEmbed),
            resolutionDependentShift: recipe.resolutionDependentShift
        )

        fbb.finish(offset: root)
        return fbb.data
    }

    public static func mapControlInputType(_ name: String) -> zzz_DflatGen_ControlInputType {
        switch name.lowercased() {
        case "custom": return .custom
        case "depth": return .depth
        case "canny": return .canny
        case "scribble": return .scribble
        case "pose": return .pose
        case "normalbae": return .normalbae
        case "color": return .color
        case "lineart": return .lineart
        case "softedge": return .softedge
        case "seg": return .seg
        case "inpaint": return .inpaint
        case "ip2p": return .ip2p
        case "shuffle": return .shuffle
        case "mlsd": return .mlsd
        case "tile": return .tile
        case "blur": return .blur
        case "lowquality": return .lowquality
        case "gray": return .gray
        default: return .unspecified
        }
    }
}
