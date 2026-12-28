use super::*;

mod account_name;
mod account_network;
mod addition;
mod authorization;
mod change;
mod credential;
mod identity_activity;
mod mutation;
mod passphrase_account;
mod post_grant;
mod presentation;
mod retirement;
mod settings;
mod setup;

#[derive(Default)]
struct RetirementPause {
    armed: bool,
    reached: bool,
    released: bool,
}
static RETIREMENT_PAUSE: OnceLock<(Mutex<RetirementPause>, std::sync::Condvar)> = OnceLock::new();
static ACK_COMMITS: OnceLock<Mutex<std::collections::HashSet<Vec<u8>>>> = OnceLock::new();

pub(super) fn pause_retired_admissions_drop() {
    let (state, wake) = RETIREMENT_PAUSE.get_or_init(Default::default);
    let mut state = state.lock().unwrap();
    if !state.armed {
        return;
    }
    state.armed = false;
    state.reached = true;
    wake.notify_all();
    while !state.released {
        state = wake.wait(state).unwrap();
    }
    *state = RetirementPause::default();
}
struct Reply {
    code: u32,
    wait: u64,
    token: Vec<u8>,
    counter: Vec<u8>,
    doc: Vec<u8>,
    extra: Zeroizing<Vec<u8>>,
}
fn raw_call(command: u32, f: [&[u8]; 8]) -> Reply {
    let mut input = Zeroizing::new(Vec::new());
    for field in f {
        input.extend_from_slice(&(field.len() as u32).to_be_bytes());
        input.extend_from_slice(field);
    }
    // SAFETY: This owned, immutable bounded input remains live until the C ABI returns.
    let result = unsafe { vault_wallet_call(command, input.as_ptr(), input.len()) };
    assert_eq!(result.status, VaultNativeStatus::Ok);
    // SAFETY: A successful ABI result owns this allocation until its paired free below.
    let bytes = Zeroizing::new(unsafe {
        std::slice::from_raw_parts(result.response.data, result.response.len).to_vec()
    });
    // SAFETY: This exact allocation came from the successful C ABI call and is freed once.
    unsafe { crate::vault_mobile_free(result.response) };
    let code = u32::from_be_bytes(bytes[..4].try_into().unwrap());
    let token = bytes[12..44].to_vec();
    let mut cursor = 44;
    let mut next = || {
        let n = u32::from_be_bytes(bytes[cursor..cursor + 4].try_into().unwrap()) as usize;
        cursor += 4;
        let value = bytes[cursor..cursor + n].to_vec();
        cursor += n;
        value
    };
    Reply {
        code,
        wait: u64::from_be_bytes(bytes[4..12].try_into().unwrap()),
        token,
        counter: next(),
        doc: next(),
        extra: Zeroizing::new(next()),
    }
}

