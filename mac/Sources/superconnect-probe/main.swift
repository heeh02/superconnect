import Foundation
import CoreGraphics
import AppKit
import SuperconnectProducer
import CGVirtualDisplayPrivate

// Phase 1 probe.
//
//   swift run superconnect-probe                       # step A only (no TCC)
//   swift run superconnect-probe --capture             # + capture & encode 5s
//   swift run superconnect-probe --capture --seconds 8 --fps 60 --bitrate 30000000
//
// Step A validates the private virtual-display API via CoreGraphics (no TCC).
// Step B validates ScreenCaptureKit enumeration + capture + VideoToolbox encode
// (needs Screen Recording permission).

let argv = CommandLine.arguments
func hasFlag(_ name: String) -> Bool { argv.contains(name) }
func value(_ name: String) -> String? {
    guard let i = argv.firstIndex(of: name), i + 1 < argv.count else { return nil }
    return argv[i + 1]
}

// `--stream` used to write unauthenticated FrameCodec bytes directly to a TCP socket. That is not
// a valid Superconnect peer and must fail before creating a display, asking for TCC, or opening a
// network connection. Secure media diagnostics belong to the authenticated Session test consumer.
if argv.dropFirst().contains(where: { $0 == "--stream" || $0.hasPrefix("--stream=") }) {
    print("[probe] --stream is unsupported; it sent unauthenticated bytes. Use the Superconnect app's authenticated Session path.")
    exit(2)
}

if hasFlag("--help") || hasFlag("-h") {
    print("""
    Usage: superconnect-probe [options]
      --capture                 capture and H.264-encode the virtual display
      --seconds N               capture duration (default: 5)
      --fps N                   encoder frame rate (default: 60)
      --bitrate BPS             encoder bitrate (default: 20000000)
      --hdrdump                 characterize virtual-display EDR
      --rottest                 test in-place virtual-display rotation
      --recreatetest            test rotation by recreating the display
      --stream TARGET           unsupported; use the app's authenticated Session path
    """)
    exit(0)
}

// ─────────────── HDR diagnostic: can a CGVirtualDisplay report EDR > 1.0? ───────────
//   swift run superconnect-probe --hdrdump
// Bounded: a few sequential create/teardown cycles (NOT a runaway sweep).
if hasFlag("--hdrdump") {
    func edr(_ id: CGDirectDisplayID) -> (Double, Double) {
        for s in NSScreen.screens
        where (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == id {
            return (s.maximumExtendedDynamicRangeColorComponentValue,
                    s.maximumPotentialExtendedDynamicRangeColorComponentValue)
        }
        return (-1, -1)
    }
    let main = CGMainDisplayID()
    let me = edr(main)
    print("[hdrdump] built-in main display \(main): EDR max=\(me.0) potential=\(me.1)  (>1.0 = the Mac CAN show HDR)")

    func test(_ label: String, isRef: Bool, tf: Int?, dumpInfo: Bool) {
        let d = CGVirtualDisplayDescriptor()
        d.queue = DispatchQueue.global(qos: .userInteractive)
        d.name = "HDRProbe"
        d.maxPixelsWide = 2880; d.maxPixelsHigh = 1920
        d.sizeInMillimeters = CGSize(width: 290, height: 190)
        d.productID = 0x53; d.vendorID = 0x43; d.serialNum = 1
        d.redPrimary = CGPoint(x: 0.708, y: 0.292); d.greenPrimary = CGPoint(x: 0.170, y: 0.797)
        d.bluePrimary = CGPoint(x: 0.131, y: 0.046); d.whitePoint = CGPoint(x: 0.3127, y: 0.3290)
        let disp = CGVirtualDisplay(descriptor: d)
        let s = CGVirtualDisplaySettings()
        s.hiDPI = 1; s.isReference = isRef
        let m = CGVirtualDisplayMode(width: 2880, height: 1920, refreshRate: 60)
        if let tf = tf { m.setValue(NSNumber(value: tf), forKey: "transferFunction") }
        s.modes = [m]
        _ = disp.apply(s)
        let id = disp.displayID
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        let e = edr(id)
        print("[\(label)] id=\(id) isRef=\(isRef) tf=\(tf.map(String.init) ?? "nil") → EDR max=\(e.0) potential=\(e.1)")
        if dumpInfo, let info = d.value(forKey: "displayInfo") {
            print("  descriptor.displayInfo keys = \((info as? [String: Any])?.keys.sorted() ?? [])")
            print("  descriptor.displayInfo = \(info)")
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))   // let teardown settle
    }
    test("baseline", isRef: false, tf: nil, dumpInfo: false)
    test("ref-only", isRef: true, tf: nil, dumpInfo: true)
    test("ref+tf16(PQ)", isRef: true, tf: 16, dumpInfo: false)
    test("ref+tf18(HLG)", isRef: true, tf: 18, dumpInfo: false)
    test("ref+tf2", isRef: true, tf: 2, dumpInfo: false)
    print("[hdrdump] done")
    exit(0)
}

