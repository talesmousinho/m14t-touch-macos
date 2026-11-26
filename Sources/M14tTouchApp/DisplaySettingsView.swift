import M14tTouchCore
import SwiftUI

public struct DisplaySettingsView: View {
    @EnvironmentObject private var model: SettingsModel

    public init() {}

    public var body: some View {
        ScrollView {
            GlassGroup(spacing: 16) {
                VStack(alignment: .leading, spacing: 16) {
                    DisplayTargetCard(
                        autoDetect: $model.preferences.autoDetectM14tDisplay,
                        displayIndex: $model.preferences.displayIndex,
                        displays: model.displays,
                        isM14tConnected: model.isM14tConnected,
                        isRefreshing: model.isRefreshingDisplays,
                        onRefresh: model.refreshDisplays
                    )

                    ResolutionPresetCard(
                        preset: $model.preferences.displayResolutionPreset,
                        onApply: model.applyDisplayResolution
                    )

                    CursorReturnCard(
                        returnCursorToMainDisplay: $model.preferences.returnCursorToMainDisplay
                    )

                    AxesOrientationCard(
                        invertX: $model.preferences.invertX,
                        invertY: $model.preferences.invertY
                    )
                }
            }
            .padding(24)
        }
    }
}

// MARK: - Display Target Card

private struct DisplayTargetCard: View {
    @Binding var autoDetect: Bool
    @Binding var displayIndex: Int
    let displays: [DisplayInfo]
    let isM14tConnected: Bool
    let isRefreshing: Bool
    let onRefresh: () -> Void

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                GlassSectionHeader(
                    title: "Target Display Mapping",
                    subtitle: "Routes M14t digitizer coordinates to the matching macOS display surface",
                    icon: "display",
                    iconColor: .blue
                )

                Divider()

                SettingRow(
                    icon: "lock.display",
                    iconColor: .blue,
                    title: "Automatically lock to ThinkVision M14t",
                    subtitle: "Matches the M14t hardware EDID across hotplugs and multi-monitor layout changes"
                ) {
                    Toggle("Auto-lock to M14t", isOn: $autoDetect)
                        .labelsHidden()
                }

                Divider()

                SettingRow(
                    icon: "display.and.arrow.down",
                    iconColor: .indigo,
                    title: "Fallback Display",
                    subtitle: "Used only when the M14t EDID is not detected"
                ) {
                    HStack(spacing: 8) {
                        Picker("Target Display", selection: $displayIndex) {
                            ForEach(displays, id: \.index) { display in
                                Text(displayTitle(display)).tag(display.index)
                            }
                        }
                        .labelsHidden()
                        .disabled(autoDetect && isM14tConnected)

                        GlassActionButton(isProminent: false, action: onRefresh) {
                            SpinningRefreshIcon(
                                systemName: "arrow.clockwise",
                                size: 12,
                                isRefreshing: isRefreshing
                            )
                        }
                        .disabled(isRefreshing)
                        .help("Refresh display list")
                    }
                }
            }
        }
    }

    private func displayTitle(_ display: DisplayInfo) -> String {
        var tags: [String] = []
        if display.isM14t { tags.append("M14t") }
        if display.isHiDPI { tags.append("2x HiDPI") }
        if display.isMain { tags.append("Main") }
        let suffix = tags.isEmpty ? "" : " (\(tags.joined(separator: ", ")))"
        return "[\(display.index)] \(display.name) — \(Int(display.bounds.width))×\(Int(display.bounds.height))\(suffix)"
    }
}

// MARK: - Resolution Preset Card

private struct ResolutionPresetCard: View {
    @Binding var preset: DisplayResolutionPreset
    let onApply: () -> Void

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 10) {
                    GlassSectionHeader(
                        title: "HiDPI Scaling & Refresh Rate",
                        subtitle: "Unlocks crisp 2x Retina rendering and 75Hz refresh rate on the 14-inch panel",
                        icon: "sparkles.rectangle.stack.fill",
                        iconColor: .purple
                    )

                    GlassActionButton(isProminent: true, tint: .purple, action: onApply) {
                        Label("Re-Apply", systemImage: "bolt.fill")
                    }
                }

                Divider()

                SettingRow(
                    icon: "aspectratio.fill",
                    iconColor: .purple,
                    title: "Resolution Preset",
                    subtitle: "Selects Retina backing framebuffer and refresh rate automatically"
                ) {
                    Picker("Resolution Preset", selection: $preset) {
                        ForEach(DisplayResolutionPreset.selectablePresets, id: \.self) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .labelsHidden()
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    PresetRecommendationRow(
                        title: "1920×1080 @ 75Hz (2x Retina 4K)",
                        badge: "Recommended",
                        detail: "75Hz refresh rate with 4K Retina downsampling for crisp text and low-latency pen inking."
                    )
                    PresetRecommendationRow(
                        title: "1600×900 @ 60Hz (2x Retina QHD+)",
                        badge: "Balanced",
                        detail: "Comfortable UI scaling and workspace density on a 14-inch screen."
                    )
                    PresetRecommendationRow(
                        title: "1344×756 @ 60Hz (2x Retina 2.6K)",
                        badge: "Larger Touch Targets",
                        detail: "Generous hit targets optimized for finger tapping."
                    )
                }
                .padding(.top, 2)
            }
        }
    }
}

private struct PresetRecommendationRow: View {
    let title: String
    let badge: String
    let detail: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "sparkle")
                .font(.caption2)
                .foregroundStyle(.purple)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                    GlassBadge(text: badge, color: .purple)
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Cursor Return Card

private struct CursorReturnCard: View {
    @Binding var returnCursorToMainDisplay: Bool

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                GlassSectionHeader(
                    title: "Multi-Display Pointer Behavior",
                    subtitle: "Keep your mouse pointer on your primary Mac screen after tapping the M14t",
                    icon: "cursorarrow.motionlines",
                    iconColor: .teal
                )

                Divider()

                SettingRow(
                    icon: "arrow.uturn.backward.circle.fill",
                    iconColor: .teal,
                    title: "Auto-Return Pointer to Main Display",
                    subtitle: "Warps the cursor back to your main screen as soon as you move your mouse or trackpad"
                ) {
                    Toggle("Auto-Return Pointer", isOn: $returnCursorToMainDisplay)
                        .labelsHidden()
                }
            }
        }
    }
}

// MARK: - Axes Orientation Card

private struct AxesOrientationCard: View {
    @Binding var invertX: Bool
    @Binding var invertY: Bool

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                GlassSectionHeader(
                    title: "Axis Orientation",
                    subtitle: "Mirror touch coordinates for inverted physical setups",
                    icon: "arrow.triangle.swap",
                    iconColor: .cyan
                )

                Divider()

                SettingRow(
                    icon: "arrow.left.and.right.square.fill",
                    iconColor: .teal,
                    title: "Invert Horizontal X Axis",
                    subtitle: "Mirrors touch and stylus coordinates left-to-right"
                ) {
                    Toggle("Invert X Axis", isOn: $invertX)
                        .labelsHidden()
                }

                Divider()

                SettingRow(
                    icon: "arrow.up.and.down.square.fill",
                    iconColor: .cyan,
                    title: "Invert Vertical Y Axis",
                    subtitle: "Mirrors touch and stylus coordinates top-to-bottom"
                ) {
                    Toggle("Invert Y Axis", isOn: $invertY)
                        .labelsHidden()
                }
            }
        }
    }
}
