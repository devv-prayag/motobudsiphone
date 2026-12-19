import SwiftUI
@main struct MotoBudsStudioApp: App {
    @StateObject private var buds = BudsManager()
    var body: some Scene { WindowGroup { ContentView().environmentObject(buds) } }
}
