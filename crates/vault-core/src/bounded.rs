//! Allocation-bounded structural pass before the upstream PCZT parser.
//!
//! `postcard` encodes collection lengths before elements. A short malicious
//! input can therefore claim a very large `Vec` length. This wrapper checks
//! every sequence/map hint before the derived PCZT deserializer allocates.

use std::{cell::Cell, collections::HashSet};
use zeroize::{Zeroize, Zeroizing};

use serde::de::{
    self, Deserialize, DeserializeSeed, Deserializer, EnumAccess, MapAccess, SeqAccess,
    VariantAccess, Visitor,
};

use crate::Error;

const HEADER_LEN: usize = 8;
const MAX_COLLECTION_ITEMS: usize = 1024;
// Allocation ceiling only. Each validator applies its own lower semantic action policy.
const MAX_PREFLIGHT_ACTIONS: usize = 64;

#[derive(Default)]
struct PreflightState {
    exceeded: Cell<bool>,
    governance: Cell<bool>,
    one_time: Cell<bool>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum PcztPurpose {
    Payment,
    Governance,
}

pub(crate) fn preflight_spend(bytes: &[u8], max_bytes: usize) -> Result<(), Error> {
    match inspect_purpose(bytes, max_bytes)? {
        PcztPurpose::Payment => Ok(()),
        PcztPurpose::Governance => Err(Error::Preflight(
            "governance requires a purpose-aware review".to_owned(),
        )),
    }
}

pub(crate) fn inspect_purpose(bytes: &[u8], max_bytes: usize) -> Result<PcztPurpose, Error> {
    if bytes.len() > max_bytes {
        return Err(Error::PcztTooLarge);
    }
    if bytes.len() < HEADER_LEN || &bytes[..4] != b"PCZT" {
        return Err(Error::InvalidHeader);
    }
    let version = u32::from_le_bytes(bytes[4..8].try_into().expect("header length checked"));
    let mut deserializer = postcard::Deserializer::from_bytes(&bytes[HEADER_LEN..]);
    // Postcard collapses every custom deserialization failure into one variant.
    // Track only limits raised by this wrapper so upstream validation failures
    // cannot be mistaken for allocation bounds.
    let state = PreflightState::default();
    let limited = Limited::new(&mut deserializer, &state);
    match version {
        1 => pczt::v1::Pczt::deserialize(limited)
            .map(|_| ())
            .map_err(|error| map_preflight_error(error, state.exceeded.get()))?,
        2 => pczt::v2::Pczt::deserialize(limited)
            .map(|_| ())
            .map_err(|error| map_preflight_error(error, state.exceeded.get()))?,
        _ => return Err(Error::UnsupportedPcztEncoding),
    }
    let remaining = deserializer
        .finalize()
        .map_err(|e| Error::Preflight(e.to_string()))?;
    if !remaining.is_empty() {
        return Err(Error::Preflight("trailing PCZT bytes".to_owned()));
    }
    if state.governance.get() && state.one_time.get() {
        return Err(Error::Preflight(
            "one-time governance inputs are not supported".to_owned(),
        ));
    }
    Ok(if state.governance.get() {
        PcztPurpose::Governance
    } else {
        PcztPurpose::Payment
    })
}

fn map_preflight_error(error: postcard::Error, limit_exceeded: bool) -> Error {
    if limit_exceeded && error == postcard::Error::SerdeDeCustom {
        Error::CollectionTooLarge
    } else {
        Error::Preflight(error.to_string())
    }
}

struct Limited<'limit, D> {
    inner: D,
    sequence_limit: usize,
    proprietary_global: Option<bool>,
    state: &'limit PreflightState,
}

impl<'limit, D> Limited<'limit, D> {
    fn new(inner: D, state: &'limit PreflightState) -> Self {
        Self {
            inner,
            sequence_limit: MAX_COLLECTION_ITEMS,
            proprietary_global: None,
            state,
        }
    }

    fn with_sequence_limit(
        inner: D,
        sequence_limit: usize,
        proprietary_global: Option<bool>,
        state: &'limit PreflightState,
    ) -> Self {
        Self {
            inner,
            sequence_limit,
            proprietary_global,
            state,
        }
    }
}

macro_rules! deserialize_scalar {
    ($($name:ident),* $(,)?) => {
        $(
            fn $name<V>(self, visitor: V) -> Result<V::Value, Self::Error>
            where
                V: Visitor<'de>,
            {
                self.inner.$name(LimitedVisitor::new(visitor, self.state))
            }
        )*
    };
}

