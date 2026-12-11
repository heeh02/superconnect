/// Deterministic responsive policy shared by the SwiftUI view and layout tests.
public enum MacPrivateReceiverDashboardLayoutMode: Equatable, Sendable {
    case split
    case stacked
}

public struct MacPrivateReceiverDashboardLayoutPlan: Equatable, Sendable {
    public let mode: MacPrivateReceiverDashboardLayoutMode
    public let contentPadding: Double
    public let sectionSpacing: Double
    public let detailWidth: Double?
    public let videoAspectRatio: Double
    public let videoMinimumHeight: Double
    public let maximumContentWidth: Double
    public let allowsVerticalScrolling: Bool
}

public enum MacPrivateReceiverDashboardLayoutPolicy {
    public static let minimumWidth: Double = 520
    public static let minimumHeight: Double = 460
    public static let splitThreshold: Double = 800

    public static func mode(forWidth width: Double) -> MacPrivateReceiverDashboardLayoutMode {
        width >= splitThreshold ? .split : .stacked
    }

    public static func plan(
        forWidth width: Double,
        height: Double,
        videoWidth: Double = 0,
        videoHeight: Double = 0
    ) -> MacPrivateReceiverDashboardLayoutPlan {
        let mode = mode(forWidth: width)
        let padding: Double
        if width >= 1_100 {
            padding = 24
        } else if width >= 840 {
            padding = 20
        } else {
            padding = 16
        }

        let detailWidth: Double? = switch mode {
        case .split:
            min(344, max(300, width * 0.29))
        case .stacked:
            nil
        }

        let videoAspectRatio: Double
        if videoWidth.isFinite, videoHeight.isFinite,
           (16...8_192).contains(videoWidth),
           (16...8_192).contains(videoHeight) {
            videoAspectRatio = videoWidth / videoHeight
        } else {
            videoAspectRatio = 1.6
        }

        return .init(
            mode: mode,
            contentPadding: padding,
            sectionSpacing: height < 560 ? 14 : 18,
            detailWidth: detailWidth,
            videoAspectRatio: videoAspectRatio,
            videoMinimumHeight: height < 600 ? 260 : 300,
            maximumContentWidth: 1_280,
            allowsVerticalScrolling: true
        )
    }
}