// ─────────────── #58 rotation: WHY does the in-place mode switch fail? ───────────────
//   swift run superconnect-probe --rottest
// Headless (no TCC, no tablet): create the app's exact LANDSCAPE virtual display, dump its full
// mode list, then attempt the in-place PORTRAIT switch exactly as HostConnection.setMode does —
// under all three CGConfigureOption scopes — logging each step. Tells us (a) is the portrait mode
// even listed, and (b) does ANY scope actually switch a virtual display in place.
if hasFlag("--rottest") {
    let cfg = VirtualDisplayConfig(pointWidth: 1440, pointHeight: 960, scale: 2, refreshRate: 120)
    let vdr = VirtualDisplay(cfg)
    Thread.sleep(forTimeInterval: 0.8)
    let did = vdr.displayID
    let mi0 = vdr.modeInfo()
    print("[rot] landscape vd id=\(did) pt=\(mi0.pointW)×\(mi0.pointH) px=\(mi0.pixelW)×\(mi0.pixelH) mirrored=\(vdr.isMirrored())")

    let opts = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
    let modes = (CGDisplayCopyAllDisplayModes(did, opts) as? [CGDisplayMode]) ?? []
    print("[rot] all listed modes (count=\(modes.count)):")
    for m in modes {
        print("[rot]   pt=\(m.width)×\(m.height) px=\(m.pixelWidth)×\(m.pixelHeight) @\(Int(m.refreshRate)) gui=\(m.isUsableForDesktopGUI())")
    }
    let candidates = modes.filter { $0.width == 960 && $0.pixelWidth == 1920 }
    print("[rot] portrait candidates (w==960 && px==1920) = \(candidates.count)")
    guard let target = candidates.max(by: { $0.refreshRate < $1.refreshRate }) else {
        print("[rot] VERDICT: portrait mode is NOT listed → macOS won't expose the 90°-swapped mode for a virtual display. In-place switch is impossible; rotation must RECREATE the display.")
        exit(0)
    }
    func trySwitch(_ scope: CGConfigureOption, _ label: String) {
        var ref: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&ref) == .success, let ref else { print("[rot] [\(label)] begin FAILED"); return }
        let r1 = CGConfigureDisplayWithDisplayMode(ref, did, target, nil)
        CGConfigureDisplayMirrorOfDisplay(ref, did, kCGNullDirectDisplay)
        let r2 = CGCompleteDisplayConfiguration(ref, scope)
        Thread.sleep(forTimeInterval: 0.9)
        let mi = vdr.modeInfo()
        let ok = (mi.pointW == 960)
        print("[rot] [\(label)] configErr=\(r1.rawValue) completeErr=\(r2.rawValue) → now pt=\(mi.pointW)×\(mi.pointH) px=\(mi.pixelW)×\(mi.pixelH)  \(ok ? "✅ SWITCHED" : "✗ unchanged")")
    }
    trySwitch(.forSession, "forSession")
    trySwitch(.permanently, "permanently")
    trySwitch(.forAppOnly, "forAppOnly")
    print("[rot] done.")
    exit(0)
}

