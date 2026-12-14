//! Current QR bytes for one exact public synthetic account capture.
#[path = "domain_capture.rs"]
mod domain_capture;
pub fn encoded(source: &[u8]) -> Vec<u8> {
    let mut fields = domain_capture::fields(source);
    assert_eq!(fields.len(), 1);
    fields.pop().unwrap()
}
