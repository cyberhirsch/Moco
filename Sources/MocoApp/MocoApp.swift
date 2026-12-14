import SwiftUI

@main
struct MocoApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("Moco") {
            MainView()
                .environmentObject(model)
                .frame(minWidth: 1100, minHeight: 720)
                .onAppear {
                    NSApplication.shared.setActivationPolicy(.regular)     // needed when started with `swift run`
                    // No .app bundle under `swift run`, so the Dock icon is set by hand.
                    if let icon = Bundle.module.url(forResource: "AppIcon", withExtension: "icns") {
                        NSApplication.shared.applicationIconImage = NSImage(contentsOf: icon)
                    }
                    NSApplication.shared.activate(ignoringOtherApps: true)
                    model.start()
                }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open…") { model.open() }.keyboardShortcut("o")
                Button("Save…") { model.save() }.keyboardShortcut("s")
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { model.undo() }.keyboardShortcut("z").disabled(!model.canUndo)
                Button("Redo") { model.redo() }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!model.canRedo)
            }
        }
    }
}
