//! Host-only replay of modeled decoded-camera events through the binary QR codec.
//!
//! This does not run a camera, authenticate custody or admit a signing profile.
//! Times are a deterministic input model, never measured phone performance.

use std::{env, fs::File, io::Read, path::Path, time::Duration};

use anyhow::{Context, Result, ensure};
use serde::{Deserialize, Serialize};
use vizor_vault_protocol::{
    Error, MAX_FRAGMENT_DATA_BYTES, MAX_SEQUENCE_NUMBER, MAX_SIGNING_ENVELOPE_BYTES,
    MAX_SIGNING_ROUND_REQUEST_CUMULATIVE_QR_COST as MAX_CUMULATIVE_QR_COST,
    MAX_SIGNING_ROUND_REQUEST_INGEST_ATTEMPTS as MAX_INGEST_ATTEMPTS,
    MAX_SIGNING_ROUND_REQUEST_UNIQUE_FRAGMENTS as MAX_UNIQUE_FRAGMENTS, Message, QrFrameEncoder,
    QrReassembler, ReceiveStatus, SESSION_TIMEOUT,
};
use vizor_vault_test_host::binary_qr::render;

const MAX_SCENARIOS: usize = 64;
const MAX_CAPTURE_EVENTS: u64 = 20_000;
const MAX_CONFIG_BYTES: usize = 64 * 1024;

#[derive(Clone, Copy, Debug, Deserialize, Serialize)]
#[serde(rename_all = "snake_case")]
enum DisplayMode {
    PrimaryLoop,
    Parity,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct Scenario {
    name: String,
    fragment_data_bytes: usize,
    frame_interval_ms: u64,
    capture_interval_ms: u64,
    capture_phase_ms: u64,
    scan_window_ms: u64,
    /// Models the combined native/channel single-flight turnaround, not CPU time.
    turnaround_ms: u64,
    drop_every_capture: Option<u64>,
    miss_first_cycle_every_frame: Option<u64>,
    display_mode: DisplayMode,
    deduplicate_consecutive: bool,
}

impl Scenario {
    fn validate(&self) -> Result<()> {
        ensure!(
            !self.name.is_empty()
                && self.name.len() <= 64
                && self
                    .name
                    .bytes()
                    .all(|c| c.is_ascii_alphanumeric() || b"-_".contains(&c)),
            "scenario name must be a short ASCII label"
        );
        ensure!(
            (1..=MAX_FRAGMENT_DATA_BYTES).contains(&self.fragment_data_bytes),
            "fragment size exceeds the codec bound"
        );
        ensure!(
            self.scan_window_ms > 0
                && u128::from(self.scan_window_ms) <= SESSION_TIMEOUT.as_millis(),
            "scan window must fit the existing protocol timeout"
        );
        ensure!(
            (1..=self.scan_window_ms).contains(&self.frame_interval_ms)
                && (1..=self.scan_window_ms).contains(&self.capture_interval_ms),
            "interval must fit the modeled scan window"
        );
        ensure!(
            self.capture_phase_ms < self.capture_interval_ms
                && self.capture_phase_ms < self.scan_window_ms,
            "capture phase must precede the first interval and scan deadline"
        );
        ensure!(
            self.turnaround_ms <= self.scan_window_ms,
            "turnaround exceeds scan window"
        );
        ensure!(
            self.drop_every_capture != Some(0),
            "zero capture-loss period"
        );
        ensure!(
            self.miss_first_cycle_every_frame != Some(0),
            "zero display-loss period"
        );
        let captures =
            (self.scan_window_ms - 1 - self.capture_phase_ms) / self.capture_interval_ms + 1;
        ensure!(
            captures <= MAX_CAPTURE_EVENTS,
            "modeled capture count exceeds the host bound"
        );
        ensure!(
            (self.scan_window_ms - 1) / self.frame_interval_ms < u64::from(MAX_SEQUENCE_NUMBER),
            "modeled display count exceeds the host bound"
        );
        Ok(())
    }
}

#[derive(Debug, Default, Serialize)]
struct Metrics {
    modeled_captures: u64,
    missed_captures: u64,
    backpressure_drops: u64,
    consecutive_drops: u64,
    native_calls: u64,
    accepted_calls: u64,
    accepted_fragment_bytes: usize,
    accepted_frame_cost: usize,
    native_duplicates: u64,
    unique_fragments: usize,
    primary_parts: usize,
    largest_qr_side_modules: usize,
    last_capture_ms: Option<u64>,
}

#[derive(Debug, Serialize)]
struct Replay {
    scenario: Scenario,
    outcome: &'static str,
    metrics: Metrics,
}

impl Replay {
    fn stop(mut self, outcome: &'static str) -> Self {
        self.outcome = outcome;
        self
    }
}

fn rejection(error: Error) -> &'static str {
    match error {
        Error::FragmentCountLimit(_) => "source_part_limit",
        Error::IngestAttemptLimit => "ingest_attempt_limit",
        Error::CumulativeByteLimit => "cumulative_byte_limit",
        Error::UniqueFragmentLimit => "unique_fragment_limit",
        Error::SessionTimedOut => "protocol_timeout",
        Error::EncoderExhausted => "encoder_exhausted",
        _ => "codec_rejected",
    }
}

