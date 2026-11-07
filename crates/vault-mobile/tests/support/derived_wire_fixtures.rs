//! Host-only public fixture export through the existing native DTO encoders.
use std::{fs, path::PathBuf};

use vault_core::{AccountContext, Policy, validate_signing_request};
use vault_protocol::{Message, UrMessageType};

#[test]
#[ignore = "exports public native DTOs into a fresh coordinated fixture stage"]
fn export_native_vault_derived_fixtures() {
    let root = PathBuf::from(
        std::env::var_os("VAULT_DERIVED_FIXTURE_ROOT").expect("VAULT_DERIVED_FIXTURE_ROOT"),
    );
    let directory = root.join("fixtures/native-vault");
    let Message::AccountExport(account) = Message::decode_for_ur_type(
        UrMessageType::Account.as_str(),
        &fs::read(directory.join("account-export.cbor")).unwrap(),
    )
    .unwrap() else {
        panic!("public account kind")
    };
    let Message::SigningRequest(request) = Message::decode_for_ur_type(
        UrMessageType::SignRequest.as_str(),
        &fs::read(directory.join("request.cbor")).unwrap(),
    )
    .unwrap() else {
        panic!("public request kind")
    };
    let response_wire = fs::read(directory.join("response.cbor")).unwrap();
    let Message::SigningResponse(response) =
        Message::decode_for_ur_type(UrMessageType::SignResponse.as_str(), &response_wire).unwrap()
    else {
        panic!("public response kind")
    };
    let context = AccountContext::from_ufvk(
        account.network,
        &account.canonical_ufvk,
        account.account_commitment,
    )
    .unwrap();
    let validated =
        validate_signing_request(Policy::nu6_3(request.network), &request, &context).unwrap();
    response
        .verify_binding(&request, *validated.review_hash())
        .unwrap();
    let review = crate::FeeWarningReview {
        source: validated.review(),
        fee_above_standard: validated.review().fee_above_standard(),
    };
    let binding = crate::native_api::NativeDisplayBinding::Ordinary(crate::VaultNativeBinding {
        handle: crate::VaultNativeToken { bytes: [0; 32] },
        request_digest: *request.request_digest.as_bytes(),
        review_hash: *validated.review_hash().as_bytes(),
        effect_hash: *validated.effect_hash(),
    });
    let display = crate::display::signing_response_display(
        &response_wire,
        &binding,
        crate::native_api::ResponseAuthority {
            profile: crate::SigningProfile::Ordinary,
            action_count: validated.review().action_count,
        },
    )
    .unwrap();
    for (name, bytes) in [
        (
            "native-review.json",
            crate::serialize_json(&review).unwrap(),
        ),
        ("response-display.cbor", response_wire),
        ("response-display.json", display),
    ] {
        let target = directory.join(name);
        assert!(!target.exists(), "fresh derived public fixture required");
        fs::write(target, bytes).unwrap();
    }
}
