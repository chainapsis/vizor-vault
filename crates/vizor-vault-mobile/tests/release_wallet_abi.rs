use vizor_vault_mobile::{vault_mobile_free, vault_wallet_call};

#[test]
fn release_library_rejects_test_only_raw_material_addition_command() {
    let input = [0u8; 32];
    // SAFETY: The immutable packet contains eight empty length-prefixed fields.
    let result = unsafe { vault_wallet_call(9, input.as_ptr(), input.len()) };
    assert!(!result.response.data.is_null());
    assert!(result.response.len >= 4);
    // SAFETY: The Rust-owned result remains live until it is freed below.
    let code = u32::from_be_bytes(unsafe {
        std::slice::from_raw_parts(result.response.data, 4)
            .try_into()
            .unwrap()
    });
    // Outcome 8 is the closed-command invalid-input result.
    assert_eq!(code, 8);
    // SAFETY: This exact successful allocation is returned once.
    unsafe { vault_mobile_free(result.response) };
}
