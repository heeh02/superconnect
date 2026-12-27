use std::collections::VecDeque;
use superconnect_linux_dev::{
    application::{RuntimeEvent, StreamMetrics},
    session::Role,
};

#[derive(Default)]
pub(crate) struct View {
    pub(crate) source: Option<u64>,
    pub(crate) receiver: Option<u64>,
    pub(crate) pairing: VecDeque<(u64, u64, String, Option<String>)>,
    pub(crate) source_metrics: StreamMetrics,
    pub(crate) receiver_metrics: StreamMetrics,
    pub(crate) message: String,
    pub(crate) last_status: String,
    pub(crate) redraw_local: bool,
    pub(crate) retired_source: u64,
    pub(crate) retired_receiver: u64,
    pub(crate) failed_generation: Option<u64>,
}
impl View {
    pub(crate) fn status(&self) -> String {
        if let Some((_, _, peer, name)) = self.pairing.front() {
            return format!(
                "PAIR {} [{}] | Y accept / N reject",
                name.as_deref().unwrap_or("peer"),
                peer
            );
        }
        format!(
            "S share/stop | Esc stop | R listen | Q quit | TX {} RX {} | {}",
            self.source_metrics.sent, self.receiver_metrics.render_calls, self.message
        )
    }
    pub(crate) fn event(&mut self, event: RuntimeEvent) {
        match event {
            RuntimeEvent::ListenerReady { address } => {
                self.message = format!("listening {address}; temporary pairing identity");
            }
            RuntimeEvent::PeerConnected {
                peer_name, role, ..
            } => {
                self.message = format!(
                    "{role:?} peer {}; authenticating",
                    peer_name.as_deref().unwrap_or("unknown")
                );
            }
            RuntimeEvent::PairingRequested {
                generation,
                operation,
                peer_id,
                peer_name,
            } => {
                // At most one prompt per owned Source/Receiver worker; terminal events precede
                // a replacement on that worker's FIFO event stream.
                self.pairing.retain(|pending| pending.0 != generation);
                self.pairing
                    .push_back((generation, operation, peer_id, peer_name));
            }
            RuntimeEvent::StreamReady {
                generation,
                role,
                peer_id,
            } => {
                if (role == Role::Source && generation <= self.retired_source)
                    || (role == Role::Receiver && generation <= self.retired_receiver)
                {
                    return;
                }
                self.failed_generation = None;
                match role {
                    Role::Source => self.source = Some(generation),
                    Role::Receiver => self.receiver = Some(generation),
                }
                self.pairing.retain(|pending| pending.0 != generation);
                self.message = format!("{role:?} authenticated: {peer_id}");
            }
            RuntimeEvent::Progress {
                generation,
                role,
                metrics,
            } => {
                println!(
                    "{}",
                    serde_json::json!({
                        "event": "stream_metrics", "generation": generation, "role": format!("{role:?}"),
                        "captured": metrics.captured, "encoded": metrics.encoded, "sent": metrics.sent,
                        "received": metrics.received, "decoded": metrics.decoded,
                        "superseded": metrics.superseded, "render_calls": metrics.render_calls,
                        "bytes_written": metrics.bytes_written,
                        "capture_us": metrics.last_capture_us, "encode_us": metrics.last_encode_us,
                        "decode_us": metrics.last_decode_us, "write_us": metrics.last_write_us,
                        "rtt_us": metrics.last_rtt_us, "writer": "serialized_write_through"
                    })
                );
                match role {
                    Role::Source if self.source == Some(generation) => {
                        self.source_metrics = metrics
                    }
                    Role::Receiver if self.receiver == Some(generation) => {
                        self.receiver_metrics = metrics
                    }
                    _ => {}
                }
            }
            RuntimeEvent::Failed {
                generation,
                role,
                reason,
            } => {
                self.clear(generation, role);
                self.failed_generation = Some(generation);
                self.message = format!("{reason}; if first pairing was interrupted, restart Linux");
            }
            RuntimeEvent::Stopped { generation, role } => {
                self.clear(generation, role);
                if self.failed_generation != Some(generation) {
                    self.message = format!("{role:?} stopped");
                }
            }
        }
    }
    pub(crate) fn decide_pairing(
        &mut self,
        approved: bool,
        mut decide: impl FnMut(u64, u64, bool) -> Result<(), String>,
    ) {
        if let Some((generation, operation, _, _)) = self.pairing.pop_front() {
            self.message = match decide(generation, operation, approved) {
                Ok(()) => "Pairing decision sent; awaiting authentication".to_owned(),
                Err(error) => format!("Pairing request ended: {error}"),
            };
        }
    }

