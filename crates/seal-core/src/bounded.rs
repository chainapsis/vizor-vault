//! Allocation-bounded structural pass before the upstream PCZT parser.
//!
//! `postcard` encodes collection lengths before elements. A short malicious
//! input can therefore claim a very large `Vec` length. This wrapper checks
//! every sequence/map hint before the derived PCZT deserializer allocates.

use std::cell::Cell;

use serde::de::{
    self, Deserialize, DeserializeSeed, Deserializer, EnumAccess, MapAccess, SeqAccess,
    VariantAccess, Visitor,
};

use crate::Error;

const HEADER_LEN: usize = 8;
const MAX_COLLECTION_ITEMS: usize = 1024;
// Allocation ceiling only. Each validator applies its own lower semantic action policy.
const MAX_PREFLIGHT_ACTIONS: usize = 64;

pub(crate) fn preflight(bytes: &[u8], max_bytes: usize) -> Result<(), Error> {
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
    let limit_exceeded = Cell::new(false);
    let limited = Limited::new(&mut deserializer, &limit_exceeded);
    match version {
        1 => pczt::v1::Pczt::deserialize(limited)
            .map(|_| ())
            .map_err(|error| map_preflight_error(error, limit_exceeded.get()))?,
        2 => pczt::v2::Pczt::deserialize(limited)
            .map(|_| ())
            .map_err(|error| map_preflight_error(error, limit_exceeded.get()))?,
        _ => return Err(Error::UnsupportedPcztEncoding),
    }
    let remaining = deserializer
        .finalize()
        .map_err(|e| Error::Preflight(e.to_string()))?;
    if !remaining.is_empty() {
        return Err(Error::Preflight("trailing PCZT bytes".to_owned()));
    }
    Ok(())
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
    limit_exceeded: &'limit Cell<bool>,
}

impl<'limit, D> Limited<'limit, D> {
    fn new(inner: D, limit_exceeded: &'limit Cell<bool>) -> Self {
        Self {
            inner,
            sequence_limit: MAX_COLLECTION_ITEMS,
            limit_exceeded,
        }
    }

