//! Deflate and gzip streams decompressed while reading, with a window of recent output so short
//! seeks back are served without starting again (issue #202).

use std::sync::Arc;

use flate2::{Decompress, FlushDecompress, Status};

use super::parts::{Parts, damaged};
use super::zipcrypt::Decrypt;
use crate::Result;

/// Compressed input read from the parts at a time, and the most output made per step.
const IN_CHUNK: usize = 256 << 10;
const OUT_CHUNK: usize = 256 << 10;

/// Where a compressed stream lies in the parts.
#[derive(Clone, Copy, Debug)]
pub(crate) struct StreamAt {
    pub start: u64,
    /// The compressed length; `None` runs to the end of the parts.
    pub len: Option<u64>,
    /// gzip framing (one or more members) instead of raw Deflate.
    pub gzip: bool,
}

/// One pass through a compressed stream from its start.
pub(crate) struct Inflater {
    parts: Arc<Parts>,
    at: StreamAt,
    dec: Decompress,
    next_in: u64,
    end: u64,
    buf: Vec<u8>,
    pos: usize,
    in_member: bool,
    done: bool,
    /// Encrypted input (ZIP, issue #215), decrypted as it is read.
    crypt: Option<Box<Decrypt>>,
    /// Stored data: the input is the output.
    stored: bool,
}

impl Inflater {
    pub(crate) fn new(parts: Arc<Parts>, at: StreamAt) -> Self {
        let end = at
            .len
            .map_or(parts.total(), |l| (at.start + l).min(parts.total()));
        Self {
            parts,
            at,
            dec: Decompress::new(false),
            next_in: at.start,
            end,
            buf: Vec::new(),
            pos: 0,
            in_member: !at.gzip,
            done: false,
            crypt: None,
            stored: false,
        }
    }

    /// A pass through an encrypted ZIP entry's data, stored or Deflate.
    pub(crate) fn encrypted(parts: Arc<Parts>, at: StreamAt, stored: bool, crypt: Decrypt) -> Self {
        Self {
            crypt: Some(Box::new(crypt)),
            stored,
            ..Self::new(parts, at)
        }
    }

    /// Keep at least `n` unread input bytes buffered, unless the stream ends first.
    async fn fill(&mut self, n: usize) -> Result<()> {
        if self.buf.len() - self.pos >= n || self.next_in >= self.end {
            return Ok(());
        }
        self.buf.drain(..self.pos);
        self.pos = 0;
        while self.buf.len() < n && self.next_in < self.end {
            let want = IN_CHUNK.max(n - self.buf.len()) as u64;
            let len = want.min(self.end - self.next_in) as usize;
            let mut b = self.parts.read_exact(self.next_in, len).await?;
            self.next_in += b.len() as u64;
            if let Some(c) = &mut self.crypt {
                c.apply(&mut b);
                let auth = c.auth_len();
                if self.next_in >= self.end && auth > 0 {
                    let code = self.parts.read_exact(self.end, auth).await?;
                    if !c.check(&code) {
                        return Err(damaged("an encrypted entry fails its check"));
                    }
                }
            }
            self.buf.extend_from_slice(&b);
        }
        Ok(())
    }

    fn unread(&self) -> &[u8] {
        &self.buf[self.pos..]
    }

    /// Read a gzip member header (RFC 1952), or end the stream when no member follows.
    async fn gzip_header(&mut self) -> Result<()> {
        self.fill(10).await?;
        let h = self.unread();
        if h.is_empty() {
            self.done = true;
            return Ok(());
        }
        if h.len() < 10 || h[0] != 0x1f || h[1] != 0x8b || h[2] != 8 {
            return Err(damaged("not a gzip stream"));
        }
        let flags = h[3];
        self.pos += 10;
        if flags & 4 != 0 {
            self.fill(2).await?;
            let h = self.unread();
            if h.len() < 2 {
                return Err(damaged("gzip header ends early"));
            }
            let xlen = u16::from_le_bytes([h[0], h[1]]) as usize;
            self.fill(2 + xlen).await?;
            self.pos += (2 + xlen).min(self.unread().len());
        }
        for bit in [8u8, 16] {
            if flags & bit != 0 {
                loop {
                    self.fill(1).await?;
                    let Some(&b) = self.unread().first() else {
                        return Err(damaged("gzip header ends early"));
                    };
                    self.pos += 1;
                    if b == 0 {
                        break;
                    }
                }
            }
        }
        if flags & 2 != 0 {
            self.fill(2).await?;
            self.pos += 2.min(self.unread().len());
        }
        self.dec.reset(false);
        self.in_member = true;
        Ok(())
    }

