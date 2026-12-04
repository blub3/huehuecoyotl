//! Encrypted ZIP entries (issue #215): traditional PKWARE encryption ("ZipCrypto", APPNOTE
//! 6.1) and WinZip AES (AE-1 and AE-2: AES-128, -192 or -256 in counter mode, keys from
//! PBKDF2-HMAC-SHA1 with 1000 rounds, an HMAC-SHA1 code over the encrypted data).
//!
//! - ZipCrypto has a one-byte password check in the 12-byte header before the data, and its
//!   key stream depends on every byte before: entries are decrypted from their start only.
//! - WinZip AES has a two-byte password check after the salt. Counter mode allows reading at
//!   any offset, so stored AES entries seek as fast as plain ones. The authentication code is
//!   checked when a compressed entry is decompressed through to its end; stored entries are
//!   read where asked and not checked as a whole.
//! - Passwords are taken as UTF-8 bytes, as 7-Zip and Info-ZIP on Linux write them.

use aes::cipher::{BlockCipherEncrypt, KeyInit};
use hmac::{Hmac, Mac};
use sha1::Sha1;

use super::parts::{Parts, damaged};
use super::rar::wrong_password;
use crate::Result;

/// How an entry is encrypted, from its directory record.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Crypt {
    /// The last header byte must be `check` (the CRC's high byte), or `alt` (the time's high
    /// byte) for entries with a data descriptor.
    Zip { check: u8, alt: Option<u8> },
    /// WinZip AES: strength 1, 2 or 3 for 128, 192 or 256 bits.
    Aes { strength: u8 },
}

// ---------------------------------------------------------------- ZipCrypto

const fn crc_table() -> [u32; 256] {
    let mut t = [0u32; 256];
    let mut i = 0;
    while i < 256 {
        let mut c = i as u32;
        let mut k = 0;
        while k < 8 {
            c = if c & 1 != 0 {
                0xEDB8_8320 ^ (c >> 1)
            } else {
                c >> 1
            };
            k += 1;
        }
        t[i] = c;
        i += 1;
    }
    t
}

static CRC: [u32; 256] = crc_table();

fn crc_byte(c: u32, b: u8) -> u32 {
    CRC[((c ^ u32::from(b)) & 0xff) as usize] ^ (c >> 8)
}

/// The three keys of ZipCrypto.
#[derive(Clone, Copy)]
pub(crate) struct ZipKeys([u32; 3]);

impl ZipKeys {
    pub(crate) fn new(password: &[u8]) -> Self {
        let mut k = Self([0x1234_5678, 0x2345_6789, 0x3456_7890]);
        for &b in password {
            k.update(b);
        }
        k
    }

    fn update(&mut self, b: u8) {
        let k = &mut self.0;
        k[0] = crc_byte(k[0], b);
        k[1] = k[1]
            .wrapping_add(k[0] & 0xff)
            .wrapping_mul(134_775_813)
            .wrapping_add(1);
        k[2] = crc_byte(k[2], (k[1] >> 24) as u8);
    }

    fn stream_byte(&self) -> u8 {
        let t = (self.0[2] | 2) & 0xffff;
        ((t * (t ^ 1)) >> 8) as u8
    }

    pub(crate) fn decrypt(&mut self, buf: &mut [u8]) {
        for b in buf {
            let p = *b ^ self.stream_byte();
            self.update(p);
            *b = p;
        }
    }

    /// For tests that write encrypted archives.
    #[cfg(test)]
    pub(crate) fn encrypt(&mut self, buf: &mut [u8]) {
        for b in buf {
            let c = *b ^ self.stream_byte();
            self.update(*b);
            *b = c;
        }
    }
}

// ---------------------------------------------------------------- WinZip AES

#[derive(Clone)]
pub(crate) enum AesKey {
    A128(Box<aes::Aes128>),
    A192(Box<aes::Aes192>),
    A256(Box<aes::Aes256>),
}

impl AesKey {
    pub(crate) fn new(key: &[u8]) -> Self {
        match key.len() {
            16 => Self::A128(Box::new(aes::Aes128::new_from_slice(key).unwrap())),
            24 => Self::A192(Box::new(aes::Aes192::new_from_slice(key).unwrap())),
            _ => Self::A256(Box::new(aes::Aes256::new_from_slice(key).unwrap())),
        }
    }

