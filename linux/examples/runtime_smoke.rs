//! Local production-runtime fixture; this is not Windows/WSL or human-consent evidence.
use std::{
    sync::{Arc, Mutex},
    thread,
    time::{Duration, Instant},
};
use superconnect_core::admission::ScAdmission;
use superconnect_linux_dev::{
    application::{ApplicationRuntime, RuntimeEvent, SourceOptions},
    credentials::{Credentials, Identity},
    native::X11,
    session::Role,
};

fn runtime() -> Result<ApplicationRuntime, String> {
    Ok(ApplicationRuntime::new(
        Arc::new(Identity::generate().map_err(str::to_owned)?),
        Arc::new(Credentials::default()),
        Arc::new(Mutex::new(ScAdmission::new(4).map_err(|_| "admission")?)),
    ))
}

fn fixture_options() -> Result<(u64, bool), String> {
    let args: Vec<_> = std::env::args().skip(1).collect();
    match args.as_slice() {
        [] => Ok((0, false)),
        [flag] if flag == "--stall-render" => Ok((0, true)),
        [flag, value] if flag == "--approval-delay-ms" => value
            .parse()
            .map(|delay| (delay, false))
            .map_err(|_| "--approval-delay-ms must be an unsigned integer".to_string()),
        _ => {
            Err("usage: runtime_smoke [--approval-delay-ms <milliseconds> | --stall-render]".into())
        }
    }
}

// A bare X server has no window manager to place the two fixture windows.
// Keep the source and the observed receiver drawable unobscured during readback.
fn place_receiver(window: u64) -> Result<(), String> {
    use std::ffi::{c_int, c_void};
    unsafe extern "C" {
        fn XOpenDisplay(name: *const u8) -> *mut c_void;
        fn XMoveWindow(d: *mut c_void, w: u64, x: c_int, y: c_int) -> c_int;
        fn XCloseDisplay(d: *mut c_void) -> c_int;
    }
    // SAFETY: X11::open has initialized Xlib. Only this fixture's live XID is moved.
    unsafe {
        let display = XOpenDisplay(std::ptr::null());
        if display.is_null() {
            return Err("fixture could not open X display".into());
        }
        XMoveWindow(display, window, 360, 0);
        XCloseDisplay(display);
    }
    Ok(())
}

fn frame_hash(bytes: &[u8]) -> u64 {
    bytes.iter().fold(0xcbf29ce484222325u64, |hash, byte| {
        (hash ^ u64::from(*byte)).wrapping_mul(0x100000001b3)
    })
}

