import SwiftUI

@main
struct MotoBudsStudioApp: App {
    @StateObject private var manager = BudsManager()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(manager)
                .preferredColorScheme(.dark)
        }
    }
}
