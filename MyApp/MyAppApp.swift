import SwiftUI

@main
struct MyAppApp: App {
    @StateObject private var model = LibraryViewModel()
    @StateObject private var photos = PhotoViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .environmentObject(photos)
                .task { await AdService.shared.start() }
        }
    }
}
