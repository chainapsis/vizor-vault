//! Wallet-side test driver. Only the public stdio wire crosses into the signer.
use serde_json::{Value, json};
use std::{
    io::{BufRead, BufReader, Write},
    process::{Child, ChildStdout, Command, Stdio},
    time::Duration,
};
use vizor_vault_core::{
    governance::{GovernanceContext, PaddingOpening, RealNoteOpening, context_key},
    signing_account::SigningAccountContext,
};
use vizor_vault_protocol::{
    QrFrameEncoder, ReviewHash,
    signing_round::{SigningRoundResponseReassembler, SigningRoundResponseReceiveStatus},
};
#[path = "../../test-support/current_account.rs"]
mod current_account;
#[path = "../../test-support/governance/governance_fixture.rs"]
mod fixtures;
#[path = "../../test-support/governance/governance_recoverable_fixture.rs"]
mod recoverable;
#[path = "../../test-support/governance/governance.rs"]
mod support;

struct Peer {
    child: Child,
    out: BufReader<ChildStdout>,
    seq: u32,
}

impl Peer {
    fn open(network: &str, account: &str) -> Self {
        let mut child = Command::new(env!("CARGO_BIN_EXE_vault-sim"))
            .arg("stdio")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .unwrap();
        let mut peer = Self {
            out: BufReader::new(child.stdout.take().unwrap()),
            child,
            seq: 0,
        };
        let ready =
            peer.send(json!({"op":"open","account":account,"network":network,"pq_keys":false}));
        assert_eq!(ready["event"], "ready");
        assert_eq!(ready["network"], network);
        peer
    }
    fn send(&mut self, mut command: Value) -> Value {
        self.seq += 1;
        command["seq"] = json!(self.seq);
        command["v"] = json!(2);
        writeln!(self.child.stdin.as_mut().unwrap(), "{command}").unwrap();
        let mut line = String::new();
        self.out.read_line(&mut line).unwrap();
        let r: Value = serde_json::from_str(&line).unwrap();
        assert_eq!(r["seq"], self.seq);
        r
    }
    fn close(mut self) {
        assert_eq!(self.send(json!({"op":"close"}))["event"], "closed");
        assert!(self.child.wait().unwrap().success());
    }
    fn refused(mut self, r: Value, status: &str) {
        assert_eq!(r["event"], "refused");
        assert_eq!(r["status"], status);
        assert_eq!(self.child.wait().unwrap().code(), Some(10));
    }
}
impl Drop for Peer {
    fn drop(&mut self) {
        self.child.stdin.take();
        let _ = self.child.wait();
    }
}

fn vote(index: usize, network: &str, account: &str, refusal: Option<&str>) {
    let mut peer = Peer::open(network, account);
    let fixture = &recoverable::FIXTURES[index];
    assert!(fixture.pairing != fixtures::FIXTURES[index].pairing);
    let request = recoverable::request(fixture);
    let mut encoder = QrFrameEncoder::for_signing_round_request(&request, 420).unwrap();
    let n = encoder.fragment_count();
    assert!(n > 2);
    let mut primary: Vec<_> = (0..n).map(|_| encoder.next_frame().unwrap()).collect();
    primary.reverse();
    primary.pop(); // Lose primary number one and deliver a duplicate.
    primary.insert(0, primary[0].clone());
    for (i, frame) in primary.iter().enumerate() {
        let progress = peer.send(json!({"op":"feed","frame":frame}));
        assert_eq!(progress["event"], "progress");
        assert_eq!(progress["unique"], i.max(1) * encoder.packing());
    }
    for _ in 0..n {
        let reviewed = peer.send(json!({"op":"feed","frame":encoder.next_frame().unwrap()}));
        if reviewed["event"] == "progress" {
            continue;
        }
        if let Some(status) = refusal {
            return peer.refused(reviewed, status);
        }
        assert_eq!(reviewed["event"], "reviewed", "{:?}", reviewed["status"]);
        assert_eq!(reviewed["purpose"], "voting_delegation");
        let review: Value =
            serde_json::from_str(reviewed["review_json"].as_str().unwrap()).unwrap();
        assert!(
            review["purpose"] == reviewed["purpose"]
                && review["review_binding"] == reviewed["binding"]
        );
        let mut binding = [0; 32];
        hex::decode_to_slice(reviewed["binding"].as_str().unwrap(), &mut binding).unwrap();
        let ready = peer.send(json!({"op":"approve","binding":reviewed["binding"]}));
        assert_eq!(ready["event"], "response_ready", "{:?}", ready["status"]);
        let mut decoder = SigningRoundResponseReassembler::for_pending_untimed(false);
        let count = ready["frame_count"].as_u64().unwrap();
        for slot in 1..=count {
            let frame = peer.send(json!({"op":"next","render":"both"}));
            assert!(
                frame["png"].is_string(),
                "{:?} {:?} {:?}",
                frame["event"],
                frame["status"],
                frame["code"]
            );
            if let SigningRoundResponseReceiveStatus::Complete(response) = decoder
                .receive(
                    &serde_json::from_value::<Vec<u8>>(frame["frame"].clone()).unwrap(),
                    Duration::ZERO,
                )
                .unwrap()
            {
                assert_eq!(slot, count);
                response
                    .verify_binding(&request, ReviewHash::new(binding))
                    .unwrap();
                assert_eq!(response.children().len(), fixture.signatures.len());
                assert_eq!(peer.send(json!({"op":"done"}))["event"], "ready");
                return peer.close();
            }
        }
        panic!("incomplete voting response");
    }
    panic!("missing Reed-Solomon recovery");
}

