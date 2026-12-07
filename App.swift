import SwiftUI
import UIKit
import SceneKit
import ARKit
import Vision

@main
struct SpatialARApp: App {
    var body: some Scene {
        WindowGroup {
            MainARView().ignoresSafeArea()
        }
    }
}

enum ViewMode: String {
    case ar = "AR View"
    case pass = "Passthrough"
    case vr = "Pure VR"
}

struct MainARView: View {
    @StateObject private var mgr = SpatialManager()
    var body: some View {
        ZStack(alignment: .top) {
            if mgr.mode == .ar {
                EyeView(mgr: mgr, offset: 0, showCam: true).ignoresSafeArea()
            } else {
                HStack(spacing: 0) {
                    EyeView(mgr: mgr, offset: -0.0315, showCam: mgr.mode == .pass)
                    EyeView(mgr: mgr, offset: 0.0315, showCam: mgr.mode == .pass)
                }.ignoresSafeArea()
            }
            Text(mgr.status)
                .font(.caption.bold())
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial)
                .clipShape(Capsule())
                .padding(.top, 16)
        }
        .onAppear { mgr.start() }
    }
}

final class SpatialManager: NSObject, ObservableObject, ARSessionDelegate, @unchecked Sendable {
    @Published var mode: ViewMode = .pass
    @Published var showBody = true
    @Published var status = "Pinch index + thumb to click floating menu"
    let session = ARSession()
    let scene = SCNScene()
    private var bodies: [UUID: [String: SCNNode]] = [:]
    private let menu = SCNNode()
    private var btns: [String: SCNNode] = [:]
    private let cursor = SCNNode()
    private let lock = NSLock()
    private var busy = false
    private var pinching = false

    override init() {
        super.init()
        session.delegate = self
        scene.rootNode.addChildNode(menu)
        let bg = SCNPlane(width: 0.68, height: 0.16)
        bg.cornerRadius = 0.035
        bg.firstMaterial?.diffuse.contents = UIColor(white: 0.12, alpha: 0.75)
        bg.firstMaterial?.isDoubleSided = true
        menu.addChildNode(SCNNode(geometry: bg))

        let items: [(String, String, Float)] = [
            ("ar", "AR View", -0.24),
            ("pass", "Passthrough", -0.08),
            ("vr", "Pure VR", 0.08),
            ("body", "Toggle Armor", 0.24)
        ]
        for (id, title, x) in items {
            let p = SCNPlane(width: 0.145, height: 0.085)
            p.cornerRadius = 0.02
            p.firstMaterial?.diffuse.contents = Self.tex(title, false)
            let n = SCNNode(geometry: p)
            n.name = id
            n.position = SCNVector3(x, 0, 0.006)
            menu.addChildNode(n)
            btns[id] = n
        }

        let s = SCNSphere(radius: 0.012)
        s.firstMaterial?.diffuse.contents = UIColor.cyan
        cursor.geometry = s
        cursor.isHidden = true
        scene.rootNode.addChildNode(cursor)
    }

    func start() {
        guard ARBodyTrackingConfiguration.isSupported else {
            status = "Body tracking unsupported"
            return
        }
        let c = ARBodyTrackingConfiguration()
        c.automaticSkeletonScaleEstimationEnabled = true
        if ARBodyTrackingConfiguration.supportsFrameSemantics(.personSegmentationWithDepth) {
            c.frameSemantics.insert(.personSegmentationWithDepth)
        }
        session.run(c)
    }

