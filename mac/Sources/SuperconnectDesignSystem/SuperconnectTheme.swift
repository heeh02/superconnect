import SwiftUI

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
