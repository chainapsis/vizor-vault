//! Regenerates public source inputs for the one coordinated fixture producer.
//! This host-only input reader is never linked into a signer or Companion.
use anyhow::{Context, Result, bail, ensure};
use minicbor::{Decoder, Encoder, data::Type};
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::{
    collections::BTreeMap,
    fs,
    path::{Path, PathBuf},
};
use vault_protocol::{
    AccountCommitment, Message, NetworkId, RequestDigest, RequestId, ReviewHash, SigningRequest,
    UrMessageType,
    logical_manifest::LogicalSigningManifest,
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
};

/// Reapplies the recorded adversarial mutations to current positive wires.
/// Rebinding a malformed request must not silently repair its intended defect.
pub fn stage_ordinary_negative_vectors(root: &Path) -> Result<Vec<String>> {
    let directory = root.join("fixtures/ordinary-send");
    let Message::SigningRequest(request) = Message::decode_for_ur_type(
        UrMessageType::SignRequest.as_str(),
        &fs::read(directory.join("request.cbor"))?,
    )?
    else {
        bail!("ordinary positive request kind")
    };
    let Message::SigningResponse(response) = Message::decode_for_ur_type(
        UrMessageType::SignResponse.as_str(),
        &fs::read(directory.join("response.cbor"))?,
    )?
    else {
        bail!("ordinary positive response kind")
    };
    let proven = fs::read(directory.join("proven.pczt"))?;
    let manifest_path = directory.join("manifest.json");
    let mut manifest: Value = serde_json::from_slice(&fs::read(&manifest_path)?)?;
    let vectors = manifest["negative_vectors"]
        .as_array()
        .context("ordinary negative vectors")?;
    let mut generated = Vec::new();
    for vector in vectors {
        let name = vector["name"].as_str().context("ordinary negative name")?;
        let (relative, bytes) = if name == "incorrect-request-digest" {
            let mut value = Cbor::parse(&Message::SigningRequest(request.clone()).encode()?)?;
            let Cbor::M(fields) = &mut value else {
                bail!("ordinary current request map")
            };
            let Cbor::B(digest) = fields.get_mut(&6).context("ordinary digest field")? else {
                bail!("ordinary digest bytes")
            };
            digest[0] ^= 1;
            let bytes = value.encode()?;
            let error = Message::decode_for_ur_type(UrMessageType::SignRequest.as_str(), &bytes)
                .expect_err("malformed request digest must be rejected");
            ensure!(
                format!("{error:?}") == vector["expected_protocol_decode_error"],
                "ordinary negative request changed verification stage"
            );
            (
                vector["malformed_request_artifact"]
                    .as_str()
                    .context("malformed request path")?,
                bytes,
            )
        } else if let Some(relative) = vector["wire_artifact"].as_str() {
            let mut changed = response.clone();
            match name {
                "wrong-request-response" => changed.request_id = RequestId::new([0x52; 32]),
                "wrong-digest-response" => changed.request_digest = RequestDigest::new([0x53; 32]),
                "wrong-review-response" => changed.review_hash = ReviewHash::new([0x54; 32]),
                "unexpected-index-response" => changed.signatures[0].action_index ^= 1,
                "corrupt-signature-response" => changed.signatures[0].signature[0] ^= 1,
                "foreign-request-signature-response" => {
                    let Message::SigningResponse(foreign) = Message::decode_for_ur_type(
                        UrMessageType::SignResponse.as_str(),
                        &fs::read(directory.join(relative))?,
                    )?
                    else {
                        bail!("ordinary foreign signature response kind")
                    };
                    changed.signatures = foreign.signatures;
                }
                _ => bail!("unrecognized ordinary negative response mutation"),
            }
            let error = vault_test_host::finalization::verify_and_finalize(
                &proven,
                &request,
                response.review_hash,
                &changed,
            )
            .expect_err("adversarial response must fail");
            ensure!(
                format!("{error:?}") == vector["expected_host_error"],
                "ordinary negative {name} changed verification stage: {error:?}"
            );
            (relative, Message::SigningResponse(changed).encode()?)
        } else {
            continue;
        };
        generated.push((relative.to_owned(), bytes));
    }
    let mut changed_paths = Vec::new();
    for (relative, bytes) in generated {
        let path = directory.join(&relative);
        if fs::read(&path)? != bytes {
            fs::write(&path, &bytes)?;
            changed_paths.push(format!("fixtures/ordinary-send/{relative}"));
        }
        manifest["artifacts"][&relative] = serde_json::json!({
            "bytes":bytes.len(), "sha256":hex::encode(Sha256::digest(&bytes))
        });
    }
    let bytes = serde_json::to_vec_pretty(&manifest)?;
    if fs::read(&manifest_path)? != bytes {
        fs::write(manifest_path, bytes)?;
        changed_paths.push("fixtures/ordinary-send/manifest.json".to_owned());
    }
    Ok(changed_paths)
}

