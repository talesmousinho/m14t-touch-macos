import AppKit
import Carbon
import M14tTouchCore
import SwiftUI

// MARK: - App Delegate (Menu Bar & Dock Lifecycle)

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var onOpenSettings: (() -> Void)?
    var onWindowVisibilityChanged: ((Bool) -> Void)?
    var onWillTerminate: (() -> Void)?
    private var windowCloseObserver: NSObjectProtocol?
    private var windowKeyObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Always inherit macOS System Settings appearance (Light / Dark / Auto) dynamically.
        NSApp.appearance = nil

        windowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let closingWindow = note.object as? NSWindow
            Task { @MainActor [weak self] in
                guard let closingWindow, Self.isPrimaryAppWindow(closingWindow) else { return }
                self?.syncActivationPolicyAfterWindowClose(closingWindow: closingWindow)
            }
        }

        windowKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let keyWindow = note.object as? NSWindow
            Task { @MainActor [weak self] in
                guard let self, let keyWindow, Self.isPrimaryAppWindow(keyWindow) else { return }
                if NSApp.activationPolicy() != .regular {
                    NSApp.setActivationPolicy(.regular)
                }
                self.onWindowVisibilityChanged?(true)
            }
        }

        if Self.wasLaunchedAsLoginItem() {
            DispatchQueue.main.async { [weak self] in
                self?.onWindowVisibilityChanged?(false)
                for window in NSApp.windows where Self.isPrimaryAppWindow(window) {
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
        if let obs = windowKeyObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        onWillTerminate?()
    }

    func showSettingsWindow() {
        NSApp.setActivationPolicy(.regular)
        onWindowVisibilityChanged?(true)
        onOpenSettings?()
        NSApp.activate(ignoringOtherApps: true)
    }

    private func syncActivationPolicyAfterWindowClose(closingWindow: NSWindow) {
        DispatchQueue.main.async { [weak self] in
            let hasVisibleMainWindow = NSApp.windows.contains { window in
                window !== closingWindow && window.isVisible && Self.isPrimaryAppWindow(window)
            }
            if !hasVisibleMainWindow {
                self?.onWindowVisibilityChanged?(false)
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }

    private static func isPrimaryAppWindow(_ window: NSWindow) -> Bool {
        window.canBecomeKey && !(window is NSPanel)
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
            SettingsWindowHostView(appDelegate: appDelegate)
                .environmentObject(model)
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
}

/// Unmounts `RootSplitView` (including Liquid Glass `SDFLayer` backdrop containers and toolbars)
/// whenever the Settings window is closed in menu bar mode so idle CPU and WindowServer commits stay at zero.
private struct SettingsWindowHostView: View {
    @EnvironmentObject private var model: SettingsModel
    @Environment(\.openWindow) private var openWindow
    let appDelegate: AppDelegate

    var body: some View {
        Group {
            if model.isSettingsWindowOpen {
                RootSplitView()
            } else {
                Color.clear
            }
        }
        .frame(minWidth: 820, minHeight: 620)
        .onAppear {
            bindLifecycleCallbacks()
        }
    }

    private func bindLifecycleCallbacks() {
        let settingsModel = model
        appDelegate.onOpenSettings = { [weak settingsModel] in
            settingsModel?.setSettingsWindowOpen(true)
            openWindow(id: "settings")
        }
        appDelegate.onWindowVisibilityChanged = { [weak settingsModel] isOpen in
            settingsModel?.setSettingsWindowOpen(isOpen)
        }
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
