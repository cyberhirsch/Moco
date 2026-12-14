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
                    // Under `swift run` there is no .app bundle, so the Dock icon is set by hand.
                    // The built app gets its icon from Info.plist and carries no package resources.
                    if Bundle.main.bundleURL.pathExtension != "app",
                       let icon = Bundle.module.url(forResource: "AppIcon", withExtension: "icns") {
                        NSApplication.shared.applicationIconImage = NSImage(contentsOf: icon)
                    }
                    NSApplication.shared.activate(ignoringOtherApps: true)
                    model.start()
                }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Shot") { model.newShot() }.keyboardShortcut("n")
                Button("Open…") { model.open() }.keyboardShortcut("o")
                Divider()
                Button("Save") { model.save() }.keyboardShortcut("s")
                Button("Save As…") { model.saveAs() }.keyboardShortcut("s", modifiers: [.command, .shift])
            }
            CommandMenu("Keyframes") {
                Button("Previous Keyframe") { model.jumpKey(nil, forward: false) }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                Button("Next Keyframe") { model.jumpKey(nil, forward: true) }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                Divider()
                Button("Select All on Track") { model.selectAllKeys() }.keyboardShortcut("a", modifiers: [.command, .option])
                Button("Copy Keyframes") { model.copyKeys() }.keyboardShortcut("c", modifiers: [.command, .option])
                    .disabled(model.selectedKeys.isEmpty)
                Button("Paste Keyframes at Playhead") { model.pasteKeys() }.keyboardShortcut("v", modifiers: [.command, .option])
                    .disabled(!model.canPasteKeys)
                Button("Delete Keyframes") { model.deleteSelectedKeys() }.disabled(model.selectedKeys.isEmpty)
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { model.undo() }.keyboardShortcut("z").disabled(!model.canUndo)
                Button("Redo") { model.redo() }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!model.canRedo)
            }
        }
    }
}
