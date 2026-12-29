import CoreGraphics
import Foundation
import ImageIO
import StudioCore
import UniformTypeIdentifiers

public struct PoseBone: Equatable, Sendable {
    public let from: PoseJointKind
    public let to: PoseJointKind
    public let r: CGFloat
    public let g: CGFloat
    public let b: CGFloat

    public init(from: PoseJointKind, to: PoseJointKind, r: CGFloat, g: CGFloat, b: CGFloat) {
        self.from = from
        self.to = to
        self.r = r
        self.g = g
        self.b = b
    }
}

public enum PoseRenderStyle: String, CaseIterable, Identifiable, Sendable {
    case openPoseSkeleton = "OpenPose Skeleton"
    case mannequinSilhouette = "Mannequin Guide"

    public var id: String { rawValue }
}

public struct PosePreset: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let document: PoseDocument

    public init(id: String, name: String, document: PoseDocument) {
        self.id = id
        self.name = name
        self.document = document
    }
}

/// Interactive pose presets, OpenPose/Mannequin PNG renderer (for Moodboard/Reference/ControlNet),
/// and geometric pose-to-prompt compiler.
public enum PoseEngine {
    public static let bones: [PoseBone] = [
        // Head & Neck
        PoseBone(from: .nose, to: .neck, r: 0.95, g: 0.25, b: 0.35),
        PoseBone(from: .nose, to: .rightEye, r: 0.90, g: 0.20, b: 0.85),
        PoseBone(from: .nose, to: .leftEye, r: 0.65, g: 0.25, b: 0.95),
        // Shoulders & Spine
        PoseBone(from: .neck, to: .rightShoulder, r: 1.00, g: 0.40, b: 0.10),
        PoseBone(from: .neck, to: .leftShoulder, r: 1.00, g: 0.72, b: 0.10),
        PoseBone(from: .neck, to: .midHip, r: 0.95, g: 0.90, b: 0.20),
        // Right Arm
        PoseBone(from: .rightShoulder, to: .rightElbow, r: 0.95, g: 0.52, b: 0.10),
        PoseBone(from: .rightElbow, to: .rightWrist, r: 1.00, g: 0.80, b: 0.15),
        // Left Arm
        PoseBone(from: .leftShoulder, to: .leftElbow, r: 0.45, g: 0.92, b: 0.20),
        PoseBone(from: .leftElbow, to: .leftWrist, r: 0.15, g: 0.88, b: 0.55),
        // Pelvis & Right Leg
        PoseBone(from: .midHip, to: .rightHip, r: 0.15, g: 0.78, b: 0.90),
        PoseBone(from: .rightHip, to: .rightKnee, r: 0.15, g: 0.60, b: 0.95),
        PoseBone(from: .rightKnee, to: .rightAnkle, r: 0.20, g: 0.35, b: 0.95),
        // Pelvis & Left Leg
        PoseBone(from: .midHip, to: .leftHip, r: 0.45, g: 0.35, b: 0.98),
        PoseBone(from: .leftHip, to: .leftKnee, r: 0.68, g: 0.30, b: 0.95),
        PoseBone(from: .leftKnee, to: .leftAnkle, r: 0.90, g: 0.28, b: 0.78)
    ]

