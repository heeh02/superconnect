use std::{collections::VecDeque, time::Instant};

use super::types::SourceOptions;
use crate::native::{Decoder, Encoder, Frame, Packet, X11};
use superconnect_core::media_recovery::{VideoCodecV1, VideoConfigWireV1, VideoHdrModeV1};
use superconnect_core::wire::VideoFrameMeta;

const MAX_PENDING_DECODE_PTS: usize = 64;

pub(super) struct SourceMedia {
    x11: X11,
    window: u64,
    options: SourceOptions,
    generation: u64,
    started_at_us: u64,
    next_frame_id: u64,
    encoder: Option<Encoder>,
    dimensions: Option<(u32, u32)>,
    force_idr: bool,
}

pub(super) struct EncodedSourceFrame {
    pub config: Option<VideoConfigWireV1>,
    pub video: Option<(VideoFrameMeta, Packet)>,
    pub capture_us: u64,
    pub encode_us: u64,
}

impl SourceMedia {
    pub(super) fn new(
        window: u64,
        options: SourceOptions,
        generation: u64,
        started_at_us: u64,
    ) -> Result<Self, String> {
        Ok(Self {
            x11: X11::open()?,
            window,
            options,
            generation,
            started_at_us,
            next_frame_id: 1,
            encoder: None,
            dimensions: None,
            force_idr: true,
        })
    }

    pub(super) fn request_idr(&mut self) {
        self.force_idr = true;
    }

    pub(super) fn capture_encode(
        &mut self,
        observed_at_us: u64,
    ) -> Result<EncodedSourceFrame, String> {
        let capture_started = Instant::now();
        let frame = self.x11.capture(self.window)?;
        let capture_us = elapsed_us(capture_started);
        let dimensions = (frame.width(), frame.height());
        if dimensions.0 < 16
            || dimensions.1 < 16
            || dimensions.0 > 8192
            || dimensions.1 > 8192
            || dimensions.0 % 2 != 0
            || dimensions.1 % 2 != 0
        {
            return Err(format!(
                "share window is {}x{}; H.264 requires even dimensions from 16 to 8192",
                dimensions.0, dimensions.1
            ));
        }
        let config = match self.dimensions {
            Some(previous) if previous != dimensions => {
                return Err(format!(
                    "share window changed from {}x{} to {}x{}; stop sharing and start again after resizing it",
                    previous.0, previous.1, dimensions.0, dimensions.1
                ));
            }
            None => {
                self.encoder = Some(Encoder::new(
                    dimensions.0,
                    dimensions.1,
                    self.options.fps,
                    self.options.bitrate_bps,
                )?);
                self.dimensions = Some(dimensions);
                Some(VideoConfigWireV1 {
                    codec: VideoCodecV1::H264,
                    width: dimensions.0,
                    height: dimensions.1,
                    hdr: VideoHdrModeV1::Off,
                    low_latency: true,
                    refresh_rate: self.options.fps,
                })
            }
            _ => None,
        };

        let frame_id = u32::try_from(self.next_frame_id)
            .map_err(|_| "share frame identity exhausted; restart the share")?;
        let pts = i64::from(frame_id);
        self.next_frame_id = self
            .next_frame_id
            .checked_add(1)
            .ok_or("share frame identity exhausted; restart the share")?;
        let encode_started = Instant::now();
        let packet = self
            .encoder
            .as_mut()
            .ok_or("H.264 encoder was not created")?
            .encode(&frame, pts, self.force_idr)?;
        let encode_us = elapsed_us(encode_started);
        let Some(packet) = packet else {
            return Ok(EncodedSourceFrame {
                config,
                video: None,
                capture_us,
                encode_us,
            });
        };
        if packet.pts() != pts {
            return Err("H.264 encoder returned an access unit with an unexpected PTS".into());
        }
        let elapsed_ms = observed_at_us.saturating_sub(self.started_at_us) / 1_000;
        let capture_time_ms = u32::try_from(elapsed_ms)
            .map_err(|_| "share ran too long for video metadata; restart the share")?;
        let is_keyframe = packet.keyframe();
        if self.force_idr && is_keyframe {
            self.force_idr = false;
        }
        Ok(EncodedSourceFrame {
            config,
            video: Some((
                VideoFrameMeta {
                    is_synthetic: false,
                    is_keyframe,
                    source_frame_id: frame_id,
                    capture_time_ms,
                    access_unit_seq: frame_id,
                    stream_epoch: self.generation,
                },
                packet,
            )),
            capture_us,
            encode_us,
        })
    }
}

pub(super) struct DecodedVideo {
    pub frame_id: u32,
    pub pts: i64,
    pub keyframe: bool,
    pub frame: Frame,
}

pub(super) struct DecoderMedia {
    decoder: Decoder,
    pending_pts: VecDeque<(i64, u32)>,
}

impl DecoderMedia {
    pub(super) fn new() -> Result<Self, String> {
        Ok(Self {
            decoder: Decoder::new()?,
            pending_pts: VecDeque::with_capacity(MAX_PENDING_DECODE_PTS),
        })
    }

    pub(super) fn decode(
        &mut self,
        meta: VideoFrameMeta,
        annex_b: &[u8],
    ) -> Result<Option<DecodedVideo>, String> {
        if meta.source_frame_id == 0 || meta.access_unit_seq == 0 {
            return Err("video frame has a zero source identity or access-unit sequence".into());
        }
        if self.pending_pts.len() == MAX_PENDING_DECODE_PTS {
            return Err("decoder output exceeded the bounded PTS correlation window".into());
        }
        let input_pts = i64::from(meta.access_unit_seq);
        if self.pending_pts.iter().any(|(pts, _)| *pts == input_pts) {
            return Err("decoder received a duplicate access-unit sequence".into());
        }
        self.pending_pts
            .push_back((input_pts, meta.source_frame_id));
        let decoded = match self.decoder.decode(annex_b, input_pts) {
            Ok(value) => value,
            Err(error) => {
                self.pending_pts.clear();
                return Err(error);
            }
        };
        let Some((frame, pts, keyframe)) = decoded else {
            return Ok(None);
        };
        let Some(index) = self
            .pending_pts
            .iter()
            .position(|(pending, _)| *pending == pts)
        else {
            self.pending_pts.clear();
            return Err("decoder returned a frame with an uncorrelated PTS".into());
        };
        let (_, frame_id) = self
            .pending_pts
            .remove(index)
            .ok_or("decoder PTS correlation changed unexpectedly")?;
        Ok(Some(DecodedVideo {
            frame_id,
            pts,
            keyframe,
            frame,
        }))
    }
}

fn elapsed_us(started: Instant) -> u64 {
    u64::try_from(started.elapsed().as_micros()).unwrap_or(u64::MAX)
}