impl<'de, 'limit, D> Deserializer<'de> for Limited<'limit, D>
where
    D: Deserializer<'de>,
{
    type Error = D::Error;

    deserialize_scalar!(
        deserialize_any,
        deserialize_bool,
        deserialize_i8,
        deserialize_i16,
        deserialize_i32,
        deserialize_i64,
        deserialize_i128,
        deserialize_u8,
        deserialize_u16,
        deserialize_u32,
        deserialize_u64,
        deserialize_u128,
        deserialize_f32,
        deserialize_f64,
        deserialize_char,
        deserialize_str,
        deserialize_string,
        deserialize_bytes,
        deserialize_byte_buf,
        deserialize_option,
        deserialize_unit,
        deserialize_identifier,
        deserialize_ignored_any,
    );

    fn deserialize_seq<V>(self, visitor: V) -> Result<V::Value, Self::Error>
    where
        V: Visitor<'de>,
    {
        self.inner
            .deserialize_seq(LimitedVisitor::with_sequence_limit(
                visitor,
                self.sequence_limit,
                self.state,
            ))
    }

    fn deserialize_map<V>(self, visitor: V) -> Result<V::Value, Self::Error>
    where
        V: Visitor<'de>,
    {
        self.inner.deserialize_map(LimitedVisitor::for_map(
            visitor,
            self.proprietary_global,
            self.state,
        ))
    }

    fn deserialize_unit_struct<V>(
        self,
        name: &'static str,
        visitor: V,
    ) -> Result<V::Value, Self::Error>
    where
        V: Visitor<'de>,
    {
        self.inner
            .deserialize_unit_struct(name, LimitedVisitor::new(visitor, self.state))
    }

    fn deserialize_newtype_struct<V>(
        self,
        name: &'static str,
        visitor: V,
    ) -> Result<V::Value, Self::Error>
    where
        V: Visitor<'de>,
    {
        self.inner
            .deserialize_newtype_struct(name, LimitedVisitor::new(visitor, self.state))
    }

    fn deserialize_tuple<V>(self, len: usize, visitor: V) -> Result<V::Value, Self::Error>
    where
        V: Visitor<'de>,
    {
        check_len::<D::Error>(len, self.state)?;
        self.inner
            .deserialize_tuple(len, LimitedVisitor::new(visitor, self.state))
    }

    fn deserialize_tuple_struct<V>(
        self,
        name: &'static str,
        len: usize,
        visitor: V,
    ) -> Result<V::Value, Self::Error>
    where
        V: Visitor<'de>,
    {
        check_len::<D::Error>(len, self.state)?;
        self.inner
            .deserialize_tuple_struct(name, len, LimitedVisitor::new(visitor, self.state))
    }

    fn deserialize_struct<V>(
        self,
        name: &'static str,
        fields: &'static [&'static str],
        visitor: V,
    ) -> Result<V::Value, Self::Error>
    where
        V: Visitor<'de>,
    {
        check_len::<D::Error>(fields.len(), self.state)?;
        let action_field = is_orchard_bundle(name, fields).then_some(0);
        self.inner.deserialize_struct(
            name,
            fields,
            LimitedVisitor::with_struct_fields(
                visitor,
                fields,
                action_field,
                name == "Global",
                self.state,
            ),
        )
    }

    fn deserialize_enum<V>(
        self,
        name: &'static str,
        variants: &'static [&'static str],
        visitor: V,
    ) -> Result<V::Value, Self::Error>
    where
        V: Visitor<'de>,
    {
        check_len::<D::Error>(variants.len(), self.state)?;
        self.inner
            .deserialize_enum(name, variants, LimitedVisitor::new(visitor, self.state))
    }

    fn is_human_readable(&self) -> bool {
        self.inner.is_human_readable()
    }
}

struct LimitedVisitor<'limit, V> {
    inner: V,
    sequence_limit: usize,
    struct_fields: Option<&'static [&'static str]>,
    action_field: Option<usize>,
    global_struct: bool,
    proprietary_global: Option<bool>,
    state: &'limit PreflightState,
}

impl<'limit, V> LimitedVisitor<'limit, V> {
    fn new(inner: V, state: &'limit PreflightState) -> Self {
        Self {
            inner,
            sequence_limit: MAX_COLLECTION_ITEMS,
            struct_fields: None,
            action_field: None,
            global_struct: false,
            proprietary_global: None,
            state,
        }
    }

    fn with_sequence_limit(inner: V, sequence_limit: usize, state: &'limit PreflightState) -> Self {
        Self {
            inner,
            sequence_limit,
            struct_fields: None,
            action_field: None,
            global_struct: false,
            proprietary_global: None,
            state,
        }
    }

    fn with_struct_fields(
        inner: V,
        fields: &'static [&'static str],
        action_field: Option<usize>,
        global_struct: bool,
        state: &'limit PreflightState,
    ) -> Self {
        Self {
            inner,
            sequence_limit: MAX_COLLECTION_ITEMS,
            struct_fields: Some(fields),
            action_field,
            global_struct,
            proprietary_global: None,
            state,
        }
    }

    fn for_map(inner: V, proprietary_global: Option<bool>, state: &'limit PreflightState) -> Self {
        Self {
            proprietary_global,
            ..Self::new(inner, state)
        }
    }
}

macro_rules! visit_scalar {
    ($($name:ident($ty:ty)),* $(,)?) => {
        $(
            fn $name<E>(self, value: $ty) -> Result<Self::Value, E>
            where
                E: de::Error,
            {
                self.inner.$name(value)
            }
        )*
    };
}

