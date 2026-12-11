use superconnect_core::media_recovery::{
    decode_video_config_wire_v1, encode_video_config_wire_v1, VideoCodecV1, VideoConfigWireErrorV1,
    VideoConfigWireV1, VideoHdrModeV1, VIDEO_CONFIG_WIRE_MAX_BYTES_V1,
};

fn sample(refresh_rate: u32) -> VideoConfigWireV1 {
    VideoConfigWireV1 {
        codec: VideoCodecV1::H264,
        width: 2560,
        height: 1600,
        hdr: VideoHdrModeV1::Off,
        low_latency: true,
        refresh_rate,
    }
}

#[test]
fn video_config_wire_round_trips_canonical_bytes() {
    let value = sample(120);
    let encoded = encode_video_config_wire_v1(value).unwrap();
    assert_eq!(encoded, "{\"type\":\"video_config\",\"codec\":\"h264\",\"width\":2560,\"height\":1600,\"hdr\":\"off\",\"lowLatency\":true,\"refreshRate\":120}");
    assert_eq!(decode_video_config_wire_v1(encoded.as_bytes()), Ok(value));
    assert_eq!(
        encode_video_config_wire_v1(sample(0)).unwrap(),
        "{\"type\":\"video_config\",\"codec\":\"h264\",\"width\":2560,\"height\":1600,\"hdr\":\"off\",\"lowLatency\":true}"
    );
}

#[test]
fn video_config_wire_accepts_legacy_defaults_and_field_order() {
    assert_eq!(
        decode_video_config_wire_v1(
            br#" { "height":1080, "type":"video_config", "width":1920, "codec":"h264" } "#
        ),
        Ok(VideoConfigWireV1 {
            codec: VideoCodecV1::H264,
            width: 1920,
            height: 1080,
            hdr: VideoHdrModeV1::Off,
            low_latency: false,
            refresh_rate: 0,
        })
    );
}

#[test]
fn video_config_wire_rejects_malformed_or_unsupported_values() {
    for input in [
        br#"{"type":"video_config","codec":"hevc","width":1920,"height":1080}"#.as_slice(),
        br#"{"type":"video_config","codec":"h264","width":15,"height":1080}"#.as_slice(),
        br#"{"type":"video_config","codec":"h264","width":1920,"height":8193}"#.as_slice(),
        br#"{"type":"video_config","codec":"h264","width":1920,"height":1080,"hdr":"hdr10"}"#
            .as_slice(),
        br#"{"type":"video_config","codec":"h264","width":1920,"height":1080,"lowLatency":1}"#
            .as_slice(),
        br#"{"type":"video_config","codec":"h264","width":1920,"height":1080,"refreshRate":241}"#
            .as_slice(),
        br#"{"type":"video_config","codec":"h264","width":1920,"width":1920,"height":1080}"#
            .as_slice(),
    ] {
        assert!(
            decode_video_config_wire_v1(input).is_err(),
            "accepted {input:?}"
        );
    }
    assert_eq!(
        decode_video_config_wire_v1(&vec![b' '; VIDEO_CONFIG_WIRE_MAX_BYTES_V1 + 1]),
        Err(VideoConfigWireErrorV1::TooLarge)
    );
}
