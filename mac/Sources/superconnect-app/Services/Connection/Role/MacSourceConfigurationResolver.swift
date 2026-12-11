import Foundation
import SuperconnectProducer

struct MacSourceTimingProfile: Equatable {
    let displayHz: Int
    let encodeFps: Int
}

/// Converts peer-reported display capabilities into Mac capture/encode driver configuration.
/// This is deliberately separate from session lifecycle: it owns no display, encoder or socket.
struct MacSourceConfigurationResolver {
    let maxFps: Int

    /// Keep the virtual display clock independent from the sustainable encoded-frame cadence.
    func timingProfile(
        from caps: [String: Any]?,
        lowLatency: Bool,
        codec: VideoCodec?
    ) -> MacSourceTimingProfile {
        let current = (caps?["refreshRate"] as? NSNumber)?.doubleValue ?? 60
        let reported = (caps?["refreshRateMax"] as? NSNumber)?.doubleValue ?? current
        let displayHz = max(30, min(Double(maxFps), reported))
        let transportCeil = Double(lowLatency ? 60 : maxFps)
        let codecCeil: Double = codec == .h264 ? 60 : .infinity
        let encodeFps = max(30, min(transportCeil, codecCeil, reported))
        return MacSourceTimingProfile(displayHz: Int(displayHz), encodeFps: Int(encodeFps))
    }

    /// Preserve native panel backing pixels while enforcing sane and encoder-safe bounds.
    func displayConfig(
        from caps: [String: Any]?,
        lowLatency: Bool,
        codec: VideoCodec?
    ) -> VirtualDisplayConfig {
        guard let caps,
              let rawWidth = (caps["screenWidth"] as? NSNumber)?.intValue,
              let rawHeight = (caps["screenHeight"] as? NSNumber)?.intValue,
              rawWidth >= 640,
              rawHeight >= 400 else {
            return VirtualDisplayConfig()
        }

        let scale = 2
        var pixelWidth = rawWidth
        var pixelHeight = rawHeight
        let maxEdge = 4096
        if max(pixelWidth, pixelHeight) > maxEdge {
            let factor = Double(maxEdge) / Double(max(pixelWidth, pixelHeight))
            pixelWidth = Int((Double(pixelWidth) * factor).rounded())
            pixelHeight = Int((Double(pixelHeight) * factor).rounded())
        }
        let step = 2 * scale
        pixelWidth -= pixelWidth % step
        pixelHeight -= pixelHeight % step
        let timing = timingProfile(from: caps, lowLatency: lowLatency, codec: codec)
        return VirtualDisplayConfig(
            pointWidth: pixelWidth / scale,
            pointHeight: pixelHeight / scale,
            scale: scale,
            refreshRate: Double(timing.displayHz)
        )
    }

    func codec(from caps: [String: Any]?) -> VideoCodec {
        if UserDefaults.standard.bool(forKey: "sc.forceH264") { return .h264 }
        let advertised = caps?["codecs"] as? [Any]
        if advertised?.compactMap({ $0 as? String }).contains("hevc") == true { return .hevc }
        return .h264
    }

    /// Private virtual displays currently have no EDR headroom, so HDR transport stays disabled.
    func hdrEnabled(from caps: [String: Any]?) -> Bool {
        _ = caps
        return false
    }
}
