//! Verify the Rust/native ownership boundary using captured owned X11 drawables.
use std::{
    thread,
    time::{Duration, Instant},
};
use superconnect_linux_dev::native::{Decoder, Encoder, Frame, X11};
fn main() -> Result<(), String> {
    if std::env::args().nth(1).as_deref() == Some("--present-stress") {
        return present_stress();
    }
    let x = X11::open()?;
    // Without a window manager both map at (0, 0). Keep the captured source unobscured.
    let sink = x.window("Superconnect Linux Rust binding receiver", 640, 360)?;
    let source = x.window("Superconnect Linux Rust binding source", 320, 180)?;
    x.status(source, "Rust binding smoke: actual X11 capture")?;
    x.status(sink, "Decoded image | Submitted to X11")?;
    let mut encoder = Encoder::new(320, 180, 30, 1_500_000)?;
    let mut decoder = Decoder::new()?;
    let mut pixels = vec![0u8; 320 * 180 * 4];
    let deadline = Instant::now() + Duration::from_secs(2);
    loop {
        if x.capture(source).is_ok() {
            break;
        }
        if Instant::now() > deadline {
            return Err("source window did not become viewable".to_owned());
        }
        thread::sleep(Duration::from_millis(10));
    }
    let mut previous = None;
    for n in 0..6i64 {
        for (i, pixel) in pixels.chunks_exact_mut(4).enumerate() {
            pixel.copy_from_slice(&[
                ((i / 320 + n as usize * 21) % 256) as u8,
                ((i % 320 + n as usize * 29) % 256) as u8,
                (n * 37) as u8,
                255,
            ]);
        }
        x.paint(source, 320, 180, &pixels)?;
        let captured = x.capture(source)?;
        if previous
            .as_ref()
            .is_some_and(|p: &Frame| p.bytes() == captured.bytes())
        {
            return Err("X11 source pixels did not change".into());
        }
        let packet = encoder
            .encode(&captured, n, n % 3 == 0)?
            .ok_or("encoder buffered a smoke frame")?;
        let (decoded, pts, key) = decoder
            .decode(packet.bytes(), packet.pts())?
            .ok_or("decoder buffered a smoke frame")?;
        if pts != n || decoded.width() != 320 || decoded.height() != 180 || (n % 3 == 0 && !key) {
            return Err("native decoder metadata mismatch".to_owned());
        }
        previous = Some(captured);
        x.present(sink, &decoded)?;
        println!("{{\"frame\":{n},\"source_xid\":{source},\"receiver_xid\":{sink},\"encoded_bytes\":{},\"keyframe\":{key}}}",packet.bytes().len());
        thread::sleep(Duration::from_millis(30));
    }
    x.destroy(sink)?;
    x.destroy(source)?;
    println!("linux_rust_native_binding_smoke:PASS:6:owned-windows-closed");
    Ok(())
}

// Run --present-stress under xvfb-run -a -s "-screen 0 1280x800x24".

const WIDTH: u32 = 960;
const HEIGHT: u32 = 540;
const BAR: usize = WIDTH as usize * 32 * 4;
const SAMPLES: usize = 160;

fn observe(window: u64, a: &Frame, b: &Frame) -> Result<[usize; 4], String> {
    // Match the capture worker by reading the XID on an independent connection.
    let reader = X11::open()?;
    let mut counts = [0; 4];
    for _ in 0..SAMPLES {
        let actual = reader.capture(window)?;
        let pixels = actual.bytes();
        let kind = if pixels == a.bytes() {
            0
        } else if pixels == b.bytes() {
            1
        } else if pixels[BAR..].chunks_exact(4).all(|p| p[..3] == [0; 3]) {
            2
        } else {
            3
        };
        counts[kind] += 1;
    }
    Ok(counts)
}

fn present_stress() -> Result<(), String> {
    let writer = X11::open()?;
    let window = writer.window("Superconnect X11 presentation stress", WIDTH, HEIGHT + 32)?;
    let a = [0, 0, 255, 255].repeat(320 * 180);
    let b = [255, 0, 0, 255].repeat((WIDTH * HEIGHT) as usize);
    writer.paint(window, 320, 180, &a)?;
    let before = writer.capture(window)?;
    writer.status(window, "Presentation test")?;
    let red = writer.capture(window)?;
    writer.paint(window, WIDTH, HEIGHT, &b)?;
    let blue = writer.capture(window)?;
    if red.bytes()[..BAR] == before.bytes()[..BAR]
        || red.bytes()[BAR..] != before.bytes()[BAR..]
        || red.bytes()[..BAR] != blue.bytes()[..BAR]
        || !red.bytes()[BAR..].chunks_exact(4).all(|p| p[2] > 240)
        || blue.bytes()[BAR..] != b
    {
        return Err("unexpected status, scaled or unscaled reference frame".into());
    }

    let mut paints = 0;
    let [red, blue, blank, partial] = thread::scope(|scope| -> Result<_, String> {
        let reader = scope.spawn(move || observe(window, &red, &blue));
        while !reader.is_finished() {
            writer.paint(window, 320, 180, &a)?;
            writer.paint(window, WIDTH, HEIGHT, &b)?;
            paints += 2;
        }
        reader.join().map_err(|_| "capture thread failed")?
    })?;
    writer.destroy(window)?;
    println!(
        "paints={paints} captures={SAMPLES} red={red} blue={blue} blank={blank} partial={partial}"
    );
    if red == 0 || blue == 0 || blank + partial != 0 {
        return Err("concurrent capture must observe only complete frames of both colors".into());
    }
    Ok(())
}
