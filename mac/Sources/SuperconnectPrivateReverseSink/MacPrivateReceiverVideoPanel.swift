import SwiftUI
import SuperconnectDesignSystem

struct MacPrivateReceiverVideoPanel<VideoContent: View>: View {
    let projection: MacPrivateReceiverDashboardProjection
    let minimumHeight: Double
    let aspectRatio: Double
    private let videoContent: VideoContent

    init(
        projection: MacPrivateReceiverDashboardProjection,
        minimumHeight: Double,
        aspectRatio: Double,
        @ViewBuilder videoContent: () -> VideoContent
    ) {
        self.projection = projection
        self.minimumHeight = minimumHeight
        self.aspectRatio = aspectRatio
        self.videoContent = videoContent()
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: SuperconnectTheme.radiusLarge, style: .continuous)
                .fill(SuperconnectTheme.videoBackdrop)

            videoContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(
                    RoundedRectangle(cornerRadius: SuperconnectTheme.radiusLarge, style: .continuous)
                )

            if projection.surface.mode == .active {
                activeChrome
            } else {
                inactiveBackdrop
                stateOverlay
            }
        }
        .aspectRatio(CGFloat(aspectRatio), contentMode: .fit)
        .frame(maxWidth: .infinity, minHeight: CGFloat(minimumHeight))
        .clipShape(RoundedRectangle(cornerRadius: SuperconnectTheme.radiusLarge, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: SuperconnectTheme.radiusLarge, style: .continuous)
                .stroke(Color.white.opacity(0.1), lineWidth: 1)
        }
        .shadow(color: Color.black.opacity(0.08), radius: 14, y: 5)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("接收画面：\(projection.surface.title)")
    }

    private var inactiveBackdrop: some View {
        ZStack {
            LinearGradient(
                colors: [Color.white.opacity(0.035), Color.clear, Color.black.opacity(0.22)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Circle()
                .stroke(projection.tone.dashboardColor.opacity(0.16), lineWidth: 1)
                .frame(width: 280, height: 280)
                .offset(x: 190, y: -130)
            Circle()
                .fill(projection.tone.dashboardColor.opacity(0.06))
                .frame(width: 190, height: 190)
                .offset(x: -240, y: 150)
        }
        .allowsHitTesting(false)
    }

    private var stateOverlay: some View {
        VStack(spacing: 12) {
            Image(systemName: projection.surface.icon)
                .font(.system(size: 25, weight: .medium))
                .foregroundStyle(projection.tone.dashboardColor)
                .frame(width: 52, height: 52)
                .background(Color.white.opacity(0.07), in: Circle())
                .overlay { Circle().stroke(Color.white.opacity(0.1), lineWidth: 1) }

            VStack(spacing: 6) {
                Text(projection.surface.title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                Text(projection.surface.detail)
                    .font(.subheadline)
                    .foregroundStyle(Color.white.opacity(0.72))
                if let guidance = projection.surface.guidance {
                    Text(guidance)
                        .font(.caption)
                        .foregroundStyle(Color.white.opacity(0.52))
                        .padding(.top, 2)
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 430)
        }
        .padding(30)
    }

    private var activeChrome: some View {
        VStack {
            Spacer()
            HStack(spacing: 8) {
                Circle()
                    .fill(projection.tone.dashboardColor)
                    .frame(width: 8, height: 8)
                Text(projection.surface.title)
                    .font(.caption.weight(.medium))
                Spacer()
                Image(systemName: "display")
                    .foregroundStyle(Color.white.opacity(0.58))
                Text("接收画面")
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.7))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(.black.opacity(0.5))
        }
    }
}