    /// XOR `buf`, which lies at `off` of the data, with the key stream. The counter is
    /// little-endian and starts at 1 (WinZip's choice).
    pub(crate) fn ctr(&self, off: u64, buf: &mut [u8]) {
        let mut block = off / 16;
        let mut skip = (off % 16) as usize;
        let mut i = 0;
        while i < buf.len() {
            let mut b = aes::Block::from((u128::from(block) + 1).to_le_bytes());
            match self {
                Self::A128(k) => k.encrypt_block(&mut b),
                Self::A192(k) => k.encrypt_block(&mut b),
                Self::A256(k) => k.encrypt_block(&mut b),
            }
            let n = (16 - skip).min(buf.len() - i);
            for (o, s) in buf[i..i + n].iter_mut().zip(&b[skip..skip + n]) {
                *o ^= s;
            }
            i += n;
            skip = 0;
            block += 1;
        }
    }
}

/// PBKDF2-HMAC-SHA1 (RFC 8018).
pub(crate) fn pbkdf2_sha1(password: &[u8], salt: &[u8], rounds: u32, out: &mut [u8]) {
    let mac = Hmac::<Sha1>::new_from_slice(password).unwrap();
    for (i, chunk) in out.chunks_mut(20).enumerate() {
        let mut m = mac.clone();
        m.update(salt);
        m.update(&(i as u32 + 1).to_be_bytes());
        let mut u: [u8; 20] = m.finalize().into_bytes().into();
        let mut t = u;
        for _ in 1..rounds {
            let mut m = mac.clone();
            m.update(&u);
            u = m.finalize().into_bytes().into();
            for (a, b) in t.iter_mut().zip(u.iter()) {
                *a ^= b;
            }
        }
        chunk.copy_from_slice(&t[..chunk.len()]);
    }
}

/// The keys WinZip AES derives from a password: AES key, HMAC key, password check.
pub(crate) fn aes_keys(
    password: &str,
    salt: &[u8],
    key_len: usize,
) -> (AesKey, Hmac<Sha1>, [u8; 2]) {
    let mut dk = [0u8; 66];
    let dk = &mut dk[..2 * key_len + 2];
    pbkdf2_sha1(password.as_bytes(), salt, 1000, dk);
    let mac = Hmac::<Sha1>::new_from_slice(&dk[key_len..2 * key_len]).unwrap();
    (
        AesKey::new(&dk[..key_len]),
        mac,
        [dk[2 * key_len], dk[2 * key_len + 1]],
    )
}

// ---------------------------------------------------------------- opened entries

#[derive(Clone)]
enum Cipher {
    Zip(ZipKeys),
    Aes { key: AesKey, mac: Hmac<Sha1> },
}

/// An encrypted entry whose password passed its check: where the encrypted data lies and the
/// keys to decrypt it.
#[derive(Clone)]
pub(crate) struct Opened {
    /// The data after the encryption header, in the parts.
    pub start: u64,
    /// Its length, without the encryption header and the authentication code.
    pub len: u64,
    cipher: Cipher,
}

/// Length of the WinZip AES authentication code after the data.
const AUTH_LEN: usize = 10;

/// Check `password` against the encryption header of the entry whose data (header included)
/// starts at `data` and is `csize` bytes long.
pub(crate) async fn open(
    parts: &Parts,
    data: u64,
    csize: u64,
    crypt: Crypt,
    password: &str,
) -> Result<Opened> {
    match crypt {
        Crypt::Zip { check, alt } => {
            if csize < 12 {
                return Err(damaged("an encrypted entry is too short"));
            }
            let mut h = parts.read_exact(data, 12).await?;
            let mut k = ZipKeys::new(password.as_bytes());
            k.decrypt(&mut h);
            if h[11] != check && Some(h[11]) != alt {
                return Err(wrong_password());
            }
            Ok(Opened {
                start: data + 12,
                len: csize - 12,
                cipher: Cipher::Zip(k),
            })
        }
        Crypt::Aes { strength } => {
            let key_len = match strength {
                1 => 16,
                2 => 24,
                3 => 32,
                _ => return Err(damaged("unknown AES strength")),
            };
            let salt_len = key_len / 2;
            let head = (salt_len + 2) as u64;
            if csize < head + AUTH_LEN as u64 {
                return Err(damaged("an encrypted entry is too short"));
            }
            let h = parts.read_exact(data, salt_len + 2).await?;
            let (key, mac, check) = aes_keys(password, &h[..salt_len], key_len);
            if h[salt_len..] != check {
                return Err(wrong_password());
            }
            Ok(Opened {
                start: data + head,
                len: csize - head - AUTH_LEN as u64,
                cipher: Cipher::Aes { key, mac },
            })
        }
    }
}

