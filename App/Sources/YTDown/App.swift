import SwiftUI

@main
struct YTDownApp: App {
    @StateObject private var manager = Manager()
    @StateObject private var updater = Updater()
    var body: some Scene {
        WindowGroup("YT Down") {
            ContentView().environmentObject(manager).environmentObject(updater)
                .frame(minWidth: 720, minHeight: 560)
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("업데이트 확인…") { updater.check(manual: true) }
            }
        }
    }
}
