import Foundation
import CoreGraphics
import AppKit
import SuperconnectCore
import SuperconnectMacPlatform
import SuperconnectProducer

// The Mac app.
//   swift run superconnect-mac                  # Phase 0: connectivity/handshake + RTT
//   swift run superconnect-mac --produce         # Extended display, view only
//   swift run superconnect-mac --produce --allow-control  # Explicit input opt-in
//   swift run superconnect-mac --produce --maxfps 60 --bitrate 30000000 --host 127.0.0.1 --port 8888
//
// In both modes the Mac is the TCP CLIENT, reaching the tablet's server through
// `hdc fport tcp:<port> tcp:<port>` over USB (or directly over LAN later).

let argv = CommandLine.arguments
setvbuf(stdout, nil, _IONBF, 0) // unbuffered stdout so logs appear live when redirected
func hasFlag(_ name: String) -> Bool { argv.contains(name) }
func value(_ name: String) -> String? {
    guard let i = argv.firstIndex(of: name), i + 1 < argv.count else { return nil }
    return argv[i + 1]
}

let host = value("--host") ?? "127.0.0.1"
let port = UInt16(value("--port") ?? "8888") ?? 8888
let bitrate = Int(value("--bitrate") ?? "50000000") ?? 50_000_000
let maxFps = Int(value("--maxfps") ?? "120") ?? 120   // cap; actual fps negotiated from the tablet's panel
let pairingRuntime: MacPairingRuntimeContext
do {
    pairingRuntime = try MacPairingRuntimeFactory.make(product: .commandLine)
} catch {
    fputs("[superconnect-mac] secure pairing identity unavailable\n", stderr)
    exit(78)
}

/// Tiny lock-guarded counter (onEncoded runs on the encoder queue, the stats
/// timer on another queue).
final class AtomicInt {
    private let lock = NSLock()
    private var v = 0
    func inc() { lock.lock(); v += 1; lock.unlock() }
    func get() -> Int { lock.lock(); defer { lock.unlock() }; return v }
}

/// Build a virtual-display config matching the tablet's native panel (from the
/// handshake caps): resolution, refresh rate, so the stream is 1:1 and as smooth
/// as the panel allows. Falls back to sensible defaults for unknown tablets.
func displayConfigFromCaps(_ caps: [String: Any]?, maxFps: Int) -> VirtualDisplayConfig {
    guard let caps,
          let sw = (caps["screenWidth"] as? NSNumber)?.intValue,
          let sh = (caps["screenHeight"] as? NSNumber)?.intValue,
          sw >= 640, sh >= 400 else {
        return VirtualDisplayConfig()
    }
    let scale = 2
    let reported = (caps["refreshRate"] as? NSNumber)?.doubleValue ?? 60
    let refresh = max(30, min(Double(maxFps), reported))
    return VirtualDisplayConfig(pointWidth: sw / scale, pointHeight: sh / scale,
                                scale: scale, refreshRate: refresh)
}

// The v1 video_config wire format currently permits H.264 SDR only.
let allowControl = hasFlag("--allow-control")
if hasFlag("--produce") {
    runProduce(host: host, port: port, bitrate: bitrate)
} else {
    runPing(host: host, port: port)
}

// ───────────────────────────── Phase 0: ping ───────────────────────────────
func runPing(host: String, port: UInt16) {
    print("[superconnect-mac] (ping) connecting to \(host):\(port) …")
    let transport = TcpTransport(host: host, port: port)
    let session = Session(
        transport: transport,
        role: "mac",
        localIdentity: pairingRuntime.localIdentity,
        secretStore: pairingRuntime.pairSecretStore,
        collaborationIntent: .init(projectionIntent: .init(inputPolicy: .viewOnly))
    )
    var pingsLeft = 3
    var shuttingDown = false

    session.onLog = { print("[session] \($0)") }
    session.onConnected = {
        print("[superconnect-mac] handshake OK. peer caps: \(session.peerCaps ?? [:])")
        session.sendPing()
        DispatchQueue.global().asyncAfter(deadline: .now() + 8) {
            fputs("[superconnect-mac] ping timeout\n", stderr)
            exit(2)
        }
    }
    session.onRTT = { rtt in
        print(String(format: "[superconnect-mac] RTT = %.3f ms", rtt))
        pingsLeft -= 1
        if pingsLeft <= 0 {
            shuttingDown = true
            session.sendBye()
            print("[superconnect-mac] done ✓")
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { exit(0) }
        } else {
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { session.sendPing() }
        }
    }
    session.onError = { fputs("[superconnect-mac] ERROR: \($0)\n", stderr); exit(1) }
    session.onClosed = { if shuttingDown { exit(0) }; fputs("[superconnect-mac] closed by peer\n", stderr); exit(1) }

    session.start()
    RunLoop.main.run()
}

