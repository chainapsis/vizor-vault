//! Restage only public synthetic bindings. The source hash pins every original
//! byte, including the captured commitment, child digests and exact PCZTs.
use minicbor::Decoder;
use sha2::{Digest, Sha256};
use std::{
    collections::BTreeMap,
    fs,
    io::Write,
    path::{Path, PathBuf},
};
use vault_protocol::{
    AccountCommitment, Message, NetworkId, RequestId, SigningRequest, UrMessageType,
    compute_account_commitment, pq_transparent::PqTransparentRequest,
};

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn save(path: &Path, bytes: &[u8]) {
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    fs::File::create_new(path)
        .unwrap()
        .write_all(bytes)
        .unwrap();
}

fn files(dir: &Path, result: &mut Vec<PathBuf>) {
    for entry in fs::read_dir(dir).unwrap() {
        let entry = entry.unwrap();
        let kind = entry.file_type().unwrap();
        if kind.is_dir() {
            files(&entry.path(), result);
        } else if kind.is_file()
            && entry
                .path()
                .extension()
                .is_some_and(|s| s == "cbor" || s == "hex")
        {
            result.push(entry.path());
        }
    }
}

type Accounts = BTreeMap<[u8; 32], AccountCommitment>;

fn current_account(source: &[u8], accounts: &mut Accounts) -> Vec<u8> {
    let mut d = Decoder::new(source);
    d.map().unwrap().unwrap();
    assert_eq!(d.u8().unwrap(), 2);
    let network = NetworkId::try_from(d.u8().unwrap()).unwrap();
    assert_eq!(d.u8().unwrap(), 3);
    let index = d.u32().unwrap();
    assert_eq!(d.u8().unwrap(), 4);
    d.skip().unwrap();
    assert_eq!(d.u8().unwrap(), 5);
    let current = compute_account_commitment(network, index, d.str().unwrap()).unwrap();
    assert_eq!(d.u8().unwrap(), 6);
    let original: [u8; 32] = d.bytes().unwrap().try_into().unwrap();
    if let Some(previous) = accounts.insert(original, current) {
        assert_eq!(previous, current);
    }
    // Retain information-only keys (including the historical height probe)
    // that the current encoder deliberately does not emit.
    let mut bytes = source.to_vec();
    bytes[d.position() - 32..d.position()].copy_from_slice(current.as_bytes());
    let decoded = Message::decode_for_ur_type(UrMessageType::Account.as_str(), &bytes).unwrap();
    let canonical = decoded.encode().unwrap();
    assert_eq!(
        Message::decode_for_ur_type(UrMessageType::Account.as_str(), &canonical).unwrap(),
        decoded
    );
    bytes
}

fn child_pins(body: &[u8], accounts: &Accounts) -> String {
    let mut d = Decoder::new(body);
    let mut network = None;
    let mut account = None;
    let mut pins = Vec::new();
    for _ in 0..d.map().unwrap().unwrap() {
        match d.u8().unwrap() {
            3 => network = Some(NetworkId::try_from(d.u8().unwrap()).unwrap()),
            4 => {
                let id: [u8; 32] = d.bytes().unwrap().try_into().unwrap();
                account = Some(accounts[&id]);
                pins.push(hex(accounts[&id].as_bytes()));
            }
            9 => {
                for _ in 0..d.array().unwrap().unwrap() {
                    let mut id = None;
                    let mut pczt = None;
                    for _ in 0..d.map().unwrap().unwrap() {
                        match d.u8().unwrap() {
                            2 => id = Some(RequestId::new(d.bytes().unwrap().try_into().unwrap())),
                            3 => pczt = Some(d.bytes().unwrap().to_vec()),
                            _ => d.skip().unwrap(),
                        }
                    }
                    let request = SigningRequest::new(
                        id.unwrap(),
                        network.unwrap(),
                        account.unwrap(),
                        pczt.unwrap(),
                    )
                    .unwrap();
                    pins.push(hex(request.request_digest.as_bytes()));
                }
            }
            _ => d.skip().unwrap(),
        }
    }
    assert!(pins.len() > 1);
    pins.join("\t")
}

/// Rebuilds a captured PQ request under a current account commitment, keeping
/// every other field, including a linked request's TEX child (key 7).
fn rebind_request(old: &PqTransparentRequest, account: AccountCommitment) -> PqTransparentRequest {
    let funding = old.funding().collect::<Vec<_>>();
    match old.tex_child() {
        Some(child) => PqTransparentRequest::linked_tex(
            old.request_id(),
            old.network(),
            account,
            old.pczt(),
            &funding,
            child,
        ),
        None => PqTransparentRequest::new(
            old.request_id(),
            old.network(),
            account,
            old.pczt(),
            &funding,
        ),
    }
    .unwrap()
}

