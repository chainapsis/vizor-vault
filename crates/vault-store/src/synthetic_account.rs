impl AccountContext {
    #[cfg(any(test, feature = "test-authorization"))]
    pub fn from_synthetic_seed(network: NetworkId, seed: &[u8]) -> Result<Self, Error> {
        validate_seed(seed)?;
        let usk = UnifiedSpendingKey::from_seed(&network_params(network), seed, AccountId::ZERO)
            .map_err(|e| Error::KeyDerivation(format!("{e:?}")))?;
        let full = usk.to_unified_full_viewing_key();
        let orchard = full.orchard().ok_or(Error::InvalidAccountContext(
            "derived UFVK has no Orchard key".to_owned(),
        ))?;
        let transparent: [u8; 65] = full
            .transparent()
            .ok_or(Error::InvalidAccountContext(
                "derived UFVK has no transparent key".to_owned(),
            ))?
            .serialize()
            .try_into()
            .map_err(|_| Error::InvalidAccountContext("invalid transparent key".to_owned()))?;
        let canonical = Ufvk::try_from_items(vec![
            Fvk::Orchard(orchard.to_bytes()),
            Fvk::Sapling(
                full.sapling()
                    .ok_or(Error::InvalidAccountContext(
                        "derived UFVK has no Sapling key".to_owned(),
                    ))?
                    .to_bytes(),
            ),
            Fvk::P2pkh(transparent),
        ])
        .map_err(|error| Error::InvalidAccountContext(error.to_string()))?
        .encode(&network_params(network).network_type());
        let commitment =
            vault_protocol::compute_account_commitment(network, ACCOUNT_INDEX, &canonical)
                .map_err(|e| Error::Protocol(format!("{e}")))?;
        let context = Self::from_ufvk(network, &canonical, commitment)?;
        #[cfg(test)]
        let context = Self {
            fixture_seed_fingerprint: Some(
                zip32::fingerprint::SeedFingerprint::from_seed(seed)
                    .ok_or(Error::InvalidSeedLength)?
                    .to_bytes(),
            ),
            ..context
        };
        Ok(context)
    }
}