// ─────────────────────────── Phase 1: produce ──────────────────────────────
func runProduce(host: String, port: UInt16, bitrate: Int) {
    print("[superconnect-mac] (produce) connecting to \(host):\(port) …")

    // Capture is mandatory. Input injection needs a separate explicit action.
    if !ScreenCapture.hasScreenRecordingPermission() {
        ScreenCapture.requestScreenRecordingPermission()
        fputs("[superconnect-mac] ⚠️ grant Screen Recording (System Settings → Privacy → Screen & System Audio Recording)\n", stderr)
    }
    if allowControl && !InputInjector.hasAccessibilityPermission() {
        InputInjector.requestAccessibilityPermission()
        fputs("[superconnect-mac] ⚠️ grant Accessibility (System Settings → Privacy → Accessibility) for input injection\n", stderr)
    }

    let transport = TcpTransport(host: host, port: port)
    let session = Session(
        transport: transport,
        role: "mac",
        localIdentity: pairingRuntime.localIdentity,
        secretStore: pairingRuntime.pairSecretStore,
        collaborationIntent: .init(projectionIntent: .init(
            inputPolicy: allowControl ? .remoteControl : .viewOnly
        ))
    )

    // Retained for the lifetime of the process so the virtual display stays attached.
    var virtualDisplay: VirtualDisplay?
    var producer: Producer?
    var injector: InputInjector?
    let frameCount = AtomicInt()

    session.onLog = { print("[session] \($0)") }

    session.onConnected = {
        print("[superconnect-mac] handshake OK. peer caps: \(session.peerCaps ?? [:])")
        let negCodec = VideoCodec.h264
        let cfg = displayConfigFromCaps(session.peerCaps, maxFps: maxFps)
        let vd = VirtualDisplay(cfg)
        virtualDisplay = vd
        if allowControl && session.allowsRemoteInput && InputInjector.hasAccessibilityPermission() {
            injector = InputInjector(displayID: vd.displayID)
        }
        let mi = vd.modeInfo()
        let negFps = Int(cfg.refreshRate)
        let actualHz = vd.currentRefreshRate()
        print("[superconnect-mac] virtual display \(vd.displayID): \(mi.pointW)×\(mi.pointH) pts, \(mi.pixelW)×\(mi.pixelH) backing @ \(negFps)Hz (macOS mode reports \(String(format: "%.0f", actualHz))Hz), codec \(negCodec.rawValue)")
        let vb = vd.bounds()
        print("[superconnect-mac] display global bounds: origin=(\(Int(vb.minX)),\(Int(vb.minY))) size=\(Int(vb.width))×\(Int(vb.height)) pts  ← touches map into this rect")

        let prod = Producer(virtualDisplay: vd, fps: negFps, bitrate: bitrate, codec: negCodec, hdr: false)
        let streamEpoch = UInt64.random(in: 1...UInt64.max)
        let frameMetaVersion = session.peerFrameMetaVersion >= Int(VideoFrameMeta.latestVersion)
            ? VideoFrameMeta.latestVersion : VideoFrameMeta.version
        prod.onResolution = { w, h in
            print("[superconnect-mac] encoding \(w)×\(h)@\(negFps) \(negCodec.rawValue) → sending video_config")
            session.sendVideoConfig(width: w, height: h, codec: negCodec.rawValue, hdr: "off")
        }
        prod.onEncoded = { au in
            // FrameIdentityV1: one atomic logical TCP record (header + meta + payload).
            let meta = VideoFrameMeta.encode(VideoFrameMeta.Fields(
                isSynthetic: au.token.isSynthetic, isKeyframe: au.isKeyframe,
                sourceFrameID: UInt32(truncatingIfNeeded: au.token.sourceFrameID),
                captureTimeMs: au.token.captureTimeMs,
                accessUnitSeq: UInt32(truncatingIfNeeded: au.token.accessUnitSeq),
                streamEpoch: streamEpoch), wireVersion: frameMetaVersion)
            var payload = Data(capacity: meta.count + au.data.count)
            payload.append(meta)
            payload.append(au.data)
            guard session.hasAuthenticatedRecords,
                  let frame = session.framedPayload(
                      channel: .video, flags: au.isKeyframe ? .keyframe : [], payload: payload
                  ) else {
                session.onError?("could not seal video frame")
                return
            }
            transport.send(frame)
            frameCount.inc()
            // Diag: keyframes are infrequent; their cadence (and their absence after ~2s
            // static) confirms idle is now P-frame-refined rather than re-keyframed.
            if au.isKeyframe { print("[superconnect-mac] keyframe \(au.data.count / 1024)KB") }
        }
        prod.onError = { fputs("[superconnect-mac] producer: \($0)\n", stderr) }
        producer = prod
        Task {
            do { try await prod.start() }
            catch { fputs("[superconnect-mac] capture failed: \(error.localizedDescription)\n", stderr) }
        }
    }

    session.onInput = { data in
        guard let event = InputCodec.decode(data) else { return }
        injector?.inject(event)
    }
    session.onInputReset = { _ in injector?.releaseAll() }
    session.onText = { injector?.injectText($0) }
    session.onError = {
        injector?.releaseAll()
        fputs("[superconnect-mac] ERROR: \($0)\n", stderr)
        // Fatal for this session (e.g. connection reset). Exit so the supervisor
        // loop relaunches and keeps retrying until the tablet accepts again.
        exit(1)
    }
    session.onClosed = {
        injector?.releaseAll()
        if let vd = virtualDisplay { print("[superconnect-mac] tearing down virtual display \(vd.displayID)") }
        // Tear down capture/encoder synchronously so stopCapture +
        // VTCompressionSessionInvalidate actually run before we exit.
        let sem = DispatchSemaphore(value: 0)
        Task { await producer?.stop(); sem.signal() }
        _ = sem.wait(timeout: .now() + 2)
        fputs("[superconnect-mac] connection closed.\n", stderr)
        exit(0)
    }

    // Periodic throughput readout.
    let timer = DispatchSource.makeTimerSource(queue: .global())
    timer.schedule(deadline: .now() + 2, repeating: 2)
    var last = 0
    timer.setEventHandler {
        let now = frameCount.get()
        let delta = now - last
        last = now
        if delta > 0 { print("[superconnect-mac] streaming ~\(delta / 2) fps") }
    }
    timer.resume()

    session.start()
    RunLoop.main.run()
}