    /// A retired image cannot remain under a new peer's status, even if Ready
    /// and the preceding Stop arrived in the same UI tick.
    pub(crate) fn needs_local_frame(&mut self, scene_due: bool) -> bool {
        std::mem::take(&mut self.redraw_local) || (self.receiver.is_none() && scene_due)
    }

    pub(crate) fn render_ack_result(&mut self, generation: u64, result: Result<(), String>) {
        if let Err(error) = result {
            // A reconnect may replace the worker between frame delivery and this ACK.
            // The rejected ACK must never cancel the listener or its replacement session.
            if self.receiver == Some(generation) {
                // A transient full command queue does not end the active session.
                // Keep consuming its frames; only terminal runtime events retire it.
                self.message = error;
            }
        }
    }

    pub(crate) fn clear(&mut self, generation: u64, role: Role) {
        self.pairing.retain(|pending| pending.0 != generation);
        match role {
            Role::Source => {
                self.retired_source = self.retired_source.max(generation);
                if self.source == Some(generation) {
                    self.source = None;
                }
            }
            Role::Receiver => {
                self.retired_receiver = self.retired_receiver.max(generation);
                if self.receiver == Some(generation) {
                    self.receiver = None;
                    self.redraw_local = true;
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn concurrent_prompts_are_retained_and_stale_decision_is_nonfatal() {
        let mut view = View::default();
        for generation in [1, 2] {
            view.event(RuntimeEvent::PairingRequested {
                generation,
                operation: generation + 10,
                peer_id: format!("peer-{generation}"),
                peer_name: None,
            });
        }
        assert_eq!(view.pairing.len(), 2);
        view.decide_pairing(true, |generation, _, _| {
            assert_eq!(generation, 1);
            Err("inactive generation".into())
        });
        assert!(view.message.contains("request ended"));
        assert_eq!(view.pairing.front().unwrap().0, 2);
        view.decide_pairing(false, |generation, operation, approved| {
            assert_eq!((generation, operation, approved), (2, 12, false));
            Ok(())
        });
        assert!(view.pairing.is_empty());
    }

    #[test]
    fn current_render_ack_queue_error_keeps_receiver_consuming() {
        let mut view = View {
            receiver: Some(13),
            ..View::default()
        };
        view.render_ack_result(13, Err("worker command queue is full".into()));
        assert_eq!(view.receiver, Some(13));
        assert_eq!(view.retired_receiver, 0);
        assert!(!view.redraw_local);
        assert!(view.message.contains("queue is full"));
    }

    #[test]
    fn stale_render_ack_preserves_replacement_receiver() {
        let mut view = View {
            receiver: Some(13),
            ..View::default()
        };
        view.render_ack_result(12, Err("inactive generation".into()));
        assert_eq!(view.receiver, Some(13));
        assert!(!view.redraw_local);
    }

    #[test]
    fn stopped_receiver_cannot_be_revived_by_queued_ready_event() {
        let mut view = View {
            receiver: Some(12),
            ..View::default()
        };
        view.clear(12, Role::Receiver);
        view.event(RuntimeEvent::StreamReady {
            generation: 12,
            role: Role::Receiver,
            peer_id: "old-peer".into(),
        });
        assert_eq!(view.receiver, None);
        assert_eq!(view.retired_receiver, 12);
        assert!(view.redraw_local);
        view.event(RuntimeEvent::StreamReady {
            generation: 13,
            role: Role::Receiver,
            peer_id: "current-peer".into(),
        });
        view.event(RuntimeEvent::Stopped {
            generation: 12,
            role: Role::Receiver,
        });
        assert_eq!(view.receiver, Some(13));
        assert!(view.needs_local_frame(false));
        assert!(!view.needs_local_frame(true));
    }

    #[test]
    fn terminal_worker_event_preserves_pairing_failure_reason() {
        let mut view = View {
            source: Some(7),
            ..View::default()
        };
        view.event(RuntimeEvent::Failed {
            generation: 7,
            role: Role::Source,
            reason: "credential unavailable".into(),
        });
        view.event(RuntimeEvent::Stopped {
            generation: 7,
            role: Role::Source,
        });
        assert_eq!(view.source, None);
        assert!(view.message.contains("credential unavailable"));
        assert!(view.message.contains("restart Linux"));
    }
}
