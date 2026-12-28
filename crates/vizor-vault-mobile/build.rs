//! Vault seed and signing randomness must come from each platform's default
//! `getrandom` backend: `CCRandomGenerateBytes` on iOS and the libc
//! `getrandom` path on Android. A `getrandom_backend` cfg replaces that source
//! for every crate in the build, so the Vault mobile library refuses any value.

fn main() {
    println!("cargo::rerun-if-changed=build.rs");
    if let Ok(backend) = std::env::var("CARGO_CFG_GETRANDOM_BACKEND") {
        println!(
            "cargo::error=vizor-vault-mobile requires the platform default getrandom backend; \
             remove getrandom_backend={backend:?} from RUSTFLAGS or Cargo configuration"
        );
    }
}
