//! Single-owner bindings to Linux native effects. X11/codec contexts are thread-affine.
mod abi;
use std::{
    ffi::{c_void, CStr},
    marker::PhantomData,
    ptr::NonNull,
    rc::Rc,
};
pub type Result<T> = std::result::Result<T, String>;
fn check(status: i32) -> Result<bool> {
    if status == 0 {
        return Ok(true);
    }
    if status == 1 {
        return Ok(false);
    }
    // Native error text is thread-local and read before the next native call.
    let text = unsafe {
        let p = abi::sc_linux_media_last_error_v1();
        if p.is_null() {
            "native media failure".to_owned()
        } else {
            CStr::from_ptr(p).to_string_lossy().into_owned()
        }
    };
    Err(text)
}
fn context(pointer: *mut c_void) -> Result<NonNull<c_void>> {
    NonNull::new(pointer).ok_or_else(|| "native effect returned a null context".to_owned())
}
pub struct X11 {
    pointer: NonNull<c_void>,
    _thread: PhantomData<Rc<()>>,
}
pub struct Frame(abi::Frame);
pub struct Packet(abi::Packet);
pub struct Encoder {
    pointer: NonNull<c_void>,
    _thread: PhantomData<Rc<()>>,
}
pub struct Decoder {
    pointer: NonNull<c_void>,
    _thread: PhantomData<Rc<()>>,
}
pub enum WindowEvent {
    Close(u64),
    Key {
        window: u64,
        key: u64,
    },
    Resize {
        window: u64,
        width: u32,
        height: u32,
    },
}
impl X11 {
    pub fn open() -> Result<Self> {
        let mut pointer = std::ptr::null_mut();
        check(unsafe { abi::sc_linux_x11_open_v1(&mut pointer) })?;
        Ok(Self {
            pointer: context(pointer)?,
            _thread: PhantomData,
        })
    }
    pub fn window(&self, title: &str, width: u32, height: u32) -> Result<u64> {
        let mut id = 0;
        check(unsafe {
            abi::sc_linux_x11_window_create_v1(
                self.pointer.as_ptr(),
                title.as_ptr(),
                title.len() as u64,
                width,
                height,
                &mut id,
            )
        })?;
        if id == 0 {
            return Err("native window has no identity".to_owned());
        }
        Ok(id)
    }
    pub fn title(&self, window: u64, text: &str) -> Result<()> {
        check(unsafe {
            abi::sc_linux_x11_window_set_title_v1(
                self.pointer.as_ptr(),
                window,
                text.as_ptr(),
                text.len() as u64,
            )
        })?;
        Ok(())
    }
    pub fn status(&self, window: u64, text: &str) -> Result<()> {
        check(unsafe {
            abi::sc_linux_x11_window_set_status_v1(
                self.pointer.as_ptr(),
                window,
                text.as_ptr(),
                text.len() as u64,
            )
        })?;
        Ok(())
    }
    pub fn destroy(&self, window: u64) -> Result<()> {
        check(unsafe { abi::sc_linux_x11_window_destroy_v1(self.pointer.as_ptr(), window) })?;
        Ok(())
    }
    pub fn event(&self) -> Result<Option<WindowEvent>> {
        let mut event = abi::Event::default();
        if !check(unsafe { abi::sc_linux_x11_poll_event_v1(self.pointer.as_ptr(), &mut event) })? {
            return Ok(None);
        }
        Ok(Some(match event.kind {
            1 => WindowEvent::Close(event.window_id),
            2 => WindowEvent::Key {
                window: event.window_id,
                key: event.key_sym,
            },
            3 => WindowEvent::Resize {
                window: event.window_id,
                width: event.width,
                height: event.height,
            },
            _ => return Err("unknown native window event".to_owned()),
        }))
    }
    pub fn capture(&self, window: u64) -> Result<Frame> {
        let mut frame = Frame(abi::Frame::default());
        if !check(unsafe {
            abi::sc_linux_x11_capture_bgra_v1(self.pointer.as_ptr(), window, &mut frame.0)
        })? {
            return Err("capture has no frame".to_owned());
        }
        frame.validate()?;
        Ok(frame)
    }
    pub fn present(&self, window: u64, frame: &Frame) -> Result<()> {
        check(unsafe {
            abi::sc_linux_x11_present_bgra_v1(self.pointer.as_ptr(), window, &frame.0)
        })?;
        Ok(())
    }
    /// UI/test-window painting only. Capturing this drawable remains a separate OS operation.
    pub fn paint(&self, window: u64, width: u32, height: u32, bytes: &[u8]) -> Result<()> {
        let stride = width.checked_mul(4).ok_or("UI frame size overflow")?;
        let size = (stride as usize)
            .checked_mul(height as usize)
            .ok_or("UI frame size overflow")?;
        if size != bytes.len() {
            return Err("UI frame byte count mismatch".to_owned());
        }
        let view = abi::Frame {
            data: bytes.as_ptr().cast_mut(),
            size: size as u64,
            width,
            height,
            stride,
            captured_monotonic_ns: 0,
        };
        check(unsafe { abi::sc_linux_x11_present_bgra_v1(self.pointer.as_ptr(), window, &view) })?;
        Ok(())
    }
}
impl Drop for X11 {
    fn drop(&mut self) {
        unsafe { abi::sc_linux_x11_close_v1(self.pointer.as_ptr()) }
    }
}
impl Frame {
    fn validate(&self) -> Result<()> {
        if self.0.data.is_null()
            || self.0.width == 0
            || self.0.height == 0
            || self.0.size > 256 * 1024 * 1024
            || self.0.size < (self.0.stride as u64) * (self.0.height as u64)
        {
            return Err("native BGRA frame is invalid".to_owned());
        }
        Ok(())
    }
    pub fn width(&self) -> u32 {
        self.0.width
    }
    pub fn height(&self) -> u32 {
        self.0.height
    }
    pub fn stride(&self) -> u32 {
        self.0.stride
    }
    pub fn captured_ns(&self) -> u64 {
        self.0.captured_monotonic_ns
    }
    pub fn bytes(&self) -> &[u8] {
        unsafe { std::slice::from_raw_parts(self.0.data, self.0.size as usize) }
    }
}
// The C ABI transfers a unique allocation; frame_free uses no X11/codec context or thread state.
unsafe impl Send for Frame {}
impl Drop for Frame {
    fn drop(&mut self) {
        unsafe { abi::sc_linux_bgra_frame_free_v1(&mut self.0) }
    }
}
impl Packet {
    pub fn bytes(&self) -> &[u8] {
        unsafe { std::slice::from_raw_parts(self.0.data, self.0.size as usize) }
    }
    pub fn keyframe(&self) -> bool {
        self.0.flags & 1 != 0
    }
    pub fn pts(&self) -> i64 {
        self.0.pts
    }
}
impl Drop for Packet {
    fn drop(&mut self) {
        unsafe { abi::sc_linux_h264_packet_free_v1(&mut self.0) }
    }
}
impl Encoder {
    pub fn new(w: u32, h: u32, fps: u32, bitrate: u32) -> Result<Self> {
        let mut pointer = std::ptr::null_mut();
        check(unsafe {
            abi::sc_linux_h264_encoder_create_v1(w, h, fps, 1, bitrate, &mut pointer)
        })?;
        Ok(Self {
            pointer: context(pointer)?,
            _thread: PhantomData,
        })
    }
    pub fn encode(&mut self, frame: &Frame, pts: i64, force_idr: bool) -> Result<Option<Packet>> {
        let mut packet = Packet(abi::Packet::default());
        if !check(unsafe {
            abi::sc_linux_h264_encode_bgra_v1(
                self.pointer.as_ptr(),
                &frame.0,
                pts,
                u32::from(force_idr),
                &mut packet.0,
            )
        })? {
            return Ok(None);
        }
        if packet.0.data.is_null() || packet.0.size == 0 || packet.0.size > 16 * 1024 * 1024 {
            return Err("invalid encoded access unit".to_owned());
        }
        Ok(Some(packet))
    }
}
impl Drop for Encoder {
    fn drop(&mut self) {
        unsafe { abi::sc_linux_h264_encoder_destroy_v1(self.pointer.as_ptr()) }
    }
}
impl Decoder {
    pub fn new() -> Result<Self> {
        let mut pointer = std::ptr::null_mut();
        check(unsafe { abi::sc_linux_h264_decoder_create_v1(&mut pointer) })?;
        Ok(Self {
            pointer: context(pointer)?,
            _thread: PhantomData,
        })
    }
    pub fn decode(&mut self, bytes: &[u8], pts: i64) -> Result<Option<(Frame, i64, bool)>> {
        let mut frame = Frame(abi::Frame::default());
        let mut frame_pts = 0;
        let mut key = 0;
        if !check(unsafe {
            abi::sc_linux_h264_decode_v1(
                self.pointer.as_ptr(),
                bytes.as_ptr(),
                bytes.len() as u64,
                pts,
                &mut frame.0,
                &mut frame_pts,
                &mut key,
            )
        })? {
            return Ok(None);
        }
        frame.validate()?;
        Ok(Some((frame, frame_pts, key != 0)))
    }
}
impl Drop for Decoder {
    fn drop(&mut self) {
        unsafe { abi::sc_linux_h264_decoder_destroy_v1(self.pointer.as_ptr()) }
    }
}
