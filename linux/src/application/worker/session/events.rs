use super::super::super::media::DecodedVideo;
use super::*;
use crate::session::UiEvent;
use std::time::{Duration, Instant};
use superconnect_core::media_recovery::KeyframeRequestReasonV1;

impl<'a> SessionLoop<'a> {
    pub(super) fn consume(&mut self, output: crate::session::DriverOutput) {
        if let Some(error) = output.error {
            self.failure
                .get_or_insert_with(|| format!("Linux session failed: {error:?}"));
        }
        for event in output.events {
            match event {
                UiEvent::PeerDiscovered(peer) => {
                    self.emit(RuntimeEvent::PeerConnected {
                        generation: self.generation,
                        role: self.role,
                        peer_id: peer.peer_id,
                        peer_name: peer.device_name,
                    });
                }
                UiEvent::PairingRequested {
                    operation,
                    peer_id,
                    device_name,
                    ..
                } => {
                    self.emit(RuntimeEvent::PairingRequested {
                        generation: self.generation,
                        operation: operation.get(),
                        peer_id,
                        peer_name: device_name,
                    });
                }
                UiEvent::ArmHandshakeTimer {
                    token, timeout_ms, ..
                } => {
                    self.arm_timer(TimerKind::Handshake(token), timeout_ms);
                }
                UiEvent::CancelHandshakeTimer { token, .. } => {
                    self.cancel_timer(
                        |kind| matches!(kind, TimerKind::Handshake(current) if current == token),
                    );
                }
                UiEvent::ArmAdmissionTimer {
                    token, timeout_ms, ..
                } => {
                    self.arm_timer(TimerKind::Admission(token), timeout_ms);
                }
                UiEvent::CancelAdmissionTimer { token, .. } => {
                    self.cancel_timer(
                        |kind| matches!(kind, TimerKind::Admission(current) if current == token),
                    );
                }
                UiEvent::Ready { peer_id } => {
                    if !self.ready {
                        self.ready = true;
                        self.next_capture = Instant::now();
                        self.next_ping = Instant::now();
                        self.emit(RuntimeEvent::StreamReady {
                            generation: self.generation,
                            role: self.role,
                            peer_id,
                        });
                    }
                }
                UiEvent::Video { meta, annex_b } if self.role == Role::Receiver => {
                    self.receive_video(meta, annex_b);
                }
                UiEvent::KeyframeRequested(_) if self.role == Role::Source => {
                    if let Some(source) = self.source.as_mut() {
                        source.request_idr();
                    }
                }
                UiEvent::Pong { sequence, t0, .. } if self.role == Role::Source => {
                    if let Some((pending_sequence, pending_at)) = self.pending_ping {
                        if sequence == pending_sequence && t0 == Some(pending_at) {
                            self.metrics.last_rtt_us =
                                Some(observed_us(&self.services.epoch).saturating_sub(pending_at));
                            self.pending_ping = None;
                        }
                    }
                }
                UiEvent::PeerBye => self.close_transport = true,
                UiEvent::CloseTransport => self.close_transport = true,
                UiEvent::Closed => self.closed = true,
                UiEvent::Fatal(reason) => {
                    self.failure
                        .get_or_insert_with(|| format!("peer session failed: {reason:?}"));
                    self.close_transport = true;
                }
                UiEvent::AdmissionRejected { busy } => {
                    let reason = if busy {
                        "receiver is busy"
                    } else {
                        "receiver capacity is full"
                    };
                    self.failure.get_or_insert_with(|| reason.to_owned());
                    self.close_transport = true;
                }
                UiEvent::Error(error) => {
                    self.failure
                        .get_or_insert_with(|| format!("Linux session failed: {error:?}"));
                }
                UiEvent::VideoConfig(_)
                | UiEvent::PeerCapabilitiesUpdated(_)
                | UiEvent::ReceiverProgress(_)
                | UiEvent::Streaming
                | UiEvent::KeyframeRequested(_)
                | UiEvent::Pong { .. }
                | UiEvent::Video { .. } => {}
            }
        }
    }

    fn receive_video(&mut self, meta: superconnect_core::wire::VideoFrameMeta, annex_b: Vec<u8>) {
        let now_us = observed_us(&self.services.epoch).max(1);
        self.metrics.received = self.metrics.received.saturating_add(1);
        if let Some(progress) = self.progress.as_mut() {
            progress.receiver_complete(meta, now_us);
            progress.decoder_submit(meta.source_frame_id, now_us);
        }
        let payload = zeroize::Zeroizing::new(annex_b);
        let started = Instant::now();
        let decoded = match self.decoder.as_mut() {
            Some(decoder) => decoder.decode(meta, &payload),
            None => Err("receiver decoder is unavailable".into()),
        };
        let decode_us = elapsed_us(started.elapsed());
        self.metrics.last_decode_us = decode_us;
        match decoded {
            Ok(Some(decoded)) => self.publish_decoded(decoded),
            Ok(None) => {}
            Err(_) => {
                let at = observed_us(&self.services.epoch).max(1);
                if let Some(progress) = self.progress.as_mut() {
                    progress.start_recovery(at);
                }
                if !self.keyframe_request_pending
                    || self.last_keyframe_request_us.is_none_or(|previous| {
                        at.saturating_sub(previous) >= KEYFRAME_RETRY_INTERVAL_US
                    })
                {
                    self.request_keyframe();
                }
            }
        }
        self.send_receiver_progress();
    }

