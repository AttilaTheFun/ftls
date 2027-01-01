import ProjectLibrary
import SwiftUI

@main
struct MyApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

struct ContentView: View {
    var body: some View {
        Text(Greeting.message)
            .padding()
    }
}

#Preview {
    ContentView()
}
