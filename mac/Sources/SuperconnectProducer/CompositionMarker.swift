/// Release-artifact proof tied to the real baseline virtual extend-display configuration.
@_cdecl("sc_mac_baseline_extend_display_marker")
@inline(never)
public func macBaselineExtendDisplayCompositionMarker() -> UInt32 {
    let config = VirtualDisplayConfig()
    return UInt32(truncatingIfNeeded: config.pointWidth)
        ^ UInt32(truncatingIfNeeded: config.pointHeight)
        ^ UInt32(truncatingIfNeeded: config.scale)
}