#[derive(Clone, Debug)]
enum Cbor {
    U(u64),
    I(i64),
    B(Vec<u8>),
    S(String),
    A(Vec<Cbor>),
    M(BTreeMap<u64, Cbor>),
    Bool(bool),
    Null,
}
impl Cbor {
    fn read(d: &mut Decoder<'_>) -> Result<Self> {
        Ok(match d.datatype()? {
            Type::U8 | Type::U16 | Type::U32 | Type::U64 => Self::U(d.u64()?),
            Type::I8 | Type::I16 | Type::I32 | Type::I64 => Self::I(d.i64()?),
            Type::Bytes => Self::B(d.bytes()?.to_vec()),
            Type::String => Self::S(d.str()?.to_owned()),
            Type::Array => {
                let n = d.array()?.context("definite public array")?;
                ensure!(n <= 4096, "public array bound");
                Self::A((0..n).map(|_| Self::read(d)).collect::<Result<_>>()?)
            }
            Type::Map => {
                let n = d.map()?.context("definite public map")?;
                ensure!(n <= 64, "public map bound");
                let mut m = BTreeMap::new();
                for _ in 0..n {
                    let k = d.u64()?;
                    ensure!(
                        m.insert(k, Self::read(d)?).is_none(),
                        "duplicate public key"
                    );
                }
                Self::M(m)
            }
            Type::Bool => Self::Bool(d.bool()?),
            Type::Null => {
                d.null()?;
                Self::Null
            }
            _ => bail!("unsupported public CBOR input"),
        })
    }
    fn parse(bytes: &[u8]) -> Result<Self> {
        let mut d = Decoder::new(bytes);
        let v = Self::read(&mut d)?;
        ensure!(d.position() == bytes.len(), "trailing public input");
        Ok(v)
    }
    fn write(&self, e: &mut Encoder<Vec<u8>>) -> Result<()> {
        match self {
            Self::U(v) => {
                e.u64(*v)?;
            }
            Self::I(v) => {
                e.i64(*v)?;
            }
            Self::B(v) => {
                e.bytes(v)?;
            }
            Self::S(v) => {
                e.str(v)?;
            }
            Self::A(v) => {
                e.array(v.len() as u64)?;
                for v in v {
                    v.write(e)?
                }
            }
            Self::M(v) => {
                e.map(v.len() as u64)?;
                for (k, v) in v {
                    e.u64(*k)?;
                    v.write(e)?
                }
            }
            Self::Bool(v) => {
                e.bool(*v)?;
            }
            Self::Null => {
                e.null()?;
            }
        }
        Ok(())
    }
    fn encode(&self) -> Result<Vec<u8>> {
        let mut e = Encoder::new(Vec::new());
        self.write(&mut e)?;
        Ok(e.into_writer())
    }
    fn bytes(&self) -> Result<&[u8]> {
        if let Self::B(v) = self {
            Ok(v)
        } else {
            bail!("public bytes")
        }
    }
    fn uint(&self) -> Result<u64> {
        if let Self::U(v) = self {
            Ok(*v)
        } else {
            bail!("public integer")
        }
    }
}
fn pczt(bytes: &[u8]) -> Result<Vec<u8>> {
    if !bytes.windows(4).any(|v| v == b"zos:") {
        return Ok(bytes.to_vec());
    }
    ensure!(
        bytes.starts_with(b"PCZT\x02\0\0\0"),
        "tagged public PCZT v2"
    );
    let wire: pczt::v2::Pczt = postcard::from_bytes(&bytes[8..])?;
    let mut value = serde_json::to_value(wire)?;
    fn visit(v: &mut Value) -> Result<()> {
        match v {
            Value::Object(m) => {
                let keys = m.keys().cloned().collect::<Vec<_>>();
                for key in keys {
                    let mut val = m.remove(&key).expect("enumerated public key");
                    visit(&mut val)?;
                    let next = key
                        .strip_prefix("zos:")
                        .map(|s| format!("vv:{s}"))
                        .unwrap_or(key);
                    if next == "vv:one_time_ivk" {
                        let a = val.as_array_mut().context("public descriptor array")?;
                        ensure!(a.len() == 10 && a[0] == 1, "public descriptor source shape");
                        a.remove(0);
                    }
                    if next == "vv:governance" {
                        let a = val.as_array_mut().context("public context bytes")?;
                        ensure!(
                            a.len() > 2 && a[0] == 0x87 && a[1] == 1,
                            "public context source shape"
                        );
                        a[0] = Value::from(0x86);
                        a.remove(1);
                    }
                    ensure!(
                        m.insert(next, val).is_none(),
                        "duplicate public proprietary key"
                    );
                }
            }
            Value::Array(a) => {
                for v in a {
                    visit(v)?
                }
            }
            _ => (),
        };
        Ok(())
    }
    visit(&mut value)?;
    let wire: pczt::v2::Pczt = serde_json::from_value(value)?;
    let mut out = bytes[..8].to_vec();
    out.extend(postcard::to_allocvec(&wire)?);
    Ok(out)
}
fn files(root: &Path) -> Result<Vec<PathBuf>> {
    let mut result = Vec::new();
    for entry in fs::read_dir(root)? {
        let entry = entry?;
        if entry.file_type()?.is_dir() {
            result.extend(files(&entry.path())?)
        } else {
            ensure!(entry.file_type()?.is_file(), "regular public input");
            result.push(entry.path())
        }
    }
    result.sort();
    Ok(result)
}
fn copy_tree(source: &Path, target: &Path) -> Result<()> {
    fs::create_dir_all(target)?;
    for entry in fs::read_dir(source)? {
        let e = entry?;
        if e.file_type()?.is_dir() {
            copy_tree(&e.path(), &target.join(e.file_name()))?
        } else {
            ensure!(e.file_type()?.is_file(), "regular public input");
            fs::copy(e.path(), target.join(e.file_name()))?;
        }
    }
    Ok(())
}
fn fixed<const N: usize>(v: &Cbor) -> Result<[u8; N]> {
    v.bytes()?
        .try_into()
        .map_err(|_| anyhow::anyhow!("public fixed length"))
}
fn request(m: &BTreeMap<u64, Cbor>) -> Result<SigningRequest> {
    SigningRequest::new(
        RequestId::new(fixed(&m[&2])?),
        NetworkId::try_from(u8::try_from(m[&3].uint()?)?)?,
        AccountCommitment::new(fixed(&m[&4])?),
        pczt(m[&5].bytes()?)?,
    )
    .map_err(Into::into)
}
fn replace_digest(v: &mut Cbor, changes: &BTreeMap<Vec<u8>, Vec<u8>>) {
    match v {
        Cbor::B(b) => {
            if let Some(new) = changes.get(b) {
                *b = new.clone()
            }
        }
        Cbor::A(a) => {
            for v in a {
                replace_digest(v, changes)
            }
        }
        Cbor::M(m) => {
            for v in m.values_mut() {
                replace_digest(v, changes)
            }
        }
        _ => (),
    }
}

