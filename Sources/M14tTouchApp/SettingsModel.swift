import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import IOKit.hid
import M14tTouchCore
import ServiceManagement
import SwiftUI

public enum SettingsTab: String, CaseIterable, Identifiable {
    case service = "Service & Permissions"
    case display = "Display & HiDPI"
    case stylus = "Smart Pencil"
    case gestures = "Gestures & Trackpad"

    public var id: String { rawValue }

    public var icon: String {
        switch self {
        case .service: return "shield.checkered"
        case .display: return "display.2"
        case .stylus: return "pencil.and.outline"
        case .gestures: return "hand.tap"
        }
    }
}

@MainActor
public final class SettingsModel: ObservableObject {
    @Published public var preferences: AppPreferences
    @Published public var displays: [DisplayInfo]
    @Published public var statusMessage = "Ready"
    @Published public var isCalibrating = false

    @Published public var accessibilityGranted = false
    @Published public var inputMonitoringGranted = false
    @Published public var isRefreshingPermissions = false
    @Published public var isRefreshingDisplays = false

    @Published public var isDriverRunning = false
    @Published public var driverPID: Int? = nil

    @Published public var selectedTab: SettingsTab = .service
    @Published public var isSaving = false
    @Published public var saveSuccess = false

    private var driver: HIDTouchDriver?
    private var lastAppliedPreferences: AppPreferences
    private var debouncedSaveTask: Task<Void, Never>?
    private var periodicTimer: Timer?
    private var notificationObserver: NSObjectProtocol?

    private static let logDirectoryURL: URL = FileManager.default
        .homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/M14tTouch", isDirectory: true)

    private static let logFileURL: URL = logDirectoryURL.appendingPathComponent("driver.log")

