//! Rebuild the public linked parent with an explicit P2PKH declaration.
//! The captured intermediate lacks both a path and a recipient declaration.
//! Keep the transaction effects and original signatures unchanged.
use vizor_vault_protocol::{
    NetworkId, SigningRequest,
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
};
use zcash_protocol::consensus::Network;

pub fn declare_parent(request: SigningRoundRequest) -> SigningRoundRequest {
    let mut children = request.children().to_vec();
    let parent = children[0].request();
    let pczt = pczt::Pczt::parse(parent.pczt()).unwrap();
    let [output] = pczt.transparent().outputs().as_slice() else {
        panic!("one intermediate")
    };
    assert!(output.user_address().is_none());
    let [0x76, 0xa9, 0x14, hash @ .., 0x88, 0xac] = output.script_pubkey().as_slice() else {
        panic!("P2PKH intermediate")
    };
    let network = match parent.network {
        NetworkId::Mainnet => Network::MainNetwork,
        NetworkId::Testnet => Network::TestNetwork,
    };
    let address = zcash_keys::address::Address::Transparent(
        transparent::address::TransparentAddress::PublicKeyHash(hash.try_into().unwrap()),
    )
    .encode(&network);
    let declared = pczt::roles::updater::Updater::new(pczt)
        .update_transparent_with(|mut bundle| {
            bundle.update_output_with(0, |mut output| {
                output.set_user_address(address);
                Ok(())
            })
        })
        .unwrap()
        .finish()
        .serialize()
        .unwrap();
    let parent = SigningRequest::new(
        parent.request_id,
        parent.network,
        parent.account_commitment,
        declared,
    )
    .unwrap();
    children[0] = SigningRoundRequestChild::new(0, parent);
    SigningRoundRequest::new(
        request.operation_id(),
        request.network(),
        request.account_commitment(),
        children,
    )
    .unwrap()
}
