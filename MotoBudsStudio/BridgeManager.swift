
import Foundation
import UIKit

@MainActor final class BridgeManager: ObservableObject {
    @Published var host = UserDefaults.standard.string(forKey: "bridgeHost") ?? ""
    @Published var connected = false
    @Published var status = "Enter PC address"
    @Published var batteryL: Int?; @Published var batteryR: Int?; @Published var batteryCase: Int?
    @Published var ancMode = 0; @Published var ancSub = 2
    @Published var gameMode = false; @Published var volumeBoost = false
    @Published var inEar = true; @Published var hiRes = false
    @Published var eqGains: [Double] = Array(repeating: 0, count: 10)
    private var timer: Timer?

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
            Task { @MainActor in await self.poll() }
        }
        Task { await poll() }
    }
    private var base: String {
        var h = host.trimmingCharacters(in: .whitespaces)
        if !h.contains(":") { h += ":8765" }
        return "http://\(h)"
    }
    func saveHost() {
        UserDefaults.standard.set(host, forKey: "bridgeHost")
        start()
    }
    func poll() async {
        guard !host.isEmpty, let url = URL(string: base + "/api/state") else { return }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            apply(data)
            connected = true; status = "Connected via PC"
        } catch {
            connected = false; status = "PC not reachable"
        }
    }
    private func apply(_ data: Data) {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if let b = o["battery"] as? [String: Any] {
            batteryL = b["left"] as? Int; batteryR = b["right"] as? Int; batteryCase = b["case"] as? Int
        }
        if let a = o["anc"] as? [String: Any] {
            ancMode = a["mode"] as? Int ?? ancMode
            ancSub = a["sub_mode"] as? Int ?? ancSub
        }
        gameMode = o["game_mode"] as? Bool ?? gameMode
        volumeBoost = o["volume_boost"] as? Bool ?? volumeBoost
        inEar = o["in_ear_detection"] as? Bool ?? inEar
        hiRes = o["hi_res"] as? Bool ?? hiRes
        if let bands = o["eq_bands"] as? [[String: Any]], bands.count == 10 {
            eqGains = bands.map { ($0["gain_db"] as? NSNumber)?.doubleValue ?? 0 }
        }
    }
    private func post(_ path: String, _ body: [String: Any]) {
        guard let url = URL(string: base + path) else { return }
        var req = URLRequest(url: url); req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        Task {
            if let (data, _) = try? await URLSession.shared.data(for: req),
               let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let st = o["state"] as? [String: Any],
               let d = try? JSONSerialization.data(withJSONObject: st) {
                await MainActor.run { self.apply(d) }
            }
            await poll()
        }
    }
    func setANC(_ mode: Int) {
        ancMode = mode
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        post("/api/anc", ["mode": mode, "sub": mode == 1 ? ancSub : (mode == 2 ? 3 : 0)])
    }
    func setStrength(_ s: Int) { ancSub = s; if ancMode == 1 { setANC(1) } }
    func toggle(_ name: String, _ on: Bool) { post("/api/toggle", ["name": name, "enabled": on]) }
    func applyEQ() { post("/api/eq", ["gains": eqGains]) }
    @Published var finding = false
    func find() { finding = true; post("/api/find", ["left": true, "right": true]) }
    func stopFind() { finding = false; post("/api/find", ["left": false, "right": false]) }
    func preset(_ gains: [Double]) { eqGains = gains; applyEQ() }
    func fit() { post("/api/fit", ["start": true]) }
    func sync() { post("/api/sync", [:]) }
}
