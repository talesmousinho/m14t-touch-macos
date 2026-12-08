import AppKit
import M14tTouchCore
import SwiftUI

// MARK: - Root Split View

struct RootSplitView: View {
    @EnvironmentObject private var model: SettingsModel

    var body: some View {
        NavigationSplitView {
            SidebarView(
                selectedTab: $model.selectedTab,
                allPermissionsGranted: model.allPermissionsGranted,
                isDriverRunning: model.isDriverRunning,
                isM14tConnected: model.isM14tConnected
            )
            .navigationSplitViewColumnWidth(min: 220, ideal: 245, max: 280)
        } detail: {
            DetailPaneView(selectedTab: model.selectedTab)
                .navigationTitle(model.selectedTab.rawValue)
                .navigationSubtitle(model.statusMessage)
        }
        .navigationSplitViewStyle(.balanced)
        .toggleStyle(.switch)
        .onChange(of: model.preferences) { _ in
            model.handlePreferencesChanged()
        }
        .toolbar {
            if #available(macOS 26, *) {
                ToolbarItem(placement: .automatic) {
                    ToolbarStatusBadges(
                        allPermissionsGranted: model.allPermissionsGranted,
                        isDriverRunning: model.isDriverRunning
                    )
                }
                .sharedBackgroundVisibility(.hidden)

                ToolbarSpacer(.fixed)

                ToolbarItemGroup(placement: .primaryAction) {
                    ToolbarDriverActions(
                        isRefreshingDisplays: model.isRefreshingDisplays,
                        onRefreshDisplays: model.refreshDisplays,
                        onRestartDriver: model.restartDriver
                    )
                }
            } else {
                ToolbarItem(placement: .status) {
                    ToolbarStatusBadges(
                        allPermissionsGranted: model.allPermissionsGranted,
                        isDriverRunning: model.isDriverRunning
                    )
                }

                ToolbarItemGroup(placement: .primaryAction) {
                    ToolbarDriverActions(
                        isRefreshingDisplays: model.isRefreshingDisplays,
                        onRefreshDisplays: model.refreshDisplays,
                        onRestartDriver: model.restartDriver
                    )
                }
            }
        }
    }
}

// MARK: - Detail Pane Router

private struct DetailPaneView: View {
    let selectedTab: SettingsTab

    var body: some View {
        Group {
            switch selectedTab {
            case .service:
                OverviewView()
            case .display:
                DisplaySettingsView()
            case .stylus:
                SmartPencilView()
            case .gestures:
                TouchGesturesView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            AdaptiveCanvasBackground()
        }
    }
}

// MARK: - Sidebar View

private struct SidebarView: View {
    @Binding var selectedTab: SettingsTab
    let allPermissionsGranted: Bool
    let isDriverRunning: Bool
    let isM14tConnected: Bool

    var body: some View {
        List(SettingsTab.allCases, selection: $selectedTab) { tab in
            SidebarItemRow(
                tab: tab,
                needsPermissionAttention: tab == .service && !allPermissionsGranted
            )
            .tag(tab)
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) {
            SidebarBrandHeader()
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 8)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SidebarStatusFooter(
                isM14tConnected: isM14tConnected,
                isDriverRunning: isDriverRunning
            )
            .padding(12)
        }
    }
}

// MARK: - Sidebar Brand Header

private struct SidebarBrandHeader: View {
    var body: some View {
        HStack(spacing: 10) {
            IconSquircle(
                icon: "hand.draw.fill",
                gradient: LinearGradient(
                    colors: [.blue, .indigo],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                size: 32
            )

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text("M14t Touch")
                        .font(.headline)
                    GlassBadge(text: "2.1", color: .accentColor)
                }

                Text("ThinkVision Driver")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
    }
}

// MARK: - Sidebar Item Row

private struct SidebarItemRow: View {
    let tab: SettingsTab
    let needsPermissionAttention: Bool

    var body: some View {
        HStack(spacing: 10) {
            IconSquircle(
                icon: tab.icon,
                gradient: gradient(for: tab),
                size: 24
            )

            Text(tab.rawValue)
                .font(.body)

            Spacer(minLength: 4)

            if needsPermissionAttention {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(AppColor.statusWarning)
                    .accessibilityLabel("Permissions required")
            }
        }
        .padding(.vertical, 2)
    }

