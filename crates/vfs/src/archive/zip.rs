//! The ZIP central directory (APPNOTE 6.3.10), including ZIP64 and spanned sets.

use super::parts::{Parts, damaged, incomplete};
use super::zipcrypt::Crypt;
use super::{Data, Item, clean_path};
use crate::Result;

const EOCD: u32 = 0x0605_4b50;
const ZIP64_LOCATOR: u32 = 0x0706_4b50;
const ZIP64_EOCD: u32 = 0x0606_4b50;
const CENTRAL: u32 = 0x0201_4b50;
const LOCAL: u32 = 0x0403_4b50;
/// Sanity limits for a damaged or hostile directory.
const MAX_DIRECTORY: u64 = 512 << 20;
const MAX_ENTRIES: u64 = 1_000_000;

fn u16le(b: &[u8], i: usize) -> u16 {
    u16::from_le_bytes([b[i], b[i + 1]])
}
fn u32le(b: &[u8], i: usize) -> u32 {
    u32::from_le_bytes(b[i..i + 4].try_into().unwrap())
}
fn u64le(b: &[u8], i: usize) -> u64 {
    u64::from_le_bytes(b[i..i + 8].try_into().unwrap())
}

/// Code page 437, bytes 0x80 to 0xFF: names without the UTF-8 flag.
const CP437: &str = "ÇüéâäàåçêëèïîìÄÅÉæÆôöòûùÿÖÜ¢£¥₧ƒáíóúñÑªº¿⌐¬½¼¡«»░▒▓│┤╡╢╖╕╣║╗╝╜╛┐└┴┬├─┼╞╟╚╔╩╦╠═╬╧╨╤╥╙╘╒╓╫╪┘┌█▄▌▐▀αßΓπΣσµτΦΘΩδ∞φε∩≡±≥≤⌠⌡÷≈°∙·√ⁿ²■\u{a0}";

fn name_of(raw: &[u8], utf8: bool) -> String {
    if utf8 || raw.is_ascii() {
        return String::from_utf8_lossy(raw).into_owned();
    }
    let high: Vec<char> = CP437.chars().collect();
    raw.iter()
        .map(|&b| {
            if b < 0x80 {
                b as char
            } else {
                high[(b - 0x80) as usize]
            }
        })
        .collect()
}