fn check_qr(fragment: &[u8], metrics: &mut Metrics) -> bool {
    let Ok(qr) = render(fragment) else {
        return false;
    };
    metrics.largest_qr_side_modules = metrics.largest_qr_side_modules.max(qr.width());
    true
}

fn replay(message: &Message, scenario: Scenario) -> Result<Replay> {
    scenario.validate()?;
    let mut result = Replay {
        scenario,
        outcome: "scan_window_exhausted",
        metrics: Metrics::default(),
    };
    let config = result.scenario.clone();
    let mut encoder = match QrFrameEncoder::new(message, config.fragment_data_bytes) {
        Ok(encoder) => encoder,
        Err(error) => return Ok(result.stop(rejection(error))),
    };
    let count = encoder.fragment_count();
    result.metrics.primary_parts = count;
    // At most the production source-part bound is retained. Parity fragments
    // are generated one at a time and are never accumulated into a trace.
    let mut primary = Vec::with_capacity(count);
    for _ in 0..count {
        let fragment = encoder.next_frame().context("encode primary fragment")?;
        if !check_qr(&fragment, &mut result.metrics) {
            return Ok(result.stop("qr_unrenderable"));
        }
        primary.push(fragment);
    }
    let mut repair = None;
    let mut last_submitted: Option<zeroize::Zeroizing<Vec<u8>>> = None;
    let mut decoder = QrReassembler::new_for(message.message_type());
    let mut busy_until_ms = 0;
    let mut capture_ms = config.capture_phase_ms;
    while capture_ms < config.scan_window_ms {
        let display_index = (capture_ms / config.frame_interval_ms) as usize;
        let fragment = match config.display_mode {
            DisplayMode::PrimaryLoop => &primary[display_index % count],
            DisplayMode::Parity if count == 1 || display_index % (count * 2) < count => {
                &primary[display_index % count]
            }
            DisplayMode::Parity => {
                let seq = (display_index % (count * 2) + 1) as u32;
                if !matches!(repair,Some((last,_)) if last==seq) {
                    let frame = encoder.frame_with_sequence(seq)?;
                    if !check_qr(&frame, &mut result.metrics) {
                        return Ok(result.stop("qr_unrenderable"));
                    }
                    repair = Some((seq, frame));
                }
                &repair.as_ref().expect("repair frame").1
            }
        };
        let metrics = &mut result.metrics;
        metrics.modeled_captures += 1;
        metrics.last_capture_ms = Some(capture_ms);
        let missed = config
            .drop_every_capture
            .is_some_and(|period| metrics.modeled_captures.is_multiple_of(period))
            || (display_index < count
                && config
                    .miss_first_cycle_every_frame
                    .is_some_and(|period| (display_index as u64 + 1).is_multiple_of(period)));
        if missed {
            metrics.missed_captures += 1;
        } else if capture_ms < busy_until_ms {
            metrics.backpressure_drops += 1;
        } else if config.deduplicate_consecutive && last_submitted.as_ref() == Some(fragment) {
            metrics.consecutive_drops += 1;
        } else {
            last_submitted = Some(fragment.clone());
            busy_until_ms = capture_ms + config.turnaround_ms;
            metrics.native_calls += 1;
            match decoder.receive(fragment, Duration::from_millis(capture_ms)) {
                Ok(status) => {
                    metrics.accepted_calls += 1;
                    metrics.accepted_fragment_bytes += fragment.len();
                    metrics.accepted_frame_cost += vizor_vault_protocol::frame_cost(fragment.len());
                    match status {
                        ReceiveStatus::Incomplete {
                            unique_fragments, ..
                        } => metrics.unique_fragments = unique_fragments,
                        ReceiveStatus::Duplicate {
                            unique_fragments, ..
                        } => {
                            metrics.unique_fragments = unique_fragments;
                            metrics.native_duplicates += 1;
                        }
                        ReceiveStatus::Complete(decoded) => {
                            metrics.unique_fragments = count * encoder.packing();
                            return Ok(result.stop(if decoded == *message {
                                "complete"
                            } else {
                                "canonical_mismatch"
                            }));
                        }
                    }
                }
                Err(error) => return Ok(result.stop(rejection(error))),
            }
        }
        capture_ms += config.capture_interval_ms;
    }
    Ok(result)
}

