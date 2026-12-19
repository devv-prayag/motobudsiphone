import SwiftUI

@main
struct MotoBudsStudioApp: App {
    @StateObject private var bleManager = MotoBudsBLEManager()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(bleManager)
        }
    }
}