#[test]
fn governance_recovers_dropped_frames_and_verifies_response_binding() {
    vote(2, "mainnet", "base", None);
    vote(4, "testnet", "base", None);
}
#[test]
fn typed_refusals() {
    vote(0, "testnet", "base", Some("NetworkMismatch"));
    vote(4, "testnet", "pass-b", Some("BindingMismatch"));
    for (command, status) in [
        (
            json!({"op":"verify_address","payload":"invalid"}),
            "InvalidInput",
        ),
        (json!({"op":"feed","frame":[1,2,3]}), "InvalidInput"),
        (
            json!({"op":"feed","frame":[8,1,16,5]}),
            "UnsupportedRequest",
        ),
        (
            json!({"op":"feed","frame":vec![8u8;vizor_vault_protocol::MAX_QR_FRAME_BYTES+1]}),
            "ResourceLimit",
        ),
        (json!({"op":"feed","frame":[255,0]}), "InvalidInput"),
        (
            json!({"op":"feed","frame":[8,1,16,127]}),
            "UnsupportedVersion",
        ),
    ] {
        let mut peer = Peer::open("testnet", "base");
        let reply = peer.send(command);
        peer.refused(reply, status);
    }
}

#[test]
fn one_time_addresses_follow_selected_network_and_account() {
    use zcash_address::{ToAddress, ZcashAddress};
    use zcash_protocol::consensus::NetworkType::Test;
    let receive: Value = serde_json::from_str(include_str!(
        "../../../fixtures/native-vault/receive-addresses.json"
    ))
    .unwrap();
    let address = |i: usize| receive["cases"][i]["address"].as_str().unwrap();
    let pq: Value = serde_json::from_str(include_str!(
        "../../../fixtures/mobile/pq-public-vault-testnet.json"
    ))
    .unwrap();
    let sapling: Value = serde_json::from_str(include_str!(
        "../../../fixtures/app/sapling-payment-owned-transparent-native-review.json"
    ))
    .unwrap();
    let sapling = sapling
        .pointer("/content/members/0/review/outputs/0/address")
        .unwrap()
        .as_str()
        .unwrap();
    let mut peer = Peer::open("mainnet", "base");
    let wrong = peer.send(json!({"op":"verify_address","payload":address(0)}));
    assert_eq!(wrong["verdict"], 9);
    assert_eq!(wrong["active_network"], 1);
    assert_eq!(wrong["detected_network"], 2);
    let testnet = peer.send(json!({"op":"switch_network","network":"testnet"}));
    assert_eq!(testnet["network"], "testnet");
    for (payload, kind, verdict) in [
        (address(0), 1, 1),
        (address(3), 1, 2),
        (address(4), 1, 4),
        (
            &ZcashAddress::from_transparent_p2pkh(Test, [7; 20]).encode(),
            2,
            5,
        ),
        (&ZcashAddress::from_tex(Test, [7; 20]).encode(), 4, 5),
        (sapling, 5, 1),
        (pq["receiveAddress"].as_str().unwrap(), 1, 1),
    ] {
        let verified = peer.send(json!({"op":"verify_address","payload":payload}));
        assert_eq!(
            verified["event"], "address_verified",
            "{:?}",
            verified["status"]
        );
        assert!(verified["address"] == payload);
        if payload == address(0) {
            assert_eq!(
                verified["receiver_mask"],
                vizor_vault_core::address_check::ORCHARD
            );
        }
        if payload == pq["receiveAddress"] {
            assert_eq!(
                verified["receiver_mask"],
                vizor_vault_core::address_check::PQ_RECEIVE
            );
        }
        assert_eq!(verified["address_kind"], kind);
        assert_eq!(verified["verdict"], verdict, "kind {kind}");
    }

    let main = peer.send(json!({"op":"switch_network","network":"mainnet"}));
    assert_eq!(main["network"], "mainnet");
    assert!(main["account_commitment"] != testnet["account_commitment"]);
    let again = peer.send(json!({"op":"switch_network","network":"testnet"}));
    assert!(again["account_commitment"] == testnet["account_commitment"]);
    peer.close();
    let mut foreign = Peer::open("testnet", "pass-b");
    let other = foreign.send(json!({"op":"verify_address","payload":pq["receiveAddress"]}));
    assert_eq!(other["verdict"], 8);
    foreign.close();
}

