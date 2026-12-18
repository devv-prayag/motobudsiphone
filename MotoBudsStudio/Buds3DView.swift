import SwiftUI
import SceneKit

/// A real-time 3D model of the Moto Buds Bass (built with SceneKit
/// geometry, glossy dark materials like the real buds) that animates
/// with the app's features:
///  - idle: buds float and slowly turn above the open case
///  - ANC on: teal rings pulse outward and get blocked
///  - transparency: rings flow through in purple
///  - bass boost: the buds pulse to the beat
///  - find my buds: buds shake with red rings
struct Buds3DView: UIViewRepresentable {
    var ancMode: Int?        // 0 off, 1 ANC, 2 transparency
    var bassPulse: Bool
    var shaking: Bool
    var connected: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling4X
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = false
        let scene = SCNScene()
        view.scene = scene
        context.coordinator.build(in: scene)
        context.coordinator.apply(ancMode: ancMode, bassPulse: bassPulse,
                                  shaking: shaking, connected: connected)
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        context.coordinator.apply(ancMode: ancMode, bassPulse: bassPulse,
                                  shaking: shaking, connected: connected)
    }

    final class Coordinator {
        private var budsNode = SCNNode()
        private var ringsNode = SCNNode()
        private var lastState = ""

        private func material(_ color: UIColor, metal: CGFloat = 0.35,
                              rough: CGFloat = 0.28) -> SCNMaterial {
            let m = SCNMaterial()
            m.lightingModel = .physicallyBased
            m.diffuse.contents = color
            m.metalness.contents = metal
            m.roughness.contents = rough
            m.clearCoat.contents = 0.85
            m.clearCoatRoughness.contents = 0.18
            return m
        }

        private func stemDark() -> SCNMaterial {
            material(UIColor(red: 0.22, green: 0.24, blue: 0.28, alpha: 1), metal: 0.5, rough: 0.3)
        }

        private func makeBud(mirror: Bool) -> SCNNode {
            let bud = SCNNode()
            let dark = material(UIColor(red: 0.115, green: 0.12, blue: 0.135, alpha: 1))
            let stemMat = material(UIColor(red: 0.24, green: 0.25, blue: 0.28, alpha: 1),
                                   metal: 0.55, rough: 0.22)
            let tipMat = material(UIColor(red: 0.10, green: 0.10, blue: 0.12, alpha: 1),
                                  metal: 0.0, rough: 0.8)

            // Head: glossy rounded body like the real bud housing.
            let headGeo = SCNSphere(radius: 0.30)
            headGeo.segmentCount = 64
            let head = SCNNode(geometry: headGeo)
            head.geometry?.materials = [dark]
            head.scale = SCNVector3(1.05, 0.92, 0.95)
            bud.addChildNode(head)

            // Silicone ear tip pointing inward.
            let tipGeo = SCNSphere(radius: 0.16)
            tipGeo.segmentCount = 48
            let tip = SCNNode(geometry: tipGeo)
            tip.geometry?.materials = [tipMat]
            tip.scale = SCNVector3(0.8, 0.95, 0.95)
            tip.position = SCNVector3(mirror ? 0.30 : -0.30, 0.02, 0)
            bud.addChildNode(tip)

            // Flat glossy stem, angled like the product photo.
            let stemGeo = SCNCapsule(capRadius: 0.11, height: 0.72)
            stemGeo.capSegmentCount = 32
            stemGeo.radialSegmentCount = 48
            let stem = SCNNode(geometry: stemGeo)
            stem.geometry?.materials = [stemMat]
            stem.scale = SCNVector3(1.15, 1.0, 0.55)
            stem.position = SCNVector3(mirror ? -0.10 : 0.10, -0.42, 0.10)
            stem.eulerAngles = SCNVector3(0, 0, mirror ? 0.38 : -0.38)
            bud.addChildNode(stem)
            return bud
        }

        func build(in scene: SCNScene) {
            // Camera
            let camera = SCNNode()
            camera.camera = SCNCamera()
            camera.position = SCNVector3(0, 0.55, 4.4)
            camera.look(at: SCNVector3(0, -0.05, 0))
            scene.rootNode.addChildNode(camera)

            // Lights: key, rim teal, rim purple, ambient.
            func light(_ type: SCNLight.LightType, _ color: UIColor,
                       _ pos: SCNVector3, _ intensity: CGFloat) {
                let n = SCNNode()
                n.light = SCNLight()
                n.light?.type = type
                n.light?.color = color
                n.light?.intensity = intensity
                n.position = pos
                scene.rootNode.addChildNode(n)
            }
            light(.omni, .white, SCNVector3(2.2, 3.0, 3.2), 950)
            if let key = scene.rootNode.childNodes.last?.light {
                key.castsShadow = true
                key.shadowRadius = 14
                key.shadowColor = UIColor(white: 0, alpha: 0.35)
            }
            light(.omni, UIColor(red: 0.98, green: 0.52, blue: 0.55, alpha: 1),
                  SCNVector3(-3.2, 0.6, 1.6), 650)
            light(.omni, UIColor(red: 1.0, green: 0.92, blue: 0.88, alpha: 1),
                  SCNVector3(3.2, -0.4, 1.2), 600)
            light(.ambient, UIColor(white: 0.55, alpha: 1), SCNVector3(0, 0, 0), 420)

            // Open case under the buds.
            let caseMat = material(UIColor(red: 0.13, green: 0.14, blue: 0.17, alpha: 1),
                                   metal: 0.15, rough: 0.5)
            let base = SCNNode(geometry: SCNBox(width: 1.85, height: 0.62, length: 1.15,
                                                chamferRadius: 0.22))
            base.geometry?.materials = [caseMat]
            base.position = SCNVector3(0, -1.12, -0.15)
            scene.rootNode.addChildNode(base)
            let lid = SCNNode(geometry: SCNBox(width: 1.85, height: 0.95, length: 0.34,
                                               chamferRadius: 0.18))
            lid.geometry?.materials = [caseMat]
            lid.position = SCNVector3(0, -0.42, -0.78)
            lid.eulerAngles = SCNVector3(-0.32, 0, 0)
            scene.rootNode.addChildNode(lid)
            // Case LED
            let led = SCNNode(geometry: SCNSphere(radius: 0.045))
            let ledMat = SCNMaterial()
            ledMat.diffuse.contents = UIColor(red: 0.2, green: 1, blue: 0.55, alpha: 1)
            ledMat.emission.contents = UIColor(red: 0.2, green: 1, blue: 0.55, alpha: 1)
            led.geometry?.materials = [ledMat]
            led.position = SCNVector3(0, -1.05, 0.46)
            scene.rootNode.addChildNode(led)

            // Case details: hinge, bud wells, logo disc, floor glow.
            let hinge = SCNNode(geometry: SCNCylinder(radius: 0.07, height: 0.7))
            hinge.geometry?.materials = [stemDark()]
            hinge.eulerAngles = SCNVector3(0, 0, CGFloat.pi / 2)
            hinge.position = SCNVector3(0, -0.82, -0.68)
            scene.rootNode.addChildNode(hinge)
            for x in [CGFloat(-0.52), CGFloat(0.52)] {
                let well = SCNNode(geometry: SCNTorus(ringRadius: 0.34, pipeRadius: 0.05))
                well.geometry?.materials = [material(UIColor(red: 0.07, green: 0.08, blue: 0.10, alpha: 1), metal: 0.1, rough: 0.7)]
                well.eulerAngles = SCNVector3(CGFloat.pi / 2, 0, 0)
                well.position = SCNVector3(x, -0.80, -0.05)
                scene.rootNode.addChildNode(well)
            }
            let floor = SCNNode(geometry: SCNCylinder(radius: 1.55, height: 0.012))
            let floorMat = SCNMaterial()
            floorMat.diffuse.contents = UIColor(red: 0.96, green: 0.55, blue: 0.58, alpha: 1)
            floorMat.emission.contents = UIColor(red: 0.85, green: 0.42, blue: 0.46, alpha: 1)
            floorMat.transparency = 0.20
            floor.geometry?.materials = [floorMat]
            floor.eulerAngles = SCNVector3(-CGFloat.pi / 2, 0, 0)
            floor.position = SCNVector3(0, -1.46, 0)
            scene.rootNode.addChildNode(floor)

            // Ambient dust particles drifting around the stage.
            let particles = SCNParticleSystem()
            particles.birthRate = 26
            particles.particleLifeSpan = 4.5
            particles.particleSize = 0.012
            particles.particleColor = UIColor(red: 1.0, green: 0.80, blue: 0.80, alpha: 0.8)
            particles.emitterShape = SCNSphere(radius: 1.7)
            particles.particleVelocity = 0.05
            particles.particleVelocityVariation = 0.05
            let particleNode = SCNNode()
            particleNode.position = SCNVector3(0, 0.2, 0)
            particleNode.addParticleSystem(particles)
            scene.rootNode.addChildNode(particleNode)

            // The two buds, rising out of the case.
            let left = makeBud(mirror: false)
            left.position = SCNVector3(-0.52, 0.28, 0.18)
            left.eulerAngles = SCNVector3(0, 0.35, 0.10)
            let right = makeBud(mirror: true)
            right.position = SCNVector3(0.52, 0.28, 0.18)
            right.eulerAngles = SCNVector3(0, -0.35, -0.10)
            budsNode.addChildNode(left)
            budsNode.addChildNode(right)
            scene.rootNode.addChildNode(budsNode)
            scene.rootNode.addChildNode(ringsNode)

            // Opening animation: rise + settle with a spring-like ease,
            // then float and slowly turn forever.
            budsNode.position = SCNVector3(0, -0.85, 0)
            budsNode.scale = SCNVector3(0.72, 0.72, 0.72)
            let rise = SCNAction.group([
                SCNAction.move(to: SCNVector3(0, 0, 0), duration: 1.15),
                SCNAction.scale(to: 1.0, duration: 1.15),
                SCNAction.rotateBy(x: 0, y: CGFloat.pi * 2, z: 0, duration: 1.15)
            ])
            rise.timingMode = .easeOut
            let floatUp = SCNAction.moveBy(x: 0, y: 0.10, z: 0, duration: 1.7)
            floatUp.timingMode = .easeInEaseOut
            let floatDown = SCNAction.moveBy(x: 0, y: -0.10, z: 0, duration: 1.7)
            floatDown.timingMode = .easeInEaseOut
            let turn = SCNAction.rotateBy(x: 0, y: 0.55, z: 0, duration: 3.4)
            turn.timingMode = .easeInEaseOut
            let turnBack = SCNAction.rotateBy(x: 0, y: -0.55, z: 0, duration: 3.4)
            turnBack.timingMode = .easeInEaseOut
            budsNode.runAction(SCNAction.sequence([
                rise,
                SCNAction.group([
                    SCNAction.repeatForever(SCNAction.sequence([floatUp, floatDown])),
                    SCNAction.repeatForever(SCNAction.sequence([turn, turnBack]))
                ])
            ]))
        }

        private func startRings(color: UIColor, speed: TimeInterval) {
            ringsNode.childNodes.forEach { $0.removeFromParentNode() }
            for i in 0..<3 {
                let ring = SCNNode(geometry: SCNTorus(ringRadius: 0.62, pipeRadius: 0.012))
                let m = SCNMaterial()
                m.diffuse.contents = color
                m.emission.contents = color
                m.transparency = 0.85
                ring.geometry?.materials = [m]
                ring.position = SCNVector3(0, 0.28, 0.18)
                ring.eulerAngles = SCNVector3(CGFloat.pi / 2.35, 0, 0)
                ring.scale = SCNVector3(0.55, 0.55, 0.55)
                ringsNode.addChildNode(ring)
                let grow = SCNAction.group([
                    SCNAction.scale(to: 2.5, duration: speed),
                    SCNAction.fadeOpacity(to: 0.0, duration: speed)
                ])
                let reset = SCNAction.group([
                    SCNAction.scale(to: 0.55, duration: 0),
                    SCNAction.fadeOpacity(to: 0.85, duration: 0)
                ])
                ring.runAction(SCNAction.sequence([
                    SCNAction.wait(duration: Double(i) * speed / 3),
                    SCNAction.repeatForever(SCNAction.sequence([grow, reset]))
                ]))
            }
        }

        func apply(ancMode: Int?, bassPulse: Bool, shaking: Bool, connected: Bool) {
            let key = "\(ancMode ?? -1)-\(bassPulse)-\(shaking)-\(connected)"
            guard key != lastState else { return }
            lastState = key

            budsNode.removeAction(forKey: "pulse")
            budsNode.removeAction(forKey: "shake")
            if shaking {
                startRings(color: UIColor(red: 1, green: 0.32, blue: 0.38, alpha: 1), speed: 0.9)
                let left = SCNAction.rotateBy(x: 0, y: 0, z: 0.09, duration: 0.07)
                let right = SCNAction.rotateBy(x: 0, y: 0, z: -0.18, duration: 0.14)
                let back = SCNAction.rotateBy(x: 0, y: 0, z: 0.09, duration: 0.07)
                budsNode.runAction(SCNAction.repeatForever(
                    SCNAction.sequence([left, right, back])), forKey: "shake")
            } else if ancMode == 1 {
                startRings(color: UIColor(red: 0.96, green: 0.42, blue: 0.48, alpha: 1), speed: 2.2)
            } else if ancMode == 2 {
                startRings(color: UIColor(red: 1.0, green: 0.92, blue: 0.88, alpha: 1), speed: 1.5)
            } else {
                ringsNode.childNodes.forEach { $0.removeFromParentNode() }
            }

            if bassPulse && !shaking {
                let up = SCNAction.scale(to: 1.07, duration: 0.22)
                up.timingMode = .easeOut
                let down = SCNAction.scale(to: 1.0, duration: 0.34)
                down.timingMode = .easeInEaseOut
                budsNode.runAction(SCNAction.repeatForever(
                    SCNAction.sequence([up, down, SCNAction.wait(duration: 0.25)])),
                    forKey: "pulse")
            }
        }
    }
}
