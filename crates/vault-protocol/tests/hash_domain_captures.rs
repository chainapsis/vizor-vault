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
    AccountCommitment, AccountExport, Message, NetworkId, RequestId, SeedFingerprint,
    SigningRequest, UrMessageType, pq_transparent::PqTransparentRequest,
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
    let origin = SeedFingerprint(d.bytes().unwrap().try_into().unwrap());
    assert_eq!(d.u8().unwrap(), 5);
    let account = AccountExport::new(network, index, origin, d.str().unwrap().to_owned()).unwrap();
    let current = account.account_commitment;
    assert_eq!(d.u8().unwrap(), 6);
    let original: [u8; 32] = d.bytes().unwrap().try_into().unwrap();
    if let Some(previous) = accounts.insert(original, current) {
        assert_eq!(previous, current);
    }
    let name = if d.position() != source.len() {
        match d.u8().unwrap() {
            21 => Some(d.str().unwrap().to_owned()),
            22 => {
                d.u32().unwrap();
                None
            }
            _ => panic!("unexpected source field"),
        }
    } else {
        None
    };
    assert_eq!(d.position(), source.len());
    let account = account.with_display_name(name).unwrap();
    let bytes = Message::AccountExport(account).encode().unwrap();
    let decoded = Message::decode_for_ur_type(UrMessageType::Account.as_str(), &bytes).unwrap();
    assert_eq!(decoded.encode().unwrap(), bytes);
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
            // These legacy structural probes have no parseable viewing keys.
            // Build their counterparts from a public synthetic scoped profile.
            let signed = include_str!("support/scoped/testnet-signed.hex").trim();
            let mut bytes = if name == "testnet-quantum-storage.hex" {
                let mut data = (0..signed.len())
                    .step_by(2)
                    .map(|i| u8::from_str_radix(&signed[i..i + 2], 16).unwrap())
                    .collect::<Vec<_>>();
                Message::decode_for_ur_type(UrMessageType::Account.as_str(), &data).unwrap();
                data.truncate(data.len() - 68);
                data[0] -= 1;
                data
            } else {
                let (network, key) = if name.starts_with("mainnet") {
                    (
                        NetworkId::Mainnet,
                        include_str!("support/scoped/mainnet.txt"),
                    )
                } else {
                    (
                        NetworkId::Testnet,
                        include_str!("support/scoped/testnet.txt"),
                    )
                };
                let a = AccountExport::new(
                    network,
                    0,
                    SeedFingerprint([0x51; 32]),
                    key.trim().to_owned(),
                )
                .unwrap()
                .with_display_name(name.contains("named").then(|| "Public fixture".to_owned()))
                .unwrap();
                Message::AccountExport(a).encode().unwrap()
            };
            if name.contains("former-start-height") {
                bytes[0] += 1;
                bytes.extend([22, 1]);
            }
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
            let current = PqTransparentRequest::new(
                old.request_id(),
                old.network(),
                accounts[old.account_commitment().as_bytes()],
                old.pczt(),
                &old.funding().collect::<Vec<_>>(),
            )
            .unwrap();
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
