import SwiftUI

/// Native material for navigation chrome only. Video surfaces and content cards remain opaque;
/// accessibility preferences always select the shared solid palette instead of translucency.
public struct SuperconnectNavigationSurface: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    public init() {}

    public var body: some View {
        Group {
            if reduceTransparency || contrast == .increased {
                SuperconnectTheme.sidebar
            } else {
                Rectangle()
                    .fill(.regularMaterial)
                    .overlay(SuperconnectTheme.sidebar.opacity(0.35))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Shared visual treatment for collaboration cards. This module contains no product tier,
/// entitlement, transport, media or window-lifecycle behavior, so every composition can use it.
public struct SuperconnectCardStyle: GroupBoxStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            configuration.label
                .font(.headline)
                .foregroundStyle(.primary)
            configuration.content
        }
        .padding(SuperconnectTheme.padding)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(
            SuperconnectTheme.surface,
            in: RoundedRectangle(cornerRadius: SuperconnectTheme.radius)
        )
        .overlay {
            RoundedRectangle(cornerRadius: SuperconnectTheme.radius)
                .stroke(SuperconnectTheme.outline, lineWidth: 1)
        }
    }
}
