include!(concat!(env!("OUT_DIR"), "/protos/mod.rs"));

#[cfg(test)]
mod desk_sync_proto_tests {
    use super::message::{
        kvm_control, message as msg_pb, misc, DeskSyncAction, DeskSyncPayload, KvmControl,
        KvmDockSwipe, Message, Misc,
    };
    use bytes::Bytes;
    use protobuf::Message as _;

    #[test]
    fn desk_sync_payload_roundtrip_on_kvm_control_field_10() {
        let mut payload = DeskSyncPayload::new();
        payload.event_id = 0x1234_5678_9ABC_DEF0;
        payload.origin_peer_id = "peer-masked-test".to_owned();
        payload.action = DeskSyncAction::DESK_SYNC_LOCK_DESK.into();
        payload.enabled = true;
        payload.mute_audio = true;
        payload.turn_off_privacy = true;
        payload.sleep_display = false;
        payload.keep_awake_grace_secs = 1800;
        payload.auto_end_secs = 3600;
        payload.hops = 0;
        payload.capability_flags = 0b1_1111;
        payload.wol_mac_bytes = Bytes::from_static(&[0x02, 0x11, 0x22, 0x33, 0x44, 0x55]);
        payload.ack_event_id = 42;
        payload.result_code = "ok".to_owned();
        payload.current_meeting_active = true;
        payload.current_dnd_active = false;

        let mut ctrl = KvmControl::new();
        ctrl.union = Some(kvm_control::Union::DeskSync(payload.clone()));
        let ctrl_bytes = ctrl.write_to_bytes().unwrap();
        // Field 10, wire type 2 (length-delimited) => tag byte (10 << 3) | 2 = 0x52.
        assert_eq!(ctrl_bytes[0], 0x52);

        let mut misc = Misc::new();
        misc.set_kvm_control(ctrl);
        let mut msg = Message::new();
        msg.set_misc(misc);

        let encoded = msg.write_to_bytes().unwrap();
        let decoded = Message::parse_from_bytes(&encoded).unwrap();
        let Some(msg_pb::Union::Misc(dec_misc)) = decoded.union else {
            panic!("expected Misc union");
        };
        let Some(misc::Union::KvmControl(dec_ctrl)) = dec_misc.union else {
            panic!("expected KvmControl union");
        };
        let Some(kvm_control::Union::DeskSync(dec)) = dec_ctrl.union else {
            panic!("expected DeskSync union");
        };

        assert_eq!(dec.event_id, payload.event_id);
        assert_eq!(dec.origin_peer_id, payload.origin_peer_id);
        assert_eq!(dec.action.enum_value(), Ok(DeskSyncAction::DESK_SYNC_LOCK_DESK));
        assert!(dec.enabled);
        assert!(dec.mute_audio);
        assert!(dec.turn_off_privacy);
        assert!(!dec.sleep_display);
        assert_eq!(dec.keep_awake_grace_secs, 1800);
        assert_eq!(dec.auto_end_secs, 3600);
        assert_eq!(dec.hops, 0);
        assert_eq!(dec.capability_flags, 0b1_1111);
        assert_eq!(dec.wol_mac_bytes.as_ref(), &[0x02, 0x11, 0x22, 0x33, 0x44, 0x55]);
        assert_eq!(dec.ack_event_id, 42);
        assert_eq!(dec.result_code, "ok");
        assert!(dec.current_meeting_active);
        assert!(!dec.current_dnd_active);
    }

    #[test]
    fn legacy_peer_ignores_unknown_field_10_without_error() {
        // Simulate a legacy message type that does not know about field 10 by parsing
        // a KvmControl(field 10 = DeskSyncPayload) wire buffer as KvmDockSwipe (which only has
        // fields 1..5). Protobuf3 decoders must succeed and stash field 10 in unknown_fields.
        let mut payload = DeskSyncPayload::new();
        payload.event_id = 99;
        payload.action = DeskSyncAction::DESK_SYNC_CAPABILITIES.into();
        let mut ctrl = KvmControl::new();
        ctrl.union = Some(kvm_control::Union::DeskSync(payload));
        let wire = ctrl.write_to_bytes().unwrap();

        let legacy_decoded = KvmDockSwipe::parse_from_bytes(&wire).unwrap();
        assert_eq!(legacy_decoded.motion, 0);
        assert_eq!(legacy_decoded.phase, 0);
        assert!(
            legacy_decoded.special_fields.unknown_fields().iter().any(|(num, _)| num == 10),
            "field 10 must be preserved harmlessly in unknown_fields by older decoders"
        );
    }

    #[test]
    fn all_desk_sync_action_enum_values_match_spec() {
        assert_eq!(DeskSyncAction::DESK_SYNC_ACTION_UNSPECIFIED as i32, 0);
        assert_eq!(DeskSyncAction::DESK_SYNC_LOCK_DESK as i32, 1);
        assert_eq!(DeskSyncAction::DESK_SYNC_LUNCH_BREAK as i32, 2);
        assert_eq!(DeskSyncAction::DESK_SYNC_WAKE_READY as i32, 3);
        assert_eq!(DeskSyncAction::DESK_SYNC_MEETING_MODE as i32, 4);
        assert_eq!(DeskSyncAction::DESK_SYNC_FOCUS_DND as i32, 5);
        assert_eq!(DeskSyncAction::DESK_SYNC_CAPABILITIES as i32, 6);
        assert_eq!(DeskSyncAction::DESK_SYNC_ACK as i32, 7);
    }
}

