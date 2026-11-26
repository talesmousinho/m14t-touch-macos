import M14tTouchCore
import SwiftUI

public struct TouchGesturesView: View {
    @EnvironmentObject private var model: SettingsModel

    public init() {}

    public var body: some View {
        ScrollView {
            GlassGroup(spacing: 16) {
                VStack(alignment: .leading, spacing: 16) {
                    OneFingerModePickerSection(
                        mode: $model.preferences.oneFingerMode
                    )

                    OneFingerBehaviorCard(
                        tapToClick: $model.preferences.tapToClick,
                        longPressRightClick: $model.preferences.longPressRightClick,
                        longPressDuration: $model.preferences.longPressDuration,
                        dragThreshold: $model.preferences.dragThreshold
                    )

                    TwoFingerTrackpadCard(
                        twoFingerRightClick: $model.preferences.twoFingerRightClick,
                        twoFingerScroll: $model.preferences.twoFingerScroll,
                        naturalScrolling: $model.preferences.naturalScrolling,
                        scrollSensitivity: $model.preferences.scrollSensitivity,
                        pinchToZoom: $model.preferences.pinchToZoom
                    )

                    ThreeFingerSpacesCard(
                        threeFingerSwipes: $model.preferences.threeFingerSwipes,
                        naturalSpacesSwipe: $model.preferences.naturalSpacesSwipe
                    )

                    DiagnosticsCard(
                        debugMode: $model.preferences.debugMode
                    )
                }
            }
            .padding(24)
        }
    }
}

// MARK: - Interactive Liquid Glass 1-Finger Mode Selector

private struct OneFingerModePickerSection: View {
    @Binding var mode: OneFingerMode
    @Namespace private var modeSelectionNamespace

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Single-Finger Touch Mode")
                .font(.headline)
                .padding(.horizontal, 4)

            GlassGroup(spacing: 12) {
                HStack(spacing: 12) {
                    ModeOptionTile(
                        title: "Desktop Select & Drag",
                        subtitle: "1 finger drags windows, sliders, and text selections; 2 fingers scroll.",
                        icon: "cursorarrow.and.square.on.square.dashed",
                        gradient: LinearGradient(colors: [.blue, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing),
                        isSelected: mode == .selectAndDrag,
                        namespace: modeSelectionNamespace,
                        onSelect: selectDesktopDrag
                    )

                    ModeOptionTile(
                        title: "iPadOS Direct Scroll",
                        subtitle: "1 finger scrolls content immediately; hold briefly (~240 ms) then drag to select.",
                        icon: "hand.draw.fill",
                        gradient: LinearGradient(colors: [.cyan, .blue], startPoint: .topLeading, endPoint: .bottomTrailing),
                        isSelected: mode == .scrollAndHoldToSelect,
                        namespace: modeSelectionNamespace,
                        onSelect: selectDirectScroll
                    )
                }
            }
            .animation(.smooth(duration: 0.28), value: mode)
        }
    }

    private func selectDesktopDrag() {
        withAnimation(.smooth(duration: 0.28)) {
            mode = .selectAndDrag
        }
    }

    private func selectDirectScroll() {
        withAnimation(.smooth(duration: 0.28)) {
            mode = .scrollAndHoldToSelect
        }
    }
}

private struct ModeOptionTile: View {
    let title: String
    let subtitle: String
    let icon: String
    let gradient: LinearGradient
    let isSelected: Bool
    let namespace: Namespace.ID
    let onSelect: () -> Void

    var body: some View {
        SelectableGlassTile(isSelected: isSelected, tint: .accentColor, action: onSelect) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    IconSquircle(icon: icon, gradient: gradient, size: 30)
                    Spacer(minLength: 8)
                    SelectionCheckmark(isSelected: isSelected, namespace: namespace)
                }

                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)

                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
    }
}

private struct SelectionCheckmark: View {
    let isSelected: Bool
    let namespace: Namespace.ID

    var body: some View {
        Group {
            if isSelected {
                if #available(macOS 26, *) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                        .glassEffect(.regular.tint(.accentColor.opacity(0.25)), in: .circle)
                        .glassEffectID("active-mode-check", in: namespace)
                } else {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                        .matchedGeometryEffect(id: "active-mode-check", in: namespace)
                }
            } else {
                Image(systemName: "circle")
                    .font(.title3)
                    .foregroundStyle(.tertiary)
            }
        }
    }
}

// MARK: - 1-Finger Tap & Press Behavior Card

private struct OneFingerBehaviorCard: View {
    @Binding var tapToClick: Bool
    @Binding var longPressRightClick: Bool
    @Binding var longPressDuration: Double
    @Binding var dragThreshold: Double

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                GlassSectionHeader(
                    title: "Single-Finger Tap & Hold",
                    subtitle: "Configure tap clicking, stationary context menus, and micro-tremor filtering",
                    icon: "hand.tap.fill",
                    iconColor: .blue
                )

                Divider()

                SettingRow(
                    icon: "hand.point.up.left.fill",
                    iconColor: AppColor.statusSuccess,
                    title: "Tap to Click",
                    subtitle: "Single-tap clicks, double-tap selects words, triple-tap selects paragraphs"
                ) {
                    Toggle("Tap to Click", isOn: $tapToClick)
                        .labelsHidden()
                }

                Divider()