impl Opened {
    /// Whether bytes can be decrypted at any offset ([`Opened::decrypt_at`]).
    pub(crate) fn seekable(&self) -> bool {
        matches!(self.cipher, Cipher::Aes { .. })
    }

    /// Decrypt `buf`, the encrypted data at `off`, in place. AES only.
    pub(crate) fn decrypt_at(&self, off: u64, buf: &mut [u8]) {
        if let Cipher::Aes { key, .. } = &self.cipher {
            key.ctr(off, buf);
        }
    }

    /// A decryptor for one pass from the start of the data.
    pub(crate) fn stream(&self) -> Decrypt {
        Decrypt {
            cipher: self.cipher.clone(),
            pos: 0,
            checked: false,
        }
    }
}

/// Decrypts an entry's data in order, checking the AES authentication code at its end.
pub(crate) struct Decrypt {
    cipher: Cipher,
    pos: u64,
    checked: bool,
}

impl Decrypt {
    /// Decrypt the next bytes of the data in place.
    pub(crate) fn apply(&mut self, buf: &mut [u8]) {
        match &mut self.cipher {
            Cipher::Zip(k) => k.decrypt(buf),
            Cipher::Aes { key, mac } => {
                mac.update(buf);
                key.ctr(self.pos, buf);
            }
        }
        self.pos += buf.len() as u64;
    }

    /// Bytes of authentication code that follow the data (read once the data is through).
    pub(crate) fn auth_len(&self) -> usize {
        match self.cipher {
            Cipher::Aes { .. } if !self.checked => AUTH_LEN,
            _ => 0,
        }
    }

    /// After the whole data went through [`Decrypt::apply`]: whether `code` matches it.
    pub(crate) fn check(&mut self, code: &[u8]) -> bool {
        self.checked = true;
        match &self.cipher {
            Cipher::Aes { mac, .. } => mac.clone().finalize().into_bytes()[..AUTH_LEN] == *code,
            Cipher::Zip(_) => true,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pbkdf2_sha1_rfc6070() {
        let mut out = [0u8; 20];
        pbkdf2_sha1(b"password", b"salt", 2, &mut out);
        assert_eq!(
            out,
            [
                0xea, 0x6c, 0x01, 0x4d, 0xc7, 0x2d, 0x6f, 0x8c, 0xcd, 0x1e, 0xd9, 0x2a, 0xce, 0x1d,
                0x41, 0xf0, 0xd8, 0xde, 0x89, 0x57
            ]
        );
        let mut out = [0u8; 25];
        pbkdf2_sha1(
            b"passwordPASSWORDpassword",
            b"saltSALTsaltSALTsaltSALTsaltSALTsalt",
            4096,
            &mut out,
        );
        assert_eq!(out[..4], [0x3d, 0x2e, 0xec, 0x4f]);
        assert_eq!(out[20..], [0x4c, 0xf2, 0xf0, 0x70, 0x38]);
    }

    #[test]
    fn crc_table_matches() {
        let c = !b"123456789".iter().fold(!0u32, |c, &b| crc_byte(c, b));
        assert_eq!(c, 0xCBF4_3926);
    }

    #[test]
    fn ctr_at_any_offset() {
        let key = AesKey::new(&[7u8; 24]);
        let mut whole = vec![0u8; 100];
        key.ctr(0, &mut whole);
        let mut part = vec![0u8; 37];
        key.ctr(21, &mut part);
        assert_eq!(part, whole[21..58]);
    }
}
