import AppKit
import Carbon
import M14tTouchCore
import SwiftUI

// MARK: - App Delegate (Menu Bar & Dock Lifecycle)

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var onOpenSettings: (() -> Void)?
    var onWillTerminate: (() -> Void)?
    private var windowCloseObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Always inherit macOS System Settings appearance (Light / Dark / Auto) dynamically.
        NSApp.appearance = nil

        windowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncActivationPolicyAfterWindowClose()
            }
        }

        if Self.wasLaunchedAsLoginItem() {
            DispatchQueue.main.async {
                for window in NSApp.windows where window.canBecomeKey {
                    window.close()
                }
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showSettingsWindow()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let obs = windowCloseObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        onWillTerminate?()
    }

    func showSettingsWindow() {
        NSApp.setActivationPolicy(.regular)
        onOpenSettings?()
        NSApp.activate(ignoringOtherApps: true)
    }

    private func syncActivationPolicyAfterWindowClose() {
        DispatchQueue.main.async {
            let hasVisibleMainWindow = NSApp.windows.contains { window in
                window.isVisible && window.canBecomeKey && !(window is NSPanel)
            }
            if !hasVisibleMainWindow {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }

    private static func wasLaunchedAsLoginItem() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == AEEventID(kAEOpenApplication),
              let prop = event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData)) else {
            return false
        }
        return prop.enumCodeValue == DescType(keyAELaunchedAsLogInItem)
    }
}

// MARK: - Main App

@main
struct M14tTouchSettingsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = SettingsModel()

    var body: some Scene {
        Window("M14t Touch", id: "settings") {
            RootSplitView()
                .environmentObject(model)
                .frame(minWidth: 820, minHeight: 620)
                .onAppear {
                    bindLifecycleCallbacks()
                }
        }
        .windowToolbarStyle(.unified)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 920, height: 700)
        .commands {
            DriverCommands(model: model)
        }

        MenuBarExtra {
            MenuBarContentView(appDelegate: appDelegate)
                .environmentObject(model)
        } label: {
            Label("M14t Touch", systemImage: model.isDriverRunning ? "hand.draw.fill" : "hand.draw")
                .symbolRenderingMode(.monochrome)
        }
        .menuBarExtraStyle(.menu)
    }

    private func bindLifecycleCallbacks() {
        NSApp.setActivationPolicy(.regular)
        let settingsModel = model
        appDelegate.onWillTerminate = { [weak settingsModel] in
            settingsModel?.stopDriver()
        }
    }
}

// MARK: - macOS Menu Bar Commands

private struct DriverCommands: Commands {
    @ObservedObject var model: SettingsModel

    var body: some Commands {
        CommandGroup(after: .sidebar) {
            Divider()
            Button("Service & Permissions") { model.selectedTab = .service }
                .keyboardShortcut("1", modifiers: .command)
            Button("Display & HiDPI") { model.selectedTab = .display }
                .keyboardShortcut("2", modifiers: .command)
            Button("Smart Pencil") { model.selectedTab = .stylus }
                .keyboardShortcut("3", modifiers: .command)
            Button("Gestures & Trackpad") { model.selectedTab = .gestures }
                .keyboardShortcut("4", modifiers: .command)
        }

        CommandMenu("Driver") {
            if model.isDriverRunning {
                Button("Pause Touch Driver") {
                    model.stopDriver()
                }
            } else {
                Button("Start Touch Driver") {
                    model.startDriver()
                }
            }

            Button("Restart Touch Driver") {
                model.restartDriver()
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])

            Divider()

            Button("Refresh Displays") {
                model.refreshDisplays()
            }
            .keyboardShortcut("r", modifiers: .command)

            Button("Open Driver Logs…") {
                model.openLogFolder()
            }
        }
    }
}
