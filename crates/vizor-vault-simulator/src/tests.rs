use super::*;
use serde_json::Value;
use vizor_vault_protocol::{
    QrFrameEncoder,
    signing_limits::MAX_SIDE,
    signing_round::SigningRoundRequest,
    signing_round::{SigningRoundResponseReassembler, SigningRoundResponseReceiveStatus},
};

const PQ: &[u8] = include_bytes!(
    "../../../fixtures/hash-domains-v1/adapter-contracts/coin-round-inputs/shielding.pb"
);
const PAY: &[u8] = include_bytes!(
    "../../../fixtures/hash-domains-v1/signing-round-v1/testnet/base-ordinary-ironwood/rounds/000-request.pb"
);

fn send(s: &mut Session, mut cmd: Value, event: &str) -> Value {
    cmd["v"] = json!(2);
    cmd["seq"] = json!(s.seq);
    let (line, _) = s.process(&serde_json::to_vec(&cmd).unwrap());
    let reply: Value = serde_json::from_slice(&line).unwrap();
    assert!(
        reply["event"] == event,
        "expected {event} at {}: {:?} {:?}",
        s.seq,
        reply["stage"].as_str(),
        reply["status"].as_str()
    );
    assert!(
        line.len()
            <= if event == "reviewed" {
                REVIEW_LINE
            } else {
                LINE
            }
    );
    reply
}
fn review(s: &mut Session, pq: bool) -> Value {
    let mut encoder = if pq {
        QrFrameEncoder::for_signing_round_request(&SigningRoundRequest::decode(PQ).unwrap(), 300)
    } else {
        QrFrameEncoder::for_signing_round_request(&SigningRoundRequest::decode(PAY).unwrap(), 300)
    }
    .unwrap();
    for i in 1..=encoder.fragment_count() {
        let last = i == encoder.fragment_count();
        let r = send(
            s,
            json!({"op":"feed","frame":encoder.next_frame().unwrap()}),
            if last { "reviewed" } else { "progress" },
        );
        if last {
            let again = send(s, json!({"op":"review"}), "reviewed");
            assert!(again["review_json"] == r["review_json"] && again["binding"] == r["binding"]);
            let review: Value = serde_json::from_str(r["review_json"].as_str().unwrap()).unwrap();
            assert_eq!(r["purpose"], "payment");
            assert!(review["review_binding"] == r["binding"] && review["purpose"] == r["purpose"]);
            return r["binding"].clone();
        }
    }
    panic!("no review")
}
#[test]
fn public_abi_rounds_and_display() {
    let s = &mut Session::new();
    send(
        s,
        json!({"op":"open","account":"base","pq_keys":true}),
        "ready",
    );
    send(s, json!({"op":"account_qr","density":1}), "account_ready");
    let account = send(s, json!({"op":"next","render":"bytes"}), "frame");
    assert!(
        serde_json::from_value::<Vec<u8>>(account["frame"].clone())
            .unwrap()
            .starts_with(&[8, 1, 16, 1])
    );
    send(s, json!({"op":"done"}), "ready");
    review(s, false);
    send(s, json!({"op":"reject"}), "rejected");
    let binding = review(s, false);
    send(
        s,
        json!({"op":"approve","binding":binding}),
        "response_ready",
    );
    let first = send(s, json!({"op":"next","render":"bytes"}), "frame");
    send(s, json!({"op":"redisplay"}), "response_ready");
    let repeated = send(s, json!({"op":"next","render":"bytes"}), "frame");
    assert!(first["frame"] == repeated["frame"]);
    send(s, json!({"op":"done"}), "ready");
    let binding = review(s, true);
    let info = send(
        s,
        json!({"op":"approve","binding":binding}),
        "response_ready",
    );
    let n = info["frame_count"].as_u64().unwrap();
    let mut decoder = SigningRoundResponseReassembler::for_pending_untimed(true);
    let mut max = 0;
    let mut first = Value::Null;
    for i in 0..n {
        let frame = send(s, json!({"op":"next","render":"both"}), "frame");
        if i == 0 {
            first = frame["frame"].clone()
        }
        max = max.max(frame["side"].as_u64().unwrap() as usize);
        let result = decoder
            .receive(
                &serde_json::from_value::<Vec<u8>>(frame["frame"].clone()).unwrap(),
                std::time::Duration::ZERO,
            )
            .unwrap();
        assert_eq!(
            matches!(result, SigningRoundResponseReceiveStatus::Complete(_)),
            i + 1 == n
        );
    }
    assert!((1..=MAX_SIDE).contains(&max));
    let tail = send(s, json!({"op":"next","render":"bytes"}), "frame");
    assert!(tail["frame"] != first && tail["slot"] == n);
    let coarse = send(
        s,
        json!({"op":"next","render":"bytes","density":1}),
        "frame",
    );
    assert!(coarse["slot"] == 2 * n);
    let png = send(
        s,
        json!({"op":"next","render":"png","density":0,"slot":0}),
        "frame",
    );
    assert!(png["slot"] == 0 && png.get("frame").is_none() && png["png"].is_string());
    send(s, json!({"op":"done"}), "ready");
    assert_eq!(vizor_vault_mobile::vault_work_pending(), 0);
    review(s, false);
    // Invalid wire syntax fails before calling mobile. A well-formed but
    // different binding below must still report the product's own status.
    let invalid = send(s, json!({"op":"approve","binding":"??"}), "error");
    assert!(invalid["stage"] == "sim" && invalid["code"] == "bad_command");
    review(s, false);
    let refused = send(
        s,
        json!({"op":"approve","binding":"00".repeat(32)}),
        "refused",
    );
    assert!(refused["stage"] == "approve" && refused["status"] == "BindingMismatch");
    assert_eq!(vizor_vault_mobile::vault_work_pending(), 0);
}
#[test]
fn closed_commands() {
    for command in [
        json!({"op":"open","account":"real","pq_keys":false}),
        json!({"op":"open","account":"base","pq_keys":false,"network":"regtest"}),
        json!({"op":"open","account":"base","pq_keys":false,"seed":"forbidden"}),
        json!({"op":"next","render":"png","slot":null}),
        json!({"op":"close","frame":""}),
        json!({"op":"feed","frame":"text"}),
        json!({"op":"feed","frame":[256]}),
        json!({"op":"feed","frame":[-1]}),
        json!({"op":"next","render":"text"}),
    ] {
        let mut input = command;
        input["v"] = json!(2);
        input["seq"] = json!(1);
        assert!(serde_json::from_value::<Request>(input).is_err());
    }
}
