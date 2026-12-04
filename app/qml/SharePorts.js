// Issue #196: the port field of Add network share and Edit share shows the protocol's standard
// port as a value. A share keeps "standard" (0) when its port is the standard one, so shares
// saved before keep working and follow the protocol (WebDAV with and without HTTPS, FTPS
// implicit on 990, issue #197; S3 like WebDAV, issue #199).
.pragma library

function standard(protocol, tls, implicitTls) {
    switch (protocol) {
    case "smb": return 445
    case "nfs": return 2049
    case "sftp": return 22
    case "ftp": return tls && implicitTls ? 990 : 21
    case "webdav": return tls ? 443 : 80
    case "s3": return tls ? 443 : 80
    }
    return 0
}

// The text the field shows for a stored port (0 or null: the standard one).
function text(port, protocol, tls, implicitTls) {
    const p = port ? port : standard(protocol, tls, implicitTls)
    return p ? String(p) : ""
}

// The field's text as a stored port: { port, valid }. Empty or the standard port is 0.
function parse(fieldText, protocol, tls, implicitTls) {
    const t = String(fieldText).trim()
    if (t === "") return { port: 0, valid: true }
    if (!/^[0-9]+$/.test(t)) return { port: 0, valid: false }
    const n = parseInt(t, 10)
    if (n < 1 || n > 65535) return { port: 0, valid: false }
    return { port: n === standard(protocol, tls, implicitTls) ? 0 : n, valid: true }
}