fn call(command: u32, f: [&[u8]; 8]) -> Reply {
    crate::storage::ensure_test_wallet_storage();
    match command {
        0 => {
            crate::storage::with_wallet(|files| {
                files.reset_test_files();
                Ok(())
            })
            .unwrap();
            raw_call(0, [&[], &[], &[], &[], &[], &[], &[], &[0]])
        }
        2 => {
            if !(f[1].is_empty() && f[2].is_empty()) {
                // Legacy tests pass the pre-reserve document and counter fields; the
                // new native contract has those bytes in the installed vault files.
                crate::storage::with_wallet(|files| {
                    files.set_test_file("wallets.bin", f[1])?;
                    files.set_test_file("attempts.bin", f[2])
                })
                .unwrap();
            }
            let empty: [&[u8]; 8] = [&[], &[], &[], &[], &[], &[], &[], &[]];
            let mut fields = [&[][..]; 8];
            fields[0] = f[0];
            fields[3] = f[3];
            fields[4] = f[4];
            fields[5] = f[5];
            fields[6] = f[6];
            fields[7] = f[7];
            let _ = empty;
            raw_call(2, fields)
        }
        3 => {
            if !(f[1].is_empty() && f[2].is_empty()) {
                crate::storage::with_wallet(|files| {
                    files.set_test_file("wallets.bin", f[1])?;
                    files.set_test_file("attempts.bin", f[2])
                })
                .unwrap();
            }
            raw_call(3, [f[0], &[], &[], f[3], f[4], f[5], f[6], f[7]])
        }
        4 => {
            let mut committed = ACK_COMMITS
                .get_or_init(|| Mutex::new(std::collections::HashSet::new()))
                .lock()
                .unwrap();
            if !committed.contains(f[6]) {
                let mut commit = [&[][..]; 8];
                commit[6] = f[6];
                let staged = raw_call(33, commit);
                if staged.code != 0 {
                    return staged;
                }
                committed.insert(f[6].to_vec());
            }
            drop(committed);
            raw_call(4, [&[], &[], &[], &[], &[], &[], f[6], &[]])
        }
        8 => {
            if !(f[1].is_empty() && f[2].is_empty()) {
                crate::storage::with_wallet(|files| {
                    files.set_test_file("wallets.bin", f[1])?;
                    files.set_test_file("attempts.bin", f[2])
                })
                .unwrap();
            }
            raw_call(8, [f[0], &[], &[], &[], &[], f[5], &[], &[]])
        }
        10 => raw_call(10, [&[], &[], &[], &[], &[], &[], f[6], &[]]),
        5 => {
            if !(f[1].is_empty() && f[2].is_empty()) {
                crate::storage::with_wallet(|files| {
                    if !f[1].is_empty() {
                        files.set_test_file("wallets.bin", f[1])?;
                    }
                    if !f[2].is_empty() {
                        files.set_test_file("attempts.bin", f[2])?;
                    }
                    Ok(())
                })
                .unwrap();
            }
            raw_call(5, [f[0], &[], &[], f[3], f[4], f[5], f[6], f[7]])
        }
        7 => {
            if !f[1].is_empty() {
                crate::storage::with_wallet(|files| files.set_test_file("wallets.bin", f[1]))
                    .unwrap();
            }
            raw_call(7, [&[], &[], &[], &[], &[], &[], &[], &[]])
        }
        12 => raw_call(12, [f[0], &[], &[], &[], f[4], f[5], f[6], f[7]]),
        14 => {
            if !(f[1].is_empty() && f[2].is_empty()) {
                crate::storage::with_wallet(|files| {
                    if !f[1].is_empty() {
                        files.set_test_file("wallets.bin", f[1])?;
                    }
                    if !f[2].is_empty() {
                        files.set_test_file("attempts.bin", f[2])?;
                    }
                    Ok(())
                })
                .unwrap();
            }
            raw_call(14, [f[0], &[], &[], f[3], f[4], f[5], f[6], f[7]])
        }
        16 => {
            if !f[1].is_empty() {
                crate::storage::with_wallet(|files| files.set_test_file("wallets.bin", f[1]))
                    .unwrap();
            }
            raw_call(16, [&[], &[], &[], &[], &[], &[], &[], &[]])
        }
        26 => {
            if !f[1].is_empty() {
                crate::storage::with_wallet(|files| files.set_test_file("wallets.bin", f[1]))
                    .unwrap();
            }
            raw_call(26, [&[], &[], &[], &[], &[], &[], f[6], &[]])
        }
        _ => raw_call(command, f),
    }
}
fn clock() -> [u8; 24] {
    let mut b = [0; 24];
    b[..16].fill(1);
    b
}
fn material() -> Zeroizing<[u8; 80]> {
    // Only the published entropy-zero vector, never a caller's material.
    static PUBLIC: std::sync::OnceLock<[u8; 80]> = std::sync::OnceLock::new();
    Zeroizing::new(*PUBLIC.get_or_init(|| {
        let mut words = [0; 24];
        words[23] = 102;
        *vizor_vault_store::native_vault::VaultDraft::restore_for_network(
            &words,
            NetworkId::Mainnet,
        )
        .unwrap()
        .complete_restore()
        .unwrap()
        .protected_payload()
        .unwrap()
    }))
}
fn presentation_name_avatar(bytes: &[u8]) -> (String, u8) {
    assert_eq!(bytes.len(), 149);
    let name_len = usize::from(u16::from_be_bytes(bytes[..2].try_into().unwrap()));
    let name = std::str::from_utf8(&bytes[2..2 + name_len])
        .unwrap()
        .to_owned();
    (name, bytes[130])
}

