//! Release-host measurements from public synthetic keys only. No device claims.
use anyhow::{Context, Result, ensure};
use serde_json::{Value, json};
use std::time::Instant;
use transparent::{
    address::TransparentAddress,
    keys::{AccountPubKey, NonHardenedChildIndex, TransparentKeyScope},
};
use vizor_vault_core::{
    AccountContext, NetworkId,
    address_check::{self, AddressCheckError, AddressVerdict, CheckProgress},
};
use zcash_address::{
    ToAddress, ZcashAddress,
    unified::{self, Encoding, Fvk, Receiver, Revision, Ufvk, Uitem},
};
use zcash_keys::keys::UnifiedSpendingKey;
use zcash_protocol::consensus::{Network, NetworkType};
use zip32::AccountId;

struct Fixture {
    account: AccountContext,
    public: AccountPubKey,
    orchard: orchard::keys::FullViewingKey,
    net: NetworkType,
}
impl Fixture {
    fn new(network: NetworkId) -> Result<Self> {
        let params = match network {
            NetworkId::Mainnet => Network::MainNetwork,
            NetworkId::Testnet => Network::TestNetwork,
        };
        let net = match network {
            NetworkId::Mainnet => NetworkType::Main,
            NetworkId::Testnet => NetworkType::Test,
        };
        // Deliberately public, fixed and unrelated to every real/device wallet.
        let full = UnifiedSpendingKey::from_seed(&params, &[0x51; 64], AccountId::ZERO)
            .context("public fixture derivation")?
            .to_unified_full_viewing_key();
        let public = full
            .p2pkh()
            .context("public fixture transparent key")?
            .clone();
        let orchard = full
            .orchard()
            .context("public fixture Orchard key")?
            .clone();
        let ufvk = Ufvk::try_from_items(
            Revision::R0,
            vec![
                Fvk::Orchard(orchard.to_bytes()),
                Fvk::Sapling(
                    full.sapling()
                        .context("public fixture Sapling key")?
                        .to_bytes(),
                ),
                Fvk::P2pkh(
                    public
                        .serialize()
                        .try_into()
                        .map_err(|_| anyhow::anyhow!("public key length"))?,
                ),
            ]
            .into_iter()
            .map(Uitem::Data)
            .collect(),
        )?
        .encode(&net);
        let commitment = vizor_vault_protocol::compute_account_commitment(network, 0, &ufvk)?;
        let account = AccountContext::from_ufvk(network, &ufvk, commitment)?;
        Ok(Self {
            account,
            public,
            orchard,
            net,
        })
    }
    fn hash(&self, scope: TransparentKeyScope, index: u32) -> Result<[u8; 20]> {
        let public = self.public.derive_address_pubkey(
            scope,
            NonHardenedChildIndex::from_index(index).context("public fixture index")?,
        )?;
        match TransparentAddress::from_pubkey(&public) {
            TransparentAddress::PublicKeyHash(hash) => Ok(hash),
            TransparentAddress::ScriptHash(_) => anyhow::bail!("public fixture kind"),
        }
    }
    fn t(&self, scope: TransparentKeyScope, index: u32) -> Result<String> {
        Ok(ZcashAddress::from_transparent_p2pkh(self.net, self.hash(scope, index)?).encode())
    }
    fn ua(&self, hash: [u8; 20]) -> Result<String> {
        Ok(unified::Address::try_from_items(
            Revision::R0,
            vec![
                Receiver::Orchard(
                    self.orchard
                        .address_at(4096u32, orchard::keys::Scope::External)
                        .to_raw_address_bytes(),
                ),
                Receiver::P2pkh(hash),
            ]
            .into_iter()
            .map(Uitem::Data)
            .collect(),
        )?
        .encode(&self.net))
    }
}
struct Case {
    name: &'static str,
    address: String,
    expected: AddressVerdict,
    branches: u32,
    leaves: u32,
    cancel_at: Option<u32>,
}
fn cases(f: &Fixture) -> Result<Vec<Case>> {
    use AddressVerdict as V;
    use TransparentKeyScope as S;
    let mut cases = vec![];
    for (name, scope, index, expected, branches, leaves) in [
        ("receive_first", S::EXTERNAL, 0, V::OwnedReceive, 1, 1),
        ("receive_last", S::EXTERNAL, 255, V::OwnedReceive, 1, 256),
        ("change_first", S::INTERNAL, 0, V::OwnedChange, 2, 257),
        ("change_last", S::INTERNAL, 255, V::OwnedChange, 2, 512),
        (
            "full_miss_outside_window",
            S::EXTERNAL,
            256,
            V::Inconclusive,
            2,
            512,
        ),
    ] {
        cases.push(Case {
            name,
            address: f.t(scope, index)?,
            expected,
            branches,
            leaves,
            cancel_at: None,
        });
    }
    cases.push(Case {
        name: "tex_receive_last",
        address: ZcashAddress::from_tex(f.net, f.hash(S::EXTERNAL, 255)?).encode(),
        expected: V::OwnedReceive,
        branches: 1,
        leaves: 256,
        cancel_at: None,
    });
    cases.push(Case {
        name: "ua_receive_last",
        address: f.ua(f.hash(S::EXTERNAL, 255)?)?,
        expected: V::OwnedReceive,
        branches: 1,
        leaves: 256,
        cancel_at: None,
    });
    cases.push(Case {
        name: "ua_full_miss",
        address: f.ua(f.hash(S::EXTERNAL, 256)?)?,
        expected: V::Inconclusive,
        branches: 2,
        leaves: 512,
        cancel_at: None,
    });
    cases.push(Case {
        name: "cancel_before_work",
        address: f.t(S::EXTERNAL, 256)?,
        expected: V::Inconclusive,
        branches: 0,
        leaves: 0,
        cancel_at: Some(0),
    });
    cases.push(Case {
        name: "cancel_first_chunk",
        address: f.t(S::EXTERNAL, 256)?,
        expected: V::Inconclusive,
        branches: 1,
        leaves: 8,
        cancel_at: Some(8),
    });
    Ok(cases)
}
fn measure(f: &Fixture, case: &Case, count: usize) -> Result<Value> {
    let mut samples = Vec::with_capacity(count);
    for sample in 0..count {
        let mut last = CheckProgress {
            branch_derivations: 0,
            child_derivations: 0,
        };
        let mut checkpoints = 0;
        let start = Instant::now();
        let result = address_check::verify_address(&f.account, &case.address, |progress| {
            last = progress;
            checkpoints += 1;
            case.cancel_at
                .is_none_or(|bound| progress.child_derivations < bound)
        });
        if case.cancel_at.is_some() {
            ensure!(
                matches!(result, Err(AddressCheckError::Cancelled)),
                "cancellation outcome"
            );
        } else {
            let result = result?;
            ensure!(
                result.verdict() == case.expected,
                "public measurement verdict"
            );
            ensure!(
                result.original_address() == case.address,
                "public measurement original echo"
            );
            drop(result);
        }
        let ns = u64::try_from(start.elapsed().as_nanos()).context("host clock range")?;
        ensure!(
            last.branch_derivations == case.branches && last.child_derivations == case.leaves,
            "public derivation count"
        );
        samples.push(json!({"sample":sample,"elapsed_ns":ns,"branches":last.branch_derivations,"leaves":last.child_derivations,"checkpoints":checkpoints}));
    }
    Ok(
        json!({"case":case.name,"network":match f.net {NetworkType::Main=>"mainnet",NetworkType::Test=>"testnet",NetworkType::Regtest=>"regtest"},"address_bytes":case.address.len(),"cancel_at":case.cancel_at,"expected_verdict":if case.cancel_at.is_some(){"cancelled".to_owned()}else{format!("{:?}",case.expected)},"samples":samples}),
    )
}
fn main() -> Result<()> {
    let mut args = std::env::args().skip(1);
    let count = args
        .next()
        .map(|s| s.parse::<usize>())
        .transpose()?
        .unwrap_or(15);
    ensure!(
        args.next().is_none() && (1..=1000).contains(&count),
        "usage: measure_address_ownership [samples 1..1000]"
    );
    ensure!(!cfg!(debug_assertions), "measurements require --release");
    let mut cases_output = vec![];
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let fixture = Fixture::new(network)?;
        for case in cases(&fixture)? {
            cases_output.push(measure(&fixture, &case, count)?);
        }
    }
    println!(
        "{}",
        serde_json::to_string_pretty(
            &json!({"schema":1,"search_limit_per_branch":address_check::TRANSPARENT_SEARCH_LIMIT,"clock":"std::time::Instant elapsed nanoseconds","profile":"run this binary from cargo --release","samples_per_case":count,"timed_scope":"verification plus result validation/drop; fixtures prepared before timing; no warm-up; no address cache; sample zero is first check of each case, not cold-process crypto initialization","native_lifecycle_tested":false,"cases":cases_output})
        )?
    );
    Ok(())
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn public_fixture_and_count_guards_cover_each_measurement_case() -> Result<()> {
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let fixture = Fixture::new(network)?;
            for case in cases(&fixture)? {
                let value = measure(&fixture, &case, 2)?;
                ensure!(
                    value["samples"].as_array().context("sample array")?.len() == 2,
                    "repeat count"
                );
            }
        }
        Ok(())
    }
}