impl<'de, 'limit, V> Visitor<'de> for LimitedVisitor<'limit, V>
where
    V: Visitor<'de>,
{
    type Value = V::Value;

    fn expecting(&self, formatter: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        self.inner.expecting(formatter)
    }

    visit_scalar!(
        visit_bool(bool),
        visit_i8(i8),
        visit_i16(i16),
        visit_i32(i32),
        visit_i64(i64),
        visit_i128(i128),
        visit_u8(u8),
        visit_u16(u16),
        visit_u32(u32),
        visit_u64(u64),
        visit_u128(u128),
        visit_f32(f32),
        visit_f64(f64),
        visit_char(char),
    );

    fn visit_str<E>(self, value: &str) -> Result<Self::Value, E>
    where
        E: de::Error,
    {
        check_len::<E>(value.len(), self.state)?;
        self.inner.visit_str(value)
    }

    fn visit_borrowed_str<E>(self, value: &'de str) -> Result<Self::Value, E>
    where
        E: de::Error,
    {
        check_len::<E>(value.len(), self.state)?;
        self.inner.visit_borrowed_str(value)
    }

    fn visit_string<E>(self, value: String) -> Result<Self::Value, E>
    where
        E: de::Error,
    {
        check_len::<E>(value.len(), self.state)?;
        self.inner.visit_string(value)
    }

    fn visit_bytes<E>(self, value: &[u8]) -> Result<Self::Value, E>
    where
        E: de::Error,
    {
        check_len::<E>(value.len(), self.state)?;
        self.inner.visit_bytes(value)
    }

    fn visit_borrowed_bytes<E>(self, value: &'de [u8]) -> Result<Self::Value, E>
    where
        E: de::Error,
    {
        check_len::<E>(value.len(), self.state)?;
        self.inner.visit_borrowed_bytes(value)
    }

    fn visit_byte_buf<E>(self, value: Vec<u8>) -> Result<Self::Value, E>
    where
        E: de::Error,
    {
        check_len::<E>(value.len(), self.state)?;
        self.inner.visit_byte_buf(value)
    }

    fn visit_none<E>(self) -> Result<Self::Value, E>
    where
        E: de::Error,
    {
        self.inner.visit_none()
    }

    fn visit_some<D>(self, deserializer: D) -> Result<Self::Value, D::Error>
    where
        D: Deserializer<'de>,
    {
        self.inner
            .visit_some(Limited::new(deserializer, self.state))
    }

    fn visit_unit<E>(self) -> Result<Self::Value, E>
    where
        E: de::Error,
    {
        self.inner.visit_unit()
    }

    fn visit_newtype_struct<D>(self, deserializer: D) -> Result<Self::Value, D::Error>
    where
        D: Deserializer<'de>,
    {
        self.inner
            .visit_newtype_struct(Limited::new(deserializer, self.state))
    }

    fn visit_seq<A>(self, seq: A) -> Result<Self::Value, A::Error>
    where
        A: SeqAccess<'de>,
    {
        let has_size_hint = if let Some(len) = seq.size_hint() {
            check_limit::<A::Error>(len, self.sequence_limit, self.state)?;
            true
        } else {
            false
        };
        self.inner.visit_seq(LimitedSeq {
            inner: seq,
            seen: 0,
            limit: self.sequence_limit,
            enforce_incrementally: !has_size_hint,
            struct_fields: self.struct_fields,
            action_field: self.action_field,
            global_struct: self.global_struct,
            state: self.state,
        })
    }

    fn visit_map<A>(self, map: A) -> Result<Self::Value, A::Error>
    where
        A: MapAccess<'de>,
    {
        if let Some(len) = map.size_hint() {
            check_len::<A::Error>(len, self.state)?;
        }
        if let Some(global) = self.proprietary_global {
            return self.inner.visit_map(ProprietaryMap {
                inner: map,
                state: self.state,
                global,
                keys: HashSet::new(),
                governance_value: false,
                one_time_value: false,
            });
        }
        self.inner.visit_map(LimitedMap {
            inner: map,
            seen: 0,
            state: self.state,
        })
    }

    fn visit_enum<A>(self, data: A) -> Result<Self::Value, A::Error>
    where
        A: EnumAccess<'de>,
    {
        self.inner.visit_enum(LimitedEnum {
            inner: data,
            state: self.state,
        })
    }
}

struct LimitedSeed<'limit, S> {
    inner: S,
    sequence_limit: usize,
    proprietary_global: Option<bool>,
    state: &'limit PreflightState,
}

impl<'de, 'limit, S> DeserializeSeed<'de> for LimitedSeed<'limit, S>
where
    S: DeserializeSeed<'de>,
{
    type Value = S::Value;

    fn deserialize<D>(self, deserializer: D) -> Result<Self::Value, D::Error>
    where
        D: Deserializer<'de>,
    {
        self.inner.deserialize(Limited::with_sequence_limit(
            deserializer,
            self.sequence_limit,
            self.proprietary_global,
            self.state,
        ))
    }
}

struct LimitedSeq<'limit, A> {
    inner: A,
    seen: usize,
    limit: usize,
    enforce_incrementally: bool,
    struct_fields: Option<&'static [&'static str]>,
    action_field: Option<usize>,
    global_struct: bool,
    state: &'limit PreflightState,
}

