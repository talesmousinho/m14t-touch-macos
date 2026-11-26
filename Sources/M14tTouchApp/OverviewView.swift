import M14tTouchCore
import SwiftUI

public struct OverviewView: View {
    @EnvironmentObject private var model: SettingsModel

    public init() {}

    public var body: some View {
        ScrollView {
            GlassGroup(spacing: 16) {
                VStack(alignment: .leading, spacing: 16) {
                    HardwareBannerCard(
                        display: model.m14tDisplay,
                        isM14tConnected: model.isM14tConnected,
                        isRefreshing: model.isRefreshingDisplays,
                        onRefresh: model.refreshDisplays
                    )

                    PermissionsHubCard(
                        allGranted: model.allPermissionsGranted,
                        accessibilityGranted: model.accessibilityGranted,
                        inputMonitoringGranted: model.inputMonitoringGranted,
                        isRefreshing: model.isRefreshingPermissions,
                        onRefresh: model.refreshPermissions,
                        onRequestAccessibility: model.requestAccessibilityPermission,
                        onOpenAccessibility: model.openAccessibilitySettings,
                        onRequestInputMonitoring: model.requestInputMonitoringPermission,
                        onOpenInputMonitoring: model.openInputMonitoringSettings
                    )

                    DriverServiceControlCard(
                        isRunning: model.isDriverRunning,
                        pid: model.driverPID,
                        runAtLogin: $model.preferences.runAtLogin,
                        onStart: startDriver,
                        onStop: model.stopDriver,
                        onRestart: model.restartDriver,
                        onOpenLogs: model.openLogFolder
                    )

                    TouchCalibrationCard(
                        isCalibrating: model.isCalibrating,
                        onStart: model.startCalibration,
                        onStop: model.stopCalibration,
                        onReset: model.resetCalibration
                    )
                }
            }
            .padding(24)
        }
        .onAppear {
            model.refreshPermissions(animated: false)
        }
    }

    private func startDriver() {
        model.startDriver()
    }
}

// MARK: - Hardware Banner Card

private struct HardwareBannerCard: View {
    @Environment(\.colorScheme) private var colorScheme

    let display: DisplayInfo?
    let isM14tConnected: Bool
    let isRefreshing: Bool
    let onRefresh: () -> Void

    private var bannerTint: Color? {
        let base = isM14tConnected ? AppColor.statusSuccess : AppColor.statusWarning
        return base.opacity(colorScheme == .light ? 0.06 : 0.12)
    }

    var body: some View {
        GlassCard(padding: 16, tint: bannerTint) {
            HStack(spacing: 14) {
                IconSquircle(
                    icon: isM14tConnected ? "display.2" : "display.trianglebadge.exclamationmark",
                    color: isM14tConnected ? AppColor.statusSuccess : AppColor.statusWarning,
                    size: 40
                )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(isM14tConnected ? "Lenovo ThinkVision M14t Connected" : "No M14t Display Detected")
                            .font(.headline)

                        GlassBadge(
                            text: isM14tConnected ? "Digitizer Active" : "Waiting for USB-C",
                            icon: isM14tConnected ? "hand.tap.fill" : "cable.connector",
                            color: isM14tConnected ? AppColor.statusSuccess : AppColor.statusWarning
                        )
                    }

                    if let display {
                        Text("Display [\(display.index)] • \(Int(display.bounds.width))×\(Int(display.bounds.height)) pt\(display.isHiDPI ? " • 2x Retina HiDPI" : "")")
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Connect your Lenovo ThinkVision M14t with a full-featured USB-C cable to enable touch and Smart Pencil input.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 12)

                GlassActionButton(isProminent: false, action: onRefresh) {
                    Label {
                        Text("Refresh")
                    } icon: {
                        SpinningRefreshIcon(
                            systemName: "arrow.clockwise",
                            size: 12,
                            isRefreshing: isRefreshing
                        )
                    }
                }
                .disabled(isRefreshing)
            }
        }
    }
}

// MARK: - Permissions Hub Card

private struct PermissionsHubCard: View {
    let allGranted: Bool
    let accessibilityGranted: Bool
    let inputMonitoringGranted: Bool
    let isRefreshing: Bool
    let onRefresh: () -> Void
    let onRequestAccessibility: () -> Void
    let onOpenAccessibility: () -> Void
    let onRequestInputMonitoring: () -> Void
    let onOpenInputMonitoring: () -> Void

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 10) {
                    GlassSectionHeader(
                        title: "Privacy & Security Permissions",
                        subtitle: "Required for M14tTouch to read USB digitizer packets and synthesize macOS gestures",
                        icon: "shield.lefthalf.filled",
                        iconColor: allGranted ? AppColor.statusSuccess : AppColor.statusWarning
                    )

                    GlassBadge(
                        text: allGranted ? "Authorized" : "Action Needed",
                        icon: allGranted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                        color: allGranted ? AppColor.statusSuccess : AppColor.statusWarning
                    )

                    GlassActionButton(isProminent: false, controlSize: .small, action: onRefresh) {
                        SpinningRefreshIcon(
                            systemName: "arrow.clockwise",
                            size: 12,
                            isRefreshing: isRefreshing
                        )
                    }
                    .disabled(isRefreshing)
                    .help("Re-check TCC permission status")
                }

                Divider()

                PermissionItemRow(
                    title: "Accessibility",
                    subtitle: "Simulates pointer clicks, text selection, drag & drop, and trackpad gestures.",
                    icon: "hand.point.up.left.and.text",
                    iconColor: .purple,
                    isGranted: accessibilityGranted,
                    onGrant: onRequestAccessibility,
                    onSettings: onOpenAccessibility
                )

                Divider()

                PermissionItemRow(
                    title: "Input Monitoring",
                    subtitle: "Opens the M14t USB HID digitizer to read multi-touch and Smart Pencil pressure/tilt.",
                    icon: "keyboard.badge.eye",
                    iconColor: .blue,
                    isGranted: inputMonitoringGranted,
                    onGrant: onRequestInputMonitoring,
                    onSettings: onOpenInputMonitoring
                )
            }
        }
    }
}