fn copied_native(result: VaultNativeFinishResult) -> Zeroizing<Vec<u8>> {
    assert_eq!(result.status, VaultNativeStatus::Ok);
    assert!(!result.response.data.is_null());
    // SAFETY: The Rust-owned result remains live until the paired free below.
    let bytes = Zeroizing::new(unsafe {
        std::slice::from_raw_parts(result.response.data, result.response.len).to_vec()
    });
    // SAFETY: This exact successful allocation is returned once.
    unsafe { crate::vault_mobile_free(result.response) };
    bytes
}

fn round(
    root: &[u8],
    doc: &[u8],
    counter: &[u8],
    pin: &[u8],
    material: &[u8],
    kind: u8,
    auth: &[u8],
) -> (Reply, Reply) {
    let clock = clock();
    let reserved = call(2, [root, doc, counter, &[], &[], &clock, auth, &[kind]]);
    assert_eq!(reserved.code, OK);
    let prepared = call(
        3,
        [
            root,
            doc,
            &reserved.counter,
            pin,
            material,
            &clock,
            &reserved.token,
            &[],
        ],
    );
    assert_eq!(prepared.code, PENDING);
    let committed = call(
        4,
        [
            &[],
            &prepared.doc,
            &prepared.counter,
            &[],
            &[],
            &[],
            &prepared.token,
            &[],
        ],
    );
    if kind == 6 && committed.code == OK {
        let staged = call(
            9,
            [
                root,
                &prepared.doc,
                &prepared.counter,
                &[],
                material,
                &[],
                &committed.token,
                &[],
            ],
        );
        assert_eq!(staged.code, PENDING);
        let done = call(
            4,
            [
                &[],
                &staged.doc,
                &staged.counter,
                &[],
                &[],
                &[],
                &staged.token,
                &[],
            ],
        );
        (staged, done)
    } else {
        (prepared, committed)
    }
}

fn admit_next_addition() {
    // Fixture preparation uses the same exact open-selection transfer as native UI.
    assert_eq!(call(17, [&[]; 8]).code, OK);
    assert_eq!(call(18, [&[]; 8]).code, OK);
}

fn reveal_prepared(root: &[u8], added: &Reply, pin: &[u8], lease: &[u8]) -> Reply {
    verification_prepared(root, added, pin, lease, 8)
}

fn verification_prepared(root: &[u8], added: &Reply, pin: &[u8], lease: &[u8], kind: u8) -> Reply {
    let now = clock();
    let selected = call(15, [&[]; 8]);
    let reserved = call(
        2,
        [
            root,
            &added.doc,
            &added.counter,
            &[],
            lease,
            &now,
            &selected.extra,
            &[kind],
        ],
    );
    assert_eq!(reserved.code, OK);
    let prepared = call(
        3,
        [
            root,
            &added.doc,
            &reserved.counter,
            pin,
            &[],
            &now,
            &reserved.token,
            &[],
        ],
    );
    assert_eq!(prepared.code, PENDING);
    assert_eq!(prepared.extra.len(), 17);
    prepared
}

fn reveal_ack(prepared: &Reply) -> Reply {
    call(
        4,
        [
            &[],
            &prepared.doc,
            &prepared.counter,
            &[],
            &[],
            &[],
            &prepared.token,
            &[],
        ],
    )
}

fn reauthorize(
    root: &[u8],
    doc: &[u8],
    counter: &[u8],
    pin: &[u8],
    intent: &[u8],
    session: &[u8],
) -> (Reply, Reply) {
    let now = clock();
    let reserved = call(2, [root, doc, counter, &[], intent, &now, session, &[7]]);
    assert_eq!(reserved.code, OK);
    let prepared = call(
        3,
        [
            root,
            doc,
            &reserved.counter,
            pin,
            &[],
            &now,
            &reserved.token,
            &[],
        ],
    );
    assert_eq!(prepared.code, PENDING);
    let committed = call(
        4,
        [
            &[],
            &prepared.doc,
            &prepared.counter,
            &[],
            &[],
            &[],
            &prepared.token,
            &[],
        ],
    );
    (prepared, committed)
}

/// A selected wallet opened and switched to Testnet through the production commands.
fn open_quantum_safe_wallet() -> (Vec<u8>, Reply) {
    open_account_wallet(NetworkId::Testnet)
}

// Reuse only a sealed synthetic document. Never share an active session or
// a reservation. round(1) installs both files and performs a real unlock.
struct SeededWalletFixture {
    root: Zeroizing<Vec<u8>>,
    doc: Vec<u8>,
    counter: Vec<u8>,
}

