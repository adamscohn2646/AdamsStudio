# Third-Party Licenses & Attributions

Adam's Studio is licensed under the GNU General Public License v3.0 (see [LICENSE](LICENSE)) and builds upon the following open-source projects:

## Upstream Diffusion Engine & Wire Schemas

- **draw-things-community** — https://github.com/drawthingsai/draw-things-community  
  - **License:** GNU General Public License v3.0 (GPL-3.0)  
  - **Usage:** Generated Swift gRPC and FlatBuffers wire schemas in `Sources/DrawThingsWire/` (`imageService.pb.swift`, `imageService.grpc.swift`, `config_generated.swift`), plus the standalone `gRPCServerCLI` and `draw-things-cli` binaries built via `scripts/sync-engine.sh`.

## Swift Package Dependencies

- **grpc-swift** — https://github.com/grpc/grpc-swift  
  - **License:** Apache License 2.0  
  - **Usage:** Local loopback gRPC client transport (`GRPC`, `SwiftNIO`).

- **swift-protobuf** — https://github.com/apple/swift-protobuf  
  - **License:** Apache License 2.0  
  - **Usage:** Protocol Buffer serialization for `DrawThingsWire`.

- **flatbuffers** — https://github.com/google/flatbuffers  
  - **License:** Apache License 2.0  
  - **Usage:** FlatBuffers serialization for `GenerationConfiguration` wire payloads.

## Optional Runtime Integrations (Not Bundled)

- **mlx-vlm** — https://github.com/Blaizzy/mlx-vlm  
  - **License:** MIT License  
  - **Usage:** Optional local Apple Silicon Vision-Language Model CLI (`mlx_vlm.generate`) for Image Interrogation, Spec Verification, Layout Polish, and Craft Design Elements analysis.
