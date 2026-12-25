import AppKit
import SwiftUI

// MARK: - Semantic Palette (System Appearance Synced)

public enum AppColor {
    /// Semantic status green (adapts automatically to macOS Light, Dark, and Increased Contrast).
    public static let statusSuccess: Color = .green

    /// Semantic status amber/orange (adapts automatically to macOS Light, Dark, and Increased Contrast).
    public static let statusWarning: Color = .orange

    public static let successGradient = LinearGradient(
        colors: [
            Color(red: 0.20, green: 0.78, blue: 0.35),
            Color(red: 0.12, green: 0.62, blue: 0.28)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    public static let warningGradient = LinearGradient(
        colors: [
            Color(red: 1.00, green: 0.62, blue: 0.04),
            Color(red: 0.90, green: 0.46, blue: 0.00)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    /// Adjusts foreground legibility of semantic accent colors on light vs dark glass surfaces.
    public static func accessibleForeground(_ base: Color, for colorScheme: ColorScheme) -> Color {
        if base == .secondary {
            return .secondary
        }
        if #available(macOS 15, *) {
            return colorScheme == .light
                ? base.mix(with: .black, by: 0.22)
                : base.mix(with: .white, by: 0.12)
        }
        return base
    }
}

// MARK: - Adaptive Detail Canvas Background

/// Provides an appearance-aware macOS backdrop behind detail `ScrollView` content so Liquid Glass
/// cards maintain crisp optical separation in both Light Mode and Dark Mode, while respecting
/// the macOS "Reduce transparency" accessibility setting.
public struct AdaptiveCanvasBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init() {}

    public var body: some View {
        ZStack {
            Color(nsColor: colorScheme == .light ? .underPageBackgroundColor : .windowBackgroundColor)

            if !reduceTransparency {
                LinearGradient(
                    colors: [
                        Color.accentColor.opacity(colorScheme == .light ? 0.04 : 0.07),
                        Color.clear,
                        Color.indigo.opacity(colorScheme == .light ? 0.03 : 0.05)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: - Liquid Glass Container

/// Wraps sibling glass elements in `GlassEffectContainer` on macOS 26+ so glass surfaces share
/// a unified optical sampling region and can blend/morph smoothly.
public struct GlassGroup<Content: View>: View {
    public let spacing: CGFloat
    @ViewBuilder public let content: () -> Content

    public init(spacing: CGFloat = 16, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    public var body: some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

// MARK: - Liquid Glass Card

/// Primary section container using native `.glassEffect` on macOS 26+ with appearance-aware edge
/// definition for both Light and Dark themes, and solid control surfaces when Reduce Transparency is on.
public struct GlassCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public let cornerRadius: CGFloat
    public let padding: CGFloat
    public let tint: Color?
    @ViewBuilder public let content: () -> Content

    private var borderStrokeColor: Color {
        colorScheme == .light
            ? Color.black.opacity(0.07)
            : Color.white.opacity(0.10)
    }

    public init(
        cornerRadius: CGFloat = 16,
        padding: CGFloat = 18,
        tint: Color? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.cornerRadius = cornerRadius
        self.padding = padding
        self.tint = tint
        self.content = content
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let base = content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)

        if reduceTransparency {
            base
                .background(Color(nsColor: .controlBackgroundColor), in: shape)
                .overlay(shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
        } else if #available(macOS 26, *) {
            Group {
                if let tint {
                    base.glassEffect(.regular.tint(tint), in: .rect(cornerRadius: cornerRadius))
                } else {
                    base.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
                }
            }
            .overlay(shape.strokeBorder(borderStrokeColor, lineWidth: 0.75))
            .shadow(
                color: Color.black.opacity(colorScheme == .light ? 0.04 : 0.16),
                radius: colorScheme == .light ? 6 : 10,
                x: 0,
                y: 2
            )
        } else {
            base
                .background {
                    shape
                        .fill(tint.map { $0.opacity(colorScheme == .light ? 0.06 : 0.10) } ?? .clear)
                        .background(
                            colorScheme == .light ? .thickMaterial : .regularMaterial,
                            in: shape
                        )
                }
                .overlay(shape.strokeBorder(borderStrokeColor, lineWidth: 1))
                .shadow(
                    color: Color.black.opacity(colorScheme == .light ? 0.04 : 0.14),
                    radius: 6,
                    x: 0,
                    y: 2
                )
        }
    }
}

// MARK: - Interactive Liquid Glass Tile

/// Tappable selection card using interactive Liquid Glass (`.interactive()`) with adaptive
/// Light and Dark mode selection contrast.
public struct SelectableGlassTile<Content: View>: View {
    public let isSelected: Bool
    public let tint: Color
    public let cornerRadius: CGFloat
    public let action: () -> Void
    @ViewBuilder public let content: () -> Content

    public init(
        isSelected: Bool,
        tint: Color = .accentColor,
        cornerRadius: CGFloat = 14,
        action: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.isSelected = isSelected
        self.tint = tint
        self.cornerRadius = cornerRadius
        self.action = action
        self.content = content
    }

    public var body: some View {
        Button(action: action) {
            content()
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .modifier(InteractiveTileGlassModifier(isSelected: isSelected, tint: tint, cornerRadius: cornerRadius))
    }
}

private struct InteractiveTileGlassModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let isSelected: Bool
    let tint: Color
    let cornerRadius: CGFloat

    private var strokeColor: Color {
        if isSelected {
            return tint.opacity(colorScheme == .light ? 0.70 : 0.55)
        }
        return colorScheme == .light ? Color.black.opacity(0.08) : Color.white.opacity(0.10)
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        if reduceTransparency {
            content
                .background(
                    shape.fill(isSelected ? tint.opacity(colorScheme == .light ? 0.12 : 0.20) : Color(nsColor: .controlBackgroundColor))
                )
                .overlay(shape.strokeBorder(strokeColor, lineWidth: isSelected ? 1.5 : 1))
        } else if #available(macOS 26, *) {
            content
                .glassEffect(
                    isSelected
                        ? .regular.tint(tint.opacity(colorScheme == .light ? 0.18 : 0.28)).interactive()
                        : .regular.interactive(),
                    in: .rect(cornerRadius: cornerRadius)
                )
                .overlay(shape.strokeBorder(strokeColor, lineWidth: isSelected ? 1.5 : 0.75))
        } else {
            content
                .background(
                    shape
                        .fill(isSelected ? tint.opacity(colorScheme == .light ? 0.12 : 0.18) : Color.clear)
                        .background(colorScheme == .light ? .thickMaterial : .regularMaterial, in: shape)
                )
                .overlay(shape.strokeBorder(strokeColor, lineWidth: isSelected ? 1.5 : 1))
        }
    }
}

// MARK: - Liquid Glass Action Button

public struct GlassActionButton<LabelContent: View>: View {
    public let isProminent: Bool
    public let tint: Color?
    public let controlSize: ControlSize
    public let action: () -> Void
    @ViewBuilder public let label: () -> LabelContent

    public init(
        isProminent: Bool = false,
        tint: Color? = nil,
        controlSize: ControlSize = .regular,
        action: @escaping () -> Void,
        @ViewBuilder label: @escaping () -> LabelContent
    ) {
        self.isProminent = isProminent
        self.tint = tint
        self.controlSize = controlSize
        self.action = action
        self.label = label
    }

    public var body: some View {
        if #available(macOS 26, *) {
            if isProminent {
                Button(action: action, label: label)
                    .buttonStyle(.glassProminent)
                    .tint(tint)
                    .controlSize(controlSize)
            } else {
                Button(action: action, label: label)
                    .buttonStyle(.glass)
                    .tint(tint)
                    .controlSize(controlSize)
            }
        } else {
            if isProminent {
                Button(action: action, label: label)
                    .buttonStyle(.borderedProminent)
                    .tint(tint ?? .accentColor)
                    .controlSize(controlSize)
            } else {
                Button(action: action, label: label)
                    .buttonStyle(.bordered)
                    .tint(tint)
                    .controlSize(controlSize)
            }
        }
    }
}

// MARK: - Apple System Settings Icon Squircle

public struct IconSquircle: View {
    @Environment(\.colorScheme) private var colorScheme

    public let icon: String
    public let gradient: LinearGradient
    public let size: CGFloat

    public init(icon: String, gradient: LinearGradient, size: CGFloat = 28) {
        self.icon = icon
        self.gradient = gradient
        self.size = size
    }

    public init(icon: String, color: Color, size: CGFloat = 28) {
        self.icon = icon
        self.gradient = LinearGradient(
            colors: [color.opacity(0.86), color],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        self.size = size
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)

        ZStack {
            shape
                .fill(gradient)
                .frame(width: size, height: size)
                .overlay(
                    shape.strokeBorder(
                        Color.white.opacity(colorScheme == .light ? 0.28 : 0.16),
                        lineWidth: 0.75
                    )
                )
                .shadow(
                    color: Color.black.opacity(colorScheme == .light ? 0.10 : 0.22),
                    radius: 1.5,
                    x: 0,
                    y: 1
                )

            Image(systemName: icon)
                .font(.system(size: size * 0.50, weight: .semibold))
                .foregroundStyle(.white)
                .symbolRenderingMode(.hierarchical)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - macOS System Settings Row

public struct SettingRow<TrailingContent: View>: View {
    public let icon: String
    public let iconColor: Color
    public let title: String
    public let subtitle: String?
    @ViewBuilder public let trailing: () -> TrailingContent

    public init(
        icon: String,
        iconColor: Color,
        title: String,
        subtitle: String? = nil,
        @ViewBuilder trailing: @escaping () -> TrailingContent
    ) {
        self.icon = icon
        self.iconColor = iconColor
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing
    }

    public var body: some View {
        HStack(alignment: .center, spacing: 12) {
            IconSquircle(icon: icon, color: iconColor, size: 26)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)

                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 16)

            trailing()
                .toggleStyle(.switch)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Section Header

public struct GlassSectionHeader: View {
    public let title: String
    public let subtitle: String?
    public let icon: String
    public let iconColor: Color

    public init(title: String, subtitle: String? = nil, icon: String, iconColor: Color = .accentColor) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.iconColor = iconColor
    }

    public var body: some View {
        HStack(alignment: .center, spacing: 10) {
            IconSquircle(icon: icon, color: iconColor, size: 28)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)

                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)
        }
    }
}

// MARK: - Status Pill / Badge

/// Semantic status capsule with high-contrast legibility in both Light Mode and Dark Mode.
public struct GlassBadge: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public let text: String
    public let icon: String?
    public let color: Color
    public let prominentGlass: Bool

    public init(
        text: String,
        icon: String? = nil,
        color: Color = AppColor.statusSuccess,
        prominentGlass: Bool = false
    ) {
        self.text = text
        self.icon = icon
        self.color = color
        self.prominentGlass = prominentGlass
    }

    public var body: some View {
        let resolvedForeground = AppColor.accessibleForeground(color, for: colorScheme)
        let fillOpacity = colorScheme == .light ? 0.14 : 0.18
        let strokeOpacity = colorScheme == .light ? 0.28 : 0.32

        let label = HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.caption2.weight(.semibold))
            }
            Text(text)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
        }
        .foregroundStyle(resolvedForeground)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)

        if prominentGlass, !reduceTransparency, #available(macOS 26, *) {
            label
                .glassEffect(.regular.tint(color.opacity(fillOpacity)), in: .capsule)
        } else {
            label
                .background(color.opacity(fillOpacity), in: Capsule())
                .overlay(Capsule().strokeBorder(color.opacity(strokeOpacity), lineWidth: 0.75))
        }
    }
}

// MARK: - Status Indicator Dot

public struct StatusDot: View {
    @Environment(\.colorScheme) private var colorScheme