    fn with_sequence_limit(
        inner: D,
        sequence_limit: usize,
        limit_exceeded: &'limit Cell<bool>,
    ) -> Self {
        Self {
            inner,
            sequence_limit,
            limit_exceeded,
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
                self.inner.$name(LimitedVisitor::new(visitor, self.limit_exceeded))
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
                self.limit_exceeded,
            ))
    }

    fn deserialize_map<V>(self, visitor: V) -> Result<V::Value, Self::Error>
    where
        V: Visitor<'de>,
    {
        self.inner
            .deserialize_map(LimitedVisitor::new(visitor, self.limit_exceeded))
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
            .deserialize_unit_struct(name, LimitedVisitor::new(visitor, self.limit_exceeded))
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
            .deserialize_newtype_struct(name, LimitedVisitor::new(visitor, self.limit_exceeded))
    }

    fn deserialize_tuple<V>(self, len: usize, visitor: V) -> Result<V::Value, Self::Error>
    where
        V: Visitor<'de>,
    {
        check_len::<D::Error>(len, self.limit_exceeded)?;
        self.inner
            .deserialize_tuple(len, LimitedVisitor::new(visitor, self.limit_exceeded))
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
        check_len::<D::Error>(len, self.limit_exceeded)?;
        self.inner.deserialize_tuple_struct(
            name,
            len,
            LimitedVisitor::new(visitor, self.limit_exceeded),
        )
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
        check_len::<D::Error>(fields.len(), self.limit_exceeded)?;
        let action_field = is_orchard_bundle(name, fields).then_some(0);
        self.inner.deserialize_struct(
            name,
            fields,
            LimitedVisitor::with_struct_fields(visitor, fields, action_field, self.limit_exceeded),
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
        check_len::<D::Error>(variants.len(), self.limit_exceeded)?;
        self.inner.deserialize_enum(
            name,
            variants,
            LimitedVisitor::new(visitor, self.limit_exceeded),
        )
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
    limit_exceeded: &'limit Cell<bool>,
}

impl<'limit, V> LimitedVisitor<'limit, V> {
    fn new(inner: V, limit_exceeded: &'limit Cell<bool>) -> Self {
        Self {
            inner,
            sequence_limit: MAX_COLLECTION_ITEMS,
            struct_fields: None,
            action_field: None,
            limit_exceeded,
        }
    }

    fn with_sequence_limit(
        inner: V,
        sequence_limit: usize,
        limit_exceeded: &'limit Cell<bool>,
    ) -> Self {
        Self {
            inner,
            sequence_limit,
            struct_fields: None,
            action_field: None,
            limit_exceeded,
        }
    }

    fn with_struct_fields(
        inner: V,
        fields: &'static [&'static str],
        action_field: Option<usize>,
        limit_exceeded: &'limit Cell<bool>,
    ) -> Self {
        Self {
            inner,
            sequence_limit: MAX_COLLECTION_ITEMS,
            struct_fields: Some(fields),
            action_field,
            limit_exceeded,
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
        check_len::<E>(value.len(), self.limit_exceeded)?;
        self.inner.visit_str(value)
    }

    fn visit_borrowed_str<E>(self, value: &'de str) -> Result<Self::Value, E>
    where
        E: de::Error,
    {
        check_len::<E>(value.len(), self.limit_exceeded)?;
        self.inner.visit_borrowed_str(value)
    }

    fn visit_string<E>(self, value: String) -> Result<Self::Value, E>
    where
        E: de::Error,
    {
        check_len::<E>(value.len(), self.limit_exceeded)?;
        self.inner.visit_string(value)
    }

    fn visit_bytes<E>(self, value: &[u8]) -> Result<Self::Value, E>
    where
        E: de::Error,
    {
        check_len::<E>(value.len(), self.limit_exceeded)?;
        self.inner.visit_bytes(value)
    }

    fn visit_borrowed_bytes<E>(self, value: &'de [u8]) -> Result<Self::Value, E>
    where
        E: de::Error,
    {
        check_len::<E>(value.len(), self.limit_exceeded)?;
        self.inner.visit_borrowed_bytes(value)
    }

    fn visit_byte_buf<E>(self, value: Vec<u8>) -> Result<Self::Value, E>
    where
        E: de::Error,
    {
        check_len::<E>(value.len(), self.limit_exceeded)?;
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
            .visit_some(Limited::new(deserializer, self.limit_exceeded))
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
            .visit_newtype_struct(Limited::new(deserializer, self.limit_exceeded))
    }

    fn visit_seq<A>(self, seq: A) -> Result<Self::Value, A::Error>
    where
        A: SeqAccess<'de>,
    {
        let has_size_hint = if let Some(len) = seq.size_hint() {
            check_limit::<A::Error>(len, self.sequence_limit, self.limit_exceeded)?;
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
            limit_exceeded: self.limit_exceeded,
        })
    }

    fn visit_map<A>(self, map: A) -> Result<Self::Value, A::Error>
    where
        A: MapAccess<'de>,
    {
        if let Some(len) = map.size_hint() {
            check_len::<A::Error>(len, self.limit_exceeded)?;
        }
        self.inner.visit_map(LimitedMap {
            inner: map,
            seen: 0,
            limit_exceeded: self.limit_exceeded,
        })
    }

    fn visit_enum<A>(self, data: A) -> Result<Self::Value, A::Error>
    where
        A: EnumAccess<'de>,
    {
        self.inner.visit_enum(LimitedEnum {
            inner: data,
            limit_exceeded: self.limit_exceeded,
        })
    }
}

struct LimitedSeed<'limit, S> {
    inner: S,
    sequence_limit: usize,
    limit_exceeded: &'limit Cell<bool>,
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
            self.limit_exceeded,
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
    limit_exceeded: &'limit Cell<bool>,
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
            check_limit::<A::Error>(self.seen.saturating_add(1), self.limit, self.limit_exceeded)?;
        }
        let sequence_limit = if self.action_field == Some(self.seen) {
            MAX_PREFLIGHT_ACTIONS
        } else {
            MAX_COLLECTION_ITEMS
        };
        let value = self.inner.next_element_seed(LimitedSeed {
            inner: seed,
            sequence_limit,
            limit_exceeded: self.limit_exceeded,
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
    limit_exceeded: &'limit Cell<bool>,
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
            limit_exceeded: self.limit_exceeded,
        })?;
        if key.is_some() {
            self.seen += 1;
            check_len::<A::Error>(self.seen, self.limit_exceeded)?;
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
            limit_exceeded: self.limit_exceeded,
        })
    }

    fn size_hint(&self) -> Option<usize> {
        self.inner.size_hint()
    }
}

struct LimitedEnum<'limit, A> {
    inner: A,
    limit_exceeded: &'limit Cell<bool>,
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
            limit_exceeded: self.limit_exceeded,
        })?;
        Ok((
            value,
            LimitedVariant {
                inner: variant,
                limit_exceeded: self.limit_exceeded,
            },
        ))
    }
}

struct LimitedVariant<'limit, A> {
    inner: A,
    limit_exceeded: &'limit Cell<bool>,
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
            limit_exceeded: self.limit_exceeded,
        })
    }

    fn tuple_variant<V>(self, len: usize, visitor: V) -> Result<V::Value, Self::Error>
    where
        V: Visitor<'de>,
    {
        check_len::<A::Error>(len, self.limit_exceeded)?;
        self.inner
            .tuple_variant(len, LimitedVisitor::new(visitor, self.limit_exceeded))
    }

    fn struct_variant<V>(
        self,
        fields: &'static [&'static str],
        visitor: V,
    ) -> Result<V::Value, Self::Error>
    where
        V: Visitor<'de>,
    {
        check_len::<A::Error>(fields.len(), self.limit_exceeded)?;
        self.inner
            .struct_variant(fields, LimitedVisitor::new(visitor, self.limit_exceeded))
    }
}