fn default_scenarios() -> Vec<Scenario> {
    let mut cases = Vec::new();
    for bytes in [200, 400, 600, 800, 1024] {
        let base = Scenario {
            name: format!("{bytes}-dedup"),
            fragment_data_bytes: bytes,
            frame_interval_ms: 200,
            capture_interval_ms: 40,
            capture_phase_ms: 0,
            scan_window_ms: 120_000,
            turnaround_ms: 0,
            drop_every_capture: None,
            miss_first_cycle_every_frame: None,
            display_mode: DisplayMode::PrimaryLoop,
            deduplicate_consecutive: true,
        };
        cases.push(Scenario {
            name: format!("{bytes}-unfiltered"),
            deduplicate_consecutive: false,
            ..base.clone()
        });
        cases.push(base.clone());
        cases.push(Scenario {
            name: format!("{bytes}-miss-first-cycle"),
            miss_first_cycle_every_frame: Some(5),
            ..base.clone()
        });
        cases.push(Scenario {
            name: format!("{bytes}-aliased-primary"),
            capture_interval_ms: 400,
            ..base.clone()
        });
        cases.push(Scenario {
            name: format!("{bytes}-aliased-parity"),
            capture_interval_ms: 400,
            display_mode: DisplayMode::Parity,
            ..base
        });
    }
    cases
}

fn read_bounded(path: &Path, maximum: usize) -> Result<Vec<u8>> {
    let mut bytes = Vec::new();
    File::open(path)
        .context("open input")?
        .take(maximum as u64 + 1)
        .read_to_end(&mut bytes)
        .context("read input")?;
    ensure!(bytes.len() <= maximum, "input exceeds the host byte bound");
    Ok(bytes)
}