impl<'de, 'limit, A> SeqAccess<'de> for LimitedSeq<'limit, A>
where
    A: SeqAccess<'de>,
{
    type Error = A::Error;

    fn next_element_seed<T>(&mut self, seed: T) -> Result<Option<T::Value>, Self::Error>
    where
        T: DeserializeSeed<'de>,
    {
        if self.enforce_incrementally {
            check_limit::<A::Error>(self.seen.saturating_add(1), self.limit, self.state)?;
        }
        let sapling_collection = self.struct_fields.is_some_and(|fields| {
            fields == ["spends", "outputs", "value_sum", "anchor", "bsk"] && self.seen < 2
        });
        let sequence_limit = if self.action_field == Some(self.seen) || sapling_collection {
            MAX_PREFLIGHT_ACTIONS
        } else {
            MAX_COLLECTION_ITEMS
        };
        let proprietary_global = self
            .struct_fields
            .and_then(|fields| fields.get(self.seen))
            .filter(|name| **name == "proprietary")
            .map(|_| self.global_struct);
        let value = self.inner.next_element_seed(LimitedSeed {
            inner: seed,
            sequence_limit,
            proprietary_global,
            state: self.state,
        })?;
        if value.is_some() {
            self.seen += 1;
        } else if let Some(fields) = self.struct_fields {
            // A postcard struct is a positional sequence with one element per
            // declared field. Retain the metadata only while traversing it.
            debug_assert!(self.seen <= fields.len());
        }
        Ok(value)
    }

    fn size_hint(&self) -> Option<usize> {
        self.inner.size_hint()
    }
}

struct LimitedMap<'limit, A> {
    inner: A,
    seen: usize,
    state: &'limit PreflightState,
}

/// Inspect reserved keys while the original map still contains every entry.
/// Replaying each bounded scalar value to the upstream seed preserves its
/// ordinary map semantics without letting duplicate keys disappear first.
/// A scoped byte value inside the existing limited metadata visitor. Its
/// partial deserialization and replay scratch are cleared on every exit.
struct MetadataBytes(Zeroizing<Vec<u8>>);
impl Drop for MetadataBytes {
    fn drop(&mut self) {
        self.0.zeroize();
        #[cfg(test)]
        METADATA_SCRATCH_DROPS
            .with(|count| count.set(count.get() + usize::from(self.0.is_empty())));
    }
}
#[cfg(test)]
thread_local! { static METADATA_SCRATCH_DROPS: Cell<usize> = const { Cell::new(0) }; }
impl<'de> Deserialize<'de> for MetadataBytes {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        struct BytesVisitor;
        impl<'de> Visitor<'de> for BytesVisitor {
            type Value = MetadataBytes;
            fn expecting(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
                f.write_str("bounded metadata bytes")
            }
            fn visit_seq<A: SeqAccess<'de>>(self, mut seq: A) -> Result<Self::Value, A::Error> {
                // Limited already checks the declared size. A fixed reserve
                // also prevents reallocations for an unknown-size sequence.
                let mut bytes =
                    MetadataBytes(Zeroizing::new(Vec::with_capacity(MAX_COLLECTION_ITEMS)));
                while let Some(byte) = seq.next_element::<u8>()? {
                    if bytes.0.len() >= MAX_COLLECTION_ITEMS {
                        return Err(de::Error::custom("metadata byte limit"));
                    }
                    bytes.0.push(byte);
                }
                Ok(bytes)
            }
        }
        deserializer.deserialize_seq(BytesVisitor)
    }
}

struct ProprietaryMap<'limit, 'de, A> {
    inner: A,
    state: &'limit PreflightState,
    global: bool,
    keys: HashSet<&'de str>,
    governance_value: bool,
    one_time_value: bool,
}

impl<'de, A: MapAccess<'de>> MapAccess<'de> for ProprietaryMap<'_, 'de, A> {
    type Error = A::Error;

    fn next_key_seed<K: DeserializeSeed<'de>>(
        &mut self,
        seed: K,
    ) -> Result<Option<K::Value>, Self::Error> {
        let key = self.inner.next_key_seed(LimitedSeed {
            inner: std::marker::PhantomData::<&'de str>,
            sequence_limit: MAX_COLLECTION_ITEMS,
            proprietary_global: None,
            state: self.state,
        })?;
        let Some(key) = key else {
            return Ok(None);
        };
        check_len::<A::Error>(self.keys.len() + 1, self.state)?;
        // Borrow from the bounded postcard input until this map is complete.
        if !self.keys.insert(key) {
            return Err(de::Error::custom("duplicate PCZT metadata key"));
        }
        self.governance_value = false;
        self.one_time_value = false;
        let reserved_prefix = vault_protocol::reserved_pczt_prefix();
        if key == vault_protocol::one_time_ivk_key() {
            if self.global {
                return Err(de::Error::custom("invalid one-time input metadata"));
            }
            self.one_time_value = true;
        }
        if key == vault_protocol::governance_key() {
            if !self.global {
                return Err(de::Error::custom("invalid reserved PCZT metadata"));
            }
            self.governance_value = true;
        }
        if key.starts_with(reserved_prefix)
            && key != vault_protocol::one_time_ivk_key()
            && key != vault_protocol::governance_key()
        {
            return Err(de::Error::custom("unknown reserved PCZT metadata"));
        }
        seed.deserialize(serde::de::value::BorrowedStrDeserializer::<A::Error>::new(
            key,
        ))
        .map(Some)
    }

    fn next_value_seed<V: DeserializeSeed<'de>>(
        &mut self,
        seed: V,
    ) -> Result<V::Value, Self::Error> {
        let value = self.inner.next_value_seed(LimitedSeed {
            inner: std::marker::PhantomData::<MetadataBytes>,
            sequence_limit: MAX_COLLECTION_ITEMS,
            proprietary_global: None,
            state: self.state,
        })?;
        if self.one_time_value {
            crate::one_time_spend::InputHint::decode(&value.0)
                .map_err(|_| de::Error::custom("invalid one-time input metadata"))?;
            self.state.one_time.set(true);
        }
        if self.governance_value {
            crate::governance::GovernanceContext::decode(&value.0)
                .map_err(|_| de::Error::custom("invalid governance context"))?;
            self.state.governance.set(true);
        }
        seed.deserialize(serde::de::value::SeqDeserializer::<_, A::Error>::new(
            value.0.iter().copied(),
        ))
    }

    fn size_hint(&self) -> Option<usize> {
        self.inner.size_hint()
    }
}