fn check_len<E: de::Error>(len: usize, limit_exceeded: &Cell<bool>) -> Result<(), E> {
    check_limit::<E>(len, MAX_COLLECTION_ITEMS, limit_exceeded)
}

fn check_limit<E: de::Error>(
    len: usize,
    limit: usize,
    limit_exceeded: &Cell<bool>,
) -> Result<(), E> {
    if len > limit {
        limit_exceeded.set(true);
        Err(E::custom("Seal collection limit exceeded"))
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
    use pczt::roles::creator::Creator;
    use std::collections::BTreeMap;
    use zcash_protocol::consensus::BranchId;

    #[allow(dead_code)]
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

    #[allow(dead_code)]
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

    #[test]
    fn rejects_actions_length_above_allocation_ceiling_before_elements() {
        // `actions` is the first Orchard-v2 Bundle field. A postcard Vec
        // starts with its declared length, so this deliberately omits every
        // element: the field-aware wrapper must reject 65 from the length
        // prefix itself, before the Vec can reserve or read an action.
        let mut bytes = vec![u8::try_from(MAX_PREFLIGHT_ACTIONS + 1).expect("small limit")];
        bytes.resize(MAX_PREFLIGHT_ACTIONS + 2, 0);
        let mut deserializer = postcard::Deserializer::from_bytes(&bytes);
        let limit_exceeded = Cell::new(false);
        let error = Bundle::deserialize(Limited::new(&mut deserializer, &limit_exceeded))
            .expect_err("65 actions must exceed the allocation ceiling");
        assert_eq!(error, postcard::Error::SerdeDeCustom);
        assert!(limit_exceeded.get());
    }

    #[test]
    fn allows_actions_length_at_allocation_ceiling() {
        // With no encoded elements, the parse must fail as input exhaustion,
        // rather than as a collection-limit violation at the inclusive ceiling.
        let mut bytes = vec![u8::try_from(MAX_PREFLIGHT_ACTIONS).expect("small limit")];
        bytes.resize(MAX_PREFLIGHT_ACTIONS + 1, 0);
        let mut deserializer = postcard::Deserializer::from_bytes(&bytes);
        let limit_exceeded = Cell::new(false);
        let error = Bundle::deserialize(Limited::new(&mut deserializer, &limit_exceeded))
            .expect_err("elements are intentionally omitted");
        assert!(!error.to_string().contains("Seal collection limit"));
        assert!(!limit_exceeded.get());
    }

    #[test]
    fn rejects_trailing_pczt_bytes() {
        let mut bytes = empty_v2_pczt();
        assert!(preflight(&bytes, MAX_PCZT_BYTES).is_ok());

        bytes.push(0);
        assert!(matches!(
            preflight(&bytes, MAX_PCZT_BYTES),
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
        let limit_exceeded = Cell::new(false);
        let actual =
            BTreeMap::<u16, u8>::deserialize(Limited::new(&mut deserializer, &limit_exceeded))
                .expect("the inclusive map limit must parse");
        assert_eq!(actual, expected);
        assert!(!limit_exceeded.get());
    }

    #[test]
    fn rejects_map_above_generic_collection_limit() {
        let oversized = (0..=MAX_COLLECTION_ITEMS)
            .map(|key| (u16::try_from(key).expect("small key"), 0u8))
            .collect::<BTreeMap<_, _>>();
        let bytes = postcard::to_allocvec(&oversized).expect("serialize map");
        let mut deserializer = postcard::Deserializer::from_bytes(&bytes);
        let limit_exceeded = Cell::new(false);
        let error =
            BTreeMap::<u16, u8>::deserialize(Limited::new(&mut deserializer, &limit_exceeded))
                .expect_err("a map above the generic cap must be rejected");
        assert_eq!(error, postcard::Error::SerdeDeCustom);
        assert!(limit_exceeded.get());
        assert!(matches!(
            map_preflight_error(error, limit_exceeded.get()),
            Error::CollectionTooLarge
        ));
    }

    #[test]
    fn upstream_custom_deserialization_error_is_not_a_collection_limit() {
        let bytes = postcard::to_allocvec(&vec![1u8, 0]).expect("serialize malformed memo");
        let mut deserializer = postcard::Deserializer::from_bytes(&bytes);
        let limit_exceeded = Cell::new(false);
        let error = pczt::orchard::MemoPlaintext::deserialize(Limited::new(
            &mut deserializer,
            &limit_exceeded,
        ))
        .expect_err("a memo plaintext with a trailing zero is noncanonical");

        assert_eq!(error, postcard::Error::SerdeDeCustom);
        assert!(!limit_exceeded.get());
        assert!(matches!(
            map_preflight_error(error, limit_exceeded.get()),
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
        assert!(preflight(&bytes, MAX_PCZT_BYTES).is_err());
    }

    #[test]
    fn rejects_raw_size_before_deserialization() {
        let bytes = vec![0; MAX_PCZT_BYTES + 1];
        assert!(matches!(
            preflight(&bytes, MAX_PCZT_BYTES),
            Err(Error::PcztTooLarge)
        ));
    }
}
