import SwiftUI

@main
struct BlendViewApp: App {
    @State private var incomingFileURL: URL?

    var body: some Scene {
        WindowGroup {
            ContentView(incomingFileURL: $incomingFileURL)
                .onOpenURL { url in
                    incomingFileURL = url
                }
        }
    }
}