// ─────────────── #58 rotation via RECREATE (the viable path) ─────────────────────────
//   swift run superconnect-probe --recreatetest
// Headless (no TCC): create the LANDSCAPE display, release it (rotation), then create the PORTRAIT
// display with a FRESH serial. Confirms a fresh-identity display comes up EXTENDED (not the
// remembered MIRROR that the old same-serial recreate produced).
if hasFlag("--recreatetest") {
    func make(_ label: String, _ pw: Int, _ ph: Int, _ serial: UInt32) -> VirtualDisplay {
        let cfg = VirtualDisplayConfig(pointWidth: pw, pointHeight: ph, scale: 2, refreshRate: 120, serial: serial)
        let vd = VirtualDisplay(cfg)
        Thread.sleep(forTimeInterval: 1.0)
        let mi = vd.modeInfo()
        print("[recreate] \(label) serial=\(serial) id=\(vd.displayID) pt=\(mi.pointW)×\(mi.pointH) px=\(mi.pixelW)×\(mi.pixelH) active=\(vd.isActiveInCoreGraphics()) mirrored=\(vd.isMirrored())")
        return vd
    }
    var vd: VirtualDisplay? = make("landscape", 1440, 960, 1)
    print("[recreate] --- rotate: release landscape, create portrait with a FRESH serial ---")
    vd = nil                                   // release → CGVirtualDisplay deallocates → display removed
    Thread.sleep(forTimeInterval: 1.0)
    vd = make("portrait ", 960, 1440, 2)
    let mi = vd!.modeInfo()
    let good = mi.pointW == 960 && mi.pointH == 1440 && !vd!.isMirrored() && vd!.isActiveInCoreGraphics()
    print("[recreate] VERDICT: \(good ? "✅ recreate+fresh-serial WORKS — portrait, extended, active" : "✗ still wrong (mirrored/inactive/wrong dims)")")
    exit(0)
}

let doCapture = hasFlag("--capture")
let seconds = Double(value("--seconds") ?? "5") ?? 5
let fps = Int(value("--fps") ?? "60") ?? 60
let bitrate = Int(value("--bitrate") ?? "20000000") ?? 20_000_000

// ─────────────── HiDPI characterization (no TCC needed) ────────────────────
//   swift run superconnect-probe --modew 1280 --modeh 800 --maxw 2560 --maxh 1600 --hidpi 1
if let mwS = value("--modew") {
    let mw = Int(mwS) ?? 1280
    let mh = Int(value("--modeh") ?? "800") ?? 800
    let maxw = Int(value("--maxw") ?? String(mw)) ?? mw
    let maxh = Int(value("--maxh") ?? String(mh)) ?? mh
    let hidpi = (value("--hidpi") ?? "1") == "1"
    let vd = VirtualDisplay(name: "exp", modeWidth: mw, modeHeight: mh,
                            maxPixelsWide: maxw, maxPixelsHigh: maxh, hiDPI: hidpi)
    Thread.sleep(forTimeInterval: 0.7)
    let b = vd.bounds()
    let mi = vd.modeInfo()
    print("[exp] mode=\(mw)×\(mh) max=\(maxw)×\(maxh) hidpi=\(hidpi) → id=\(vd.displayID) active=\(vd.isActiveInCoreGraphics()) mirrored=\(vd.isMirrored())")
    print("[exp]   bounds(pts)=\(Int(b.width))×\(Int(b.height))  modePoints=\(mi.pointW)×\(mi.pointH)  backingPixels=\(mi.pixelW)×\(mi.pixelH)")
    exit(0)
}

// ───────────────────────── Step A: virtual display ─────────────────────────
print("[probe] === step A: virtual display (risk #1, no TCC) ===")
// Custom backing/refresh: --vw 2880 --vh 1920 --vfps 120 (backing pixels; HiDPI 2×)
var vdCfg = VirtualDisplayConfig()
if let vw = Int(value("--vw") ?? "0"), let vh = Int(value("--vh") ?? "0"), vw > 0, vh > 0 {
    vdCfg.pointWidth = vw / 2; vdCfg.pointHeight = vh / 2
    vdCfg.refreshRate = Double(value("--vfps") ?? "60") ?? 60
}
print("[probe] creating CGVirtualDisplay \(vdCfg.pointWidth * vdCfg.scale)×\(vdCfg.pointHeight * vdCfg.scale)@\(Int(vdCfg.refreshRate)) HiDPI …")
let vd = VirtualDisplay(vdCfg)
Thread.sleep(forTimeInterval: 0.7)

