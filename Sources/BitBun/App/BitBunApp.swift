import AppKit
import SwiftUI

@main
struct BitBunApp: App {
    @StateObject private var peerService = PeerService()
    @StateObject private var updateModel = UpdateModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(peerService)
                .environmentObject(updateModel)
                .background(WindowConfigurator())
                .frame(minWidth: 440, minHeight: 340)
                .ignoresSafeArea(.container, edges: .top)
                .sheet(isPresented: $updateModel.isPresented, onDismiss: updateModel.dismiss) {
                    UpdateSheet()
                        .environmentObject(updateModel)
                }
        }
        .defaultSize(width: 520, height: 400)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}

            CommandGroup(after: .appInfo) {
                Button("检查更新…") {
                    updateModel.present()
                }
            }
        }
    }
}

private struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { configure(view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { configure(nsView.window) }
    }

    private func configure(_ window: NSWindow?) {
        guard let window else { return }
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.styleMask.insert(.fullSizeContentView)
        window.isMovableByWindowBackground = true
        window.backgroundColor = .clear
        window.isOpaque = false
        window.standardWindowButton(.closeButton)?.isHidden = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
    }
}
