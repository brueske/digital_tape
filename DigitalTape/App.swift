import SwiftUI
import AVFoundation

@main
struct DigitalTapeApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 480, height: 640)
        .windowResizability(.contentSize)
    }
}