    private static func tex(_ t: String, _ on: Bool) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 300, height: 170)).image { _ in
            (on ? UIColor.systemCyan : UIColor(white: 1, alpha: 0.25)).setFill()
            UIBezierPath(roundedRect: CGRect(x: 8, y: 8, width: 284, height: 154), cornerRadius: 34).fill()
            let p = NSMutableParagraphStyle()
            p.alignment = .center
            t.draw(
                in: CGRect(x: 10, y: 63, width: 280, height: 48),
                withAttributes: [
                    .font: UIFont.systemFont(ofSize: 32, weight: .bold),
                    .foregroundColor: on ? UIColor.black : UIColor.white,
                    .paragraphStyle: p
                ]
            )
        }
    }

    func session(_ s: ARSession, didUpdate f: ARFrame) {
        let cam = f.camera.transform
        var handData: (Float, Float, Bool)? = nil
        lock.lock()
        let canRun = !busy
        if canRun { busy = true }
        lock.unlock()

        if canRun {
            let req = VNDetectHumanHandPoseRequest()
            req.maximumHandCount = 1
            let handler = VNImageRequestHandler(cvPixelBuffer: f.capturedImage, orientation: .right, options: [:])
            if (try? handler.perform([req])) != nil,
               let obs = req.results?.first,
               let i = try? obs.recognizedPoint(.indexTip),
               let th = try? obs.recognizedPoint(.thumbTip),
               i.confidence > 0.6,
               th.confidence > 0.6 {
                let dx = i.location.x - th.location.x
                let dy = i.location.y - th.location.y
                let isPinch = hypot(dx, dy) ((hx - 0.5) * 0.85, (hy - 0.5) * 0.50, -0.635, 1)
                self.cursor.isHidden = false
                self.cursor.simdTransform = simd_mul(cam, lp)
                self.cursor.geometry?.firstMaterial?.diffuse.contents = p ? UIColor.green : UIColor.cyan

                var hitID: String?
                for (id, b) in self.btns {
                    let bx = self.cursor.worldPosition.x - b.worldPosition.x
                    let by = self.cursor.worldPosition.y - b.worldPosition.y
                    let hit = hypot(bx, by) < 0.075
                    if hit { hitID = id }
                    let lbl = id == "body"
                        ? (self.showBody ? "Armor: ON" : "Armor: OFF")
                        : (id == "ar" ? "AR View" : id == "pass" ? "Passthrough" : "Pure VR")
                    (b.geometry as? SCNPlane)?.firstMaterial?.diffuse.contents = Self.tex(lbl, hit)
                }

                if p && !self.pinching, let cid = hitID {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    if cid == "ar" {
                        self.mode = .ar
                        self.status = "Mode: Normal AR"
                    } else if cid == "pass" {
                        self.mode = .pass
                        self.status = "Mode: Stereo Passthrough"
                    } else if cid == "vr" {
                        self.mode = .vr
                        self.status = "Mode: Pure VR"
                    } else if cid == "body" {
                        self.showBody.toggle()
                        self.status = self.showBody ? "Armor: ON" : "Armor: OFF"
                        self.bodies.values.forEach { $0["root"]?.isHidden = !self.showBody }
                    }
                }
                self.pinching = p
            } else {
                self.cursor.isHidden = true
                self.pinching = false
            }
        }
    }

    func session(_ s: ARSession, didUpdate anchors: [ARAnchor]) {
        var updates: [(UUID, simd_float4x4, [String: simd_float4x4])] = []
        for a in anchors {
            guard let b = a as? ARBodyAnchor else { continue }
            var jm: [String: simd_float4x4] = [:]
            for j in ["spine_4_joint", "left_hand_joint", "right_hand_joint"] {
                if let jt = b.skeleton.modelTransform(for: ARSkeleton.JointName(rawValue: j)) {
                    jm[j] = jt
                }
            }
            updates.append((b.identifier, b.transform, jm))
        }
        guard !updates.isEmpty else { return }
        let safeUpdates = updates
        Task { @MainActor in
            for (id, rootT, jm) in safeUpdates {
                if self.bodies[id] == nil {
                    let r = SCNNode()
                    r.isHidden = !self.showBody
                    self.scene.rootNode.addChildNode(r)
                    let chest: SCNNode
                    if let u = Bundle.main.url(forResource: "Model", withExtension: "usdz"),
                       let sc = try? SCNScene(url: u, options: nil) {
                        chest = sc.rootNode.clone()
                    } else {
                        let g = SCNBox(width: 0.24, height: 0.30, length: 0.14, chamferRadius: 0.03)
                        g.firstMaterial?.diffuse.contents = UIColor.cyan
                        chest = SCNNode(geometry: g)
                    }
                    let hg = SCNSphere(radius: 0.08)
                    hg.firstMaterial?.diffuse.contents = UIColor.magenta
                    let lh = SCNNode(geometry: hg)
                    let rh = SCNNode(geometry: hg)
                    r.addChildNode(chest)
                    r.addChildNode(lh)
                    r.addChildNode(rh)
                    self.bodies[id] = [
                        "root": r,
                        "spine_4_joint": chest,
                        "left_hand_joint": lh,
                        "right_hand_joint": rh
                    ]
                }
                guard let n = self.bodies[id] else { continue }
                n["root"]?.simdTransform = rootT
                for (j, jt) in jm {
                    n[j]?.simdTransform = jt
                }
            }
        }
    }
}

struct EyeView: UIViewRepresentable {
