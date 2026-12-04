//! tar archives (POSIX ustar, pax and GNU long names), plain or in gzip.

use std::sync::Arc;

use super::inflate::{Inflater, StreamAt};
use super::parts::{Parts, damaged};
use super::{Data, Item, clean_path};
use crate::Result;

const BLOCK: u64 = 512;
const MAX_ENTRIES: usize = 1_000_000;
/// Long names and pax records larger than this are damage, not names.
const MAX_META: u64 = 1 << 20;

/// The tar stream, read forward only: positioned reads of a plain tar, or a gzip stream
/// decompressed on the way.
enum Input {
    Plain(Arc<Parts>),
    Gz {
        inf: Box<Inflater>,
        pos: u64,
        buf: Vec<u8>,
    },
}

impl Input {
    /// `len` bytes at `at` (never before an earlier read); fewer at the end.
    async fn read(&mut self, at: u64, len: usize) -> Result<Vec<u8>> {
        match self {
            Input::Plain(p) => p.read(at, len).await,
            Input::Gz { inf, pos, buf } => {
                // `buf` holds the output from `pos` on.
                while *pos + (buf.len() as u64) < at + len as u64 {
                    let Some(chunk) = inf.next_chunk().await? else {
                        break;
                    };
                    let skip = at.saturating_sub(*pos).min(buf.len() as u64) as usize;
                    buf.drain(..skip);
                    *pos += skip as u64;
                    buf.extend_from_slice(&chunk);
                }
                let skip = at.saturating_sub(*pos).min(buf.len() as u64) as usize;
                buf.drain(..skip);
                *pos += skip as u64;
                let n = len.min(buf.len());
                Ok(buf[..n].to_vec())
            }
        }
    }
}

fn octal(f: &[u8]) -> Option<u64> {
    if f.first().is_some_and(|b| b & 0x80 != 0) {
        // GNU base-256 for large values.
        return Some(f[1..].iter().fold(0u64, |v, &b| (v << 8) | u64::from(b)));
    }
    let s = std::str::from_utf8(f).ok()?;
    let s = s.trim_matches(|c: char| c == '\0' || c == ' ');
    if s.is_empty() {
        return Some(0);
    }
    u64::from_str_radix(s, 8).ok()
}

fn cstr(f: &[u8]) -> String {
    let end = f.iter().position(|&b| b == 0).unwrap_or(f.len());
    String::from_utf8_lossy(&f[..end]).into_owned()
}

fn checksum_ok(h: &[u8]) -> bool {
    let Some(want) = octal(&h[148..156]) else {
        return false;
    };
    let sum: u64 = h
        .iter()
        .enumerate()
        .map(|(i, &b)| {
            if (148..156).contains(&i) {
                32
            } else {
                u64::from(b)
            }
        })
        .sum();
    sum == want
}

/// pax records: "len key=value\n".
fn pax(rec: &[u8], path: &mut Option<String>, size: &mut Option<u64>, mtime: &mut Option<i64>) {
    let mut r = rec;
    while let Some(sp) = r.iter().position(|&b| b == b' ') {
        let Some(len) = std::str::from_utf8(&r[..sp])
            .ok()
            .and_then(|s| s.parse::<usize>().ok())
        else {
            return;
        };
        if len <= sp + 1 || len > r.len() {
            return;
        }
        let kv = String::from_utf8_lossy(&r[sp + 1..len - 1]).into_owned();
        if let Some((k, v)) = kv.split_once('=') {
            match k {
                "path" => *path = Some(v.to_string()),
                "size" => *size = v.parse().ok(),
                "mtime" => *mtime = v.split('.').next().and_then(|s| s.parse().ok()),
                _ => {}
            }
        }
        r = &r[len..];
    }
}

pub(crate) async fn read(parts: Arc<Parts>, gzip: bool) -> Result<Vec<Item>> {
    let mut input = if gzip {
        Input::Gz {
            inf: Box::new(Inflater::new(
                parts,
                StreamAt {
                    start: 0,
                    len: None,
                    gzip: true,
                },
            )),
            pos: 0,
            buf: Vec::new(),
        }
    } else {
        Input::Plain(parts)
    };
    let mut items = Vec::new();
    let mut at = 0u64;
    let (mut long_name, mut pax_path, mut pax_size, mut pax_mtime) = (None, None, None, None);
    loop {
        let h = input.read(at, BLOCK as usize).await?;
        if h.len() < BLOCK as usize || h.iter().all(|&b| b == 0) {
            break; // the end blocks, or a tar without them
        }
        if !checksum_ok(&h) {
            return Err(damaged("a tar header is broken"));
        }
        let size = octal(&h[124..136]).ok_or_else(|| damaged("a tar header is broken"))?;
        let kind = h[156];
        let data = at + BLOCK;
        let next = data + size.div_ceil(BLOCK) * BLOCK;
        match kind {
            b'L' | b'x' | b'g' => {
                if size > MAX_META {
                    return Err(damaged("a tar header is too large"));
                }
                let meta = input.read(data, size as usize).await?;
                if kind == b'L' {
                    long_name = Some(cstr(&meta));
                } else if kind == b'x' {
                    pax(&meta, &mut pax_path, &mut pax_size, &mut pax_mtime);
                }
            }
            _ => {
                let mut name = cstr(&h[0..100]);
                if &h[257..262] == b"ustar" {
                    let prefix = cstr(&h[345..500]);
                    if !prefix.is_empty() {
                        name = format!("{prefix}/{name}");
                    }
                }
                let name = pax_path.take().or(long_name.take()).unwrap_or(name);
                let size = pax_size.take().unwrap_or(size);
                let mtime = pax_mtime
                    .take()
                    .unwrap_or_else(|| octal(&h[136..148]).unwrap_or(0) as i64);
                let is_dir = kind == b'5';
                let next = data + size.div_ceil(BLOCK) * BLOCK;
                if (is_dir || kind == b'0' || kind == 0 || kind == b'7')
                    && let Some(path) = clean_path(&name)
                {
                    items.push(Item {
                        path,
                        is_dir,
                        size: if is_dir { 0 } else { size },
                        mtime,
                        compressed: gzip,
                        encrypted: false,
                        data: if gzip {
                            Data::InStream(data)
                        } else {
                            Data::Stored(data)
                        },
                    });
                    if items.len() > MAX_ENTRIES {
                        return Err(damaged("too many entries"));
                    }
                }
                at = next;
                continue;
            }
        }
        at = next;
    }
    Ok(items)
}
