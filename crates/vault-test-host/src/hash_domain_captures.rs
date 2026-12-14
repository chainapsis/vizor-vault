//! Bind the unchanged public producer PCZTs and captured signatures to the
//! current review. Only write to a fresh, explicitly supplied staging tree.
use crate::{
    current_account, native_immediate_corpus::NativeImmediateCase,
    native_producer_corpus::NativeCorpusCase, round_fixture,
};
use std::{fs, io::Write, path::Path};
use vault_core::{
    signing_account::SigningAccountContext, signing_round_verification::prepare_request,
    spend::SpendPolicy,
};
use vault_protocol::{
    Message, ReviewHash, UrMessageType,
    signing_round::{SigningRoundRequest, SigningRoundResponse},
};

#[path = "../../vault-protocol/tests/support/retained_response_facts.rs"]
mod retained_response_facts;

fn save(path: &Path, bytes: &[u8]) {
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    fs::File::create_new(path)
        .unwrap()
        .write_all(bytes)
        .unwrap();
}

fn capture(
    source: &Path,
    output: &Path,
    account: &[u8],
    prefix: &str,
) -> (SigningRoundRequest, SigningAccountContext) {
    let Message::AccountExport(export) =
        Message::decode_for_ur_type(UrMessageType::Account.as_str(), account).unwrap()
    else {
        panic!("public account");
    };
    let context = SigningAccountContext::from_account_export(&export).unwrap();
    let request_name = format!("{prefix}request.cbor");
    let request =
        round_fixture::retained_public_request(&fs::read(source.join(&request_name)).unwrap());
    assert_eq!(request.account_commitment(), export.account_commitment);
    let prepared = prepare_request(
        &context,
        SpendPolicy::provisional(export.network),
        request.clone(),
        round_fixture::limits(),
    )
    .unwrap();
    let response_name = format!("{prefix}response.cbor");
    let facts = retained_response_facts::structural_response(
        &fs::read(source.join(&response_name)).unwrap(),
        &request,
    );
    assert!(facts.sapling_proof_keys().is_empty());
    let response = SigningRoundResponse::new(
        &request,
        ReviewHash::new(*prepared.review().binding().as_bytes()),
        facts.children().to_vec(),
    )
    .unwrap()
    .encode()
    .unwrap();
    prepared.verify_response(&response).unwrap();
    save(&output.join(request_name), &request.encode().unwrap());
    save(&output.join(response_name), &response);
    (request, context)
}

fn capture_vault(source: &Path, output: &Path, prefix: &str) {
    let name = format!("{prefix}account-export.cbor");
    let account = current_account::encoded(&fs::read(source.join(&name)).unwrap());
    let (request, context) = capture(source, output, &account, prefix);
    save(&output.join(name), &account);
    let network = request.network();
    let spend = context
        .validate_member(
            SpendPolicy::provisional(network),
            request.children()[0].request(),
            vault_core::spend::SpendScope::Single,
        )
        .unwrap();
    let review =
        crate::spend_review::encode(spend.review(), spend.review_hash().as_bytes()).unwrap();
    save(&output.join(format!("{prefix}review.json")), &review);
    let receive = crate::receive_fixture::fixture_for_network(network, &account, &review).unwrap();
    save(
        &output.join(format!("{prefix}receive-addresses.json")),
        &receive,
    );
    if network == vault_protocol::NetworkId::Mainnet {
        let frames = super::request_frames(&request.encode().unwrap()).unwrap();
        save(
            &output.join(format!("{prefix}request-frames.json")),
            &frames,
        );
    }
}

#[test]
#[ignore = "explicit public fixture capture to a new directory"]
fn capture_public_host_envelopes() {
    assert!(std::env::var_os("VAULT_PROTOCOL_V1_STAGED_ROOT").is_none());
    let source = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures");
    let output = std::env::var_os("VAULT_HOST_CAPTURE_DIR").unwrap();
    let output = Path::new(&output);
    fs::create_dir(output).unwrap();
    for case in NativeCorpusCase::ALL {
        let relative = Path::new("native-producer-roundtrip").join(case.label());
        let account = current_account::encoded(
            &fs::read(source.join(&relative).join("account-export.cbor")).unwrap(),
        );
        capture(
            &source.join(&relative),
            &output.join(&relative),
            &account,
            "",
        );
        save(
            &output.join(&relative).join("account-export.cbor"),
            &account,
        );
    }
    for case in NativeImmediateCase::ALL {
        let relative = Path::new("native-immediate-producer").join(case.label());
        capture(
            &source.join(&relative),
            &output.join(&relative),
            &case.account_export_bytes().unwrap(),
            "",
        );
    }
    for (relative, prefix) in [
        ("native-vault", ""),
        ("native-vault-v2/mainnet", "mainnet-"),
    ] {
        capture_vault(&source.join(relative), &output.join(relative), prefix);
    }
    let ordinary = "signing-round-v1/testnet/base-ordinary-ironwood";
    let pairing = current_account::encoded(
        &fs::read(source.join(ordinary).join("account-export.cbor")).unwrap(),
    );
    capture(
        &source.join(ordinary).join("rounds"),
        &output.join(ordinary).join("rounds"),
        &pairing,
        "000-",
    );
    fs::create_dir(output.join("companion-account")).unwrap();
    crate::qr_fixture::write_companion_account_vectors(
        &output.join("companion-account/vectors.json"),
    )
    .unwrap();
}