    private func gradient(for tab: SettingsTab) -> LinearGradient {
        switch tab {
        case .service:
            return AppColor.successGradient
        case .display:
            return LinearGradient(colors: [.blue.opacity(0.85), .blue], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .stylus:
            return LinearGradient(colors: [.pink.opacity(0.85), .pink], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .gestures:
            return LinearGradient(colors: [.cyan.opacity(0.85), .teal], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

// MARK: - Sidebar Status Footer

private struct SidebarStatusFooter: View {
    let isM14tConnected: Bool
    let isDriverRunning: Bool

    var body: some View {
        GlassGroup(spacing: 8) {
            GlassCard(cornerRadius: 12, padding: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        StatusDot(color: isM14tConnected ? AppColor.statusSuccess : AppColor.statusWarning)
                        Text(isM14tConnected ? "M14t Connected" : "No M14t Detected")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(isM14tConnected ? .primary : .secondary)
                        Spacer(minLength: 0)
                    }

                    HStack(spacing: 8) {
                        StatusDot(color: isDriverRunning ? AppColor.statusSuccess : .secondary, isPulsing: isDriverRunning)
                        Text(isDriverRunning ? "Driver Active" : "Driver Paused")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(isDriverRunning ? .primary : .secondary)
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }
}

// MARK: - Toolbar Components

private struct ToolbarStatusBadges: View {
    let allPermissionsGranted: Bool
    let isDriverRunning: Bool

    var body: some View {
        GlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                if !allPermissionsGranted {
                    GlassBadge(
                        text: "Permissions Needed",
                        icon: "exclamationmark.triangle.fill",
                        color: AppColor.statusWarning,
                        prominentGlass: true
                    )
                }

                GlassBadge(
                    text: isDriverRunning ? "Active" : "Paused",
                    icon: isDriverRunning ? "bolt.fill" : "pause.fill",
                    color: isDriverRunning ? AppColor.statusSuccess : .secondary,
                    prominentGlass: true
                )
            }
        }
    }
}

private struct ToolbarDriverActions: View {
    let isRefreshingDisplays: Bool
    let onRefreshDisplays: () -> Void
    let onRestartDriver: () -> Void

    var body: some View {
        Button(action: onRefreshDisplays) {
            Label {
                Text("Refresh Displays")
            } icon: {
                SpinningRefreshIcon(
                    systemName: "arrow.clockwise",
                    size: 13,
                    isRefreshing: isRefreshingDisplays
                )
            }
        }
        .disabled(isRefreshingDisplays)
        .help("Re-scan connected displays (⌘R)")

        Button(action: onRestartDriver) {
            Label("Restart Driver", systemImage: "bolt.horizontal.circle")
        }
        .help("Restart in-app touch & stylus driver (⇧⌘R)")
    }
}

// MARK: - MenuBarExtra Dropdown Content

struct MenuBarContentView: View {
    @EnvironmentObject private var model: SettingsModel
    @Environment(\.openWindow) private var openWindow
    let appDelegate: AppDelegate

    var body: some View {
        Group {
            Text(model.isM14tConnected ? "ThinkVision M14t: Connected" : "ThinkVision M14t: Not Connected")
            Text(model.isDriverRunning ? "Touch Driver: Active" : "Touch Driver: Paused")

            if !model.allPermissionsGranted {
                Button("Grant Permissions…") {
                    openSettingsWindow(selecting: .service)
                }
            }

            Divider()

            if model.isDriverRunning {
                Button("Pause Driver") {
                    model.stopDriver()
                }
                Button("Restart Driver") {
                    model.restartDriver()
                }
            } else {
                Button("Start Driver") {
                    model.startDriver()
                }
            }

            Menu("Display Scaling") {
                Picker("Resolution Preset", selection: $model.preferences.displayResolutionPreset) {
                    ForEach(DisplayResolutionPreset.selectablePresets, id: \.self) { preset in
                        Text(preset.label).tag(preset)
                    }
                }
            }

            Divider()

            Button("Settings…") {
                openSettingsWindow()
            }
            .keyboardShortcut(",", modifiers: .command)

            Divider()

            Button("Quit M14tTouch") {
                quitApp()
            }
            .keyboardShortcut("q", modifiers: .command)
        }
        .onAppear {
            bindDelegateCallbacks()
        }
    }

    private func openSettingsWindow(selecting tab: SettingsTab? = nil) {
        if let tab {
            model.selectedTab = tab
        }
        model.setSettingsWindowOpen(true)
        NSApp.setActivationPolicy(.regular)
        openWindow(id: "settings")
        NSApp.activate(ignoringOtherApps: true)
    }

    private func quitApp() {
        model.stopDriver()
        NSApp.terminate(nil)
    }

    private func bindDelegateCallbacks() {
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
