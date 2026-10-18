import SwiftUI

@main
struct YTDownApp: App {
    @StateObject private var manager = Manager()
    var body: some Scene {
        WindowGroup("YT Down") {
            ContentView().environmentObject(manager)
                .frame(minWidth: 720, minHeight: 560)
        }
    }
}
