import QtQuick
import QtTest
import CoyotlUi

// Issue #122: editing a share with a stub core: the fields filled from the share, a test that
// names missing folders, saving with and without a new password, changing a folder's type and
// removing a folder after a confirmation, and removing the whole share.
Item {
    id: root
    width: 1100
    height: 900

    QtObject {
        id: stub
        signal musicDetailReady(var requestId, string kind, var detail)
        signal librariesListed(var requestId)
        signal requestFailed(var requestId, int kind, string message)
        property int next: 0
        property var calls: []
        property bool gone: false
        property var missing: []
        property bool ftps: false   // issue #197: an FTPS share with a trusted certificate
        property string serverCert: "AA:BB"
        property bool dav: false    // issue #198: WebDAV over HTTPS with a client certificate
        property var certCalls: []
        property bool s3: false     // issue #199: an S3 share with a base folder in its bucket
        property bool s3Refuses: false
        property bool sftp: false   // issue #200: an SFTP share with a key and a chosen certificate
        function later(f) { Qt.callLater(f) }
        function libraryCall(action, args) {
            const id = ++next
            certCalls = certCalls.concat([args])
            // Issue #200: a certificate next to "id_ed25519", an expired one chosen, none for others.
            if (action === "sshCertificate") {
                const info = /old/.test(args.cert) ? { path: args.cert, keyId: "old", principals: ["me"], validAfter: 1577836800, validBefore: 1577923200, problem: "the certificate expired on 2020-01-02" }
                    : args.cert !== "" ? { path: args.cert, keyId: "me", principals: ["me"], validAfter: 1700000000, validBefore: 2000000000, problem: null }
                    : /id_ed25519$/.test(args.key) ? { path: args.key + "-cert.pub", keyId: "me", principals: ["me", "admin"], validAfter: 1700000000, validBefore: 2000000000, problem: null }
                    : { none: true }
                later(() => stub.musicDetailReady(id, "sshCertificate", info))
                return id
            }
            later(() => stub.musicDetailReady(id, "clientCertificate",
                { subject: "CN=me", issuer: "CN=Home CA", notBefore: 1700000000, notAfter: 2000000000, fingerprint: "11:22" }))
            return id
        }
        function overview() {
            if (sftp) return { shares: [{ id: 3, name: "srv on nas.local", protocol: "sftp", host: "nas.local", port: null, share: "/srv", user: "me", tls: false,
                keyFile: "/home/me/.ssh/id_ed25519", sshCert: "/home/me/me-cert.pub", certFingerprint: null, caFile: null, clientCert: null, clientKey: null, token: false,
                folders: [{ sourceId: 7, name: "Movies", root: "/Movies", content: "video", files: 1, scanning: false }] }], local: [] }
            if (s3) return { shares: [{ id: 3, name: "media on storage.local", protocol: "s3", host: "storage.local", port: 9000, share: "media/Movies", user: "AKID", tls: false,
                region: "eu-1", pathStyle: true, certFingerprint: null, caFile: null, keyFile: null, clientCert: null, clientKey: null, token: false,
                folders: [{ sourceId: 7, name: "Alien", root: "/Alien", content: "video", files: 1, scanning: false }] }], local: [] }
            if (dav) return { shares: [{ id: 3, name: "dav on nas.local", protocol: "webdav", host: "nas.local", port: null, share: "", user: "me", tls: true,
                certFingerprint: "AA:BB", caFile: null, keyFile: null, clientCert: "/home/me/me.p12", clientKey: null, token: false,
                folders: [{ sourceId: 7, name: "Movies", root: "/Movies", content: "video", files: 12, scanning: false },
                          { sourceId: 8, name: "Music", root: "/Music", content: "music", files: 30, scanning: false }] }], local: [] }
            if (ftps) return { shares: [{ id: 3, name: "files on nas.local", protocol: "ftp", host: "nas.local", port: null, share: "", user: "me", tls: true,
                implicitTls: false, certFingerprint: "AA:BB", caFile: null, keyFile: null, folders: [{ sourceId: 7, name: "Movies", root: "/Movies", content: "video", files: 12, scanning: false },
                          { sourceId: 8, name: "Music", root: "/Music", content: "music", files: 30, scanning: false }] }], local: [] }
            return { shares: gone ? [] : [{ id: 3, name: "media on nas.local", protocol: "smb", host: "nas.local", port: null, share: "media", user: "me", tls: false, keyFile: null,
                folders: [{ sourceId: 7, name: "Movies", root: "/Movies", content: "video", files: 12, scanning: false },
                          { sourceId: 8, name: "Music", root: "/Music", content: "music", files: 30, scanning: false }] }], local: [] }
        }
        function shares() { const id = ++next; later(() => stub.musicDetailReady(id, "shares", stub.overview())); return id }
        function shareEdit(share, spec, password, save) {
            const id = ++next
            calls = calls.concat([{ what: "edit", share: share, spec: spec, password: password, save: save }])
            if (s3Refuses) { later(() => stub.requestFailed(id, 1, "the secret key does not match")); return id }
            if (/old/.test(spec.ssh_cert || "")) { later(() => stub.requestFailed(id, 1, "SFTP login with the key failed: the certificate expired on 2020-01-02")); return id }
            let d = { ok: missing.length === 0, missing: missing, joins: null, saved: save && missing.length === 0, hostKey: "" }
            if (spec.token && password !== "tok")
                d = { ok: false, missing: [], joins: null, saved: false, refused: "token", detail: "HTTP 401" }
            else if (/stranger/.test(spec.client_cert || ""))
                d = { ok: false, missing: [], joins: null, saved: false, refused: "clientCertificate", detail: "UnknownCA" }
            else if (spec.tls && spec.cert_fingerprint !== serverCert)
                d = { ok: false, missing: [], joins: null, saved: false, certificate: { issue: spec.cert_fingerprint ? "changed" : "unknownIssuer",
                      fingerprint: serverCert, subject: "CN=nas", issuer: "CN=nas", notBefore: 1700000000, notAfter: 2000000000, detail: "" } }
            later(() => stub.musicDetailReady(id, "shareEdit", d))
            return id
        }
        function shareFolderContent(source, content) {
            const id = ++next
            calls = calls.concat([{ what: "content", source: source, content: content }])
            later(() => stub.musicDetailReady(id, "shares", stub.overview()))
            return id
        }
        function removeLibrary(source) {
            const id = ++next
            calls = calls.concat([{ what: "remove", source: source }])
            later(() => stub.librariesListed(id))
            return id
        }
        function shareRemove(share) {
            const id = ++next
            calls = calls.concat([{ what: "removeShare", share: share }])
            gone = true
            later(() => stub.musicDetailReady(id, "shares", stub.overview()))
            return id
        }
    }

    property var events: []
    Loader {
        id: loader
        anchors.fill: parent
        sourceComponent: ShareEditor {
            backend: stub
            shareId: 3
            onClosed: root.events = root.events.concat(["closed"])
            onAddFoldersRequested: (share, name) => root.events = root.events.concat(["add " + share])
        }
    }

    TestCase {
        name: "ShareEditor"
        when: windowShown
        property var ed: null

        function part(name) { return findChild(ed, name) }
        function init() {
            stub.calls = []
            stub.gone = false
            stub.missing = []
            stub.ftps = false
            stub.serverCert = "AA:BB"
            stub.dav = false
            stub.s3 = false
            stub.s3Refuses = false
            stub.sftp = false
            stub.certCalls = []
            root.events = []
            loader.active = false
            loader.active = true
            ed = loader.item
            tryVerify(() => ed.info !== null && part("type1") !== null)
        }

        // Issue #197: an FTPS share shows its trusted certificate; a changed one is shown and can
        // be trusted; Forget stops trusting it; the encryption can change.
        // Issue #198: the client certificate of a share, described with its stored passphrase;
        // one the server refuses; and a WebDAV access token instead of the password.
        function test_clientCertificateAndToken() {
            stub.dav = true
            loader.active = false
            loader.active = true
            ed = loader.item
            tryVerify(() => ed.info !== null && ed.info.protocol === "webdav")
            compare(part("clientCertField").text, "/home/me/me.p12")
            verify(!part("clientKeyField").visible)
            compare(part("clientPassField").text, "", "the passphrase stays in the keystore")
            tryVerify(() => part("clientCertInfo").text.indexOf("Issued to CN=me by CN=Home CA") >= 0)
            compare(stub.certCalls[0].share, 3, "described with the stored passphrase")
            part("test").clicked()
            tryVerify(() => stub.calls.length === 1)
            compare(stub.calls[0].spec.client_cert, "/home/me/me.p12")
            compare(stub.calls[0].spec.client_passphrase, "", "empty keeps the stored one")

            part("clientCertField").text = "/home/me/stranger.pem"
            verify(part("clientKeyField").visible)
            part("save").clicked()
            tryVerify(() => part("status").text.indexOf("Client certificate refused") >= 0)
            verify(part("status").text.indexOf("Nothing was saved") >= 0)
            tryVerify(() => part("clientCertField").activeFocus)
            part("cancel").clicked()
            compare(part("clientCertField").text, "/home/me/me.p12")

            // A token in place of the password: the new token is asked for.
            verify(part("userField").visible)
            part("authToken").clicked()
            verify(!part("userField").visible)
            verify(part("passwordField").visible)
            part("passwordField").text = "bad"
            part("test").clicked()
            tryVerify(() => part("status").text.indexOf("Token refused") >= 0)
            part("passwordField").text = "tok"
            part("save").clicked()
            tryVerify(() => stub.calls[stub.calls.length - 1].password === "tok" && !ed.busy)
            const last = stub.calls[stub.calls.length - 1]
            verify(last.spec.token && last.save)
            compare(last.spec.user, "")
            verify(part("status").text.indexOf("Saved") >= 0)
        }
        // Issue #199: an S3 share: its bucket and base folder apart, the region and addressing;
        // a refused secret key keeps the stored one.
        function test_s3() {
            stub.s3 = true
            loader.active = false
            loader.active = true
            ed = loader.item
            tryVerify(() => ed.info !== null && ed.info.protocol === "s3")
            compare(part("bucketField").text, "media")
            compare(part("shareField").text, "Movies")
            compare(part("regionField").text, "eu-1")
            verify(part("pathStyleBox").checked)
            verify(part("tlsBox").visible && !part("tlsBox").checked)
            compare(part("portField").text, "9000")
            verify(!part("authToken").visible, "no access token for S3")
            part("shareField").text = "Shows/"
            part("regionField").text = ""
            part("pathStyleBox").checked = false
            part("test").clicked()
            tryVerify(() => stub.calls.length === 1)
            const s = stub.calls[0].spec
            compare(s.share, "media/Shows")
            compare(s.region, null)
            compare(s.path_style, false)
            compare(s.user, "AKID")
            compare(s.port, 9000)
            part("bucketField").text = ""
            part("test").clicked()
            verify(part("status").text.indexOf("bucket") >= 0)
            compare(stub.calls.length, 1, "nothing tried without a bucket")
            part("bucketField").text = "media"
            stub.s3Refuses = true
            part("changePassword").clicked()
            part("passwordField").text = "wrong"
            part("save").clicked()
            tryVerify(() => part("status").text.indexOf("The stored secret key stays") >= 0)
        }
        // Issue #200: an SFTP share's chosen certificate, shown; an expired one says why it failed.
        function test_sftpCertificate() {
            stub.sftp = true
            loader.active = false
            loader.active = true
            ed = loader.item
            tryVerify(() => ed.info !== null && ed.info.protocol === "sftp")
            compare(part("sshCertField").text, "/home/me/me-cert.pub")
            tryVerify(() => part("sshCertInfo").text.indexOf("Certificate for me, valid until") >= 0)
            verify(part("sshCertInfo").text.indexOf("Found next to") < 0, "a chosen one is not 'found'")
            part("test").clicked()
            tryVerify(() => stub.calls.length === 1)
            compare(stub.calls[0].spec.ssh_cert, "/home/me/me-cert.pub")
            compare(stub.calls[0].spec.key_file, "/home/me/.ssh/id_ed25519")
            part("sshCertField").text = "/home/me/old-cert.pub"
            part("test").clicked()
            tryVerify(() => part("status").text.indexOf("expired on 2020-01-02") >= 0)
            part("sshCertField").text = ""
            compare(ed.spec().ssh_cert, null)
        }
        function test_ftpsCertificate() {
            stub.ftps = true
            loader.active = false
            loader.active = true
            ed = loader.item
            tryVerify(() => ed.info !== null && ed.info.protocol === "ftp")
            verify(part("ftps_explicit").primary)
            compare(part("portField").text, "21")
            verify(part("trustedCertificate").text.indexOf("AA:BB") >= 0)
            verify(part("caField").visible)
            part("test").clicked()
            tryVerify(() => stub.calls.length === 1)
            compare(stub.calls[0].spec.cert_fingerprint, "AA:BB")
            verify(stub.calls[0].spec.tls && !stub.calls[0].spec.implicit_tls)
            tryVerify(() => !ed.busy)
            verify(!part("certNote").visible)

            // The server shows another certificate now.
            stub.serverCert = "CC:DD"
            part("save").clicked()
            const note = part("certNote")
            tryVerify(() => note.visible)
            verify(findChild(note, "certHeading").text.indexOf("changed") > 0)
            verify(part("status").text.indexOf("Nothing was saved") >= 0)
            findChild(note, "trustCertificate").clicked()
            tryVerify(() => stub.calls.length === 3)
            compare(stub.calls[2].spec.cert_fingerprint, "CC:DD")
            compare(stub.calls[2].save, true, "trusting repeats the save")

            // Forget, and implicit FTPS on its standard port.
            part("forgetCertificate").clicked()
            verify(part("trustedCertificate").text.indexOf("system") > 0)
            part("ftps_implicit").clicked()
            compare(part("portField").text, "990")
            part("test").clicked()
            tryVerify(() => stub.calls.length === 4)
            compare(stub.calls[3].spec.cert_fingerprint, null)
            verify(stub.calls[3].spec.implicit_tls)
            compare(stub.calls[3].spec.port, 0)
            tryVerify(() => part("certNote").visible)
            verify(findChild(part("certNote"), "certHeading").text.indexOf("not trusted") > 0)
            // No encryption: no certificate.
            part("ftps_none").clicked()
            compare(part("portField").text, "21")
            verify(!part("caField").visible)
        }

        // Issue #196: a share saved with the standard port shows it; a port of its own is saved.
        function test_port() {
            compare(part("portField").text, "445", "standard SMB port shown")
            part("test").clicked()
            tryVerify(() => stub.calls.length === 1)
            compare(stub.calls[0].spec.port, 0, "the standard port stays standard")

            part("portField").text = "0"
            part("test").clicked()
            verify(part("status").text.indexOf("65535") >= 0, "an invalid port is refused")
            compare(stub.calls.length, 1)

            part("portField").text = "1445"
            part("test").clicked()
            tryVerify(() => stub.calls.length === 2)
            compare(stub.calls[1].spec.port, 1445)
        }

        function test_fillTestAndSave() {
            compare(part("hostField").text, "nas.local")
            compare(part("shareField").text, "media")
            compare(part("userField").text, "me")
            verify(!part("passwordField").visible, "the password is not shown")

            stub.missing = ["Movies"]
            part("hostField").text = "192.168.1.20"
            part("test").clicked()
            tryVerify(() => part("status").text.indexOf("Movies") >= 0)
            compare(stub.calls[0].spec.host, "192.168.1.20")
            compare(stub.calls[0].password, "", "no new password: the stored one is used")
            compare(stub.calls[0].save, false)

            stub.missing = []
            part("changePassword").clicked()
            verify(part("passwordField").visible)
            part("passwordField").text = "new-secret"
            part("save").clicked()
            tryVerify(() => stub.calls.length === 2 && !ed.busy)
            compare(stub.calls[1].password, "new-secret")
            compare(stub.calls[1].save, true)
            tryVerify(() => !part("passwordField").visible, 5000, "the form is filled again after saving")
        }

        function test_changeTypeAndRemoveFolder() {
            part("type0").clicked()
            verify(part("question0").visible)
            verify(part("question0").text.indexOf("Music") >= 0, part("question0").text)
            part("type0").clicked()
            verify(part("question0").text.indexOf("Audiobooks") >= 0, "pressing again picks the next type")
            part("confirm0").clicked()
            tryVerify(() => stub.calls.length === 1)
            compare(stub.calls[0].what, "content")
            compare(stub.calls[0].source, 7)
            compare(stub.calls[0].content, "audiobooks")

            tryVerify(() => !ed.busy)
            part("remove1").clicked()
            verify(part("question1").visible)
            part("keep1").clicked()
            verify(!part("question1").visible)
            compare(stub.calls.length, 1, "Keep removes nothing")
            part("remove1").clicked()
            part("confirm1").clicked()
            tryVerify(() => stub.calls.length === 2)
            compare(stub.calls[1].what, "remove")
            compare(stub.calls[1].source, 8)
        }

        function test_removeShare() {
            part("addFolders").clicked()
            compare(JSON.stringify(root.events), JSON.stringify(["add 3"]))
            part("removeShare").clicked()
            const q = part("shareQuestion").text
            verify(q.indexOf("2 folder") >= 0 && q.indexOf("42 file") >= 0, q)
            part("confirmRemoveShare").clicked()
            tryVerify(() => root.events.indexOf("closed") >= 0)
            compare(stub.calls[0].what, "removeShare")
            compare(stub.calls[0].share, 3)
        }
    }
}