fn run((approval_delay_ms, stall_render): (u64, bool)) -> Result<(), String> {
    let x11 = X11::open()?;
    let source_window = x11.window("Linux runtime fixture — actual captured source", 320, 180)?;
    let receiver_window =
        x11.window("Linux runtime fixture — actual decoded receiver", 320, 212)?;
    // Synchronize creation before requesting placement from a second X11 connection.
    x11.status(receiver_window, "Authenticated test stream")?;
    place_receiver(receiver_window)?;
    let mut source = runtime()?;
    let mut receiver = runtime()?;
    let address = receiver.start_loopback_listener(0)?;
    let mut pixels = vec![0u8; 320 * 180 * 4];
    let mut tick = 0u64;
    let mut approvals = 0u64;
    let mut first_pairing_seen = false;
    let mut pending_approval = None;
    let mut completed_rounds = 0u64;
    let mut decoded_frames = 0u64;
    let mut drawable_frames = 0u64;
    let mut hashes = std::collections::BTreeSet::new();
    let mut drawable_hashes = std::collections::BTreeSet::new();
    let started = Instant::now();
    for round in 0..3 {
        let generation = source.start_source(source_window, address, SourceOptions::default())?;
        let deadline = Instant::now() + Duration::from_secs(20);
        let mut rendered = 0u64;
        let mut next_paint = Instant::now();
        let mut ready = [false; 2];
        // Hold the UI consumer beyond the receiver's 64-frame progress window. Both
        // protocol workers must keep draining TCP without inventing render calls.
        let stall_until = if stall_render && round == 0 { 80 } else { 0 };
        let mut decoded_during_stall = 0;
        let mut superseded_during_stall = 0;
        while rendered < 12 {
            if Instant::now() >= deadline {
                return Err(format!(
                    "round {round} timed out: ready={ready:?} rendered={rendered} decoded_during_stall={decoded_during_stall}"
                ));
            }
            if Instant::now() >= next_paint {
                for (index, pixel) in pixels.chunks_exact_mut(4).enumerate() {
                    let x = index % 320;
                    let y = index / 320;
                    pixel.copy_from_slice(&[
                        (x as u64 + tick * 7) as u8,
                        (y as u64 + tick * 11) as u8,
                        if (x as u64 + tick * 5) % 160 < 30 {
                            250
                        } else {
                            20
                        },
                        255,
                    ]);
                }
                x11.paint(source_window, 320, 180, &pixels)?;
                tick += 1;
                next_paint = Instant::now() + Duration::from_millis(25);
            }
            for (index, endpoint) in [&mut source, &mut receiver].into_iter().enumerate() {
                while let Some(event) = endpoint.poll_event() {
                    match event {
                        RuntimeEvent::PairingRequested {
                            generation,
                            operation,
                            ..
                        } => {
                            // Both peers/windows belong to this local test. Exercise the real
                            // consent command, rather than preloading or forging a credential.
                            if !first_pairing_seen && approval_delay_ms > 0 {
                                first_pairing_seen = true;
                                pending_approval = Some((
                                    index,
                                    generation,
                                    operation,
                                    Instant::now() + Duration::from_millis(approval_delay_ms),
                                ));
                                println!(
                                    "fixture_pairing_approval_deferred:round={round}:endpoint={index}:delay_ms={approval_delay_ms}"
                                );
                            } else {
                                first_pairing_seen = true;
                                endpoint.approve_pairing(generation, operation, true)?;
                                approvals += 1;
                                println!("fixture_pairing_approval:round={round}:endpoint={index}");
                            }
                        }
                        RuntimeEvent::StreamReady { .. } => ready[index] = true,
                        RuntimeEvent::Progress {
                            role: Role::Receiver,
                            metrics,
                            ..
                        } if decoded_during_stall < stall_until => {
                            if metrics.render_calls != 0 {
                                return Err("unpainted frames were counted as rendered".into());
                            }
                            if metrics.superseded != metrics.decoded.saturating_sub(1) {
                                return Err("unclaimed decoded frames escaped accounting".into());
                            }
                            decoded_during_stall = metrics.decoded;
                            superseded_during_stall = metrics.superseded;
                        }
                        RuntimeEvent::Failed { reason, .. } => return Err(reason),
                        _ => {}
                    }
                }
            }
            if pending_approval
                .as_ref()
                .is_some_and(|(_, _, _, due)| Instant::now() >= *due)
            {
                let (endpoint_index, generation, operation, _) = pending_approval
                    .take()
                    .expect("approval deadline was reached");
                match endpoint_index {
                    0 => source.approve_pairing(generation, operation, true)?,
                    1 => receiver.approve_pairing(generation, operation, true)?,
                    _ => return Err("pairing request came from an unknown endpoint".into()),
                }
                approvals += 1;
                println!("fixture_pairing_approval:round={round}:endpoint={endpoint_index}");
            }
            while decoded_during_stall >= stall_until && rendered < 12 {
                let Some(frame) = receiver.poll_decoded_frame() else {
                    break;
                };
                if rendered == 0 && stall_until > 0 {
                    if u64::from(frame.frame_id) < decoded_during_stall {
                        return Err("stalled UI resumed on an obsolete frame".into());
                    }
                    println!(
                        "fixture_render_resumed:decoded={decoded_during_stall}:superseded={superseded_during_stall}:first_frame_id={}",
                        frame.frame_id
                    );
                }
                decoded_frames += 1;
                x11.present(receiver_window, &frame.frame)?;
                drawable_frames += 1;
                receiver.acknowledge_render(
                    frame.generation,
                    frame.decoder_generation,
                    frame.frame_id,
                    receiver.observed_us(),
                )?;
                hashes.insert(frame_hash(frame.frame.bytes()));
                let drawable = x11.capture(receiver_window)?;
                drawable_hashes.insert(frame_hash(drawable.bytes()));
                rendered += 1;
            }
            thread::sleep(Duration::from_millis(2));
        }
        if !ready.into_iter().all(|value| value) {
            return Err("rendered frame preceded authenticated Ready".into());
        }
        completed_rounds += 1;
        println!(
            "fixture_round:round={round}:rendered={rendered}:distinct_frames={}",
            hashes.len()
        );
        source.stop_source(Some(generation));
        let stop_deadline = Instant::now() + Duration::from_secs(3);
        let mut stopped = [false; 2];
        while !stopped.into_iter().all(|value| value) {
            if Instant::now() >= stop_deadline {
                return Err("workers failed to stop".into());
            }
            for (index, endpoint) in [&mut source, &mut receiver].into_iter().enumerate() {
                while let Some(event) = endpoint.poll_event() {
                    match event {
                        RuntimeEvent::Stopped { .. } => stopped[index] = true,
                        RuntimeEvent::Failed { reason, .. }
                            if reason == "peer closed the TCP stream" =>
                        {
                            stopped[index] = true;
                            println!("fixture_remote_close:round={round}:endpoint={index}");
                        }
                        RuntimeEvent::Failed { reason, .. } => return Err(reason),
                        _ => {}
                    }
                }
            }
            while receiver.poll_decoded_frame().is_some() {}
            thread::sleep(Duration::from_millis(2));
        }
    }
    source.shutdown();
    receiver.shutdown();
    x11.destroy(source_window)?;
    x11.destroy(receiver_window)?;
    if approvals != 1
        || completed_rounds != 3
        || decoded_frames != 36
        || drawable_frames != 36
        || hashes.len() < 24
        || drawable_hashes.len() < 24
    {
        return Err(format!(
            "unexpected rounds={completed_rounds} approvals={approvals} decoded_frames={decoded_frames} drawable_frames={drawable_frames} distinct_frames={} distinct_drawables={}",
            hashes.len(),
            drawable_hashes.len()
        ));
    }
    println!("runtime_fixture_pass:rounds={completed_rounds}:approvals={approvals}:decoded_frames={decoded_frames}:receiver_drawables={drawable_frames}:distinct_decoded_frames={}:distinct_receiver_drawables={}:approval_delay_ms={approval_delay_ms}:elapsed_ms={}",
        hashes.len(), drawable_hashes.len(), started.elapsed().as_millis());
    Ok(())
}
fn main() {
    let result = fixture_options().and_then(run);
    if let Err(error) = result {
        eprintln!("runtime_fixture_failed:{error}");
        std::process::exit(1);
    }
}
