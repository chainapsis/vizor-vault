//! Measures public constructor fixtures without signing or baseline test execution.
use vizor_vault_protocol::QrFrameEncoder;
use vizor_vault_store::signing_round_capacity_fixture::{
    SigningRoundCapacityShape, signing_round_capacity_fixture,
};
fn main() -> anyhow::Result<()> {
    let mut results = Vec::new();
    for shape in [
        SigningRoundCapacityShape::LowIndices,
        SigningRoundCapacityShape::HighIndices,
        SigningRoundCapacityShape::WiderIndices,
    ] {
        let fixture = signing_round_capacity_fixture(shape);
        let bytes = fixture.response.encode_sensitive()?;
        results.push(serde_json::json!({"shape":format!("{shape:?}"), "children":fixture.response.children().len(), "signatures":fixture.response.children().iter().map(|child|child.signatures().len()).sum::<usize>(), "responseBytes":bytes.len(), "responseFrames400":QrFrameEncoder::for_signing_round_response(&fixture.response,400)?.fragment_count(), "responseFrames200":QrFrameEncoder::for_signing_round_response(&fixture.response,200)?.fragment_count(), "requestBytes":fixture.request.encode()?.len()}));
    }
    println!("{}", serde_json::to_string_pretty(&results)?);
    Ok(())
}