impl<'de, 'limit, A> MapAccess<'de> for LimitedMap<'limit, A>
where
    A: MapAccess<'de>,
{
    type Error = A::Error;

    fn next_key_seed<K>(&mut self, seed: K) -> Result<Option<K::Value>, Self::Error>
    where
        K: DeserializeSeed<'de>,
    {
        let key = self.inner.next_key_seed(LimitedSeed {
            inner: seed,
            sequence_limit: MAX_COLLECTION_ITEMS,
            proprietary_global: None,
            state: self.state,
        })?;
        if key.is_some() {
            self.seen += 1;
            check_len::<A::Error>(self.seen, self.state)?;
        }
        Ok(key)
    }

    fn next_value_seed<V>(&mut self, seed: V) -> Result<V::Value, Self::Error>
    where
        V: DeserializeSeed<'de>,
    {
        self.inner.next_value_seed(LimitedSeed {
            inner: seed,
            sequence_limit: MAX_COLLECTION_ITEMS,
            proprietary_global: None,
            state: self.state,
        })
    }

    fn size_hint(&self) -> Option<usize> {
        self.inner.size_hint()
    }
}

struct LimitedEnum<'limit, A> {
    inner: A,
    state: &'limit PreflightState,
}

impl<'de, 'limit, A> EnumAccess<'de> for LimitedEnum<'limit, A>
where
    A: EnumAccess<'de>,
{
    type Error = A::Error;
    type Variant = LimitedVariant<'limit, A::Variant>;

    fn variant_seed<V>(self, seed: V) -> Result<(V::Value, Self::Variant), Self::Error>
    where
        V: DeserializeSeed<'de>,
    {
        let (value, variant) = self.inner.variant_seed(LimitedSeed {
            inner: seed,
            sequence_limit: MAX_COLLECTION_ITEMS,
            proprietary_global: None,
            state: self.state,
        })?;
        Ok((
            value,
            LimitedVariant {
                inner: variant,
                state: self.state,
            },
        ))
    }
}

struct LimitedVariant<'limit, A> {
    inner: A,
    state: &'limit PreflightState,
}

impl<'de, 'limit, A> VariantAccess<'de> for LimitedVariant<'limit, A>
where
    A: VariantAccess<'de>,
{
    type Error = A::Error;

    fn unit_variant(self) -> Result<(), Self::Error> {
        self.inner.unit_variant()
    }

    fn newtype_variant_seed<T>(self, seed: T) -> Result<T::Value, Self::Error>
    where
        T: DeserializeSeed<'de>,
    {
        self.inner.newtype_variant_seed(LimitedSeed {
            inner: seed,
            sequence_limit: MAX_COLLECTION_ITEMS,
            proprietary_global: None,
            state: self.state,
        })
    }

    fn tuple_variant<V>(self, len: usize, visitor: V) -> Result<V::Value, Self::Error>
    where
        V: Visitor<'de>,
    {
        check_len::<A::Error>(len, self.state)?;
        self.inner
            .tuple_variant(len, LimitedVisitor::new(visitor, self.state))
    }

    fn struct_variant<V>(
        self,
        fields: &'static [&'static str],
        visitor: V,
    ) -> Result<V::Value, Self::Error>
    where
        V: Visitor<'de>,
    {
        check_len::<A::Error>(fields.len(), self.state)?;
        self.inner
            .struct_variant(fields, LimitedVisitor::new(visitor, self.state))
    }
}

fn check_len<E: de::Error>(len: usize, state: &PreflightState) -> Result<(), E> {
    check_limit::<E>(len, MAX_COLLECTION_ITEMS, state)
}

fn check_limit<E: de::Error>(len: usize, limit: usize, state: &PreflightState) -> Result<(), E> {
    if len > limit {
        state.exceeded.set(true);
        Err(E::custom("Vault collection limit exceeded"))
    } else {
        Ok(())
    }
}