/// Seconds since 1970 from an MS-DOS date and time (taken as UTC).
pub(crate) fn dos_time(date: u16, time: u16) -> i64 {
    let (y, m, d) = (
        1980 + i64::from(date >> 9),
        i64::from((date >> 5) & 15),
        i64::from(date & 31),
    );
    if !(1..=12).contains(&m) || d == 0 {
        return 0;
    }
    // Days from civil (Howard Hinnant).
    let y2 = if m <= 2 { y - 1 } else { y };
    let era = y2.div_euclid(400);
    let yoe = y2 - era * 400;
    let mp = (m + 9) % 12;
    let doy = (153 * mp + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    let days = era * 146_097 + doe - 719_468;
    days * 86_400
        + i64::from(time >> 11) * 3600
        + i64::from((time >> 5) & 63) * 60
        + i64::from(time & 31) * 2
}

struct Directory {
    disk: u32,
    cd_disk: u32,
    entries: u64,
    size: u64,
    offset: u64,
}

async fn directory(parts: &Parts) -> Result<Directory> {
    let total = parts.total();
    let tail_len = total.min(22 + 0xFFFF + 20);
    let tail = parts
        .read_exact(total - tail_len, tail_len as usize)
        .await?;
    let at = (0..tail.len().saturating_sub(21))
        .rev()
        .find(|&i| u32le(&tail, i) == EOCD && i + 22 + u16le(&tail, i + 20) as usize == tail.len())
        .or_else(|| {
            (0..tail.len().saturating_sub(21))
                .rev()
                .find(|&i| u32le(&tail, i) == EOCD)
        })
        .ok_or_else(|| damaged("no ZIP directory found"))?;
    let e = &tail[at..];
    let mut d = Directory {
        disk: u32::from(u16le(e, 4)),
        cd_disk: u32::from(u16le(e, 6)),
        entries: u64::from(u16le(e, 10)),
        size: u64::from(u32le(e, 12)),
        offset: u64::from(u32le(e, 16)),
    };
    if at >= 20 && u32le(&tail, at - 20) == ZIP64_LOCATOR {
        let l = &tail[at - 20..at];
        let z64_disk = u32le(l, 4) as usize;
        let z64_at = parts.start_of(z64_disk)? + u64le(l, 8);
        let z = parts.read_exact(z64_at, 56).await?;
        if u32le(&z, 0) != ZIP64_EOCD {
            return Err(damaged("the ZIP64 directory is missing"));
        }
        d = Directory {
            disk: u32le(&z, 16),
            cd_disk: u32le(&z, 20),
            entries: u64le(&z, 32),
            size: u64le(&z, 40),
            offset: u64le(&z, 48),
        };
    }
    Ok(d)
}

/// The entries of a ZIP archive. `spanned`: offsets count from the start of each part.
/// `password`: whether one was given; without it encrypted entries are locked.
pub(crate) async fn read(parts: &Parts, spanned: bool, password: bool) -> Result<Vec<Item>> {
    let d = directory(parts).await?;
    if spanned && d.disk as usize + 1 != parts.count() {
        let have = parts.count() - 1;
        let want = d.disk as usize;
        return Err(incomplete(&format!("{have} of {want} .z parts found")));
    }
    let global = |disk: u32, off: u64| -> Result<u64> {
        Ok(if spanned {
            parts.start_of(disk as usize)? + off
        } else {
            off
        })
    };
    if d.size > MAX_DIRECTORY || d.entries > MAX_ENTRIES {
        return Err(damaged("the directory is too large"));
    }
    let cd = parts
        .read_exact(global(d.cd_disk, d.offset)?, d.size as usize)
        .await?;
    let mut items = Vec::new();
    let mut i = 0usize;
    while i + 46 <= cd.len() && u32le(&cd, i) == CENTRAL {
        let h = &cd[i..];
        let flags = u16le(h, 8);
        let mut method = u16le(h, 10);
        let (nlen, xlen, clen) = (
            u16le(h, 28) as usize,
            u16le(h, 30) as usize,
            u16le(h, 32) as usize,
        );
        if i + 46 + nlen + xlen + clen > cd.len() {
            return Err(damaged("a directory entry is cut off"));
        }
        let mut csize = u64::from(u32le(h, 20));
        let mut size = u64::from(u32le(h, 24));
        let mut disk = u32::from(u16le(h, 34));
        let mut local = u64::from(u32le(h, 42));
        let mut mtime = dos_time(u16le(h, 14), u16le(h, 12));
        // ZipCrypto's check byte: the CRC's high byte, or the time's with a data descriptor.
        let mut crypt = Crypt::Zip {
            check: (u32le(h, 16) >> 24) as u8,
            alt: (flags & 8 != 0).then_some((u16le(h, 12) >> 8) as u8),
        };
        let name = name_of(&h[46..46 + nlen], flags & 0x800 != 0);
        // Extra fields: ZIP64 sizes and offsets, the Unix modification time.
        let extra = &h[46 + nlen..46 + nlen + xlen];
        let mut x = 0usize;
        while x + 4 <= extra.len() {
            let (id, len) = (u16le(extra, x), u16le(extra, x + 2) as usize);
            let f = &extra[x + 4..(x + 4 + len).min(extra.len())];
            if id == 0x0001 {
                let mut k = 0usize;
                let mut take = |v: &mut u64, wide: bool| {
                    if wide && k + 8 <= f.len() {
                        *v = u64le(f, k);
                        k += 8;
                    }
                };
                let wide = (
                    size == 0xFFFF_FFFF,
                    csize == 0xFFFF_FFFF,
                    local == 0xFFFF_FFFF,
                );
                take(&mut size, wide.0);
                take(&mut csize, wide.1);
                take(&mut local, wide.2);
                if disk == 0xFFFF && k + 4 <= f.len() {
                    disk = u32le(f, k);
                }
            } else if id == 0x9901 && method == 99 && f.len() >= 7 && &f[2..4] == b"AE" {
                // WinZip AES: version, vendor, strength, the actual compression method.
                crypt = Crypt::Aes { strength: f[4] };
                method = u16le(f, 5);
            } else if id == 0x5455 && f.len() >= 5 && f[0] & 1 != 0 {
                mtime = i64::from(i32::from_le_bytes(f[1..5].try_into().unwrap()));
            }
            x += 4 + len;
        }
        i += 46 + nlen + xlen + clen;

        let is_dir = name.ends_with('/');
        let encrypted = flags & 1 != 0;
        let header = global(disk, local)?;
        let data = if is_dir {
            Data::Stored(0)
        } else if encrypted && !password {
            Data::Locked
        } else if encrypted && flags & 0x40 != 0 {
            Data::Unsupported("PKWARE strong encryption".into())
        } else if encrypted && method == 99 {
            Data::Unsupported("AES encryption without its extra field".into())
        } else {
            match method {
                0 | 8 => Data::ZipLocal {
                    header,
                    method,
                    csize,
                    crypt: encrypted.then_some(crypt),
                },
                9 => Data::Unsupported("Deflate64 compression".into()),
                12 => Data::Unsupported("bzip2 compression".into()),
                14 => Data::Unsupported("LZMA compression in ZIP".into()),
                93 => Data::Unsupported("Zstandard compression in ZIP".into()),
                m => Data::Unsupported(format!("ZIP compression method {m}")),
            }
        };
        let Some(path) = clean_path(&name) else {
            continue;
        };
        items.push(Item {
            path,
            is_dir,
            size: if is_dir { 0 } else { size },
            mtime,
            compressed: method != 0,
            encrypted,
            data,
        });
    }
    if (items.len() as u64) < d.entries.min(MAX_ENTRIES) && i < cd.len() {
        return Err(damaged("the directory ends early"));
    }
    Ok(items)
}

/// Where the data of an entry starts, from its local header.
pub(crate) async fn data_start(parts: &Parts, header: u64) -> Result<u64> {
    let h = parts.read_exact(header, 30).await?;
    if u32le(&h, 0) != LOCAL {
        return Err(damaged("an entry's header is missing"));
    }
    Ok(header + 30 + u64::from(u16le(&h, 26)) + u64::from(u16le(&h, 28)))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn times_and_names() {
        // 2024-02-29 13:45:30
        let date = ((2024 - 1980) << 9) | (2 << 5) | 29;
        let time = (13 << 11) | (45 << 5) | 15;
        assert_eq!(dos_time(date, time), 1_709_214_330);
        assert_eq!(CP437.chars().count(), 128);
        assert_eq!(name_of(b"Gr\x81\xe1e.mkv", false), "Grüße.mkv");
        assert_eq!(name_of("Grüße.mkv".as_bytes(), true), "Grüße.mkv");
    }
}
