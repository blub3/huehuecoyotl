#!/usr/bin/env bash
# Splits the 3.1 issues #194 (archives) and #195 (network shares) into sub-issues, one pull
# request each, in milestone 3.1, and links them to their parent as GitHub sub-issues.
#
# Usage:  run inside a clone of the repository, with the GitHub CLI signed in:
#           bash create-issues-3.1.sh            create everything
#           DRY_RUN=1 bash create-issues-3.1.sh  only print what would be created
#
# Safe to run twice: an issue whose exact title already exists is skipped.
set -euo pipefail

command -v gh >/dev/null || { echo "The GitHub CLI (gh) is not installed." >&2; exit 1; }
REPO="${REPO:-$(gh repo view --json nameWithOwner -q .nameWithOwner)}"
DRY_RUN="${DRY_RUN:-0}"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
echo "Repository: $REPO"

RULES='## Working rules

- Read `docs/SPEC.md` and `CONTRIBUTING.md` first. Their rules apply: C++ only where Qt or mpv APIs are used and Rust everywhere else, no GPL dependencies, offline-first, no secrets in the repository or in logs.
- Sign off every commit (`git commit -s`), open a pull request that references this issue, and keep the local checks green.
- Update `docs/SPEC.md` in the same pull request when behaviour described there changes.
- If something in this issue contradicts the specification or cannot be done, stop and say so in a comment. Do not choose a different design on your own.'