fn is_orchard_bundle(name: &str, fields: &[&str]) -> bool {
    const V1_FIELDS: &[&str] = &["actions", "flags", "value_sum", "anchor", "zkproof", "bsk"];
    const V2_FIELDS: &[&str] = &[
        "actions",
        "flags",
        "value_sum",
        "anchor",
        "note_version",
        "zkproof",
        "bsk",
    ];

    name == "Bundle" && (fields == V1_FIELDS || fields == V2_FIELDS)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::MAX_PCZT_BYTES;
    use pczt::{
        Pczt,
        roles::{creator::Creator, updater::Updater},
    };
    use std::collections::BTreeMap;
    use zcash_protocol::consensus::BranchId;

    #[test]
    fn metadata_scratch_clears_after_success_and_partial_byte_deserialization() {
        let encoded = postcard::to_allocvec(&vec![0x53u8; 64]).unwrap();
        METADATA_SCRATCH_DROPS.with(|count| count.set(0));
        for end in 1..encoded.len() {
            let state = PreflightState::default();
            let mut decoder = postcard::Deserializer::from_bytes(&encoded[..end]);
            let result = LimitedSeed {
                inner: std::marker::PhantomData::<MetadataBytes>,
                sequence_limit: MAX_COLLECTION_ITEMS,
                proprietary_global: None,
                state: &state,
            }
            .deserialize(&mut decoder);
            assert!(result.is_err());
        }
        let failed = METADATA_SCRATCH_DROPS.with(Cell::get);
        assert_eq!(failed, encoded.len() - 1);
        let state = PreflightState::default();
        let mut decoder = postcard::Deserializer::from_bytes(&encoded);
        let value = LimitedSeed {
            inner: std::marker::PhantomData::<MetadataBytes>,
            sequence_limit: MAX_COLLECTION_ITEMS,
            proprietary_global: None,
            state: &state,
        }
        .deserialize(&mut decoder)
        .unwrap();
        assert_eq!(value.0.as_slice(), &[0x53; 64]);
        drop(value);
        assert_eq!(METADATA_SCRATCH_DROPS.with(Cell::get), failed + 1);
    }

    #[derive(Debug, serde::Deserialize, serde::Serialize)]
    struct Bundle {
        actions: Vec<Action>,
        flags: u8,
        value_sum: (u64, bool),
        anchor: Option<[u8; 32]>,
        note_version: u8,
        zkproof: Option<Vec<u8>>,
        bsk: Option<[u8; 32]>,
    }

    #[derive(Debug, serde::Deserialize, serde::Serialize)]
    struct Action {
        value: u8,
    }

    fn empty_v2_pczt() -> Vec<u8> {
        Creator::new(BranchId::Nu6_3.into(), 1, 1, None, None)
            .expect("NU6.3 creator")
            .build()
            .expect("empty PCZT")
            .serialize()
            .expect("v2 serialization")
    }

    fn governance_value() -> Vec<u8> {
        use crate::governance::{GovernanceContext, PaddingOpening, RealNoteOpening};
        GovernanceContext {
            round_id: [1; 32],
            round_name: "Public parser fixture".into(),
            snapshot_height: 1,
            real_notes: vec![RealNoteOpening {
                scope: 0,
                diversifier: [0; 11],
                value_zat: 13_000_000,
                rho: [0; 32],
                rseed: [0; 32],
            }],
            padding: vec![
                PaddingOpening {
                    rho: [0; 32],
                    rseed: [0; 32]
                };
                4
            ],
            van_blinding: [2; 32],
        }
        .encode()
        .unwrap()
    }

    fn global_metadata(branch: BranchId, entries: &[(&str, Vec<u8>)]) -> Vec<u8> {
        let pczt = Creator::new(branch.into(), 1, 1, None, None)
            .unwrap()
            .build()
            .unwrap();
        Updater::new(pczt)
            .update_global_with(|mut global| {
                for (key, value) in entries {
                    global.set_proprietary((*key).to_owned(), value.clone());
                }
            })
            .finish()
            .serialize()
            .unwrap()
    }

    #[test]
    fn governance_raw_preflight_recognizes_both_encodings_but_payment_admission_stays_closed() {
        for (branch, version) in [(BranchId::Nu6, 1), (BranchId::Nu6_3, 2)] {
            let bytes = global_metadata(
                branch,
                &[(crate::governance::context_key(), governance_value())],
            );
            assert_eq!(u32::from_le_bytes(bytes[4..8].try_into().unwrap()), version);
            assert_eq!(
                inspect_purpose(&bytes, MAX_PCZT_BYTES).unwrap(),
                PcztPurpose::Governance
            );
            assert!(preflight_spend(&bytes, MAX_PCZT_BYTES).is_err());
        }
    }

    #[test]
    fn proprietary_preflight_rejects_nonadjacent_extension_duplicates() {
        for branch in [BranchId::Nu6, BranchId::Nu6_3] {
            for last in [1, 3] {
                let mut bytes = global_metadata(
                    branch,
                    &[
                        ("ext:a", vec![1]),
                        ("ext:b", vec![2]),
                        ("ext:c", vec![last]),
                    ],
                );
                preflight_spend(&bytes, MAX_PCZT_BYTES).unwrap();
                let offset = bytes.windows(5).position(|part| part == b"ext:c").unwrap();
                bytes[offset..offset + 5].copy_from_slice(b"ext:a");
                assert!(matches!(
                    preflight_spend(&bytes, MAX_PCZT_BYTES),
                    Err(Error::Preflight(_))
                ));
            }
        }
    }

    #[test]
    fn extension_keys_are_local_to_each_proprietary_map() {
        let source = include_bytes!(
            "../../../fixtures/signing-round-v1/testnet/base-ordinary-ironwood/members/000-signer.pczt"
        );
        let mut bytes = Updater::new(Pczt::parse(source).unwrap())
            .update_ironwood_with(|mut bundle| {
                bundle.update_action_with(0, |mut action| {
                    action.set_spend_proprietary("ext:a".into(), vec![1]);
                    action.set_output_proprietary("ext:a".into(), vec![2]);
                    action.set_output_proprietary("ext:b".into(), vec![3]);
                    Ok(())
                })
            })
            .unwrap()
            .finish()
            .serialize()
            .unwrap();
        preflight_spend(&bytes, MAX_PCZT_BYTES).unwrap();
        let offset = bytes.windows(5).position(|part| part == b"ext:b").unwrap();
        bytes[offset..offset + 5].copy_from_slice(b"ext:a");
        assert!(matches!(
            preflight_spend(&bytes, MAX_PCZT_BYTES),
            Err(Error::Preflight(_))
        ));
    }

    #[test]
    fn governance_raw_preflight_rejects_duplicates_before_upstream_map_collapse() {
        let key = crate::governance::context_key();
        let mut alternate = key.to_owned();
        let last = alternate.len() - 1;
        alternate.replace_range(last.., if key.ends_with('x') { "y" } else { "x" });
        for branch in [BranchId::Nu6, BranchId::Nu6_3] {
            let mut bytes = global_metadata(
                branch,
                &[(key, governance_value()), (&alternate, governance_value())],
            );
            let offset = bytes
                .windows(alternate.len())
                .position(|part| part == alternate.as_bytes())
                .unwrap();
            bytes[offset..offset + key.len()].copy_from_slice(key.as_bytes());
            let upstream = Pczt::parse(&bytes).unwrap();
            assert_eq!(
                upstream.global().proprietary().len(),
                1,
                "upstream already lost the duplicate identity"
            );
            assert!(inspect_purpose(&bytes, MAX_PCZT_BYTES).is_err());
        }
    }

    #[test]
    fn governance_raw_preflight_rejects_wrong_spend_and_output_maps() {
        let source = include_bytes!(
            "../../../fixtures/signing-round-v1/testnet/base-ordinary-ironwood/members/000-signer.pczt"
        );
        for output in [false, true] {
            let bytes = Updater::new(Pczt::parse(source).unwrap())
                .update_ironwood_with(|mut bundle| {
                    bundle.update_action_with(0, |mut action| {
                        if output {
                            action.set_output_proprietary(
                                crate::governance::context_key().into(),
                                governance_value(),
                            );
                        } else {
                            action.set_spend_proprietary(
                                crate::governance::context_key().into(),
                                governance_value(),
                            );
                        }
                        Ok(())
                    })
                })
                .unwrap()
                .finish()
                .serialize()
                .unwrap();
            assert!(Pczt::parse(&bytes).is_ok());
            assert!(inspect_purpose(&bytes, MAX_PCZT_BYTES).is_err());
        }
    }

    #[test]
    fn governance_raw_preflight_rejects_unknown_namespace_and_malformed_context() {
        let unknown = format!("{}unknown", vault_protocol::reserved_pczt_prefix());
        for (key, value) in [
            (unknown.as_str(), governance_value()),
            (crate::governance::context_key(), vec![0x87, 1]),
            (crate::governance::context_key(), vec![0; 1025]),
        ] {
            let bytes = global_metadata(BranchId::Nu6_3, &[(key, value)]);
            assert!(inspect_purpose(&bytes, MAX_PCZT_BYTES).is_err());
        }
    }

    #[test]
    fn governance_raw_preflight_preserves_bounded_unrelated_metadata() {
        let bytes = global_metadata(
            BranchId::Nu6_3,
            &[
                ("vendor:opaque", vec![0x9f; 1024]),
                (
                    "vendor:text",
                    crate::governance::context_key().as_bytes().to_vec(),
                ),
            ],
        );
        assert_eq!(
            inspect_purpose(&bytes, MAX_PCZT_BYTES).unwrap(),
            PcztPurpose::Payment
        );
        preflight_spend(&bytes, MAX_PCZT_BYTES).unwrap();
    }

    #[test]
    fn rejects_actions_length_above_allocation_ceiling_before_elements() {
        // `actions` is the first Orchard-v2 Bundle field. A postcard Vec
        // starts with its declared length, so this deliberately omits every
        // element: the field-aware wrapper must reject 65 from the length
        // prefix itself, before the Vec can reserve or read an action.
        let mut bytes = vec![u8::try_from(MAX_PREFLIGHT_ACTIONS + 1).expect("small limit")];
        bytes.resize(MAX_PREFLIGHT_ACTIONS + 2, 0);
        let mut deserializer = postcard::Deserializer::from_bytes(&bytes);
        let state = PreflightState::default();
        let error = Bundle::deserialize(Limited::new(&mut deserializer, &state))
            .expect_err("65 actions must exceed the allocation ceiling");
        assert_eq!(error, postcard::Error::SerdeDeCustom);
        assert!(state.exceeded.get());
    }

    #[test]
    fn sapling_spend_and_output_lengths_are_bounded_before_allocation() {
        for (prefix, count, exceeds) in [
            (vec![], 64, false),
            (vec![], 65, true),
            (vec![0], 64, false),
            (vec![0], 65, true),
        ] {
            // Sapling Bundle begins with spends then outputs. An empty first
            // vector permits testing the second length without any elements.
            let mut bytes = prefix;
            bytes.push(count);
            // postcard caps its sequence hint at remaining input bytes.
            // Supply that many inert bytes so the claimed length is visible.
            bytes.resize(bytes.len() + usize::from(count), 0);
            let mut deserializer = postcard::Deserializer::from_bytes(&bytes);
            let state = PreflightState::default();
            let error =
                <pczt::sapling::Bundle>::deserialize(Limited::new(&mut deserializer, &state))
                    .expect_err("elements are deliberately absent");
            assert_eq!(state.exceeded.get(), exceeds);
            if exceeds {
                assert_eq!(error, postcard::Error::SerdeDeCustom);
            }
        }
    }

    #[test]
    fn allows_actions_length_at_allocation_ceiling() {
        // With no encoded elements, the parse must fail as input exhaustion,
        // rather than as a collection-limit violation at the inclusive ceiling.
        let mut bytes = vec![u8::try_from(MAX_PREFLIGHT_ACTIONS).expect("small limit")];
        bytes.resize(MAX_PREFLIGHT_ACTIONS + 1, 0);
        let mut deserializer = postcard::Deserializer::from_bytes(&bytes);
        let state = PreflightState::default();
        let error = Bundle::deserialize(Limited::new(&mut deserializer, &state))
            .expect_err("elements are intentionally omitted");
        assert!(!error.to_string().contains("Vault collection limit"));
        assert!(!state.exceeded.get());
    }

    #[test]
    fn rejects_trailing_pczt_bytes() {
        let mut bytes = empty_v2_pczt();
        assert!(preflight_spend(&bytes, MAX_PCZT_BYTES).is_ok());

        bytes.push(0);
        assert!(matches!(
            preflight_spend(&bytes, MAX_PCZT_BYTES),
            Err(Error::Preflight(message)) if message == "trailing PCZT bytes"
        ));
    }

    #[test]
    fn allows_map_at_generic_collection_limit() {
        let expected = (0..MAX_COLLECTION_ITEMS)
            .map(|key| (u16::try_from(key).expect("small key"), 0u8))
            .collect::<BTreeMap<_, _>>();
        let bytes = postcard::to_allocvec(&expected).expect("serialize map");
        let mut deserializer = postcard::Deserializer::from_bytes(&bytes);
        let state = PreflightState::default();
        let actual = BTreeMap::<u16, u8>::deserialize(Limited::new(&mut deserializer, &state))
            .expect("the inclusive map limit must parse");
        assert_eq!(actual, expected);
        assert!(!state.exceeded.get());
    }

    #[test]
    fn rejects_map_above_generic_collection_limit() {
        let oversized = (0..=MAX_COLLECTION_ITEMS)
            .map(|key| (u16::try_from(key).expect("small key"), 0u8))
            .collect::<BTreeMap<_, _>>();
        let bytes = postcard::to_allocvec(&oversized).expect("serialize map");
        let mut deserializer = postcard::Deserializer::from_bytes(&bytes);
        let state = PreflightState::default();
        let error = BTreeMap::<u16, u8>::deserialize(Limited::new(&mut deserializer, &state))
            .expect_err("a map above the generic cap must be rejected");
        assert_eq!(error, postcard::Error::SerdeDeCustom);
        assert!(state.exceeded.get());
        assert!(matches!(
            map_preflight_error(error, state.exceeded.get()),
            Error::CollectionTooLarge
        ));
    }

    #[test]
    fn upstream_custom_deserialization_error_is_not_a_collection_limit() {
        let bytes = postcard::to_allocvec(&vec![1u8, 0]).expect("serialize malformed memo");
        let mut deserializer = postcard::Deserializer::from_bytes(&bytes);
        let state = PreflightState::default();
        let error =
            pczt::orchard::MemoPlaintext::deserialize(Limited::new(&mut deserializer, &state))
                .expect_err("a memo plaintext with a trailing zero is noncanonical");

        assert_eq!(error, postcard::Error::SerdeDeCustom);
        assert!(!state.exceeded.get());
        assert!(matches!(
            map_preflight_error(error, state.exceeded.get()),
            Error::Preflight(_)
        ));
    }

    #[test]
    fn rejects_declared_huge_collection_before_pczt_parse() {
        // Header for PCZT v2 plus a body whose first Vec-like length is an
        // attacker-controlled large varint. The concrete parse error may occur
        // earlier as the schema evolves; either outcome is bounded.
        let mut bytes = b"PCZT".to_vec();
        bytes.extend_from_slice(&2u32.to_le_bytes());
        bytes.extend_from_slice(&[0xff, 0xff, 0xff, 0xff, 0x0f]);
        assert!(preflight_spend(&bytes, MAX_PCZT_BYTES).is_err());
    }

    #[test]
    fn rejects_raw_size_before_deserialization() {
        let bytes = vec![0; MAX_PCZT_BYTES + 1];
        assert!(matches!(
            preflight_spend(&bytes, MAX_PCZT_BYTES),
            Err(Error::PcztTooLarge)
        ));
    }
}
