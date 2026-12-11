import SwiftUI
import SuperconnectDesignSystem

/// Read-only receiver workspace. The caller supplies already-authorized video content; this view
/// never opens a window, starts a listener, accepts a peer, submits media or claims presentation.
public struct MacPrivateReceiverDashboardView<VideoContent: View>: View {
    public let presentation: MacPrivateReceiverDashboardPresentation
    private let videoContent: VideoContent

    public init(
        presentation: MacPrivateReceiverDashboardPresentation,
        @ViewBuilder videoContent: () -> VideoContent
    ) {
        self.presentation = presentation
        self.videoContent = videoContent()
    }

    public var body: some View {
        GeometryReader { geometry in
            let plan = MacPrivateReceiverDashboardLayoutPolicy.plan(
                forWidth: Double(geometry.size.width),
                height: Double(geometry.size.height),
                videoWidth: Double(presentation.snapshot.videoWidth),
                videoHeight: Double(presentation.snapshot.videoHeight)
            )
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: CGFloat(plan.sectionSpacing)) {
                    MacPrivateReceiverDashboardHeader(
                        projection: projection,
                        layoutMode: plan.mode
                    )
                    workspace(plan: plan)
                }
                .padding(CGFloat(plan.contentPadding))
                .frame(maxWidth: CGFloat(plan.maximumContentWidth), alignment: .topLeading)
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .scrollIndicators(.automatic)
        }
        .frame(
            minWidth: MacPrivateReceiverDashboardLayoutPolicy.minimumWidth,
            minHeight: MacPrivateReceiverDashboardLayoutPolicy.minimumHeight
        )
        .background(SuperconnectTheme.canvas)
        .tint(SuperconnectTheme.accent)
    }

    private var projection: MacPrivateReceiverDashboardProjection {
        MacPrivateReceiverDashboardProjection(presentation)
    }

    @ViewBuilder
    private func workspace(plan: MacPrivateReceiverDashboardLayoutPlan) -> some View {
        switch plan.mode {
        case .split:
            HStack(alignment: .top, spacing: CGFloat(plan.sectionSpacing)) {
                videoPanel(plan: plan)
                    .frame(maxWidth: .infinity)
                MacPrivateReceiverEvidenceColumn(projection: projection)
                    .frame(width: plan.detailWidth.map { CGFloat($0) })
            }
        case .stacked:
            VStack(alignment: .leading, spacing: CGFloat(plan.sectionSpacing)) {
                videoPanel(plan: plan)
                MacPrivateReceiverEvidenceColumn(projection: projection)
            }
        }
    }

    private func videoPanel(
        plan: MacPrivateReceiverDashboardLayoutPlan
    ) -> some View {
        MacPrivateReceiverVideoPanel(
            projection: projection,
            minimumHeight: plan.videoMinimumHeight,
            aspectRatio: plan.videoAspectRatio
        ) {
            videoContent
        }
    }
}

public extension MacPrivateReceiverDashboardView where VideoContent == EmptyView {
    init(presentation: MacPrivateReceiverDashboardPresentation) {
        self.init(presentation: presentation) { EmptyView() }
    }
}