                SettingRow(
                    icon: "clock.arrow.circlepath",
                    iconColor: .orange,
                    title: "Long-Press for Secondary Click",
                    subtitle: "Holding one finger still opens the right-click context menu (\(String(format: "%.2f", longPressDuration)) s)"
                ) {
                    HStack(spacing: 12) {
                        if longPressRightClick {
                            Slider(value: $longPressDuration, in: 0.25...0.90, step: 0.05)
                                .frame(width: 110)
                        }
                        Toggle("Long-Press Secondary Click", isOn: $longPressRightClick)
                            .labelsHidden()
                    }
                }

                Divider()

                SettingRow(
                    icon: "waveform.path.badge.plus",
                    iconColor: .blue,
                    title: "Tap Jitter Threshold",
                    subtitle: "Suppresses natural fingertip movement before starting a drag (\(String(format: "%.1f", dragThreshold)) pt)"
                ) {
                    Slider(value: $dragThreshold, in: 1.5...12.0, step: 0.5)
                        .frame(width: 140)
                }
            }
        }
    }
}

// MARK: - 2-Finger Trackpad Card

private struct TwoFingerTrackpadCard: View {
    @Binding var twoFingerRightClick: Bool
    @Binding var twoFingerScroll: Bool
    @Binding var naturalScrolling: Bool
    @Binding var scrollSensitivity: Double
    @Binding var pinchToZoom: Bool

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                GlassSectionHeader(
                    title: "Two-Finger Trackpad Gestures",
                    subtitle: "Inertial scrolling, secondary tap, and pinch zoom matching Apple Magic Trackpad",
                    icon: "hand.point.up.braille.fill",
                    iconColor: .teal
                )

                Divider()

                SettingRow(
                    icon: "cursorarrow.rays",
                    iconColor: .teal,
                    title: "Two-Finger Tap for Secondary Click",
                    subtitle: "Tap two fingers simultaneously to open context menus"
                ) {
                    Toggle("Two-Finger Secondary Click", isOn: $twoFingerRightClick)
                        .labelsHidden()
                }

                Divider()

                SettingRow(
                    icon: "arrow.up.and.down.circle.fill",
                    iconColor: .blue,
                    title: "Two-Finger Inertial Scroll",
                    subtitle: "Smooth momentum scrolling across documents and web pages"
                ) {
                    Toggle("Two-Finger Scroll", isOn: $twoFingerScroll)
                        .labelsHidden()
                }

                Divider()

                SettingRow(
                    icon: "gauge.with.dots.needle.50percent",
                    iconColor: .cyan,
                    title: "Scroll Speed",
                    subtitle: "Multiplier applied to touch scroll gestures (\(String(format: "%.2f×", scrollSensitivity)))"
                ) {
                    Slider(value: $scrollSensitivity, in: 0.5...2.5, step: 0.05)
                        .frame(width: 140)
                        .disabled(!twoFingerScroll)
                }

                Divider()

                SettingRow(
                    icon: "arrow.triangle.swap",
                    iconColor: AppColor.statusSuccess,
                    title: "Natural Scrolling",
                    subtitle: "Content tracks finger movement direction"
                ) {
                    Toggle("Natural Scrolling", isOn: $naturalScrolling)
                        .labelsHidden()
                }

                Divider()

                SettingRow(
                    icon: "arrow.up.left.and.down.right.magnifyingglass",
                    iconColor: .indigo,
                    title: "Pinch to Zoom",
                    subtitle: "Smooth magnification in Safari, Preview, Figma, Maps, and Photos"
                ) {
                    Toggle("Pinch to Zoom", isOn: $pinchToZoom)
                        .labelsHidden()
                }
            }
        }
    }
}

// MARK: - 3 & 4-Finger Spaces Card

private struct ThreeFingerSpacesCard: View {
    @Binding var threeFingerSwipes: Bool
    @Binding var naturalSpacesSwipe: Bool

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                GlassSectionHeader(
                    title: "Multi-Finger System Gestures",
                    subtitle: "Navigate macOS Spaces, Mission Control, and App Exposé with 3 or 4 fingers",
                    icon: "square.split.3x3.fill",
                    iconColor: .purple
                )

                Divider()

                SettingRow(
                    icon: "rectangle.split.3x1.fill",
                    iconColor: .purple,
                    title: "Three & Four-Finger Swipes",
                    subtitle: "Swipe horizontally to switch Spaces; swipe up for Mission Control and down for App Exposé"
                ) {
                    Toggle("Multi-Finger Swipes", isOn: $threeFingerSwipes)
                        .labelsHidden()
                }

                Divider()

                SettingRow(
                    icon: "arrow.left.and.right.text.vertical",
                    iconColor: .indigo,
                    title: "Natural Desktop Swipe Direction",
                    subtitle: "Desktop movement follows finger direction"
                ) {
                    Toggle("Natural Spaces Swipe", isOn: $naturalSpacesSwipe)
                        .labelsHidden()
                        .disabled(!threeFingerSwipes)
                }
            }
        }
    }
}

// MARK: - Diagnostics Card

private struct DiagnosticsCard: View {
    @Binding var debugMode: Bool

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                GlassSectionHeader(
                    title: "Diagnostics",
                    subtitle: "Inspect raw USB HID reports and gesture state transitions",
                    icon: "terminal.fill",
                    iconColor: .secondary
                )

                Divider()

                SettingRow(
                    icon: "terminal",
                    iconColor: .gray,
                    title: "Verbose HID Debug Logging",
                    subtitle: "Appends raw digitizer packets to ~/Library/Logs/M14tTouch/driver.log"
                ) {
                    Toggle("Verbose HID Debug Logging", isOn: $debugMode)
                        .labelsHidden()
                }
            }
        }
    }
}
