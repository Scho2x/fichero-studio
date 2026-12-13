import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct FicheroStudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var link = PrinterLink()
    @StateObject private var state = AppState()

    var body: some Scene {
        Window("Fichero Studio", id: "main") {
            ContentView()
                .environmentObject(link)
                .environmentObject(state)
                // Taille libre : le contenu ne pilote plus la taille de la fenêtre.
                .frame(minWidth: 900, maxWidth: .infinity, minHeight: 560, maxHeight: .infinity)
        }
        .defaultSize(width: 1120, height: 760)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Ouvrir…") { state.openFile() }
                    .keyboardShortcut("o", modifiers: .command)
            }
        }
    }
}
