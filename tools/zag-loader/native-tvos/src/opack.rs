//! The OPACK subset carried in the pair-setup identity `Info` item.
//!
//! Encoding covers the dictionary of strings, data and booleans the host sends;
//! decoding also accepts integers, arrays and back-references, with depth, size
//! and item-count limits because the input comes from the network.

use plist::{Dictionary, Value};

use crate::Failure;

const MAX_DEPTH: usize = 8;
const MAX_ITEMS: usize = 256;

pub fn encode(dict: &Dictionary) -> Vec<u8> {
    let mut out = Vec::new();
    encode_value(&Value::Dictionary(dict.clone()), &mut out);
    out
}

fn encode_len(out: &mut Vec<u8>, inline_base: u8, sized_base: u8, len: usize) {
    if len <= 0x20 {
        out.push(inline_base + len as u8);
    } else if len <= 0xff {
        out.extend_from_slice(&[sized_base, len as u8]);
    } else {
        out.push(sized_base + 1);
        out.extend_from_slice(&(len as u16).to_le_bytes());
    }
}

fn encode_value(value: &Value, out: &mut Vec<u8>) {
    match value {
        Value::Boolean(true) => out.push(0x01),
        Value::Boolean(false) => out.push(0x02),
        Value::String(s) => {
            encode_len(out, 0x40, 0x61, s.len());
            out.extend_from_slice(s.as_bytes());
        }
        Value::Data(d) => {
            encode_len(out, 0x70, 0x91, d.len());
            out.extend_from_slice(d);
        }
        Value::Dictionary(d) => {
            let open = d.len() >= 15;
            out.push(if open { 0xef } else { 0xe0 + d.len() as u8 });
            for (key, value) in d {
                encode_value(&Value::String(key.clone()), out);
                encode_value(value, out);
            }
            if open {
                out.push(0x03);
            }
        }
        // Not used by the host identity.
        _ => out.push(0x04),
    }
}

pub fn decode_dictionary(bytes: &[u8]) -> Result<Dictionary, Failure> {
    let mut reader = Reader { bytes, offset: 0, objects: Vec::new(), items: 0 };
    let value = reader.value(0)?;
    if reader.offset != bytes.len() {
        return Err(Failure::malformed("trailing bytes after device identity"));
    }
    value.into_dictionary().ok_or_else(|| Failure::malformed("device identity is not a dictionary"))
}

struct Reader<'a> {
    bytes: &'a [u8],
    offset: usize,
    objects: Vec<Value>,
    items: usize,
}