fn install_seeded_single_wallet() -> (Vec<u8>, Reply) {
    static TEMPLATE: std::sync::OnceLock<SeededWalletFixture> = std::sync::OnceLock::new();
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let fixture = TEMPLATE.get_or_init(|| {
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (current, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);

        assert_eq!(call(6, [&[]; 8]).code, OK);
        SeededWalletFixture {
            root,
            doc: current.doc,
            counter: current.counter,
        }
    });
    crate::storage::with_wallet(|files| {
        files.reset_test_files();
        Ok(())
    })
    .unwrap();
    let (current, done) = round(
        &fixture.root,
        &fixture.doc,
        &fixture.counter,
        b"012345",
        &[],
        1,
        &[],
    );
    assert_eq!(done.code, OK);
    (fixture.root.to_vec(), current)
}

fn open_account_wallet(network: NetworkId) -> (Vec<u8>, Reply) {
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let root = call(0, [&[]; 8]).extra.to_vec();
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (current, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    bind_fixture_network(root, current, network)
}

fn open_seeded_wallet(network: NetworkId) -> (Vec<u8>, Reply) {
    let (root, current) = install_seeded_single_wallet();
    bind_fixture_network(root, current, network)
}

fn bind_fixture_network(root: Vec<u8>, current: Reply, network: NetworkId) -> (Vec<u8>, Reply) {
    // Native code binds the custody generation it opened, as the viewing fixture does.
    // SAFETY: The fixed fixture generation remains readable for this call.
    assert_eq!(
        unsafe { crate::vault_network_bind_current([1u8; 32].as_ptr(), 32) },
        VaultNativeStatus::Ok
    );
    if network == NetworkId::Mainnet {
        assert_eq!(crate::selected_network(), network);
        return (root, current);
    }
    let switch = crate::viewing_api::network::begin_with_verified_fixture(
        NetworkId::Testnet as u32,
        &[1; 32],
    );
    assert_eq!(switch.status, VaultNativeStatus::Ok);
    let record = material();
    // SAFETY: The test-owned record remains readable for this call.
    assert_eq!(
        unsafe {
            crate::vault_network_switch_prepare(switch.token.clone(), record.as_ptr(), record.len())
        },
        VaultNativeStatus::Ok
    );
    assert_eq!(
        crate::vault_network_switch_commit(switch.token),
        VaultNativeStatus::Ok
    );
    (root, current)
}

/// The protected read native code makes for the Quantum-Safe account QR: a PIN
/// reauthorization for purpose 6, then command 5. Returns the record and the
/// read's token.
fn account_qr_read(root: &[u8], current: &mut Reply) -> (Zeroizing<Vec<u8>>, Vec<u8>) {
    let session = call(15, [&[]; 8]).extra;
    let mut intent = [42; 33];
    intent[0] = 6;
    let (next, granted) = reauthorize(
        root,
        &current.doc,
        &current.counter,
        b"012345",
        &intent,
        &session,
    );
    assert_eq!(granted.code, OK);
    let read = call(
        5,
        [root, &next.doc, &[], &[], &intent, &[], &[], &granted.token],
    );
    assert_eq!(read.code, OK);
    current.doc = next.doc;
    current.counter = next.counter;
    (read.extra, granted.token)
}

fn reveal_account_qr(record: &[u8]) -> VaultNativeStatus {
    // SAFETY: The test-owned record remains readable for this call.
    let result = unsafe { crate::vault_custody_pq_account_qr(record.as_ptr(), record.len()) };
    if result.status == VaultNativeStatus::Ok {
        // SAFETY: The library returned this buffer, and it is freed once.
        unsafe { crate::vault_mobile_free(result.response) };
    } else {
        assert!(result.response.data.is_null() && result.response.len == 0);
    }
    result.status
}

fn staged_action(
    root: &[u8],
    doc: &[u8],
    counter: &[u8],
    pin: &[u8],
    kind: u8,
    auth: &[u8],
) -> Reply {
    let now = clock();
    let reserved = call(2, [root, doc, counter, &[], &[], &now, auth, &[kind]]);
    assert_eq!(reserved.code, OK);
    let prepared = call(
        3,
        [
            root,
            doc,
            &reserved.counter,
            pin,
            &[],
            &now,
            &reserved.token,
            &[],
        ],
    );
    assert_eq!(prepared.code, PENDING);
    prepared
}
