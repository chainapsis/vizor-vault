use std::time::Duration;

use vault_protocol::{PhaseBudgetPolicy, QrTransportProfile, ResourcePolicyError};

fn profile() -> QrTransportProfile {
    QrTransportProfile {
        fragment_data_bytes: 800,
        frame_interval: Duration::from_millis(200),
        max_source_parts: 128,
        max_transport_bytes: 70 * 1024,
        max_fragment_utf8_bytes: 4096,
        max_renderable_qr_utf8_bytes: 2331,
        max_unique_fragments: 256,
        max_ingest_attempts: 512,
        max_cumulative_fragment_bytes: 512 * 1024,
    }
}

#[test]
fn admits_the_frozen_seventeen_input_transport_request() {
    let shape = profile().shape(20_786).unwrap();
    assert_eq!(shape.envelope_bytes, 20_786);
    assert_eq!(shape.primary_parts, 26);
    assert_eq!(shape.primary_cycle, Duration::from_millis(5_200));
}

#[test]
fn transport_budget_admits_request_without_charging_proved_pczt() {
    assert!(profile().shape(20_786).is_ok());
    assert_eq!(
        profile().shape(87_369),
        Err(ResourcePolicyError::TransportByteLimit {
            required: 87_369,
            maximum: 70 * 1024,
        })
    );
    assert_eq!(
        profile().shape(70 * 1024 + 1),
        Err(ResourcePolicyError::TransportByteLimit {
            required: 70 * 1024 + 1,
            maximum: 70 * 1024,
        })
    );
}

#[test]
fn fragment_and_accumulator_limits_are_independent() {
    assert!(profile().check_fragment_utf8(4096).is_ok());
    assert_eq!(
        profile().check_fragment_utf8(4097),
        Err(ResourcePolicyError::FragmentUtf8Limit {
            required: 4097,
            maximum: 4096,
        })
    );
    assert!(profile().check_renderable_qr_utf8(2331).is_ok());
    assert_eq!(
        profile().check_renderable_qr_utf8(2332),
        Err(ResourcePolicyError::RenderableQrLimit {
            required: 2332,
            maximum: 2331,
        })
    );
    assert!(profile().check_ingest(256, 512, 512 * 1024).is_ok());
    assert_eq!(
        profile().check_ingest(256, 513, 512 * 1024),
        Err(ResourcePolicyError::IngestAttemptLimit {
            required: 513,
            maximum: 512,
        })
    );
    assert_eq!(
        profile().check_ingest(257, 1, 1),
        Err(ResourcePolicyError::UniqueFragmentLimit {
            required: 257,
            maximum: 256,
        })
    );
    assert_eq!(
        profile().check_ingest(1, 1, 512 * 1024 + 1),
        Err(ResourcePolicyError::CumulativeFragmentByteLimit {
            required: 512 * 1024 + 1,
            maximum: 512 * 1024,
        })
    );
}

#[test]
fn source_part_limit_is_checked_before_transport_use() {
    let constrained = QrTransportProfile {
        max_transport_bytes: usize::MAX,
        ..profile()
    };
    assert_eq!(
        constrained.shape(128 * 800 + 1),
        Err(ResourcePolicyError::SourcePartLimit {
            required: 129,
            maximum: 128,
        })
    );
}

#[test]
fn rejects_part_counts_that_cannot_enter_duration_arithmetic() {
    let permissive = QrTransportProfile {
        fragment_data_bytes: 2,
        max_source_parts: usize::MAX,
        max_transport_bytes: usize::MAX,
        ..profile()
    };
    assert_eq!(
        permissive.shape((u32::MAX as usize + 1) * 2),
        Err(ResourcePolicyError::DurationOverflow)
    );
}

#[test]
fn rejects_a_zero_frame_interval() {
    let invalid = QrTransportProfile {
        frame_interval: Duration::ZERO,
        ..profile()
    };
    assert_eq!(
        invalid.shape(20_786),
        Err(ResourcePolicyError::InvalidTransportProfile)
    );
}

#[test]
fn scan_and_review_receive_distinct_deadlines() {
    let shape = profile().shape(20_786).unwrap();
    let budget = PhaseBudgetPolicy {
        scan_cycles: 3,
        scan_grace: Duration::from_secs(5),
        max_scan: Duration::from_secs(90),
        review: Duration::from_secs(120),
    }
    .budget(shape)
    .unwrap();
    assert_eq!(budget.scan, Duration::from_millis(20_600));
    assert_eq!(budget.review, Duration::from_secs(120));
}

#[test]
fn phase_budget_is_bounded_and_rejects_zero_length_phases() {
    let shape = profile().shape(70 * 1024).unwrap();
    let bounded = PhaseBudgetPolicy {
        scan_cycles: 10,
        scan_grace: Duration::from_secs(5),
        max_scan: Duration::from_secs(45),
        review: Duration::from_secs(120),
    }
    .budget(shape)
    .unwrap();
    assert_eq!(bounded.scan, Duration::from_secs(45));

    let invalid = PhaseBudgetPolicy {
        scan_cycles: 0,
        scan_grace: Duration::ZERO,
        max_scan: Duration::from_secs(45),
        review: Duration::from_secs(120),
    };
    assert_eq!(
        invalid.budget(shape),
        Err(ResourcePolicyError::InvalidPhasePolicy)
    );
}

#[test]
fn scan_cap_must_fit_one_complete_cycle_and_startup_grace() {
    let shape = profile().shape(20_786).unwrap();
    let insufficient = PhaseBudgetPolicy {
        scan_cycles: 3,
        scan_grace: Duration::from_secs(5),
        max_scan: Duration::from_secs(10),
        review: Duration::from_secs(120),
    };
    assert_eq!(
        insufficient.budget(shape),
        Err(ResourcePolicyError::InsufficientScanBudget {
            required: Duration::from_millis(10_200),
            maximum: Duration::from_secs(10),
        })
    );
}

#[test]
fn source_count_uses_whole_field_words_even_for_odd_payload_targets() {
    let odd = QrTransportProfile {
        fragment_data_bytes: 441,
        ..profile()
    };
    assert_eq!(odd.shape(881).unwrap().primary_parts, 3);
    let too_small = QrTransportProfile {
        fragment_data_bytes: 1,
        ..profile()
    };
    assert_eq!(too_small.shape(1), Err(ResourcePolicyError::EmptyFragment));
}
