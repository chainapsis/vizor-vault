//! Measure the real bounded response codec with an inert, synthetic carrier.
use std::time::{Duration, Instant};
use vizor_vault_protocol::{
    AccountCommitment, ActionSignature, DEFAULT_FRAGMENT_DATA_BYTES, NetworkId, PoolId,
    QrFrameEncoder, RequestId, ReviewHash, SigningRequest,
    logical_manifest::LogicalOperationId,
    signing_limits::{
        COARSER_PIECE_BYTES, ORDINARY_RESPONSE, PQ_RESPONSE, RESPONSE_FRAGMENT_BYTES,
    },
    signing_round::{
        SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse,
        SigningRoundResponseItem, SigningRoundResponseReassembler,
        SigningRoundResponseReceiveStatus,
    },
};

const HEADER: &[u8] = b"HWKS\x0e\x04";
const HISTORICAL_MAX: usize = 56_278;

// There is no NU9 field in RoundResponse. Use fixed-width slots as byte
// containers only. These values are never sent to a wallet or used to sign.
fn wrap(proof: &[u8]) -> SigningRoundResponse {
    let account = AccountCommitment::new([1; 32]);
    let network = NetworkId::Testnet;
    let child = SigningRequest::new(RequestId::new([2; 32]), network, account, vec![3]).unwrap();
    let request = SigningRoundRequest::new(
        LogicalOperationId::new([4; 32]),
        network,
        account,
        vec![SigningRoundRequestChild::new(0, child)],
    )
    .unwrap();

    let mut hwks = HEADER.to_vec();
    hwks.extend(u32::try_from(proof.len()).unwrap().to_le_bytes());
    hwks.extend(proof);
    let pq = PoolId::QuantumSafe.signature_bytes();
    let small = PoolId::Ironwood.signature_bytes();
    let large_bytes = 7 * pq;
    let remainder = hwks.len().saturating_sub(large_bytes).div_ceil(small) * small;
    hwks.resize(large_bytes + remainder, 0);
    let mut slots = Vec::new();
    for (pool, data) in [
        (PoolId::Ironwood, &hwks[..remainder]),
        (PoolId::QuantumSafe, &hwks[remainder..]),
    ] {
        for (index, bytes) in data.chunks_exact(pool.signature_bytes()).enumerate() {
            slots.push(ActionSignature {
                pool,
                action_index: index as u32,
                signature: bytes.into(),
            });
        }
    }
    SigningRoundResponse::new_for_pending(
        &request,
        ReviewHash::new([5; 32]),
        vec![SigningRoundResponseItem::new(slots)],
        vec![],
        true,
    )
    .unwrap()
}

fn extract(response: &SigningRoundResponse) -> Vec<u8> {
    let bytes: Vec<u8> = response.children()[0]
        .signatures()
        .iter()
        .flat_map(|s| s.signature.iter().copied())
        .collect();
    let body = bytes.strip_prefix(HEADER).unwrap();
    let (len, payload) = body.split_first_chunk().unwrap();
    let (proof, padding) = payload.split_at(u32::from_le_bytes(*len) as usize);
    assert!(padding.iter().all(|&b| b == 0));
    proof.to_vec()
}

fn report(label: &str, proof: &[u8]) -> SigningRoundResponse {
    let response = wrap(proof);
    let bytes = response.encode_sensitive().unwrap().len();
    println!(
        "{label} raw={} hwks={} wrapped={bytes} ordinary({})={:+} unified({})={:+} B",
        proof.len(),
        proof.len() + 10,
        ORDINARY_RESPONSE.bytes,
        ORDINARY_RESPONSE.bytes as i64 - bytes as i64,
        PQ_RESPONSE.bytes,
        PQ_RESPONSE.bytes as i64 - bytes as i64
    );
    response
}

fn scan(response: &SigningRoundResponse, piece: usize, loss: u32) -> Option<(usize, usize)> {
    let start = Instant::now();
    let mut tx = if piece == COARSER_PIECE_BYTES[0] {
        let primary =
            QrFrameEncoder::for_signing_round_response(response, RESPONSE_FRAGMENT_BYTES).unwrap();
        if primary.packing() == 1 {
            return None;
        }
        primary.with_packing(1).unwrap()
    } else {
        QrFrameEncoder::for_signing_round_response(response, piece).unwrap()
    };
    let k = tx.fragment_count();
    let mut encode = start.elapsed();
    let mut decode = Duration::ZERO;
    let mut rx = SigningRoundResponseReassembler::for_pending_untimed(true);
    let mut seed = 0x5eedu32;
    let mut received = 0;
    for shown in 1..=2 * k {
        let start = Instant::now();
        let frame = tx.next_frame().unwrap();
        encode += start.elapsed();
        // Match the protocol playback tests' deterministic random draw.
        seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
        if (seed >> 8) % 100 < loss {
            continue;
        }
        received += 1;
        let start = Instant::now();
        let result = rx
            .receive(&frame, Duration::from_millis(shown as u64 * 125))
            .unwrap();
        decode += start.elapsed();
        if let SigningRoundResponseReceiveStatus::Complete(back) = result {
            assert_eq!(&*back, response);
            assert!(extract(&back) == extract(response));
            let n = shown as f64;
            println!(
                "{piece} {loss}% {k} {shown} {received} {} {:.6} {:.6} {:.3} {:.3} {:.3}",
                shown - received,
                encode.as_secs_f64() * 1000.0,
                decode.as_secs_f64() * 1000.0,
                n / 8.0,
                n / 10.0,
                n / 12.0
            );
            return Some((k, shown));
        }
    }
    panic!("response incomplete after one source and repair cycle");
}

fn benchmark(label: &str, proof: &[u8]) {
    assert!(nu9_mobile_bench::verify(proof));
    let response = report(label, proof);
    assert!(extract(&response) == proof);
    println!("piece_B loss source shown received dropped encode_ms decode_ms s@8 s@10 s@12");
    for piece in [
        COARSER_PIECE_BYTES[0],
        DEFAULT_FRAGMENT_DATA_BYTES,
        RESPONSE_FRAGMENT_BYTES,
    ] {
        for loss in [0, 10, 20] {
            if scan(&response, piece, loss).is_none() {
                println!("{piece} unavailable for this size");
                break;
            }
        }
    }
}

fn main() {
    // Report the middle and the largest of a fixed sample, even if coarse
    // playback disappears. The historical length is a separate sizing probe.
    let mut samples: Vec<_> = (0..33).map(|_| nu9_mobile_bench::prove().bytes).collect();
    samples.sort_by_key(Vec::len);
    report("size-only", &vec![0; HISTORICAL_MAX]);
    benchmark("verified-median/33", &samples[16]);
    benchmark("verified-max/33", &samples[32]);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn historical_size_with_framing() {
        let response = wrap(&vec![1; HISTORICAL_MAX]);
        let len = response.encode_sensitive().unwrap().len();
        assert!(len > HISTORICAL_MAX && len < ORDINARY_RESPONSE.bytes);
        assert_eq!(scan(&response, COARSER_PIECE_BYTES[0], 0), None);
    }

    #[test]
    fn losses_require_repairs() {
        let proof = vec![2; 55_414];
        let response = wrap(&proof);
        assert!(extract(&response) == proof);
        for piece in [
            COARSER_PIECE_BYTES[0],
            DEFAULT_FRAGMENT_DATA_BYTES,
            RESPONSE_FRAGMENT_BYTES,
        ] {
            let (k, shown) = scan(&response, piece, 0).unwrap();
            assert_eq!(k, shown);
            assert!(scan(&response, piece, 20).unwrap().1 > k);
        }
    }
}