    private let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.timeStyle = .medium
        return df
    }()

    private static let logDateFormatter: ISO8601DateFormatter = {
        let df = ISO8601DateFormatter()
        df.formatOptions = [.withInternetDateTime]
        return df
    }()

    public init() {
        var loadedPrefs = PreferencesStore.load() ?? AppPreferences()
        loadedPrefs.runAtLogin = (SMAppService.mainApp.status == .enabled)
        self.preferences = loadedPrefs
        self.lastAppliedPreferences = loadedPrefs
        self.displays = DisplayResolver.all()

        cleanupLegacyLaunchAgent()
        startDriver(savePreferences: false)
        refreshAll(animated: false)
        setupObservers()
    }

    deinit {
        if let obs = notificationObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        periodicTimer?.invalidate()
    }

    private func setupObservers() {
        notificationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshAll(animated: true)
            }
        }

        periodicTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshPermissions(animated: false)
            }
        }
    }

    /// Unloads and removes the legacy v2.1 external LaunchAgent (`~/.local/bin/m14ttouch`)
    /// so it does not conflict or double-emit touch events alongside the in-app driver.
    private func cleanupLegacyLaunchAgent() {
        let legacyStatus = LaunchAgentManager.helperStatus()
        if legacyStatus.isInstalled || legacyStatus.isRunning {
            try? LaunchAgentManager.stop()
            try? LaunchAgentManager.remove()

            let pkill = Process()
            pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
            pkill.arguments = ["-x", "m14ttouch"]
            try? pkill.run()
            pkill.waitUntilExit()
        }
    }

    // MARK: - Status & Diagnostics

    public var allPermissionsGranted: Bool {
        accessibilityGranted && inputMonitoringGranted
    }

    public var m14tDisplay: DisplayInfo? {
        displays.first(where: { $0.isM14t })
    }

    public var isM14tConnected: Bool {
        m14tDisplay != nil
    }

    public func refreshAll(animated: Bool = true) {
        let loginEnabled = (SMAppService.mainApp.status == .enabled)
        if preferences.runAtLogin != loginEnabled {
            preferences.runAtLogin = loginEnabled
            lastAppliedPreferences.runAtLogin = loginEnabled
        }
        refreshDriverStatus()
        refreshPermissions(animated: animated)
        refreshDisplays()
    }

    public func refreshPermissions() {
        refreshPermissions(animated: true)
    }

    public func refreshPermissions(animated: Bool) {
        if animated {
            isRefreshingPermissions = true
        }

        driver?.recheckPermissions()
        let ax = AXIsProcessTrusted()
        let im = (IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted)

        accessibilityGranted = ax
        inputMonitoringGranted = im
        refreshDriverStatus()

        if animated {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                self?.isRefreshingPermissions = false
            }
        }
    }

    public func refreshDriverStatus() {
        let running = driver?.isRunning ?? false
        isDriverRunning = running
        driverPID = running ? Int(ProcessInfo.processInfo.processIdentifier) : nil
    }

    public func refreshDisplays() {
        isRefreshingDisplays = true
        displays = DisplayResolver.all()
        if let m14t = displays.first(where: { $0.isM14t }) {
            preferences.displayIndex = m14t.index
            lastAppliedPreferences.displayIndex = m14t.index
        } else if !displays.contains(where: { $0.index == preferences.displayIndex }) {
            let fallback = displays.first?.index ?? 1
            preferences.displayIndex = fallback
            lastAppliedPreferences.displayIndex = fallback
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            self?.isRefreshingDisplays = false
        }
    }

    // MARK: - Actions

    /// Immediately applies preference edits to the in-process driver and login item,
    /// debouncing JSON disk writes so slider drags remain butter-smooth.
    public func handlePreferencesChanged() {
        guard preferences != lastAppliedPreferences else { return }
        let previous = lastAppliedPreferences
        lastAppliedPreferences = preferences

        if preferences.runAtLogin != previous.runAtLogin {
            do {
                try applyRunAtLogin()
            } catch {
                preferences.runAtLogin = previous.runAtLogin
                lastAppliedPreferences.runAtLogin = previous.runAtLogin
                statusMessage = "Login item error: \(error.localizedDescription)"
                return
            }
        }

        if preferences.requiresDriverRestart(comparedTo: previous) {
            var config = preferences.touchConfig
            config.promptForAccessibility = false
            config.autoCalibrate = isCalibrating
            driver?.updateConfig(config)
        }

        if preferences.displayResolutionPreset != previous.displayResolutionPreset,
           preferences.displayResolutionPreset != .systemDefault {
            applyDisplayResolution()
        } else {
            statusMessage = "Updated at \(timeFormatter.string(from: Date()))"
        }

        let snapshot = preferences
        debouncedSaveTask?.cancel()
        debouncedSaveTask = Task {
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            try? PreferencesStore.save(snapshot)
        }
    }

    public func save() {
        isSaving = true
        do {
            try PreferencesStore.save(preferences)
            try applyRunAtLogin()

            var config = preferences.touchConfig
            config.promptForAccessibility = false
            config.autoCalibrate = isCalibrating
            driver?.updateConfig(config)

            if preferences.displayResolutionPreset != .systemDefault {
                _ = DisplayResolver.applyResolutionPreset(
                    preferences.displayResolutionPreset,
                    fallbackIndex: preferences.displayIndex,
                    preferAutoDetectM14t: preferences.autoDetectM14tDisplay
                )
                refreshDisplays()
            }

            statusMessage = "Settings saved & applied at \(timeFormatter.string(from: Date()))"
            saveSuccess = true
            refreshDriverStatus()

            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                self?.saveSuccess = false
                self?.isSaving = false
            }
        } catch {
            statusMessage = "Save failed: \(error.localizedDescription)"
            isSaving = false
        }
    }

    public func startDriver(savePreferences: Bool = true) {
        if savePreferences {
            try? PreferencesStore.save(preferences)
        }

        if let existing = driver, existing.isRunning {
            refreshDriverStatus()
            return
        }

        var config = preferences.touchConfig
        config.promptForAccessibility = false

        let newDriver = HIDTouchDriver(config: config)
        newDriver.onLog = { message in
            Self.appendDriverLog(message)
        }
        newDriver.onPermissionStateChanged = { [weak self] ax, im in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.accessibilityGranted = ax
                self.inputMonitoringGranted = im
            }
        }

        newDriver.start()
        self.driver = newDriver
        refreshDriverStatus()
        statusMessage = "Touch driver active"
    }

    public func stopDriver() {
        if isCalibrating {
            stopCalibration()
        }
        driver?.stop()
        driver = nil
        refreshDriverStatus()
        statusMessage = "Touch driver stopped"
    }

    public func restartDriver() {
        save()
        driver?.stop()
        driver = nil
        startDriver(savePreferences: false)
        statusMessage = "Touch driver restarted"
    }

    public func applyDisplayResolution() {
        let result = DisplayResolver.applyResolutionPreset(
            preferences.displayResolutionPreset,
            fallbackIndex: preferences.displayIndex,
            preferAutoDetectM14t: preferences.autoDetectM14tDisplay
        )
        refreshDisplays()
        switch result {
        case .success(let msg):
            try? PreferencesStore.save(preferences)
            statusMessage = msg
        case .failure(let err):
            statusMessage = err.localizedDescription
        }
    }

    public func startCalibration() {
        if driver == nil || !(driver?.isRunning ?? false) {
            startDriver(savePreferences: true)
        }
        driver?.setAutoCalibrate(true)
        isCalibrating = true
        statusMessage = "Calibration active: Touch all four corners of the M14t, then click Stop"
    }

    public func stopCalibration() {
        guard isCalibrating else { return }
        driver?.setAutoCalibrate(false)
        isCalibrating = false
        statusMessage = "Calibration saved and stopped"
    }

    public func resetCalibration() {
        _ = CalibrationStore.reset()
        if let driver {
            var config = preferences.touchConfig
            config.promptForAccessibility = false
            driver.updateConfig(config)
        }
        statusMessage = "Restored factory Lenovo M14t calibration (12372×6960)"
    }

    // MARK: - Native Permission Handlers (M14tTouch.app)

    public func requestAccessibilityPermission() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        accessibilityGranted = trusted
        if !trusted {
            openAccessibilitySettings()
            statusMessage = "Enable M14tTouch in System Settings → Privacy & Security → Accessibility"
        } else {
            driver?.recheckPermissions()
            statusMessage = "Accessibility permission granted"
        }
    }

    public func openAccessibilitySettings() {
        openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    public func requestInputMonitoringPermission() {
        let granted = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        inputMonitoringGranted = granted
        if !granted {
            openInputMonitoringSettings()
            statusMessage = "Enable M14tTouch in System Settings → Privacy & Security → Input Monitoring"
        } else {
            driver?.recheckPermissions()
            statusMessage = "Input Monitoring permission granted"
        }
    }

    public func openInputMonitoringSettings() {
        openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
    }

    public func openLogFolder() {
        try? FileManager.default.createDirectory(at: Self.logDirectoryURL, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Self.logDirectoryURL)
    }

    private func applyRunAtLogin() throws {
        let service = SMAppService.mainApp
        if preferences.runAtLogin {
            if service.status != .enabled {
                try service.register()
            }
        } else {
            if service.status == .enabled {
                try service.unregister()
            }
        }
    }

    private func openSystemSettings(_ rawURL: String) {
        guard let url = URL(string: rawURL) else { return }
        NSWorkspace.shared.open(url)
    }

    private static func appendDriverLog(_ message: String) {
        try? FileManager.default.createDirectory(at: logDirectoryURL, withIntermediateDirectories: true)
        let timestamp = logDateFormatter.string(from: Date())
        let line = "[\(timestamp)] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }

        if FileManager.default.fileExists(atPath: logFileURL.path),
           let handle = try? FileHandle(forWritingTo: logFileURL) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: logFileURL, options: .atomic)
        }
    }
}
