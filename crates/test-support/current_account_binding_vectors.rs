//! Current O+S+T account bindings, separate from frozen historical vectors.
use std::{fs, path::Path};

pub fn assert_vector(name: &str, actual: &[u8]) {
    assert!(
        !name.is_empty()
            && name
                .bytes()
                .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
    );
    if let Some(root) = std::env::var_os("VAULT_BINDING_VECTOR_EXPORT_DIR") {
        let root = Path::new(&root);
        fs::create_dir_all(root).unwrap();
        assert!(!root.is_symlink());
        let path = root.join(format!("{name}.bin"));
        if path.exists() {
            assert_eq!(
                fs::read(path).unwrap(),
                actual,
                "conflicting public vector export"
            );
        } else {
            fs::write(path, actual).unwrap();
        }
    } else {
        let path = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fixtures/current-account-binding-vectors")
            .join(format!("{name}.bin"));
        assert_eq!(
            fs::read(path).unwrap(),
            actual,
            "public wire binding vector: {name}"
        );
    }
}
