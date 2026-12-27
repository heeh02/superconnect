//! Private interactive Windows–WSL development endpoint.
mod view;
use std::{
    net::{Ipv4Addr, SocketAddr},
    sync::{Arc, Mutex},
    thread,
    time::{Duration, Instant},
};
use superconnect_core::admission::ScAdmission;
use superconnect_linux_dev::{
    application::{ApplicationRuntime, DecodedFrame, SourceOptions, StreamMetrics},
    credentials::{Credentials, Identity},
    native::{WindowEvent, X11},
    session::Role,
};
use view::View;

struct Options {
    port: u16,
    target: SocketAddr,
    capture_window: Option<u64>,
    fps: u32,
    bitrate: u32,
}
fn options() -> Result<Options, String> {
    let mut value = Options {
        port: 8891,
        target: (Ipv4Addr::LOCALHOST, 8890).into(),
        capture_window: None,
        fps: 30,
        bitrate: 5_000_000,
    };
    let mut args = std::env::args().skip(1);
    while let Some(arg) = args.next() {
        let mut next = || {
            args.next()
                .ok_or_else(|| format!("missing value after {arg}"))
        };
        match arg.as_str() {
            "--listen-port" => value.port = next()?.parse().map_err(|_| "invalid listen port")?,
            "--target" => {
                value.target = next()?
                    .parse()
                    .map_err(|_| "target requires numeric IP:port")?
            }
            "--capture-window" => {
                let id = next()?;
                value.capture_window = Some(if let Some(hex) = id.strip_prefix("0x") {
                    u64::from_str_radix(hex, 16).map_err(|_| "invalid X11 window ID")?
                } else {
                    id.parse().map_err(|_| "invalid X11 window ID")?
                });
            }
            "--fps" => value.fps = next()?.parse().map_err(|_| "invalid frame rate")?,
            "--bitrate" => value.bitrate = next()?.parse().map_err(|_| "invalid bitrate")?,
            "--help" => {
                println!("Superconnect Linux development (private, view-only)\n\
                    --listen-port 8891 --target 127.0.0.1:8890 [--capture-window XID]\n\
                    --fps 30 --bitrate 5000000\n\
                    S: explicitly share/stop selected X11 window (default: this application).\n\
                    Y/N: approve/decline peer. Esc: stop both streams. R: listen again. Q: quit.\n\
                    Pairing identity is temporary for this application launch.\n\
                    If first pairing is interrupted, restart this app for a fresh identity and consent.");
                std::process::exit(0);
            }
            _ => return Err(format!("unknown option {arg}")),
        }
    }
    if value.port == 0
        || value.target.port() == 0
        || value.capture_window == Some(0)
        || !(1..=60).contains(&value.fps)
        || !(250_000..=30_000_000).contains(&value.bitrate)
    {
        return Err("invalid port, window, frame rate or bitrate".to_owned());
    }
    Ok(value)
}

/// Keep the backdrop steady. Only the marker moves while this window is being shared.
fn scene(pixels: &mut [u8], tick: usize) {
    let phase = tick % 280;
    let center = 20 + 2 * phase.min(280 - phase);
    for (index, pixel) in pixels.chunks_exact_mut(4).enumerate() {
        let x = index % 320;
        let y = index / 320;
        let color = if x.abs_diff(center) < 10 && y.abs_diff(90) < 33 {
            [192, 232, 78, 255]
        } else if y.abs_diff(90) < 2 && (20..300).contains(&x) {
            [136, 105, 69, 255]
        } else {
            [60 + (x / 6) as u8, 34 + (y / 6) as u8, 23, 255]
        };
        pixel.copy_from_slice(&color);
    }
}

