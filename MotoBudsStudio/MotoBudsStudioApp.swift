import SwiftUI
@main struct MotoBudsStudioApp: App {
    @StateObject var bridge = BridgeManager()
    var body: some Scene { WindowGroup { ContentView().environmentObject(bridge) } }
}
