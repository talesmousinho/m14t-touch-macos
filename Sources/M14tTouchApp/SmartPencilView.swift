import M14tTouchCore
import SwiftUI

public struct SmartPencilView: View {
    @EnvironmentObject private var model: SettingsModel

    public init() {}

    public var body: some View {
        ScrollView {
            GlassGroup(spacing: 16) {
                VStack(alignment: .leading, spacing: 16) {
                    SmartPencilMasterCard(
                        stylusEnabled: $model.preferences.stylusEnabled,
                        palmRejection: $model.preferences.palmRejectionWhileStylusInRange
                    )

                    BarrelButtonsCard(
                        stylusEnabled: model.preferences.stylusEnabled,
                        bottomAction: $model.preferences.barrelButtonAction,
                        topAction: $model.preferences.secondaryBarrelButtonAction
                    )

                    DigitizerSpecsGrid()
                }
            }
            .padding(24)
        }
    }
}

// MARK: - Smart Pencil Master Card

private struct SmartPencilMasterCard: View {
    @Binding var stylusEnabled: Bool
    @Binding var palmRejection: Bool

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 10) {
                    GlassSectionHeader(
                        title: "Lenovo Active Pen (Smart Pencil)",
                        subtitle: "Wacom AES digitizer input with native macOS tablet pressure and tilt events",
                        icon: "pencil.tip.crop.circle",
                        iconColor: .pink
                    )

                    Toggle("Enable Smart Pencil", isOn: $stylusEnabled)
                        .labelsHidden()
                }

                Divider()

                SettingRow(
                    icon: "hand.raised.slash.fill",
                    iconColor: .orange,
                    title: "Palm Rejection in Hover Range",
                    subtitle: "Ignores finger touches automatically while the pen tip hovers within 15 mm of the glass"
                ) {
                    Toggle("Palm Rejection", isOn: $palmRejection)
                        .labelsHidden()
                        .disabled(!stylusEnabled)
                }
            }
        }
    }
}

// MARK: - Barrel Buttons Card

private struct BarrelButtonsCard: View {
    let stylusEnabled: Bool
    @Binding var bottomAction: StylusButtonAction
    @Binding var topAction: StylusButtonAction

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                GlassSectionHeader(
                    title: "Barrel Buttons",
                    subtitle: "Assign macOS tablet and shortcut actions to the two physical side buttons",
                    icon: "slider.vertical.3",
                    iconColor: .indigo
                )

                Divider()

                VStack(spacing: 12) {
                    SettingRow(
                        icon: "cursorarrow.click.2",
                        iconColor: .blue,
                        title: "Lower Barrel Button",
                        subtitle: "Closest to the pen tip (primary index-finger button)"
                    ) {
                        StylusActionPicker(title: "Lower Barrel Button", selection: $bottomAction)
                    }

                    Divider()

                    SettingRow(
                        icon: "eraser.line.dashed",
                        iconColor: .purple,
                        title: "Upper Barrel Button",
                        subtitle: "Secondary upper rocker button on the pen barrel"
                    ) {
                        StylusActionPicker(title: "Upper Barrel Button", selection: $topAction)
                    }
                }
                .disabled(!stylusEnabled)
                .opacity(stylusEnabled ? 1.0 : 0.5)
            }
        }
    }
}

private struct StylusActionPicker: View {
    let title: String
    @Binding var selection: StylusButtonAction

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(StylusButtonAction.allCases, id: \.self) { action in
                Label(action.label, systemImage: symbolName(for: action))
                    .tag(action)
            }
        }
        .labelsHidden()
        .frame(width: 240)
    }

    private func symbolName(for action: StylusButtonAction) -> String {
        switch action {
        case .rightClick: return "cursorarrow.click.2"
        case .eraser: return "eraser.line.dashed"
        case .middleClick: return "arrow.up.and.down.and.arrow.left.and.right"
        case .doubleClick: return "hand.tap"
        case .undo: return "arrow.uturn.backward"
        case .disabled: return "nosign"
        }
    }
}

// MARK: - Digitizer Specs Grid (Sibling Liquid Glass Tiles)

private struct DigitizerSpecsGrid: View {
    var body: some View {
        GlassGroup(spacing: 12) {
            HStack(spacing: 12) {
                SpecGlassTile(icon: "waveform", color: .pink, title: "4,096 Levels", subtitle: "Tip Pressure")
                SpecGlassTile(icon: "angle", color: .purple, title: "±60° Tilt", subtitle: "X/Y Vector")
                SpecGlassTile(icon: "bolt.horizontal.fill", color: .blue, title: "240 Hz", subtitle: "Report Rate")
                SpecGlassTile(icon: "hand.raised.slash.fill", color: .orange, title: "Hardware", subtitle: "Palm Reject")
            }
        }
    }
}

private struct SpecGlassTile: View {
    let icon: String
    let color: Color
    let title: String
    let subtitle: String

    var body: some View {
        GlassCard(cornerRadius: 14, padding: 12) {
            HStack(spacing: 10) {
                IconSquircle(icon: icon, color: color, size: 28)

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
