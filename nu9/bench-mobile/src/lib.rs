//! Regtest only. No user input, production signing or wallet storage.
use vault_nu9_adapter::{Account, Network, Proof};

// HWKS request followed by the synthetic host commitment and full-payload SigHash.
const FIXTURE: &[u8; 3432] = include_bytes!("../regtest.bin");
const REQUEST_END: usize = FIXTURE.len() - 64 - 32;
const DIGEST_START: usize = REQUEST_END + 64;

pub fn prove() -> Proof {
    let account = Account::derive(Network::Regtest, 0, &[7; 32]).unwrap();
    let review = account.review(&FIXTURE[..REQUEST_END], 999).unwrap();
    let shown = review.summary().clone();
    assert_eq!(shown.sighash, FIXTURE[DIGEST_START..]);
    let approved = review.approve(&shown).unwrap();
    account.authorize(approved).unwrap()
}

#[cfg(feature = "verify")]
pub fn verify(bytes: &[u8]) -> bool {
    use orchard::{
        circuit::{KeySwitchAuthKey, KeySwitchAuthProof},
        hardware_wallet::KeyCommitment,
    };
    KeySwitchAuthKey::new().unwrap().verify(
        &KeyCommitment::from_bytes(FIXTURE[REQUEST_END..DIGEST_START].try_into().unwrap()),
        FIXTURE[DIGEST_START..].try_into().unwrap(),
        &KeySwitchAuthProof::from_bytes(bytes.to_vec()),
    )
}

fn peak_rss_bytes() -> i64 {
    let mut usage = std::mem::MaybeUninit::<libc::rusage>::uninit();
    // SAFETY: getrusage initializes the entire writable structure on success.
    let usage = unsafe {
        assert_eq!(libc::getrusage(libc::RUSAGE_SELF, usage.as_mut_ptr()), 0);
        usage.assume_init()
    };
    let unit = if cfg!(target_vendor = "apple") {
        1
    } else {
        1024
    };
    usage.ru_maxrss * unit
}

// SAFETY: unique benchmark entry point, no parameters or shared mutable state.
#[unsafe(no_mangle)]
pub extern "C" fn nu9_mobile_bench() {
    let proof = prove();
    let rss = peak_rss_bytes();
    #[cfg(feature = "verify")]
    assert!(verify(&proof.bytes));
    println!(
        "proof_B={} prove_ms={:.6} through_prove_peak_B={} process_peak_B={} verified={}",
        proof.bytes.len(),
        proof.proving_time.as_secs_f64() * 1000.0,
        rss,
        peak_rss_bytes(),
        cfg!(feature = "verify")
    );
}

#[cfg(all(test, feature = "verify"))]
#[test]
fn host_accepts_only_intact_proof() {
    let mut proof = prove();
    assert!(verify(&proof.bytes));
    proof.bytes.pop();
    assert!(!verify(&proof.bytes));
}
