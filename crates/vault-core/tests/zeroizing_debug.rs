use zeroize::Zeroizing;

#[test]
fn zeroizing_debug_never_formats_the_wrapped_value() {
    // Deliberately public canaries: failures must not print wallet material.
    let text = Zeroizing::new(String::from("PUBLIC-DEBUG-CANARY"));
    let bytes = Zeroizing::new(vec![90_u8; 32]);
    assert!(!format!("{text:?}").contains("PUBLIC-DEBUG-CANARY"));
    assert!(!format!("{bytes:?}").contains("90"));
}