impl Reader<'_> {
    fn take(&mut self, len: usize) -> Result<&[u8], Failure> {
        let end = self.offset.checked_add(len).filter(|end| *end <= self.bytes.len());
        let end = end.ok_or_else(|| Failure::malformed("truncated device identity"))?;
        let slice = &self.bytes[self.offset..end];
        self.offset = end;
        Ok(slice)
    }

    fn uint(&mut self, width: usize) -> Result<u64, Failure> {
        let mut buf = [0u8; 8];
        buf[..width].copy_from_slice(self.take(width)?);
        Ok(u64::from_le_bytes(buf))
    }

    fn sized(&mut self, tag: u8, inline_base: u8, sized_base: u8) -> Result<usize, Failure> {
        let len = if tag < sized_base {
            (tag - inline_base) as u64
        } else {
            self.uint(1 << (tag - sized_base))?
        };
        usize::try_from(len)
            .ok()
            .filter(|len| *len <= self.bytes.len())
            .ok_or_else(|| Failure::malformed("device identity length is out of range"))
    }

    fn remember(&mut self, value: Value) -> Value {
        if !self.objects.contains(&value) {
            self.objects.push(value.clone());
        }
        value
    }

    fn value(&mut self, depth: usize) -> Result<Value, Failure> {
        self.items += 1;
        if depth > MAX_DEPTH || self.items > MAX_ITEMS {
            return Err(Failure::malformed("device identity is too deeply nested or too large"));
        }
        let tag = self.take(1)?[0];
        Ok(match tag {
            0x01 => Value::Boolean(true),
            0x02 => Value::Boolean(false),
            0x08..=0x2f => Value::Integer(((tag - 8) as u64).into()),
            0x30..=0x33 => {
                let n = self.uint(1 << (tag - 0x30))?;
                self.remember(Value::Integer(n.into()))
            }
            0x40..=0x64 => {
                let len = self.sized(tag, 0x40, 0x61)?;
                let text = std::str::from_utf8(self.take(len)?)
                    .map_err(|_| Failure::malformed("device identity holds invalid UTF-8"))?
                    .to_owned();
                self.remember(Value::String(text))
            }
            0x70..=0x94 => {
                let len = self.sized(tag, 0x70, 0x91)?;
                let data = self.take(len)?.to_vec();
                self.remember(Value::Data(data))
            }
            0xa0..=0xc0 => self.lookup((tag - 0xa0) as u64)?,
            0xc1..=0xc4 => {
                let index = self.uint(1 << (tag - 0xc1))?;
                self.lookup(index)?
            }
            0xd0..=0xdf => {
                let mut items = Vec::new();
                self.collection(tag - 0xd0, depth, |reader, depth| {
                    items.push(reader.value(depth)?);
                    Ok(())
                })?;
                Value::Array(items)
            }
            0xe0..=0xef => {
                let mut dict = Dictionary::new();
                self.collection(tag - 0xe0, depth, |reader, depth| {
                    let key = reader
                        .value(depth)?
                        .into_string()
                        .ok_or_else(|| Failure::malformed("device identity key is not a string"))?;
                    let value = reader.value(depth)?;
                    dict.insert(key, value);
                    Ok(())
                })?;
                Value::Dictionary(dict)
            }
            _ => return Err(Failure::malformed(format!("unsupported device identity tag 0x{tag:02x}"))),
        })
    }

    fn lookup(&self, index: u64) -> Result<Value, Failure> {
        usize::try_from(index)
            .ok()
            .and_then(|index| self.objects.get(index).cloned())
            .ok_or_else(|| Failure::malformed("device identity back-reference is out of range"))
    }

    /// Counts 0..14 are explicit; 15 means "until the 0x03 terminator".
    fn collection(
        &mut self,
        count: u8,
        depth: usize,
        mut item: impl FnMut(&mut Self, usize) -> Result<(), Failure>,
    ) -> Result<(), Failure> {
        if count < 15 {
            for _ in 0..count {
                item(self, depth + 1)?;
            }
            return Ok(());
        }
        loop {
            match self.bytes.get(self.offset) {
                Some(0x03) => {
                    self.offset += 1;
                    return Ok(());
                }
                Some(_) => item(self, depth + 1)?,
                None => return Err(Failure::malformed("unterminated device identity collection")),
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn host_identity_round_trips() {
        let mut dict = Dictionary::new();
        dict.insert("accountID".into(), Value::String("A".repeat(36)));
        dict.insert("altIRK".into(), Value::Data(vec![9; 16]));
        dict.insert("name".into(), Value::String("Zag Loader".into()));
        assert_eq!(decode_dictionary(&encode(&dict)).unwrap(), dict);
    }

    #[test]
    fn back_references_resolve() {
        // {"model": "AppleTV", "name": <ref 1>}
        let bytes = [&[0xe2, 0x45][..], b"model", &[0x47], b"AppleTV", &[0x44], b"name", &[0xa1]].concat();
        let dict = decode_dictionary(&bytes).unwrap();
        assert_eq!(dict.get("name").and_then(Value::as_string), Some("AppleTV"));
    }

    #[test]
    fn hostile_input_is_rejected() {
        assert!(decode_dictionary(&[0xe1, 0x45]).is_err());
        assert!(decode_dictionary(&[0xe1, 0x41, b'a', 0xc4, 0xff, 0xff, 0xff, 0xff, 0, 0, 0, 0]).is_err());
        assert!(decode_dictionary(&[0x61, 0xff]).is_err());
        assert!(decode_dictionary(&vec![0xd1; 64]).is_err());
        assert!(decode_dictionary(&[0xef, 0x41, b'a', 0x01]).is_err());
        assert!(decode_dictionary(&[0x41, b'a']).is_err());
    }
}