    fn publish_decoded(&mut self, decoded: DecodedVideo) {
        let observed = observed_us(&self.services.epoch).max(1);
        if let Some(progress) = self.progress.as_mut() {
            progress.decoder_output(decoded.frame_id, observed);
        }
        self.metrics.decoded = self.metrics.decoded.saturating_add(1);
        if decoded.keyframe {
            self.keyframe_request_pending = false;
        }
        let decoder_generation = self
            .progress
            .as_ref()
            .map_or(self.generation, ReceiverProgress::decoder_generation);
        let frame = DecodedFrame {
            generation: self.generation,
            decoder_generation,
            frame_id: decoded.frame_id,
            frame: decoded.frame,
            pts: decoded.pts,
            decoded_at_us: observed,
        };
        if self.cancel.is_cancelled() {
            return;
        }
        // Every encoded access unit has already gone through the decoder. Only
        // replace unclaimed pixel buffers, never a frame the UI is painting.
        let previous = match self.services.latest_frame.lock() {
            Ok(mut slot) => slot.replace(frame),
            Err(_) => {
                self.failure
                    .get_or_insert_with(|| "Linux decoded frame storage is unavailable".into());
                self.close_transport = true;
                return;
            }
        };
        if let Some(previous) = previous {
            if previous.generation == self.generation
                && previous.decoder_generation == decoder_generation
            {
                if let Some(progress) = self.progress.as_mut() {
                    progress.discard_decoded(previous.frame_id, observed);
                }
                self.metrics.superseded = self.metrics.superseded.saturating_add(1);
            }
            // Dropping the native frame wipes its pixel storage outside the lock.
        }
    }

    fn request_keyframe(&mut self) {
        let output = self
            .driver
            .request_keyframe(KeyframeRequestReasonV1::DecoderError, |bytes| {
                write_all(&self.stream, &mut self.metrics, bytes)
            });
        self.last_keyframe_request_us = Some(observed_us(&self.services.epoch));
        self.keyframe_request_pending = true;
        self.consume(output);
    }

    pub(super) fn tick_media(&mut self) {
        if !self.ready {
            return;
        }
        let now = Instant::now();
        if self.role == Role::Source {
            if now >= self.next_capture {
                self.next_capture = now + self.capture_interval;
                self.capture_and_send();
            }
            if now >= self.next_ping {
                self.send_ping();
                self.next_ping = now + PING_INTERVAL;
            }
        }
    }

    fn capture_and_send(&mut self) {
        let at = observed_us(&self.services.epoch);
        let captured = match self.source.as_mut() {
            Some(source) => source.capture_encode(at),
            None => Err("share capture worker is unavailable".into()),
        };
        match captured {
            Ok(frame) => {
                self.metrics.captured = self.metrics.captured.saturating_add(1);
                self.metrics.last_capture_us = frame.capture_us;
                self.metrics.last_encode_us = frame.encode_us;
                if let Some(config) = frame.config {
                    self.send_video_config(config);
                }
                if let Some((meta, packet)) = frame.video {
                    self.metrics.encoded = self.metrics.encoded.saturating_add(1);
                    self.send_video(meta, packet.bytes());
                }
            }
            Err(reason) => {
                self.failure.get_or_insert(reason);
                self.close_transport = true;
            }
        }
    }

    fn send_video_config(&mut self, config: superconnect_core::media_recovery::VideoConfigWireV1) {
        let output = self.driver.send_video_config(config, |bytes| {
            write_all(&self.stream, &mut self.metrics, bytes)
        });
        self.consume(output);
    }

    fn send_video(&mut self, meta: superconnect_core::wire::VideoFrameMeta, bytes: &[u8]) {
        let output = self.driver.send_video(meta, bytes, |frame| {
            write_all(&self.stream, &mut self.metrics, frame)
        });
        let successful = output.error.is_none();
        self.consume(output);
        if successful {
            self.metrics.sent = self.metrics.sent.saturating_add(1);
        }
    }

    fn send_ping(&mut self) {
        let sequence = self.ping_sequence;
        let Some(next) = sequence.checked_add(1) else {
            self.failure = Some("local ping sequence exhausted".into());
            return;
        };
        self.ping_sequence = next;
        let sent_at = observed_us(&self.services.epoch);
        let output = self.driver.send_ping(sequence, Some(sent_at), |bytes| {
            write_all(&self.stream, &mut self.metrics, bytes)
        });
        if output.error.is_none() {
            self.pending_ping = Some((sequence, sent_at));
        }
        self.consume(output);
    }

    pub(super) fn send_receiver_progress(&mut self) {
        if self.role != Role::Receiver {
            return;
        }
        let Some(progress) = self.progress.as_mut() else {
            return;
        };
        let Some(wire) = progress.wire_if_due(observed_us(&self.services.epoch)) else {
            return;
        };
        let output = self.driver.send_receiver_progress(wire, |bytes| {
            write_all(&self.stream, &mut self.metrics, bytes)
        });
        self.consume(output);
    }

    pub(super) fn send_metrics_if_due(&mut self) {
        if Instant::now() < self.next_metrics {
            return;
        }
        self.next_metrics = Instant::now() + METRICS_INTERVAL;
        self.services
            .sample_metrics(self.generation, self.role, &self.metrics);
    }

    fn arm_timer(&mut self, kind: TimerKind, timeout_ms: u64) {
        if self.timers.len() == TIMER_CAPACITY {
            self.failure
                .get_or_insert_with(|| "session timer capacity exceeded".into());
            self.close_transport = true;
            return;
        }
        self.timers.push(Timer {
            deadline: Instant::now() + Duration::from_millis(timeout_ms),
            kind,
        });
    }

    fn cancel_timer(&mut self, matches: impl Fn(TimerKind) -> bool) {
        self.timers.retain(|timer| !matches(timer.kind));
    }
}