issue() {  # parent, title, labels; body on stdin
  local parent="$1" title="$2" labels="$3" f="$TMP/body.md"
  { cat; printf '\n%s\n' "$RULES"; } > "$f"
  if [ "$DRY_RUN" = 1 ]; then echo "issue      [3.1, #$parent] $title"; return; fi
  if gh issue list --repo "$REPO" --state all --limit 1000 --json title -q '.[].title' | grep -Fxq "$title"; then
    echo "exists     $title"; return
  fi
  local url num id
  url=$(gh issue create --repo "$REPO" --title "$title" --milestone 3.1 --label "$labels" --body-file "$f")
  num=${url##*/}
  id=$(gh api "repos/$REPO/issues/$num" -q .id)
  gh api -X POST "repos/$REPO/issues/$parent/sub_issues" -F sub_issue_id="$id" >/dev/null
  echo "created    #$num $title"
}

# ---------------------------------------------------------------- #195 network shares

issue 195 'Network shares: fill in the standard port' 'feature,ui' <<'EOF'
## Context

Part of #195. Choosing a protocol should show its standard port, which the user can change.

## What to build

- Add network share, step 1, and Edit share: the port field shows the protocol's standard port as a value (SMB 445, NFS 2049, SFTP 22, FTP 21, WebDAV 443 with HTTPS and 80 without), not an empty field with a placeholder.
- Changing the protocol or the HTTPS box changes the port, unless the user typed one: a typed port is kept. Clearing the field brings back the standard port.
- A port that is the protocol's standard port is still saved as "standard" (0), so existing shares are unchanged.
- Ports outside 1 to 65535 are refused with a message next to the field.

## Tests

- QML: the port per protocol, HTTPS on and off, a typed port kept across protocol changes, clearing it, an invalid port.

## Acceptance criteria

- [ ] Choosing a protocol shows its standard port, and a typed port is kept.
- [ ] Shares saved before keep working unchanged.
EOF

issue 195 'Network shares: FTPS, implicit and explicit, with server certificate trust' 'feature,core,ui' <<'EOF'
## Context

Part of #195. FTP shares are unencrypted today (`crates/vfs/src/ftp.rs`: "FTPS is not offered yet").

## Dependencies

- Network shares: fill in the standard port

## What to build

- FTPS through `suppaftp` with rustls on the ring provider, like the other TLS code (no OpenSSL, no aws-lc): **implicit** (standard port 990) and **explicit** (`AUTH TLS`, port 21). Data connections are protected too (`PROT P`).
- The server certificate is checked against the system's certificates. One that does not pass (self-signed, as on many NAS) shows its fingerprint, issuer and validity in the Sign in step and can be trusted for this share only, like SFTP host keys: the fingerprint is stored on the share, and a changed certificate is refused later with a clear message. The same trust applies to WebDAV over HTTPS.
- Optionally a CA certificate file per share, for servers signed by a private CA.
- Add network share lists FTPS with "Implicit" and "Explicit"; Edit share shows the trusted fingerprint and can forget it.

## Tests

- Conformance suite against an FTPS test server (implicit and explicit, self-signed): list, read with seeking, write.
- A changed certificate is refused; a trusted one works after a restart; a CA file makes the server trusted.

## Acceptance criteria

- [ ] FTPS shares (implicit and explicit) scan, play with seeking and save, on Linux and Windows.
- [ ] A self-signed certificate is shown and trusted only after the user agrees; a changed one is refused.
EOF

issue 195 'Network shares: client certificates (mTLS) and access tokens' 'feature,core,ui' <<'EOF'
## Context

Part of #195. Some servers require a client certificate (mutual TLS) or a token instead of a password.

## Dependencies

- Network shares: FTPS, implicit and explicit, with server certificate trust

## What to build

- **Client certificate** for FTPS and WebDAV shares: a PEM certificate with its key, or a PKCS#12 (`.p12`, `.pfx`) file. Like the SFTP key file, the share stores the file's path; the key's passphrase goes to the keystore. The certificate's subject and expiry date are shown after choosing it, in a **Security** section of the Sign in step and of Edit share.
- **WebDAV access token** as an alternative to the password, sent as `Authorization: Bearer`, kept in the keystore.
- **Test connection** says "Client certificate refused" or "Token refused" when that is the cause.

## Tests

- WebDAV and FTPS test servers that require a client certificate: works with the right one, a clear error with a wrong or missing one.
- WebDAV with a token. No passphrase or token in logs or the diagnostics export.

## Acceptance criteria

- [ ] FTPS and WebDAV shares work with a client certificate.
- [ ] WebDAV shares work with an access token.
EOF

issue 195 'Network shares: S3-compatible storage' 'feature,core,ui' <<'EOF'
## Context

Part of #195. A new backend for S3-compatible storage (AWS, MinIO, Garage, Ceph, NAS gateways).

## Dependencies

- Network shares: fill in the standard port

## What to build

- `crates/vfs/src/s3.rs` behind an `s3` Cargo feature: endpoint URL (standard port 443), region, bucket, optional prefix (the base folder), and path-style addressing.
- Listing with `ListObjectsV2` and `/` as delimiter; reads with ranged `GET`, so seeking works like WebDAV. Writing (#151) with `PUT`, multipart above 64 MB; rename is copy plus delete, and `safe_write` documents that it is not atomic on S3.
- Signing (AWS Signature V4) written small on `hmac` and `sha2`, on the existing `reqwest` and rustls stack.
- Access key ID stored with the share, secret key in the keystore. Discovery does not find S3 endpoints: they are typed by hand.
- Add network share: S3 as a protocol with bucket, region and addressing; Edit share the same.

## Tests

- Conformance suite against `rclone serve s3`: list, read with seeking, write, rename, remove; a wrong secret gives a clear error.
- Signature V4 against the published AWS test vectors.

## Acceptance criteria

- [ ] An S3 bucket scans, plays with seeking and saves, on Linux and Windows.
- [ ] The secret key is kept in the keystore and never logged.
EOF

issue 195 'SFTP: RSA keys and OpenSSH user certificates' 'feature,core' <<'EOF'
## Context

Part of #195. SFTP signs in with a password or an Ed25519 or ECDSA key today.

## What to build

- RSA keys, signed with `rsa-sha2-256` or `rsa-sha2-512` (never `ssh-rsa` with SHA-1).
- OpenSSH user certificates: a certificate next to the key (`id_ed25519-cert.pub`) is found and used, and one can be chosen by hand. Its principals and validity are shown.
- Keys with and without a passphrase work as today; the passphrase stays in the keystore.

## Tests

- The SFTP test server with an RSA key, and with a user CA that accepts only certificates: works with a valid certificate, a clear error with an expired one.

## Acceptance criteria

- [ ] SFTP works with RSA keys and OpenSSH user certificates.
EOF

issue 195 'SMB: sign in with Kerberos' 'feature,core,ui' <<'EOF'
## Context

Part of #195. SMB signs in with NTLM (user and password) or as a guest. The `smb` crate supports Kerberos too.

## What to build

- On Windows: the logged-in domain user through SSPI, without typing a password.
- On Linux: user and password against the domain's KDC through the `smb` crate's Kerberos support. First check whether the `sspi` crate can use the system's ticket cache (`kinit`); if it can, that is offered as well.
- The Sign in step uses Kerberos when the user name has a realm (`user@EXAMPLE.COM`), and says so.
- **Test connection** says "Kerberos ticket could not be obtained" when that is the cause.

## Tests

- Against a Samba AD domain controller in a container: sign in with Kerberos, a wrong password, an unknown realm.

## Acceptance criteria

- [ ] An SMB share in a domain works with Kerberos on Linux and Windows.
EOF

# ---------------------------------------------------------------- #194 archives

issue 194 'Archives: read ZIP and tar archives without unpacking' 'feature,core' <<'EOF'
## Context

Part of #194. The base of archive support: an archive reader that offers the files inside an archive through the `Source` trait, so playback, the media probe and Save work unchanged.

## What to build

- In `crates/vfs`: an archive reader that opens an archive on any `Source` (local or share) and offers its entries with `list`, `stat` and `read_at`. Nothing is extracted to disk.
- Split sets: the parts of one archive are grouped and read as one stream, across part boundaries (`.zip` + `.z01` …).
- **Stored entries:** `read_at` maps straight to offsets in the parts; seeking is as fast as for a plain file.
- **Compressed entries** (Deflate, gzip): decompressed while reading. A seek back starts again from the entry's start or from the nearest checkpoint. RAM use is capped by a buffer size (default 64 MB; the setting comes with the Settings tab).
- Formats: ZIP and ZIP64 (stored, Deflate), tar, tar.gz and .tgz. Encryption comes with the password issue.
- `zip` (MIT) checked against `deny.toml` before use.

## Tests

- Fixture archives made in the tests: stored and Deflate ZIP, ZIP64, split ZIP, tar, tar.gz.
- `read_at` across part boundaries, seeking in stored and compressed entries, the buffer cap, a truncated archive.

## Acceptance criteria

- [ ] A video in a stored ZIP plays through the archive reader with seeking.
- [ ] Compressed entries play, within the buffer cap.
EOF

issue 194 'Archives: RAR 4 and 5, stored, split and encrypted' 'feature,core' <<'EOF'
## Context

Part of #194. RAR is read by our own code from the published format description, **without compression** (maintainer decision on #194): there is no pure-Rust RAR decompressor, and the UnRAR licence is not OSI-approved.

## Dependencies

- Archives: read ZIP and tar archives without unpacking

## What to build

- RAR 4 and RAR 5 headers, stored entries only, through the archive reader.
- Split sets: `.part01.rar` … and `.rar` + `.r00` …, with part numbers and end flags read from the headers.
- Encryption: RAR 4 (AES-128) and RAR 5 (AES-256, PBKDF2-HMAC-SHA256 with its password check value), for entries and for encrypted headers (`-hp`). The password comes from the caller; the password list comes with its own issue.
- A compressed RAR entry is listed with the reason "Not supported: compressed RAR".

## Tests

- Small checked-in RAR fixtures (made with RAR `-m0`): RAR 4 and 5, split, encrypted entries, encrypted headers, one compressed.
- Seeking across parts; a wrong password is reported as such.

## Acceptance criteria

- [ ] A video in a split, stored, encrypted RAR 5 set plays with seeking, given its password.
- [ ] Compressed RAR is listed as not supported, never as broken.
EOF

issue 194 'Archives: 7z' 'feature,core' <<'EOF'
## Context

Part of #194.

## Dependencies

- Archives: read ZIP and tar archives without unpacking

## What to build

- 7z through the archive reader: copy (stored), LZMA and LZMA2, solid blocks, split sets (`.7z.001` …).
- AES-256 encryption of entries and of headers (`-mhe`); the password comes from the caller.
- `sevenz-rust2` (Apache-2.0) checked against `deny.toml` before use, or a small reader of our own for the stored case.
- In solid blocks a seek back decompresses from the block start: the media page says "Compressed: seeking can be slow".

## Tests

- Fixtures made in the tests where the crate can write them, otherwise small checked-in ones: stored, LZMA2, solid, split, encrypted, encrypted headers.

## Acceptance criteria

- [ ] A video in a stored 7z set plays with seeking; compressed ones play.
EOF

issue 194 'Archives: scan archives, check split sets' 'feature,core' <<'EOF'
## Context

Part of #194. The scanner treats archives like folders and checks split sets.

## Dependencies

- Archives: read ZIP and tar archives without unpacking

## What to build

- Media inside archives become library items like any other file. Files are stored as the archive's path plus the path inside it (migration, next free number).
- The parts of a split set are scanned once as one archive, never one item per part.
- **Completeness:** every part from the first to the last must be there with the size its headers announce; otherwise the set is **Incomplete** and the missing parts are named.
- **Integrity:** with scan depth Thorough (default) the headers of every part are read and checked; a broken header marks the set **Damaged**. Quick reads only names and the first part.
- **Encrypted** archives without a known password are **Locked** (the password list comes with its own issue).
- **Skip damaged archives** (default on): an Incomplete or Damaged set is noted once and not opened again until one of its files changes.
- The Sources page names archives that need attention on their folder's card ("3 archives need attention").

## Tests

- Scanner tests with archives in a folder and on a share: items found, a missing part, a broken header, an unchanged damaged set not opened twice.

## Acceptance criteria

- [ ] Media in archives appear in the library and play.
- [ ] Incomplete and Damaged sets are reported, and scans do not hang or repeat errors on them.
EOF

issue 194 'Archives: password list and the Settings tab "Archives"' 'feature,core,ui' <<'EOF'
## Context

Part of #194. Mock-up: Settings › Archives on the canvas linked from #194.

## Dependencies

- Archives: scan archives, check split sets

## What to build

- Settings gets a tab **Archives**: the **Passwords** table (label, password masked as `••••••••` with an eye button, "opens N archives", Add, Edit, Remove), **Max buffer size** (MB, 16 to 1024, default 64), **Scan depth** (Quick, Thorough) and **Skip damaged archives**.
- Passwords are kept in the system keystore (`archive-password:<id>`); the database keeps the label and the reference. Never in logs or the diagnostics export.
- The eye shows a password while its row is focused; leaving the row hides it.
- Matching: a background job of low priority tries the stored passwords on Locked archives, using each format's password check. A password that worked is remembered for that archive. Adding a password retries every Locked archive.
- Removing a password that opened archives asks first and names the items that can no longer play.

**Input:** keyboard and remote reach every control; all strings use `qsTr`, including German.

## Tests

- Core: matching among several passwords, remembering the match, retry after adding one.
- QML: the tab with a stub core, the eye toggle, removing a password in use.

## Acceptance criteria

- [ ] A Locked archive opens after its password is added, without a manual rescan.
- [ ] Passwords stay in the keystore and never appear in logs or diagnostics.
EOF

issue 194 'Archives: badge, parts and states on the media page' 'feature,ui' <<'EOF'
## Context

Part of #194. Mock-up: media page on the canvas linked from #194.

## Dependencies

- Archives: scan archives, check split sets

## What to build

- An item from an archive shows a badge next to its technical details: **In archive** or **Split archive · N parts**.
- The badge opens the parts list (names, sizes, state) and the check result ("All 5 parts present, headers checked on …"), and says whether entries are stored or compressed ("Compressed: seeking can be slow").
- Locked items show a lock and **Add password…** (opens Settings › Archives) in place of Play. Incomplete or Damaged items name the missing or broken parts, with **Check again**.

**Input:** keyboard and remote reach every control; all strings use `qsTr`, including German.

## Tests

- QML with a stub core: the badge, the parts list, Locked, Incomplete and Damaged states.

## Acceptance criteria

- [ ] The media page shows how an archived item is stored and whether all its parts were found.
EOF