    public static let presets: [PosePreset] = [
        PosePreset(
            id: "standing-heroic",
            name: "Standing Heroic",
            document: PoseDocument(
                name: "Standing Heroic",
                joints: PoseDocument.standingHeroicJoints(),
                cameraAngle: "low-angle three-quarter view",
                gazeDirection: "looking forward with steady intensity",
                framing: "full-body shot"
            )
        ),
        PosePreset(
            id: "seated-gunner-action",
            name: "Seated Action (Cockpit / Gunner)",
            document: PoseDocument(
                name: "Seated Action (Cockpit / Gunner)",
                joints: [
                    PoseJoint(kind: .nose, x: 0.55, y: 0.22),
                    PoseJoint(kind: .rightEye, x: 0.53, y: 0.205),
                    PoseJoint(kind: .leftEye, x: 0.565, y: 0.21),
                    PoseJoint(kind: .neck, x: 0.49, y: 0.29),
                    PoseJoint(kind: .rightShoulder, x: 0.40, y: 0.33),
                    PoseJoint(kind: .rightElbow, x: 0.31, y: 0.44),
                    PoseJoint(kind: .rightWrist, x: 0.41, y: 0.49),
                    PoseJoint(kind: .leftShoulder, x: 0.57, y: 0.31),
                    PoseJoint(kind: .leftElbow, x: 0.66, y: 0.42),
                    PoseJoint(kind: .leftWrist, x: 0.56, y: 0.48),
                    PoseJoint(kind: .midHip, x: 0.47, y: 0.56),
                    PoseJoint(kind: .rightHip, x: 0.42, y: 0.57),
                    PoseJoint(kind: .rightKnee, x: 0.33, y: 0.47),
                    PoseJoint(kind: .rightAnkle, x: 0.28, y: 0.68),
                    PoseJoint(kind: .leftHip, x: 0.53, y: 0.57),
                    PoseJoint(kind: .leftKnee, x: 0.65, y: 0.72),
                    PoseJoint(kind: .leftAnkle, x: 0.76, y: 0.87)
                ],
                cameraAngle: "dynamic side-three-quarter angle",
                gazeDirection: "neck turned sharply looking up and over her shoulder",
                framing: "full-body seated action shot"
            )
        ),
        PosePreset(
            id: "over-shoulder-look",
            name: "Looking Over Shoulder",
            document: PoseDocument(
                name: "Looking Over Shoulder",
                joints: [
                    PoseJoint(kind: .nose, x: 0.44, y: 0.17),
                    PoseJoint(kind: .rightEye, x: 0.425, y: 0.155),
                    PoseJoint(kind: .leftEye, x: 0.46, y: 0.16),
                    PoseJoint(kind: .neck, x: 0.51, y: 0.24),
                    PoseJoint(kind: .rightShoulder, x: 0.41, y: 0.27),
                    PoseJoint(kind: .rightElbow, x: 0.36, y: 0.43),
                    PoseJoint(kind: .rightWrist, x: 0.39, y: 0.57),
                    PoseJoint(kind: .leftShoulder, x: 0.61, y: 0.26),
                    PoseJoint(kind: .leftElbow, x: 0.68, y: 0.41),
                    PoseJoint(kind: .leftWrist, x: 0.63, y: 0.55),
                    PoseJoint(kind: .midHip, x: 0.52, y: 0.53),
                    PoseJoint(kind: .rightHip, x: 0.46, y: 0.54),
                    PoseJoint(kind: .rightKnee, x: 0.44, y: 0.73),
                    PoseJoint(kind: .rightAnkle, x: 0.43, y: 0.91),
                    PoseJoint(kind: .leftHip, x: 0.58, y: 0.54),
                    PoseJoint(kind: .leftKnee, x: 0.60, y: 0.74),
                    PoseJoint(kind: .leftAnkle, x: 0.62, y: 0.91)
                ],
                cameraAngle: "rear three-quarter view",
                gazeDirection: "head turned sharply looking back over the right shoulder",
                framing: "medium-full shot"
            )
        ),
        PosePreset(
            id: "dynamic-sprint",
            name: "Dynamic Action / Forward Lean",
            document: PoseDocument(
                name: "Dynamic Action / Forward Lean",
                joints: [
                    PoseJoint(kind: .nose, x: 0.62, y: 0.18),
                    PoseJoint(kind: .rightEye, x: 0.60, y: 0.165),
                    PoseJoint(kind: .leftEye, x: 0.635, y: 0.17),
                    PoseJoint(kind: .neck, x: 0.57, y: 0.25),
                    PoseJoint(kind: .rightShoulder, x: 0.49, y: 0.28),
                    PoseJoint(kind: .rightElbow, x: 0.37, y: 0.36),
                    PoseJoint(kind: .rightWrist, x: 0.28, y: 0.31),
                    PoseJoint(kind: .leftShoulder, x: 0.63, y: 0.29),
                    PoseJoint(kind: .leftElbow, x: 0.72, y: 0.39),
                    PoseJoint(kind: .leftWrist, x: 0.79, y: 0.31),
                    PoseJoint(kind: .midHip, x: 0.47, y: 0.52),
                    PoseJoint(kind: .rightHip, x: 0.43, y: 0.53),
                    PoseJoint(kind: .rightKnee, x: 0.32, y: 0.69),
                    PoseJoint(kind: .rightAnkle, x: 0.19, y: 0.82),
                    PoseJoint(kind: .leftHip, x: 0.52, y: 0.53),
                    PoseJoint(kind: .leftKnee, x: 0.65, y: 0.66),
                    PoseJoint(kind: .leftAnkle, x: 0.62, y: 0.87)
                ],
                cameraAngle: "low-angle tracking shot",
                gazeDirection: "focused forward along the direction of momentum",
                framing: "wide action shot"
            )
        )
    ]