/// Reads one fixed public corpus, emits only current SDK messages, and records
/// every changed file. No runtime wire compatibility path is introduced.
pub fn stage(source: &Path, destination: &Path) -> Result<()> {
    ensure!(!destination.exists(), "fresh public input destination");
    for relative in [
        "fixtures",
        "crates/vault-core/tests/fixtures",
        "crates/vault-mobile/test-fixtures",
    ] {
        copy_tree(&source.join(relative), &destination.join(relative))?;
    }
    let paths = files(destination)?;
    let mut digests = BTreeMap::<Vec<u8>, Vec<u8>>::new();
    let mut hashes = BTreeMap::<String, String>::new();
    let mut maps = Vec::new();
    for path in &paths {
        if path.extension().and_then(|s| s.to_str()) == Some("pczt") {
            let old = fs::read(path)?;
            let new = pczt(&old)?;
            if new != old {
                hashes.insert(
                    hex::encode(Sha256::digest(&old)),
                    hex::encode(Sha256::digest(&new)),
                );
                fs::write(path, new)?;
            }
        }
        if path.extension().and_then(|s| s.to_str()) != Some("cbor") {
            continue;
        }
        let old = fs::read(path)?;
        let Ok(Cbor::M(mut m)) = Cbor::parse(&old) else {
            continue;
        };
        if !matches!(m.get(&1), Some(Cbor::U(1))) {
            continue;
        }
        m.remove(&1);
        m.remove(&20);
        if matches!(m.get(&5),Some(Cbor::B(b)) if b.starts_with(b"PCZT")) {
            let r = request(&m)?;
            digests.insert(
                m[&6].bytes()?.to_vec(),
                r.request_digest.as_bytes().to_vec(),
            );
            m.insert(5, Cbor::B(r.pczt().to_vec()));
            m.insert(6, Cbor::B(r.request_digest.as_bytes().to_vec()));
        }
        maps.push((path.clone(), old, m));
    }
    // Reconstruct round-zero manifests and request bindings with the real SDK.
    for (_, _, m) in &mut maps {
        if !matches!(
            (m.get(&9), m.get(&10)),
            (Some(Cbor::A(_)), Some(Cbor::B(_)))
        ) {
            continue;
        }
        if m[&7].uint()? != 0 {
            continue;
        } // regenerated round-family producer owns later rounds
        let network = NetworkId::try_from(u8::try_from(m[&3].uint()?)?)?;
        let account = AccountCommitment::new(fixed(&m[&4])?);
        let mut children = Vec::new();
        if let Cbor::A(items) = &mut m.get_mut(&9).context("public children")? {
            for item in items {
                let Cbor::M(item) = item else {
                    bail!("public request child map")
                };
                let r = SigningRequest::new(
                    RequestId::new(fixed(&item[&2])?),
                    network,
                    account,
                    pczt(item[&3].bytes()?)?,
                )?;
                digests.insert(
                    item[&4].bytes()?.to_vec(),
                    r.request_digest.as_bytes().to_vec(),
                );
                item.insert(3, Cbor::B(r.pczt().to_vec()));
                item.insert(4, Cbor::B(r.request_digest.as_bytes().to_vec()));
                children.push(SigningRoundRequestChild::new(
                    u32::try_from(item[&1].uint()?)?,
                    r,
                ));
            }
        }
        let mut manifest = Cbor::parse(m[&6].bytes()?)?;
        let Cbor::A(a) = &mut manifest else {
            bail!("public manifest")
        };
        ensure!(
            a.len() == 7 && matches!(a[0], Cbor::U(1)),
            "public manifest source shape"
        );
        a.remove(0);
        replace_digest(&mut manifest, &digests);
        let manifest = LogicalSigningManifest::decode(&manifest.encode()?)?;
        let r = SigningRoundRequest::round_zero(manifest, children)?;
        digests.insert(
            m[&5].bytes()?.to_vec(),
            r.manifest_digest().as_bytes().to_vec(),
        );
        digests.insert(
            m[&10].bytes()?.to_vec(),
            r.round_digest().as_bytes().to_vec(),
        );
        let Cbor::M(current) = Cbor::parse(&r.encode()?)? else {
            unreachable!()
        };
        *m = current;
    }
    for (path, old, mut m) in maps {
        if matches!(m.get(&10), Some(Cbor::A(_))) {
            if let Some(Cbor::A(items)) = m.get_mut(&10) {
                for item in items {
                    if let Cbor::M(fields) = item {
                        *item = fields.remove(&5).context("public response signatures")?;
                    }
                }
            }
        }
        let mut value = Cbor::M(m);
        replace_digest(&mut value, &digests);
        let new = value.encode()?;
        hashes.insert(
            hex::encode(Sha256::digest(&old)),
            hex::encode(Sha256::digest(&new)),
        );
        fs::write(path, new)?;
    }
    for (old, new) in &digests {
        hashes.insert(hex::encode(old), hex::encode(new));
    }
    fn rewrite(v: &mut Value, changes: &BTreeMap<String, String>) {
        match v {
            Value::String(s) => {
                if let Some(new) = changes.get(s) {
                    *s = new.clone()
                } else {
                    *s = s.replace("zos-", "vv-").replace("zos:", "vv:")
                }
            }
            Value::Array(a) => {
                for v in a {
                    rewrite(v, changes)
                }
            }
            Value::Object(m) => {
                m.remove("software_version");
                m.remove("softwareVersion");
                for v in m.values_mut() {
                    rewrite(v, changes)
                }
            }
            _ => (),
        }
    }
    let mut sizes = BTreeMap::new();
    for path in &paths {
        let bytes = fs::read(path)?;
        sizes.insert(hex::encode(Sha256::digest(&bytes)), bytes.len());
    }
    fn descriptors(v: &mut Value, sizes: &BTreeMap<String, usize>) {
        match v {
            Value::Object(m) => {
                if let Some(size) = m
                    .get("sha256")
                    .and_then(Value::as_str)
                    .and_then(|s| sizes.get(s))
                {
                    for key in ["bytes", "size", "byte_count"] {
                        if m.contains_key(key) {
                            m.insert(key.to_owned(), Value::from(*size));
                        }
                    }
                }
                for v in m.values_mut() {
                    descriptors(v, sizes)
                }
            }
            Value::Array(a) => {
                for v in a {
                    descriptors(v, sizes)
                }
            }
            _ => (),
        }
    }
    for _ in 0..8 {
        let mut changed = false;
        for path in &paths {
            if path.extension().and_then(|s| s.to_str()) == Some("json") {
                let old = fs::read(path)?;
                if let Ok(mut value) = serde_json::from_slice::<Value>(&old) {
                    let original = value.clone();
                    rewrite(&mut value, &hashes);
                    descriptors(&mut value, &sizes);
                    if value != original {
                        let new = serde_json::to_vec_pretty(&value)?;
                        let new_hash = hex::encode(Sha256::digest(&new));
                        hashes.insert(hex::encode(Sha256::digest(&old)), new_hash.clone());
                        sizes.insert(new_hash, new.len());
                        fs::write(path, new)?;
                        changed = true;
                    }
                }
            }
        }
        if !changed {
            break;
        }
    }
    fs::write(
        destination.join("public-input-reconstruction.json"),
        serde_json::to_vec_pretty(
            &serde_json::json!({"source":source,"syntheticOnly":true,"digestRebindings":digests.len(),"contentRebindings":hashes.len(),"runtimeCompatibility":false}),
        )?,
    )?;
    Ok(())
}
