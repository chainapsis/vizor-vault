//! Test-only, explicit export to an absent external file or comparison
//! against the checked-in vector. An export never replaces a capture.
use std::{fs, io::Write, path::Path};

pub fn assert_vector(name: &str, bytes: &[u8]) {
    if let Some(root) = std::env::var_os("VAULT_DOMAIN_VECTOR_DIR") {
        let root = Path::new(&root);
        assert!(root.is_absolute() && !root.is_symlink());
        fs::File::create_new(root.join(name))
            .unwrap()
            .write_all(bytes)
            .unwrap();
        return;
    }
    let path = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/hash-domains-v1")
        .join(name);
    assert!(
        fs::read(path).unwrap() == bytes,
        "public vector drift: {name}"
    );
}