    /// Compiles geometric joint positions & limb angles into natural-language anatomical pose instructions
    /// so text-driven DiT models (like Krea 2) follow exact pose structure.
    public static func compilePoseDescription(from pose: PoseDocument) -> String {
        var clauses: [String] = []
        if !pose.framing.isEmpty || !pose.cameraAngle.isEmpty {
            clauses.append("\(pose.framing), \(pose.cameraAngle)")
        }

        // Torso lean
        if let neck = pose.point(for: .neck), let hip = pose.point(for: .midHip) {
            let dx = neck.x - hip.x
            if abs(dx) > 0.06 {
                clauses.append(dx > 0 ? "torso leaning dynamically to the right" : "torso leaning dynamically to the left")
            } else {
                clauses.append("upright balanced torso")
            }
        }

        // Head turn / gaze
        if !pose.gazeDirection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            clauses.append(pose.gazeDirection.trimmingCharacters(in: .whitespacesAndNewlines))
        } else if let nose = pose.point(for: .nose), let neck = pose.point(for: .neck) {
            let dx = nose.x - neck.x
            if abs(dx) > 0.04 {
                clauses.append(dx > 0 ? "head turned to the right" : "head turned to the left")
            }
        }

        // Right arm angle & height
        if let s = pose.point(for: .rightShoulder),
           let e = pose.point(for: .rightElbow),
           let w = pose.point(for: .rightWrist) {
            let bend = interiorAngleDegrees(a: s, b: e, c: w)
            if w.y < s.y - 0.05 {
                clauses.append("right arm raised above shoulder height")
            } else if bend < 105 {
                clauses.append("right arm sharply bent at the elbow with hand pulled inward")
            } else if bend > 155 {
                clauses.append("right arm extended nearly straight")
            } else {
                clauses.append("right arm actively bent at the elbow")
            }
        }

        // Left arm angle & height
        if let s = pose.point(for: .leftShoulder),
           let e = pose.point(for: .leftElbow),
           let w = pose.point(for: .leftWrist) {
            let bend = interiorAngleDegrees(a: s, b: e, c: w)
            if w.y < s.y - 0.05 {
                clauses.append("left arm raised high")
            } else if bend < 105 {
                clauses.append("left arm tightly flexed at the elbow")
            } else if bend > 155 {
                clauses.append("left arm extended outward")
            } else {
                clauses.append("left arm angled forward at the elbow")
            }
        }

        // Legs (asymmetry / flexion / extension)
        if let rh = pose.point(for: .rightHip), let rk = pose.point(for: .rightKnee), let ra = pose.point(for: .rightAnkle),
           let lh = pose.point(for: .leftHip), let lk = pose.point(for: .leftKnee), let la = pose.point(for: .leftAnkle) {
            let rightBend = interiorAngleDegrees(a: rh, b: rk, c: ra)
            let leftBend = interiorAngleDegrees(a: lh, b: lk, c: la)
            if abs(rightBend - leftBend) > 35 {
                let bentLeg = rightBend < leftBend ? "right" : "left"
                let straightLeg = rightBend < leftBend ? "left" : "right"
                let kneeHigh = (rightBend < leftBend ? rk.y < rh.y : lk.y < lh.y)
                if kneeHigh {
                    clauses.append("\(bentLeg) leg sharply bent with knee drawn high toward the chest while the \(straightLeg) leg is extended")
                } else {
                    clauses.append("asymmetric stance with \(bentLeg) knee deeply bent and \(straightLeg) leg extended")
                }
            } else if rightBend < 120 && leftBend < 120 {
                clauses.append("both knees bent in a crouched or seated posture")
            } else {
                let stanceWidth = abs(ra.x - la.x)
                clauses.append(stanceWidth > 0.28 ? "wide grounded action stance" : "planted standing stance")
            }
        }

