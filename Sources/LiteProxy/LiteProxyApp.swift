import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillTerminate(_ notification: Notification) {
        SystemProxyManager.disable()
    }
}

@main
struct LiteProxyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var store = ProxyStore()

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(store: store)
        } label: {
            Image(systemName: store.isRunning ? "bolt.shield.fill" : "bolt.shield")
        }
        .menuBarExtraStyle(.window)

        Window("LiteProxy", id: "dashboard") {
            DashboardView(store: store)
        }
        .defaultSize(width: 960, height: 620)
    }
}