fn run() -> Result<(), String> {
    let args = options()?;
    let identity = Arc::new(Identity::generate().map_err(str::to_owned)?);
    let credentials = Arc::new(Credentials::default());
    let admission = Arc::new(Mutex::new(
        ScAdmission::new(4).map_err(|_| "admission configuration")?,
    ));
    let x11 = X11::open()?;
    let window = x11.window(
        "Superconnect Linux Development — private view-only",
        960,
        572,
    )?;
    x11.status(
        window,
        "Starting; no capture until S. Y/N approves only displayed peer.",
    )?;
    let mut runtime = ApplicationRuntime::new(identity.clone(), credentials, admission);
    let bound = runtime.start_loopback_listener(args.port)?;
    println!(
        "linux_dev_ready:pid={}:xid={}:listen={}:peer={}",
        std::process::id(),
        window,
        bound,
        identity.peer_id()
    );
    let capture = args.capture_window.unwrap_or(window);
    let mut view = View::default();
    let mut pixels = vec![0u8; 320 * 180 * 4];
    let mut tick = 0usize;
    let mut next_scene = Instant::now();
    let mut repaint = true;
    let mut animating = false;
    let mut pending_frame: Option<DecodedFrame> = None;
    let mut running = true;
    while running {
        while let Some(event) = runtime.poll_event() {
            view.event(event);
        }
        while let Some(event) = x11.event()? {
            match event {
                WindowEvent::Close(id) if id == window => running = false,
                WindowEvent::Resize { window: id, .. } if id == window => repaint = true,
                WindowEvent::Key { window: id, key } if id == window => match key {
                    0x71 | 0x51 => running = false,
                    0xff1b => {
                        runtime.stop_all();
                        if let Some(generation) = view.receiver {
                            view.clear(generation, Role::Receiver);
                        }
                        if let Some(generation) = view.source {
                            view.clear(generation, Role::Source);
                        }
                        view.pairing.clear();
                        view.message = "Stopping both streams".to_owned();
                        pending_frame = None;
                        repaint = true;
                    }
                    0x79 | 0x59 | 0x6e | 0x4e => {
                        view.decide_pairing(
                            key == 0x79 || key == 0x59,
                            |generation, operation, approved| {
                                runtime.approve_pairing(generation, operation, approved)
                            },
                        );
                    }
                    0x72 | 0x52 => match runtime.start_loopback_listener(args.port) {
                        Ok(address) => view.message = format!("Listening again on {address}"),
                        Err(error) => view.message = error,
                    },
                    0x73 | 0x53 => {
                        if let Some(generation) = view.source {
                            runtime.stop_source(Some(generation));
                            view.clear(generation, Role::Source);
                            view.message = "Stopping source".to_owned();
                        } else {
                            let options = SourceOptions {
                                fps: args.fps,
                                bitrate_bps: args.bitrate,
                            };
                            match runtime.start_source(capture, args.target, options) {
                                Ok(generation) => {
                                    view.source = Some(generation);
                                    view.source_metrics = StreamMetrics::default();
                                    view.message = format!(
                                        "Connecting to {}; selected XID {capture}",
                                        args.target
                                    );
                                }
                                Err(error) => view.message = error,
                            }
                        }
                    }
                    _ => {}
                },
                _ => {}
            }
        }
        if !running {
            break;
        }
        if pending_frame.is_none() {
            pending_frame = runtime.poll_decoded_frame();
        }
        if let Some(frame) = pending_frame.take() {
            if view.receiver == Some(frame.generation) {
                let render_started = Instant::now();
                x11.present(window, &frame.frame)?;
                view.redraw_local = false;
                let render_us = render_started.elapsed().as_micros() as u64;
                let observed_us = runtime.observed_us();
                println!(
                    "{}",
                    serde_json::json!({
                        "event": "render_call", "generation": frame.generation,
                        "frame_id": frame.frame_id, "render_us": render_us,
                        "decoded_to_render_call_us": observed_us.saturating_sub(frame.decoded_at_us),
                        "physical_presentation": false
                    })
                );
                let result = runtime.acknowledge_render(
                    frame.generation,
                    frame.decoder_generation,
                    frame.frame_id,
                    observed_us,
                );
                view.render_ack_result(frame.generation, result);
            } else if view.receiver.is_none() && frame.generation > view.retired_receiver {
                // A Ready notification and the frame use separate bounded channels.
                // Preserve the frame until that notification has been consumed.
                pending_frame = Some(frame);
            }
        }
        // Replace a retired remote image immediately with the local scene. Never flash a
        // black intermediate frame or animate the idle window 30 times per second.
        let animate = capture == window && view.source.is_some();
        repaint |= animate != animating;
        animating = animate;
        if view.needs_local_frame(repaint || (animate && Instant::now() >= next_scene)) {
            scene(&mut pixels, tick);
            x11.paint(window, 320, 180, &pixels)?;
            repaint = false;
            if animate {
                tick = tick.wrapping_add(1);
                next_scene = Instant::now() + Duration::from_millis(33);
            }
        }
        let status = view.status();
        if status != view.last_status {
            x11.status(window, &status)?;
            view.last_status = status;
        }
        let idle = view.receiver.is_none() && view.source.is_none();
        thread::sleep(Duration::from_millis(if idle { 12 } else { 2 }));
    }
    runtime.shutdown();
    x11.destroy(window)?;
    println!("linux_dev_stopped:owned-workers-drained");
    Ok(())
}
fn main() {
    if let Err(error) = run() {
        eprintln!("linux_dev_error:{error}");
        std::process::exit(1);
    }
}
