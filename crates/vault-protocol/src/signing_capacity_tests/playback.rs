//! Host transport measurements using deterministic misses and entry positions.
//! Time is simulated. These cases measure neither camera nor signing performance.
use super::*;

fn request_cycle(mut encoder: UrFragmentEncoder) -> Vec<Zeroizing<String>> {
    let k = encoder.fragment_count();
    assert!(matches!(k, 219 | 256));
    (0..2 * k)
        .map(|_| Zeroizing::new(encoder.next_fragment().unwrap()))
        .collect()
}

fn response_cycle(encoder: UrFragmentEncoder) -> Vec<Zeroizing<String>> {
    let k = encoder.fragment_count();
    // Both large responses exceed the 128-part limit at either coarser density.
    assert!(matches!(k, 209 | 219));
    let budget = signing_response_repair_budget(k, &[]).unwrap();
    (1..=k as u32)
        .chain(encoder.repair_tail(budget).unwrap())
        .map(|seq| Zeroizing::new(encoder.fragment_with_sequence(seq).unwrap()))
        .collect()
}

// Keep generated text private even on failure. The same frame IDs repeat on
// pass two. No reset, counter substitution or third pass is allowed.
fn playback<T: PartialEq>(
    family: UrMessageType,
    cycle: Vec<Zeroizing<String>>,
    expected: &T,
    decode: fn(&[u8]) -> Result<T, Error>,
) {
    let slots = cycle.len();
    let text: usize = cycle.iter().map(|frame| frame.len()).sum();
    assert!(slots * 2 <= 1024 && text * 2 <= 1572864);
    if family == UrMessageType::PqResponse {
        assert_eq!(slots, 509);
        assert!(text * 2 <= 1293878);
    }
    let mut seed = 0x5eedu32;
    let mut draw = || {
        seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
        (seed >> 8) as usize
    };
    for trial in 0..6 {
        let start = match trial {
            0 => 0,
            1 => slots - 1,
            _ => draw() % slots,
        };
        let mut rx = BoundedUrReassembler::new(ReassemblyLifetime::Timed, STANDARD_UR_ADMISSION)
            .with_family(family);
        let mut attempts = 0;
        let mut bytes = 0;
        let mut misses = 0;
        let mut duplicates = 0;
        let mut complete = None;
        'scan: for slot in 0..slots * 2 {
            if trial >= 2 && draw() % 100 < 10 {
                misses += 1;
                continue;
            }
            let frame = &cycle[(start + slot) % slots];
            let now = Duration::from_millis(slot as u64 * 167);
            for _ in 0..=usize::from(trial >= 2 && draw() % 100 < 5) {
                attempts += 1;
                bytes += frame.len();
                match rx.receive(frame, now, decode).unwrap() {
                    BoundedReceiveStatus::Complete(value) => {
                        assert!(&value == expected);
                        complete = Some(slot + 1);
                        break 'scan;
                    }
                    BoundedReceiveStatus::Duplicate { .. } => duplicates += 1,
                    BoundedReceiveStatus::Incomplete { .. } => {}
                }
                assert_eq!((rx.attempts, rx.cumulative_bytes), (attempts, bytes));
            }
        }
        assert!(attempts <= 1024 && bytes <= 1572864);
        let shown = complete.expect("incomplete scan");
        if trial >= 2 {
            assert!(misses > 0 && duplicates > 0);
        }
        println!(
            "{family:?} slots={slots} loop_bytes={text} start={start} shown={shown} misses={misses} duplicates={duplicates} attempts={attempts} bytes={bytes}"
        );
    }
}

#[test]
fn switching_density_preserves_attempts_and_deadline() {
    let _policy = measure();
    let reply = response(97, 0).unwrap();
    let frame = |piece| {
        let tx = UrFragmentEncoder::for_signing_round_response(&reply, piece).unwrap();
        Zeroizing::new(tx.fragment_with_sequence(1).unwrap())
    };
    let primary = frame(600);
    let coarse = frame(200);
    let mut rx = signing_round::SigningRoundResponseReassembler::new();
    // Repeated callbacks at the same timestamp isolate the attempt cap.
    // Revisiting the original geometry must not grant another scan budget.
    for i in 0..1024 {
        let part = if i == 512 { &coarse } else { &primary };
        rx.receive(part, Duration::ZERO).unwrap();
    }
    assert!(matches!(
        rx.receive(&coarse, Duration::ZERO),
        Err(Error::IngestAttemptLimit)
    ));
    rx.receive(&primary, Duration::ZERO).unwrap();
    rx.receive(&coarse, SESSION_TIMEOUT - Duration::from_millis(1))
        .unwrap();
    assert!(matches!(
        rx.receive(&primary, SESSION_TIMEOUT),
        Err(Error::SessionTimedOut)
    ));
}

#[test]
fn ordinary_playback_at_both_request_limits_and_response_limit() {
    let _policy = measure();
    for (piece, sizes) in [(300, [38285, 38286]), (600, [65535, 65308])] {
        let request = ordinary(&sizes).unwrap();
        let tx = UrFragmentEncoder::for_signing_round_request(&request, piece).unwrap();
        playback(
            UrMessageType::RoundRequest,
            request_cycle(tx),
            &request,
            SigningRoundRequest::decode,
        );
    }
    // This independent structural response has a different member set.
    let reply = response(1896, 42).unwrap();
    let tx = UrFragmentEncoder::for_signing_round_response(&reply, 600).unwrap();
    playback(
        UrMessageType::RoundResponse,
        response_cycle(tx),
        &reply,
        SigningRoundResponse::decode,
    );
}

#[test]
fn pq_playback_from_both_request_limits_to_sixteen_signatures() {
    let _policy = measure();
    for (piece, size) in [(300, 68481), (600, 122753)] {
        let mut parents = (0..16).map(|i| vec![i; size / 16]).collect::<Vec<_>>();
        parents[0].extend(vec![0; size % 16]);
        let request = payment(&parents.iter().map(Vec::as_slice).collect::<Vec<_>>()).unwrap();
        let tx = UrFragmentEncoder::for_pq_transparent_request(&request, piece).unwrap();
        playback(
            UrMessageType::PqRequest,
            request_cycle(tx),
            &request,
            PqTransparentRequest::decode,
        );

        let signatures = (0..16)
            .map(|i| PqInputSignature::new(i, &[0; PQ_SIGNATURE_BYTES]).unwrap())
            .collect();
        let reply = PqTransparentResponse::new(&request, signatures).unwrap();
        let tx = UrFragmentEncoder::for_pq_transparent_response(&reply, 600).unwrap();
        playback(
            UrMessageType::PqResponse,
            response_cycle(tx),
            &reply,
            PqTransparentResponse::decode,
        );
    }
}