#[test]
fn nu9_mobile_review_approval_display_and_policy() {
    use vizor_vault_protocol::{
        AccountCommitment, NetworkId, RequestFormat, RequestId, SigningRequest,
        logical_manifest::LogicalOperationId,
        signing_round::{ShieldedAuthorization, SigningRoundRequest, SigningRoundRequestChild},
    };
    const HYBRID_PAYMENT: &[u8] =
        include_bytes!("../../vizor-vault-store/tests/hwks/hybrid-payment.hwks");
    const MAIN_HYBRID_PAYMENT: &[u8] =
        include_bytes!("../../vizor-vault-store/tests/hwks/mainnet-hybrid-payment.hwks");
    const MAIN_PAY: &[u8] = include_bytes!("../../vizor-vault-store/tests/hwks/mainnet-pay.hwks");
    const MAIN_PQ: &[u8] =
        include_bytes!("../../vizor-vault-store/tests/hwks/mainnet-payment.hwks");
    const SELF: &[u8] = include_bytes!("../../vizor-vault-store/tests/hwks/self.hwks");
    const PAY: &[u8] = include_bytes!("../../vizor-vault-store/tests/hwks/pay.hwks");
    const MAX: &[u8] = include_bytes!("../../vizor-vault-store/tests/hwks/max.hwks");
    const PQ: &[u8] = include_bytes!("../../vizor-vault-store/tests/hwks/payment.hwks");
    const HYBRID: &[u8] = include_bytes!("../../vizor-vault-store/tests/hwks/hybrid.hwks");
    for (network, body, refusal) in [
        ("testnet", SELF, None),
        ("testnet", PAY, None),
        ("testnet", MAX, None),
        ("testnet", PQ, None),
        ("mainnet", MAIN_PAY, None),
        ("mainnet", MAIN_PQ, None),
        ("testnet", HYBRID_PAYMENT, None),
        ("mainnet", MAIN_HYBRID_PAYMENT, None),
        ("testnet", HYBRID, Some("HybridNotSupported")),
    ] {
        let mut peer = Peer::open(network, "base");
        let ready = peer.send(json!({"op":"account_qr","density":0}));
        assert_eq!(ready["frame_count"], 2);
        let ready = peer.send(json!({"op":"done"}));
        let mut account = [0; 32];
        hex::decode_to_slice(ready["account_commitment"].as_str().unwrap(), &mut account).unwrap();
        let account = AccountCommitment::new(account);
        let id = if network == "testnet" {
            NetworkId::Testnet
        } else {
            NetworkId::Mainnet
        };
        let payment = body[5] == 3;
        let format = if payment {
            RequestFormat::HwksPqShielded
        } else {
            RequestFormat::HwksKeySwitch
        };
        let child = SigningRequest::with_format(
            RequestId::new([17; 32]),
            id,
            account,
            format,
            body.to_vec(),
        )
        .unwrap();
        let request = SigningRoundRequest::new(
            LogicalOperationId::new([17; 32]),
            id,
            account,
            vec![SigningRoundRequestChild::new(0, child)],
        )
        .unwrap();
        let mut encoder = QrFrameEncoder::for_signing_round_request(&request, 800).unwrap();
        let mut review = Value::Null;
        for i in 0..encoder.fragment_count() {
            review = peer.send(json!({"op":"feed","frame":encoder.next_frame().unwrap()}));
            if i + 1 < encoder.fragment_count() {
                assert_eq!(review["event"], "progress");
            }
        }
        if let Some(status) = refusal {
            assert_eq!(review["code"], "policy");
            peer.refused(review, status);
            continue;
        }
        assert_eq!(review["event"], "reviewed");
        assert_eq!(
            review["purpose"],
            if payment { "pq_shielded" } else { "key_switch" }
        );
        let mut binding = [0; 32];
        hex::decode_to_slice(review["binding"].as_str().unwrap(), &mut binding).unwrap();
        let ready = peer.send(json!({"op":"approve","binding":review["binding"]}));
        assert_eq!(ready["event"], "response_ready");
        let count = ready["frame_count"].as_u64().unwrap();
        assert_eq!(ready["repair"], count);
        if !payment {
            assert_eq!(ready["coarser"], json!([]));
        }
        let mut decoder = SigningRoundResponseReassembler::for_request_untimed(&request, false);
        let mut response = None;
        for slot in 0..count {
            let frame = peer.send(json!({"op":"next","slot":slot,"render":"bytes"}));
            let bytes = serde_json::from_value::<Vec<u8>>(frame["frame"].clone()).unwrap();
            if let SigningRoundResponseReceiveStatus::Complete(value) =
                decoder.receive(&bytes, Duration::ZERO).unwrap()
            {
                assert_eq!(slot + 1, count);
                response = Some(value);
            }
        }
        let response = response.unwrap();
        response
            .verify_binding(&request, ReviewHash::new(binding))
            .unwrap();
        assert_eq!(
            response.encode_sensitive().unwrap().len().div_ceil(882) as u64,
            count
        );
        match response.children()[0].authorization().unwrap() {
            ShieldedAuthorization::KeySwitch(proof) => assert!(!payment && proof.len() > 50_000),
            ShieldedAuthorization::PqShielded(signature) => {
                assert!(payment && signature.len() == 8954)
            }
        }
        assert_eq!(peer.send(json!({"op":"done"}))["event"], "ready");
        peer.close();
    }
}
