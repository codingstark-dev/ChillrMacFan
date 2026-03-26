import SwiftUI

@main
struct ChillrMacfanApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .frame(minWidth: 700, minHeight: 500)
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 800, height: 620)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}
