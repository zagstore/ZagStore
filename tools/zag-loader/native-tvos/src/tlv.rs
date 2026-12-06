//! TLV8 as used by HomeKit-style pair-setup and pair-verify.
//!
//! Values longer than 255 bytes are split into consecutive items of the same
//! type; `decode` joins any such run again (peers differ in where they split),
//! so callers always see one entry per run.

use crate::Failure;

pub const METHOD: u8 = 0x00;
pub const IDENTIFIER: u8 = 0x01;
pub const SALT: u8 = 0x02;
pub const PUBLIC_KEY: u8 = 0x03;
pub const PROOF: u8 = 0x04;
pub const ENCRYPTED_DATA: u8 = 0x05;
pub const STATE: u8 = 0x06;
pub const ERROR: u8 = 0x07;
pub const RETRY_DELAY: u8 = 0x08;
pub const SIGNATURE: u8 = 0x0a;
pub const INFO: u8 = 0x11;

/// Largest pairing TLV payload accepted from a device.
pub const MAX_TLV_BYTES: usize = 16 * 1024;

pub fn encode(items: &[(u8, &[u8])]) -> Vec<u8> {
    let mut out = Vec::new();
    for (kind, value) in items {
        if value.is_empty() {
            out.extend_from_slice(&[*kind, 0]);
            continue;
        }
        for chunk in value.chunks(255) {
            out.push(*kind);
            out.push(chunk.len() as u8);
            out.extend_from_slice(chunk);
        }
    }
    out
}

pub fn decode(bytes: &[u8]) -> Result<Vec<(u8, Vec<u8>)>, Failure> {
    if bytes.len() > MAX_TLV_BYTES {
        return Err(Failure::malformed("pairing TLV exceeds the size limit"));
    }
    let mut items: Vec<(u8, Vec<u8>)> = Vec::new();
    let mut offset = 0;
    while offset < bytes.len() {
        if offset + 2 > bytes.len() {
            return Err(Failure::malformed("truncated pairing TLV header"));
        }
        let kind = bytes[offset];
        let len = bytes[offset + 1] as usize;
        offset += 2;
        let value = bytes
            .get(offset..offset + len)
            .ok_or_else(|| Failure::malformed("truncated pairing TLV value"))?;
        offset += len;
        match items.last_mut() {
            Some((last, data)) if *last == kind => data.extend_from_slice(value),
            _ => items.push((kind, value.to_vec())),
        }
    }
    Ok(items)
}

pub fn find(items: &[(u8, Vec<u8>)], kind: u8) -> Option<&[u8]> {
    items.iter().find(|(k, _)| *k == kind).map(|(_, v)| v.as_slice())
}

pub fn require<'a>(items: &'a [(u8, Vec<u8>)], kind: u8, what: &str) -> Result<&'a [u8], Failure> {
    find(items, kind).ok_or_else(|| Failure::malformed(format!("pairing response is missing {what}")))
}

/// A device error item, split into the expected authentication refusal
/// (wrong PIN, unknown pairing) and everything that is not.
#[derive(Debug, PartialEq, Eq)]
pub enum Refusal {
    Authentication,
    Other(Failure),
}

pub fn refusal(items: &[(u8, Vec<u8>)]) -> Option<Refusal> {
    let code = find(items, ERROR)?.first().copied().unwrap_or(0);
    Some(match code {
        2 => Refusal::Authentication,
        3 => {
            let delay = find(items, RETRY_DELAY).filter(|d| !d.is_empty() && d.len() <= 8).map(|d| {
                let mut b = [0u8; 8];
                b[..d.len()].copy_from_slice(d);
                u64::from_le_bytes(b)
            });
            let wait = delay.map(|s| format!(" {s} seconds")).unwrap_or_default();
            Refusal::Other(Failure::new("device_backoff", format!("the Apple TV asks to wait{wait} before pairing again")))
        }
        5 => Refusal::Other(Failure::new("device_max_tries", "the Apple TV stopped pairing after too many attempts; restart pairing on the Apple TV")),
        6 => Refusal::Other(Failure::new("device_unavailable", "the Apple TV is not accepting pairing right now")),
        7 => Refusal::Other(Failure::new("device_busy", "the Apple TV is busy with another pairing")),
        code => Refusal::Other(Failure::new("device_error", format!("the Apple TV returned unexpected pairing error {code}"))),
    })
}

/// Fails on a device error item, and on a state other than `expected`.
pub fn expect_state(items: &[(u8, Vec<u8>)], expected: u8) -> Result<(), Failure> {
    match refusal(items) {
        Some(Refusal::Authentication) => {
            return Err(Failure::new("pairing_rejected", "the Apple TV rejected the pairing credentials"))
        }
        Some(Refusal::Other(failure)) => return Err(failure),
        None => {}
    }
    match find(items, STATE).and_then(|s| s.first().copied()) {
        Some(state) if state == expected => Ok(()),
        Some(state) => Err(Failure::malformed(format!("expected pairing state {expected}, got {state}"))),
        None => Err(Failure::malformed("pairing response has no state")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn long_values_round_trip_through_fragments() {
        let key = vec![7u8; 384];
        let encoded = encode(&[(STATE, &[3]), (PUBLIC_KEY, &key), (PROOF, &[1; 64])]);
        let items = decode(&encoded).unwrap();
        assert_eq!(items.len(), 3);
        assert_eq!(find(&items, PUBLIC_KEY).unwrap(), key.as_slice());
        // A peer that splits at 254 bytes is joined the same way.
        let odd = [&[PUBLIC_KEY, 254][..], &key[..254], &[PUBLIC_KEY, 130], &key[254..]].concat();
        assert_eq!(find(&decode(&odd).unwrap(), PUBLIC_KEY).unwrap(), key.as_slice());
    }

    #[test]
    fn truncated_and_oversized_input_is_rejected() {
        assert!(decode(&[STATE]).is_err());
        assert!(decode(&[STATE, 4, 1]).is_err());
        assert!(decode(&vec![0u8; MAX_TLV_BYTES + 1]).is_err());
    }

    #[test]
    fn refusals_are_distinguished() {
        let code = |c: u8, extra: &[(u8, &[u8])]| {
            let mut items = vec![(STATE, &[4u8][..]), (ERROR, std::slice::from_ref(&c))];
            items.extend_from_slice(extra);
            refusal(&decode(&encode(&items)).unwrap()).unwrap()
        };
        assert_eq!(code(2, &[]), Refusal::Authentication);
        let Refusal::Other(backoff) = code(3, &[(RETRY_DELAY, &[30])]) else { panic!() };
        assert_eq!(backoff.code, "device_backoff");
        assert!(backoff.message.contains("30 seconds"));
        for (c, expected) in [(5, "device_max_tries"), (6, "device_unavailable"), (7, "device_busy"), (1, "device_error"), (9, "device_error")] {
            let Refusal::Other(f) = code(c, &[]) else { panic!() };
            assert_eq!(f.code, expected);
        }
        assert!(refusal(&decode(&encode(&[(STATE, &[4])])).unwrap()).is_none());
    }

    #[test]
    fn error_items_win_over_state() {
        let items = decode(&encode(&[(STATE, &[4]), (ERROR, &[2])])).unwrap();
        assert_eq!(expect_state(&items, 4).unwrap_err().code, "pairing_rejected");
        let items = decode(&encode(&[(STATE, &[2])])).unwrap();
        assert_eq!(expect_state(&items, 4).unwrap_err().code, "malformed_response");
    }
}