        let sentence = clauses.joined(separator: ", ")
        return sentence.isEmpty ? "" : sentence.prefix(1).uppercased() + sentence.dropFirst() + "."
    }

    /// Renders a high-contrast PNG pose guide (OpenPose skeleton or mannequin) ready to attach as a Moodboard/Reference image.
    public static func renderPosePNG(
        pose: PoseDocument,
        width: Int = 1024,
        height: Int = 1024,
        style: PoseRenderStyle = .openPoseSkeleton
    ) -> Data? {
        guard width > 0, height > 0 else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let w = CGFloat(width)
        let h = CGFloat(height)
        // Flip to top-left origin matching normalized PoseJoint coordinates
        ctx.translateBy(x: 0, y: h)
        ctx.scaleBy(x: 1, y: -1)

        // Background
        if style == .openPoseSkeleton {
            ctx.setFillColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
        } else {
            ctx.setFillColor(red: 0.10, green: 0.11, blue: 0.13, alpha: 1.0)
        }
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        let scale = min(w, h)
        let lineWidth = style == .openPoseSkeleton ? scale * 0.014 : scale * 0.042
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        // Draw torso polygon for mannequin mode
        if style == .mannequinSilhouette,
           let rs = pose.point(for: .rightShoulder),
           let ls = pose.point(for: .leftShoulder),
           let lh = pose.point(for: .leftHip),
           let rh = pose.point(for: .rightHip) {
            ctx.setFillColor(red: 0.78, green: 0.80, blue: 0.84, alpha: 0.92)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: rs.x * w, y: rs.y * h))
            ctx.addLine(to: CGPoint(x: ls.x * w, y: ls.y * h))
            ctx.addLine(to: CGPoint(x: lh.x * w, y: lh.y * h))
            ctx.addLine(to: CGPoint(x: rh.x * w, y: rh.y * h))
            ctx.closePath()
            ctx.fillPath()
        }

        // Draw bones
        for bone in bones {
            guard let a = pose.point(for: bone.from), let b = pose.point(for: bone.to) else { continue }
            if style == .openPoseSkeleton {
                ctx.setStrokeColor(red: bone.r, green: bone.g, blue: bone.b, alpha: 0.95)
            } else {
                ctx.setStrokeColor(red: 0.82, green: 0.84, blue: 0.88, alpha: 0.95)
            }
            ctx.setLineWidth(lineWidth)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: a.x * w, y: a.y * h))
            ctx.addLine(to: CGPoint(x: b.x * w, y: b.y * h))
            ctx.strokePath()
        }

        // Head circle in mannequin mode
        if style == .mannequinSilhouette, let nose = pose.point(for: .nose) {
            let r = scale * 0.055
            ctx.setFillColor(red: 0.90, green: 0.92, blue: 0.95, alpha: 1.0)
            ctx.fillEllipse(in: CGRect(x: nose.x * w - r, y: nose.y * h - r, width: r * 2, height: r * 2))
        }

        // Draw joint dots
        let dotR = scale * 0.012
        for joint in pose.joints {
            ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.95)
            ctx.fillEllipse(in: CGRect(x: joint.x * w - dotR, y: joint.y * h - dotR, width: dotR * 2, height: dotR * 2))
        }

        guard let cgImage = ctx.makeImage() else { return nil }
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutableData, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutableData as Data
    }

    public static func interiorAngleDegrees(
        a: (x: Double, y: Double),
        b: (x: Double, y: Double),
        c: (x: Double, y: Double)
    ) -> Double {
        let v1x = a.x - b.x
        let v1y = a.y - b.y
        let v2x = c.x - b.x
        let v2y = c.y - b.y
        let m1 = hypot(v1x, v1y)
        let m2 = hypot(v2x, v2y)
        guard m1 > 1e-6, m2 > 1e-6 else { return 180.0 }
        let dot = max(-1.0, min(1.0, (v1x * v2x + v1y * v2y) / (m1 * m2)))
        return acos(dot) * 180.0 / .pi
    }
}

public struct PoseControlExtension: StudioExtension {
    public let metadata = StudioExtensionMetadata(
        id: "pose-studio",
        name: "Pose Studio",
        systemImage: "figure.walk.motion",
        summary: "Articulated 2D skeleton pose editor with presets, OpenPose/mannequin reference export, and geometric pose-to-prompt compilation."
    )

    public init() {}
}