fn main() -> Result<()> {
    let mut args = env::args_os().skip(1);
    let message_kind = args
        .next()
        .context("usage: qr_scan_replay <kind> <canonical.pb> <report.json> [scenarios.json]")?;
    let message_kind = message_kind
        .to_str()
        .context("message type must be UTF-8")?;
    let message_kind = match message_kind {
        "1" => vizor_vault_protocol::MessageKind::Account,
        "4" => vizor_vault_protocol::MessageKind::RoundRequest,
        "5" => vizor_vault_protocol::MessageKind::RoundResponse,
        _ => vizor_vault_protocol::MessageKind::Unknown,
    };
    ensure!(
        message_kind != vizor_vault_protocol::MessageKind::Unknown,
        "unsupported message type"
    );
    let input = args.next().context("missing canonical PROTOBUF path")?;
    let output = args.next().context("missing report path")?;
    let scenarios = args.next();
    ensure!(args.next().is_none(), "unexpected extra argument");
    let bytes = read_bounded(Path::new(&input), MAX_SIGNING_ENVELOPE_BYTES)?;
    let message =
        Message::decode_for_kind(message_kind, &bytes).context("decode canonical input")?;
    ensure!(message.encode()? == bytes, "input must be canonical");
    let scenarios: Vec<Scenario> = match scenarios {
        Some(path) => serde_json::from_slice(&read_bounded(Path::new(&path), MAX_CONFIG_BYTES)?)
            .context("decode scenarios")?,
        None => default_scenarios(),
    };
    ensure!(
        !scenarios.is_empty() && scenarios.len() <= MAX_SCENARIOS,
        "invalid scenario count"
    );
    let results = scenarios
        .into_iter()
        .map(|s| replay(&message, s))
        .collect::<Result<Vec<_>>>()?;
    let report = serde_json::json!({
        "schema": "vizor.qr-scan-replay.v1",
        "hostOnly": true,
        "physicalCameraEvidence": false,
        "timingBasis": "modeled decoded capture timestamps; no wall-clock measurement",
        "adapterModel": "single flight then consecutive equality; no pixel decoding or OS callbacks",
        "canonicalEnvelopeBytes": bytes.len(),
        "qrErrorCorrection": "M",
        "limits": { "ingestAttempts": MAX_INGEST_ATTEMPTS,
            "cumulativeFrameCost": MAX_CUMULATIVE_QR_COST,
            "uniqueFragments": MAX_UNIQUE_FRAGMENTS },
        "results": results,
    });
    std::fs::write(output, serde_json::to_vec_pretty(&report)?).context("write host report")?;
    println!(
        "Wrote {} host-only replay scenarios; physical camera acceptance remains unverified",
        results.len()
    );
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fixture() -> Message {
        Message::decode_for_kind(
            vizor_vault_protocol::MessageKind::RoundRequest,
            include_bytes!(
                "../../../fixtures/hash-domains-v1/native-immediate-producer/test-immediate-17/request.pb"
            ),
        )
        .unwrap()
    }

    fn scenario() -> Scenario {
        // Keep an even primary count for the every-other-frame sampling case.
        Scenario {
            fragment_data_bytes: 198,
            ..default_scenarios().remove(1)
        }
    }

    #[test]
    fn real_codec_reproduces_repeated_capture_budget_failure_and_dedup_recovery() {
        let message = fixture();
        let config = Scenario {
            capture_interval_ms: 2,
            scan_window_ms: 30_000,
            ..scenario()
        };
        let filtered = replay(&message, config.clone()).unwrap();
        assert_eq!(filtered.metrics.primary_parts, 106);
        assert_eq!(filtered.outcome, "complete");
        assert_eq!(filtered.metrics.native_calls, 106);
        assert_eq!(filtered.metrics.native_duplicates, 0);
        assert_eq!(filtered.metrics.last_capture_ms, Some(21_000));
        let unfiltered = replay(
            &message,
            Scenario {
                deduplicate_consecutive: false,
                ..config
            },
        )
        .unwrap();
        assert_eq!(unfiltered.outcome, "ingest_attempt_limit");
        assert_eq!(
            unfiltered.metrics.accepted_calls,
            MAX_INGEST_ATTEMPTS as u64
        );
        assert_eq!(
            unfiltered.metrics.native_calls,
            MAX_INGEST_ATTEMPTS as u64 + 1
        );
    }

    #[test]
    fn misses_in_first_cycle_recover_without_global_duplicate_suppression() {
        let result = replay(
            &fixture(),
            Scenario {
                miss_first_cycle_every_frame: Some(5),
                ..scenario()
            },
        )
        .unwrap();
        assert_eq!(result.outcome, "complete");
        assert!(result.metrics.native_duplicates > 0);
        assert!(result.metrics.native_calls > result.metrics.primary_parts as u64);
        assert!(result.metrics.last_capture_ms.unwrap() >= 21_200);
    }

    #[test]
    fn sampling_alias_does_not_claim_primary_loop_completion() {
        let result = replay(
            &fixture(),
            Scenario {
                capture_interval_ms: 400,
                ..scenario()
            },
        )
        .unwrap();
        assert_eq!(result.outcome, "scan_window_exhausted");
        assert_eq!(result.metrics.unique_fragments, 106);
        assert!(result.metrics.native_duplicates > 0);
    }

    #[test]
    fn parity_recovers_missing_primary_parts_under_the_same_sampling_alias() {
        let result = replay(
            &fixture(),
            Scenario {
                capture_interval_ms: 400,
                display_mode: DisplayMode::Parity,
                ..scenario()
            },
        )
        .unwrap();
        assert_eq!(result.outcome, "complete");
        assert!(result.metrics.last_capture_ms.unwrap() > 20_800);
        assert!(result.metrics.native_calls <= MAX_INGEST_ATTEMPTS as u64);
    }

    #[test]
    fn complete_loss_ends_at_scan_deadline_without_starting_a_native_session() {
        let result = replay(
            &fixture(),
            Scenario {
                drop_every_capture: Some(1),
                ..scenario()
            },
        )
        .unwrap();
        assert_eq!(result.outcome, "scan_window_exhausted");
        assert_eq!(result.metrics.modeled_captures, 3000);
        assert_eq!(result.metrics.native_calls, 0);
        assert_eq!(
            result.metrics.missed_captures,
            result.metrics.modeled_captures
        );
    }

    #[test]
    fn backpressure_does_not_extend_on_suppressed_duplicate_captures() {
        let result = replay(
            &fixture(),
            Scenario {
                turnaround_ms: 80,
                ..scenario()
            },
        )
        .unwrap();
        assert_eq!(result.outcome, "complete");
        assert_eq!(result.metrics.native_calls, 106);
        assert_eq!(result.metrics.last_capture_ms, Some(21_000));
        assert!(result.metrics.backpressure_drops > 0);
        assert!(result.metrics.consecutive_drops > 0);
    }

    #[test]
    fn binary_qr_supports_dense_frames_at_level_m() {
        let result = replay(
            &fixture(),
            Scenario {
                fragment_data_bytes: 1280,
                ..scenario()
            },
        )
        .unwrap();
        assert_eq!(result.outcome, "complete");
        assert!(result.metrics.largest_qr_side_modules <= 177);
    }

    #[test]
    fn cumulative_bytes_can_exhaust_before_the_attempt_limit() {
        let result = replay(
            &fixture(),
            Scenario {
                fragment_data_bytes: 1024,
                capture_interval_ms: 1,
                scan_window_ms: 20_000,
                deduplicate_consecutive: false,
                ..scenario()
            },
        )
        .unwrap();
        assert_eq!(result.outcome, "cumulative_byte_limit");
        assert!(result.metrics.accepted_calls < MAX_INGEST_ATTEMPTS as u64);
        assert!(result.metrics.accepted_frame_cost <= MAX_CUMULATIVE_QR_COST);
        assert_eq!(
            result.metrics.native_calls,
            result.metrics.accepted_calls + 1
        );
    }

    #[test]
    fn source_part_rejection_precedes_camera_and_reassembly() {
        let result = replay(
            &fixture(),
            Scenario {
                fragment_data_bytes: 2,
                ..scenario()
            },
        )
        .unwrap();
        assert_eq!(result.outcome, "source_part_limit");
        assert_eq!(result.metrics.modeled_captures, 0);
        assert_eq!(result.metrics.native_calls, 0);
    }

    #[test]
    fn capture_phase_cannot_extend_the_absolute_scan_deadline() {
        let config = Scenario {
            capture_phase_ms: 17,
            scan_window_ms: 21_017,
            ..scenario()
        };
        let expired = replay(&fixture(), config.clone()).unwrap();
        assert_eq!(expired.outcome, "scan_window_exhausted");
        assert_eq!(expired.metrics.unique_fragments, 210);
        let completed = replay(
            &fixture(),
            Scenario {
                scan_window_ms: 21_018,
                ..config
            },
        )
        .unwrap();
        assert_eq!(completed.outcome, "complete");
        assert_eq!(completed.metrics.last_capture_ms, Some(21_017));
        assert_eq!(completed.metrics.unique_fragments, 212);
    }

    #[test]
    fn scenario_configuration_rejects_unknown_fields() {
        let mut config = serde_json::to_value(scenario()).unwrap();
        config["unrecognized_setting"] = serde_json::json!(true);
        assert!(serde_json::from_value::<Scenario>(config).is_err());
    }

    #[test]
    fn repeated_replay_has_no_decoder_or_duplicate_history_from_the_previous_capture() {
        let first = replay(&fixture(), scenario()).unwrap();
        let second = replay(&fixture(), scenario()).unwrap();
        assert_eq!(
            serde_json::to_value(first.metrics).unwrap(),
            serde_json::to_value(second.metrics).unwrap()
        );
        assert_eq!(second.outcome, "complete");
    }

    #[test]
    fn host_work_and_model_inputs_are_bounded() {
        for invalid in [
            Scenario {
                frame_interval_ms: 0,
                ..scenario()
            },
            Scenario {
                capture_interval_ms: 0,
                ..scenario()
            },
            Scenario {
                capture_interval_ms: u64::MAX,
                ..scenario()
            },
            Scenario {
                capture_phase_ms: 40,
                ..scenario()
            },
            Scenario {
                scan_window_ms: 120_001,
                ..scenario()
            },
            Scenario {
                capture_interval_ms: 1,
                ..scenario()
            },
            Scenario {
                frame_interval_ms: 1,
                ..scenario()
            },
            Scenario {
                turnaround_ms: u64::MAX,
                ..scenario()
            },
            Scenario {
                fragment_data_bytes: 0,
                ..scenario()
            },
            Scenario {
                drop_every_capture: Some(0),
                ..scenario()
            },
            Scenario {
                miss_first_cycle_every_frame: Some(0),
                ..scenario()
            },
        ] {
            assert!(invalid.validate().is_err());
        }
    }

    #[test]
    fn bounded_input_reader_rejects_instead_of_allocating_the_entire_file() {
        let directory = tempfile::tempdir().unwrap();
        let input = directory.path().join("synthetic.bin");
        std::fs::write(&input, [0; 65]).unwrap();
        assert!(read_bounded(&input, 64).is_err());
        assert_eq!(read_bounded(&input, 65).unwrap().len(), 65);
    }
}