private struct PermissionItemRow: View {
    let title: String
    let subtitle: String
    let icon: String
    let iconColor: Color
    let isGranted: Bool
    let onGrant: () -> Void
    let onSettings: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            IconSquircle(icon: icon, color: iconColor, size: 28)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.body.weight(.medium))

                    GlassBadge(
                        text: isGranted ? "Granted" : "Not Granted",
                        icon: isGranted ? "checkmark" : nil,
                        color: isGranted ? AppColor.statusSuccess : AppColor.statusWarning
                    )
                }

                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 12)

            if isGranted {
                GlassActionButton(isProminent: false, action: onSettings) {
                    Label("System Settings…", systemImage: "gearshape")
                }
            } else {
                GlassActionButton(isProminent: true, tint: .accentColor, action: onGrant) {
                    Label("Grant Access", systemImage: "checkmark.shield")
                }
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Driver Service Control Card

private struct DriverServiceControlCard: View {
    let isRunning: Bool
    let pid: Int?
    @Binding var runAtLogin: Bool
    let onStart: () -> Void
    let onStop: () -> Void
    let onRestart: () -> Void
    let onOpenLogs: () -> Void

    private var statusBadgeText: String {
        guard isRunning else { return "Paused" }
        if let pid {
            return "Active (PID \(pid))"
        }
        return "Active"
    }

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 10) {
                    GlassSectionHeader(
                        title: "In-App Touch Driver",
                        subtitle: "Runs directly inside M14tTouch — closing this window keeps the driver active in the menu bar",
                        icon: "cpu.fill",
                        iconColor: .blue
                    )

                    GlassBadge(
                        text: statusBadgeText,
                        icon: isRunning ? "bolt.fill" : "pause.fill",
                        color: isRunning ? AppColor.statusSuccess : .secondary
                    )
                }

                Divider()

                SettingRow(
                    icon: "bolt.badge.clock.fill",
                    iconColor: .indigo,
                    title: "Open at Login",
                    subtitle: "Launches M14tTouch quietly in the menu bar when you sign in to macOS"
                ) {
                    Toggle("Open at Login", isOn: $runAtLogin)
                        .labelsHidden()
                }

                Divider()

                GlassGroup(spacing: 10) {
                    HStack(spacing: 10) {
                        if isRunning {
                            GlassActionButton(isProminent: false, action: onStop) {
                                Label("Pause Driver", systemImage: "pause.fill")
                            }
                            GlassActionButton(isProminent: false, action: onRestart) {
                                Label("Restart Driver", systemImage: "arrow.clockwise")
                            }
                        } else {
                            GlassActionButton(isProminent: true, tint: AppColor.statusSuccess, action: onStart) {
                                Label("Start Driver", systemImage: "play.fill")
                            }
                        }

                        Spacer(minLength: 8)

                        GlassActionButton(isProminent: false, action: onOpenLogs) {
                            Label("View Logs…", systemImage: "doc.text.magnifyingglass")
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Touch Calibration Card

private struct TouchCalibrationCard: View {
    let isCalibrating: Bool
    let onStart: () -> Void
    let onStop: () -> Void
    let onReset: () -> Void

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                GlassSectionHeader(
                    title: "Digitizer Calibration",
                    subtitle: "Fine-tune raw USB touch bounds (factory default: 12372×6960) if touches drift near the bezels",
                    icon: "scope",
                    iconColor: .purple
                )

                Divider()

                HStack(alignment: .center, spacing: 14) {
                    Text(
                        isCalibrating
                            ? "Touch all four corners of the M14t screen firmly, then click Finish Calibration."
                            : "Use interactive 4-corner calibration or restore Lenovo factory bounds."
                    )
                    .font(.subheadline)
                    .foregroundStyle(isCalibrating ? .primary : .secondary)

                    Spacer(minLength: 12)

                    GlassGroup(spacing: 10) {
                        HStack(spacing: 10) {
                            if isCalibrating {
                                GlassActionButton(isProminent: true, tint: .red, action: onStop) {
                                    Label("Finish Calibration", systemImage: "stop.fill")
                                }
                            } else {
                                GlassActionButton(isProminent: false, action: onStart) {
                                    Label("Calibrate Corners…", systemImage: "viewfinder")
                                }
                            }

                            GlassActionButton(isProminent: false, action: onReset) {
                                Label("Reset Factory", systemImage: "arrow.counterclockwise")
                            }
                        }
                    }
                }
            }
        }
    }
}
