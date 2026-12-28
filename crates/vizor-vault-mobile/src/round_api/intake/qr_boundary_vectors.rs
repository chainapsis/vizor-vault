use super::*;

#[test]
fn shared_combined_pczt_and_child_vectors_keep_resource_status() {
    let fixture = std::fs::read_to_string(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../fixtures/hash-domains-v1/qr-independent-request-boundaries.tsv"
    ))
    .unwrap();
    let mut checked = 0;
    for line in fixture.lines().filter(|line| !line.starts_with('#')) {
        let fields: Vec<_> = line.split('\t').collect();
        assert_eq!(fields.len(), 5);
        if !matches!(fields[1], "combined_pczt" | "children") {
            continue;
        }
        let body = hex::decode(fields[4]).unwrap();
        let result = SigningRoundRequest::decode(&body);
        if fields[3] == "complete" {
            let request = result.unwrap();
            let mut tx =
                vizor_vault_protocol::QrFrameEncoder::for_signing_round_request(&request, 600)
                    .unwrap();
            let mut rx =
                vizor_vault_protocol::signing_round::SigningRoundRequestReassembler::new_untimed();
            let count = tx.fragment_count();
            for n in 1..=count {
                let frame = tx.next_frame().unwrap();
                let received = rx.receive(&frame, std::time::Duration::ZERO).unwrap();
                assert_eq!(
                    matches!(
                        received,
                        vizor_vault_protocol::signing_round::SigningRoundRequestReceiveStatus::Complete(
                            _
                        )
                    ),
                    n == count
                );
            }
        } else {
            assert_eq!(fields[3], "resource_limit");
            assert_eq!(
                map_intake_transport(result.unwrap_err()),
                VaultNativeStatus::ResourceLimit,
                "{}",
                fields[0]
            );
        }
        checked += 1;
    }
    assert_eq!(checked, 4);
}