let active = vd.isActiveInCoreGraphics()
let mirrored = vd.isMirrored()
let bounds = vd.bounds()
let mi = vd.modeInfo()
print("[probe] displayID              = \(vd.displayID)")
print("[probe] active in CoreGraphics = \(active)")
print("[probe] mirrored               = \(mirrored)   (false ⇒ true extended display)")
print("[probe] logical points         = \(mi.pointW)×\(mi.pointH)  (bounds \(Int(bounds.width))×\(Int(bounds.height)) @ (\(Int(bounds.minX)),\(Int(bounds.minY))))")
print("[probe] backing pixels         = \(mi.pixelW)×\(mi.pixelH)  (HiDPI ⇒ 2× points)")

guard vd.displayID != 0, active, !mirrored else {
    print("[probe] ❌ step A FAIL — not an active extended display.")
    exit(1)
}
print("[probe] ✅ step A PASS — extended virtual display recognized by CoreGraphics.")

if !doCapture {
    print("[probe] (run with --capture to validate ScreenCaptureKit + VideoToolbox)")
    exit(0)
}

// ───────────────────────── Step B: capture + encode ────────────────────────
print("[probe] === step B: capture + encode (risk #1 capture half) ===")
if !ScreenCapture.hasScreenRecordingPermission() {
    print("[probe] ⚠️ Screen Recording permission not granted — requesting…")
    ScreenCapture.requestScreenRecordingPermission()
    print("[probe]   If capture yields 0 frames, grant it in:")
    print("[probe]   System Settings → Privacy & Security → Screen & System Audio Recording")
    print("[probe]   (enable your terminal), then re-run.")
}

final class Stats {
    private let lock = NSLock()
    private(set) var frames = 0, bytes = 0, keyframes = 0
    func add(bytes n: Int, keyframe: Bool) {
        lock.lock(); frames += 1; bytes += n; if keyframe { keyframes += 1 }; lock.unlock()
    }
    func snapshot() -> (Int, Int, Int) {
        lock.lock(); defer { lock.unlock() }; return (frames, bytes, keyframes)
    }
}
let stats = Stats()

let producer = Producer(virtualDisplay: vd, fps: fps, bitrate: bitrate)
producer.onError = { print("[probe] producer error: \($0)") }
producer.onEncoded = { au in
    stats.add(bytes: au.data.count, keyframe: au.isKeyframe)
}

print("[probe] capturing display \(vd.displayID) for \(Int(seconds))s @ \(fps)fps, bitrate \(bitrate / 1_000_000) Mbps …")
let sem = DispatchSemaphore(value: 0)
Task {
    do {
        try await producer.start()
    } catch {
        print("[probe] ❌ capture start failed: \(error.localizedDescription)")
        sem.signal()
        return
    }
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    await producer.stop()
    sem.signal()
}
sem.wait()

let (frames, bytes, keyframes) = stats.snapshot()
let avgFps = Double(frames) / seconds
let mbps = Double(bytes * 8) / seconds / 1_000_000
print("[probe] ── results ──")
print("[probe] frames encoded   = \(frames)  (~\(String(format: "%.1f", avgFps)) fps)")
print("[probe] keyframes        = \(keyframes)")
print("[probe] encoded bytes    = \(bytes)  (~\(String(format: "%.1f", mbps)) Mbps)")
if frames > 0 {
    print("[probe] ✅ step B PASS — ScreenCaptureKit enumerated & captured the virtual display; VideoToolbox produced an H.264 stream.")
    exit(0)
} else {
    print("[probe] ❌ step B — 0 frames. Almost certainly Screen Recording permission (TCC) is not granted to the terminal. Grant it and re-run.")
    exit(3)
}