    /// The next piece of output, or `None` at the end of the stream.
    pub(crate) async fn next_chunk(&mut self) -> Result<Option<Vec<u8>>> {
        loop {
            if self.done {
                return Ok(None);
            }
            if !self.in_member {
                self.gzip_header().await?;
                continue;
            }
            if self.stored {
                self.fill(IN_CHUNK).await?;
                if self.unread().is_empty() {
                    self.done = true;
                    continue;
                }
                let out = self.unread().to_vec();
                self.pos = self.buf.len();
                return Ok(Some(out));
            }
            self.fill(1).await?;
            let mut out = Vec::with_capacity(OUT_CHUNK);
            let (in0, out0) = (self.dec.total_in(), self.dec.total_out());
            let status = self
                .dec
                .decompress_vec(&self.buf[self.pos..], &mut out, FlushDecompress::None)
                .map_err(|e| damaged(&e.to_string()))?;
            self.pos += (self.dec.total_in() - in0) as usize;
            let made = self.dec.total_out() - out0;
            if status == Status::StreamEnd {
                if self.at.gzip {
                    self.fill(8).await?;
                    self.pos += 8.min(self.unread().len());
                    self.in_member = false;
                } else {
                    self.done = true;
                }
            } else if made == 0 && self.unread().is_empty() && self.next_in >= self.end {
                return Err(damaged("the compressed data ends early"));
            }
            if !out.is_empty() {
                return Ok(Some(out));
            }
        }
    }
}

/// Decompressed output from `start` on, kept within `cap` bytes.
/// Where a window's output comes from.
enum Feed {
    Inflate(Box<Inflater>),
    /// A 7z block decoded on its own thread (issue #204).
    Seven(super::seven::BlockStream),
}

impl Feed {
    async fn next_chunk(&mut self) -> Result<Option<Vec<u8>>> {
        match self {
            Feed::Inflate(i) => i.next_chunk().await,
            Feed::Seven(s) => s.next_chunk().await,
        }
    }
}

pub(crate) struct Window {
    inf: Feed,
    start: u64,
    data: Vec<u8>,
    eof: bool,
}

impl Window {
    pub(crate) fn new(parts: Arc<Parts>, at: StreamAt) -> Self {
        Self::inflater(Inflater::new(parts, at))
    }

    /// A window over an encrypted ZIP entry (issue #215).
    pub(crate) fn encrypted(parts: Arc<Parts>, at: StreamAt, stored: bool, crypt: Decrypt) -> Self {
        Self::inflater(Inflater::encrypted(parts, at, stored, crypt))
    }

    fn inflater(i: Inflater) -> Self {
        Self {
            inf: Feed::Inflate(Box::new(i)),
            start: 0,
            data: Vec::new(),
            eof: false,
        }
    }

    /// A window over a 7z block's output.
    pub(crate) fn seven(stream: super::seven::BlockStream) -> Self {
        Self {
            inf: Feed::Seven(stream),
            start: 0,
            data: Vec::new(),
            eof: false,
        }
    }

    pub(crate) fn end(&self) -> u64 {
        self.start + self.data.len() as u64
    }

    /// Whether reading at `off` can go on from here without starting again.
    pub(crate) fn reaches(&self, off: u64) -> bool {
        off >= self.start
    }

    /// Up to `len` bytes of output from `off`; fewer at the end. `off` must not lie before the
    /// window (see [`Window::reaches`]).
    pub(crate) async fn read(&mut self, off: u64, len: usize, cap: usize) -> Result<Vec<u8>> {
        let want = off + len as u64;
        while self.end() < want && !self.eof {
            match self.inf.next_chunk().await? {
                Some(chunk) => {
                    self.data.extend_from_slice(&chunk);
                    // Keep at most `cap` bytes, but never drop what is still to be returned.
                    let keep_from = off.min(self.end().saturating_sub(cap as u64));
                    if keep_from > self.start {
                        let n = (keep_from - self.start) as usize;
                        self.data.drain(..n);
                        self.start = keep_from;
                    }
                }
                None => self.eof = true,
            }
        }
        let from = (off.max(self.start) - self.start) as usize;
        let to = (want.min(self.end()) - self.start) as usize;
        Ok(if from < to {
            self.data[from..to].to_vec()
        } else {
            Vec::new()
        })
    }
}