    public let color: Color
    public let isPulsing: Bool

    public init(color: Color, isPulsing: Bool = false) {
        self.color = color
        self.isPulsing = isPulsing
    }

    public var body: some View {
        let resolvedColor = AppColor.accessibleForeground(color, for: colorScheme)

        ZStack {
            if isPulsing {
                Circle()
                    .fill(resolvedColor.opacity(0.22))
                    .frame(width: 14, height: 14)
            }

            Circle()
                .fill(resolvedColor)
                .frame(width: 8, height: 8)
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

// MARK: - Refresh Symbol

public struct SpinningRefreshIcon: View {
    public let systemName: String
    public let size: CGFloat
    public let isRefreshing: Bool

    // Plain `State` storage instead of the `@State` attribute: with the macOS 27 SDK
    // `@State` is a SwiftUI macro whose plugin ships only with Xcode, so the attribute
    // form fails to build with Command Line Tools alone.
    private let fallbackAngleState = State(initialValue: 0.0)

    private var fallbackAngle: Double {
        get { fallbackAngleState.wrappedValue }
        nonmutating set { fallbackAngleState.wrappedValue = newValue }
    }

    public init(systemName: String = "arrow.clockwise", size: CGFloat = 13, isRefreshing: Bool) {
        self.systemName = systemName
        self.size = size
        self.isRefreshing = isRefreshing
    }

    public var body: some View {
        if #available(macOS 15, *) {
            Image(systemName: systemName)
                .font(.system(size: size, weight: .medium))
                .symbolEffect(.rotate, isActive: isRefreshing)
        } else {
            Image(systemName: systemName)
                .font(.system(size: size, weight: .medium))
                .rotationEffect(.degrees(fallbackAngle))
                .task(id: isRefreshing) {
                    guard isRefreshing else {
                        fallbackAngle = 0
                        return
                    }
                    while !Task.isCancelled && isRefreshing {
                        fallbackAngle = (fallbackAngle + 12).truncatingRemainder(dividingBy: 360)
                        try? await Task.sleep(nanoseconds: 16_000_000)
                    }
                    fallbackAngle = 0
                }
        }
    }
}
