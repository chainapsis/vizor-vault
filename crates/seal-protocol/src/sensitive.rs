use minicbor::encode::Write;
use zeroize::{Zeroize, Zeroizing};

/// Counts canonical CBOR bytes without retaining the encoded value.
#[derive(Default)]
pub(crate) struct CountingWriter {
    len: usize,
}

impl CountingWriter {
    pub(crate) fn len(&self) -> usize {
        self.len
    }
}

impl Write for CountingWriter {
    type Error = ();

    fn write_all(&mut self, bytes: &[u8]) -> Result<(), Self::Error> {
        self.len = self.len.checked_add(bytes.len()).ok_or(())?;
        Ok(())
    }
}

/// A fixed-capacity CBOR writer whose owned bytes are erased on every exit path.
///
/// Callers measure the canonical encoding first. Rejecting writes beyond that
/// measurement prevents reallocations from leaving superseded private copies.
pub(crate) struct SensitiveWriter {
    bytes: Option<Zeroizing<Vec<u8>>>,
    limit: usize,
}

impl SensitiveWriter {
    pub(crate) fn with_capacity(limit: usize) -> Self {
        Self {
            bytes: Some(Zeroizing::new(Vec::with_capacity(limit))),
            limit,
        }
    }

    pub(crate) fn finish(mut self) -> Result<Zeroizing<Vec<u8>>, ()> {
        let bytes = self.bytes.take().ok_or(())?;
        if bytes.len() != self.limit {
            return Err(());
        }
        Ok(bytes)
    }
}

impl Write for SensitiveWriter {
    type Error = ();

    fn write_all(&mut self, incoming: &[u8]) -> Result<(), Self::Error> {
        let bytes = self.bytes.as_mut().ok_or(())?;
        let next = bytes.len().checked_add(incoming.len()).ok_or(())?;
        if next > self.limit || next > bytes.capacity() {
            return Err(());
        }
        bytes.extend_from_slice(incoming);
        Ok(())
    }
}

impl Drop for SensitiveWriter {
    fn drop(&mut self) {
        if let Some(bytes) = &mut self.bytes {
            bytes.zeroize();
        }
    }
}

/// Builds a final private-data string without reallocating it. The string is
/// erased on errors and deliberately released only when it becomes a QR frame.
pub(crate) struct SensitiveString {
    value: Option<String>,
    limit: usize,
}

impl SensitiveString {
    pub(crate) fn with_capacity(limit: usize) -> Self {
        Self {
            value: Some(String::with_capacity(limit)),
            limit,
        }
    }

    pub(crate) fn push_ascii(&mut self, bytes: &[u8]) -> Result<(), ()> {
        if !bytes.is_ascii() {
            return Err(());
        }
        let value = self.value.as_mut().ok_or(())?;
        let next = value.len().checked_add(bytes.len()).ok_or(())?;
        if next > self.limit || next > value.capacity() {
            return Err(());
        }
        // The ASCII check above makes this conversion infallible.
        value.push_str(std::str::from_utf8(bytes).map_err(|_| ())?);
        Ok(())
    }

    pub(crate) fn finish(mut self) -> Result<String, ()> {
        if self.value.as_ref().ok_or(())?.len() != self.limit {
            return Err(());
        }
        self.value.take().ok_or(())
    }
}

impl Drop for SensitiveString {
    fn drop(&mut self) {
        if let Some(value) = &mut self.value {
            value.zeroize();
        }
    }
}

impl std::fmt::Write for SensitiveString {
    fn write_str(&mut self, value: &str) -> std::fmt::Result {
        self.push_ascii(value.as_bytes())
            .map_err(|_| std::fmt::Error)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sensitive_writer_never_grows_past_its_measured_capacity() {
        let mut writer = SensitiveWriter::with_capacity(3);
        writer.write_all(&[1, 2, 3]).unwrap();
        assert!(writer.write_all(&[4]).is_err());
        assert_eq!(writer.finish().unwrap().as_slice(), &[1, 2, 3]);
    }

    #[test]
    fn sensitive_string_never_grows_past_its_measured_capacity() {
        let mut value = SensitiveString::with_capacity(3);
        value.push_ascii(b"abc").unwrap();
        assert!(value.push_ascii(b"d").is_err());
        assert_eq!(value.finish().unwrap(), "abc");
    }

    #[test]
    fn sensitive_string_keeps_short_values_guarded_on_finish_error() {
        let mut value = SensitiveString::with_capacity(4);
        value.push_ascii(b"abc").unwrap();
        assert!(value.finish().is_err());
    }
}