#[test]
fn rebinding_a_linked_request_keeps_the_tex_child() {
    let account = AccountCommitment::new([7; 32]);
    let funding: [&[u8]; 2] = [b"funding-0", b"funding-1"];
    for child in [None, Some(&b"unsigned-tex-payment"[..])] {
        let old = match child {
            Some(child) => PqTransparentRequest::linked_tex(
                RequestId::new([1; 32]),
                NetworkId::Testnet,
                account,
                b"bonsai-payment",
                &funding,
                child,
            ),
            None => PqTransparentRequest::new(
                RequestId::new([1; 32]),
                NetworkId::Testnet,
                account,
                b"bonsai-payment",
                &funding,
            ),
        }
        .unwrap();
        let rebuilt = rebind_request(&old, account);
        assert_eq!(rebuilt.tex_child(), child);
        assert_eq!(rebuilt.encode().unwrap(), old.encode().unwrap());
        assert_eq!(rebuilt.request_digest(), old.request_digest());
        let decoded = PqTransparentRequest::decode(&rebuilt.encode().unwrap()).unwrap();
        assert_eq!(decoded.tex_child(), child);
    }
}

#[test]
fn rebinding_the_checked_in_linked_request_is_byte_identical() {
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join(
        "../../fixtures/hash-domains-v1/adapter-contracts/pq-inputs/tex_payment.request.cbor",
    );
    let bytes = fs::read(path).unwrap();
    let old = PqTransparentRequest::decode(&bytes).unwrap();
    assert!(
        old.tex_child().is_some(),
        "the fixture must be a linked request"
    );
    let rebuilt = rebind_request(&old, old.account_commitment());
    assert_eq!(rebuilt.encode().unwrap().as_slice(), bytes.as_slice());
    assert_eq!(rebuilt.tex_child(), old.tex_child());
}

#[test]
#[ignore = "exports public account and request bindings to a new directory"]
fn export_hash_domain_captures() {
    let output = PathBuf::from(std::env::var_os("VAULT_DOMAIN_CAPTURE_DIR").unwrap());
    assert!(output.is_absolute());
    fs::create_dir(&output).unwrap();
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures");
    let mut inputs = Vec::new();
    for family in [
        "account-export",
        "signing-round-v1",
        "approved-schedule-producer",
        "transparent-operations",
        "transparent-tex-operations",
        "governance-v3",
        "governance-tx1-profile-v1",
        "native-immediate-producer",
        "governance-bip39-v1",
        "native-vault",
        "native-vault-v2",
        "native-producer-roundtrip",
        "sapling-viewing-account",
        "sapling-payments",
        "sapling-self-only",
        "mobile",
        "source-part-boundary",
        "adapter-contracts/pq-inputs",
    ] {
        files(&root.join(family), &mut inputs);
    }
    inputs.sort();
    let mut accounts = Accounts::new();
    let mut pins = BTreeMap::new();
    for path in &inputs {
        let name = path.file_name().unwrap().to_str().unwrap();
        if name.ends_with(".hex") && path.starts_with(root.join("account-export")) {
            let text = fs::read_to_string(path).unwrap();
            let source = (0..text.trim().len())
                .step_by(2)
                .map(|i| u8::from_str_radix(&text[i..i + 2], 16).unwrap())
                .collect::<Vec<_>>();
            let bytes = if name == "testnet-quantum-storage.hex" {
                // Preserve the unsigned negative vector. Exercise the normal
                // parser and round trip with a structural field 24 first.
                let mut paired = source.clone();
                paired[0] += 1;
                paired.extend([0x18, 24, 0x58, 64]);
                paired.extend([0x42; 64]);
                let mut unsigned = current_account(&paired, &mut accounts);
                unsigned.truncate(source.len());
                unsigned[0] = source[0];
                assert_eq!(
                    Message::decode_for_ur_type(UrMessageType::Account.as_str(), &unsigned),
                    Err(vault_protocol::Error::CborShape)
                );
                unsigned
            } else {
                current_account(&source, &mut accounts)
            };
            save(
                &output.join("account-export").join(name),
                format!("{}\n", hex(&bytes)).as_bytes(),
            );
        } else if name.contains("account") {
            let source = fs::read(path).unwrap();
            let current = current_account(&source, &mut accounts);
            pins.insert(hex(&Sha256::digest(&source)), hex(&current));
        }
    }
    for path in &inputs {
        let name = path.file_name().unwrap().to_str().unwrap();
        if !name.contains("request") {
            continue;
        }
        let body = fs::read(path).unwrap();
        if name.ends_with(".request.cbor") {
            let old = PqTransparentRequest::decode(&body).unwrap();
            let current = rebind_request(&old, accounts[old.account_commitment().as_bytes()]);
            save(
                &output.join("adapter-contracts/pq-inputs").join(name),
                &current.encode().unwrap(),
            );
        } else {
            eprintln!(
                "Public source {}",
                path.strip_prefix(&root).unwrap().display()
            );
            pins.insert(hex(&Sha256::digest(&body)), child_pins(&body, &accounts));
        }
    }
    let rows = pins
        .into_iter()
        .map(|(k, v)| format!("{k}\t{v}\n"))
        .collect::<String>();
    save(&output.join("retained-bindings.tsv"), rows.as_bytes());
}
