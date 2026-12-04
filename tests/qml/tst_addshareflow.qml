import QtQuick
import QtTest
import CoyotlUi

// Issue #121: adding a share in three steps with a stub core: a found server, its SMB shares
// (one already added leads to its Add folders), the folders and the share created with them;
// a server typed by hand; a server that does not list its shares; Back and leaving early.
Item {
    id: root
    width: 1200
    height: 800

    QtObject {
        id: stub
        signal serversDiscovered(var requestId, var servers)
        signal musicDetailReady(var requestId, string kind, var detail)
        signal requestFailed(var requestId, int kind, string message)
        property int next: 0
        property var signIns: []
        property var created: null
        property bool refuseList: false
        property bool needCert: false   // issue #198: the FTPS server asks for a client certificate
        property var certCalls: []
        function later(f) { Qt.callLater(f) }
        // Issue #198: a PKCS#12 file needs the passphrase "pw".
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
            const info = /\.p12$/.test(args.cert) && args.passphrase !== "pw"
                ? { refused: args.passphrase === "" ? "passphraseNeeded" : "passphraseWrong", detail: "" }
                : { subject: "CN=me", issuer: "CN=Home CA", notBefore: 1700000000, notAfter: 2000000000, fingerprint: "11:22" }
            later(() => stub.musicDetailReady(id, "clientCertificate", info))
            return id
        }
        function discover() {
            const id = ++next
            later(() => stub.serversDiscovered(id, [{ name: "nas", protocol: "smb", host: "nas.local", port: 445, tls: false }]))
            return id
        }
        function shares() {
            const id = ++next
            later(() => stub.musicDetailReady(id, "shares", { shares: [{ id: 5, name: "backup on nas.local", protocol: "smb", host: "nas.local", folders: [] }], local: [] }))
            return id
        }
        function shareSignIn(spec, password) {
            const id = ++next
            signIns = signIns.concat([{ spec: spec, password: password }])
            // Issue #197: a self-signed certificate until it is trusted.
            if (spec.token && password !== "tok") {
                later(() => stub.musicDetailReady(id, "shareSignIn", { refused: "token", detail: "HTTP 401" }))
            } else if (needCert && spec.tls && spec.cert_fingerprint && !spec.client_cert) {
                later(() => stub.musicDetailReady(id, "shareSignIn", { refused: "clientCertificateMissing", detail: "CertificateRequired" }))
            } else if (spec.tls && !spec.cert_fingerprint) {
                later(() => stub.musicDetailReady(id, "shareSignIn", { certificate: { issue: "unknownIssuer", fingerprint: "AB:CD:EF",
                    subject: "CN=nas", issuer: "CN=nas", notBefore: 1700000000, notAfter: 2000000000, detail: "UnknownIssuer" } }))
            } else if (spec.protocol === "smb" && spec.share === "") {
                if (refuseList) later(() => stub.requestFailed(id, 4, "refused"))
                else later(() => stub.musicDetailReady(id, "shareSignIn", { shares: [{ name: "backup", existing: 5 }, { name: "media", existing: null }] }))
            } else {
                later(() => stub.musicDetailReady(id, "shareSignIn", { connected: true, folders: 1, existing: null, hostKey: "" }))
            }
            return id
        }
        function shareBrowse(target, password, path) {
            const id = ++next
            later(() => stub.musicDetailReady(id, "shareFolders", { share: null, path: "/", parent: "", folders: [
                { name: "Movies", path: "/Movies", guess: "video", looked: true, videos: 3, audio: 0, books: 0, folders: 0, inLibrary: [], inside: null }] }))
            return id
        }
        function shareCreate(spec, password, folders) {
            const id = ++next
            created = { spec: spec, password: password, folders: folders }
            later(() => stub.musicDetailReady(id, "shares", {}))
            return id
        }
        function shareAddFolders(share, folders) { return 0 }
    }

    property var events: []
    Loader {
        id: loader
        anchors.fill: parent
        focus: true
        sourceComponent: AddShareFlow {
            backend: stub
            onOpenExisting: (share, name) => root.events = root.events.concat(["existing " + share + " " + name])
            onFinished: root.events = root.events.concat(["finished"])
            onClosed: root.events = root.events.concat(["closed"])
        }
    }

    TestCase {
        name: "AddShareFlow"
        when: windowShown
        property var flow: null

        function part(name) { return findChild(flow, name) }
        function init() {
            root.events = []
            stub.signIns = []
            stub.created = null
            stub.refuseList = false
            stub.needCert = false
            stub.certCalls = []
            loader.active = false
            loader.active = true
            flow = loader.item
            tryVerify(() => flow.servers.length === 1 && flow.known.length === 1)
        }

        function test_foundServerToNewShare() {
            verify(part("server0").text.indexOf("already added") > 0, "a server with a share in the library says so")
            part("server0").clicked()
            compare(flow.step, 2)
            compare(flow.host, "nas.local")
            part("userField").text = "me"
            part("passwordField").text = "secret"
            part("connect").clicked()
            tryVerify(() => flow.smbShares.length === 2)
            compare(stub.signIns[0].spec.share, "")
            compare(stub.signIns[0].password, "secret")

            tryVerify(() => part("share1") !== null)
            part("share1").clicked()
            tryCompare(flow, "step", 3)
            compare(stub.signIns[1].spec.share, "media")
            tryVerify(() => findChild(flow, "tick0") !== null)
            findChild(flow, "tick0").clicked()
            findChild(flow, "addChosen").clicked()
            tryVerify(() => root.events.indexOf("finished") >= 0)
            compare(stub.created.spec.host, "nas.local")
            compare(stub.created.spec.share, "media")
            compare(stub.created.spec.user, "me")
            compare(stub.created.password, "secret")
            compare(stub.created.folders[0].path, "/Movies")
        }

        function test_existingShareOpensItsFolders() {
            part("server0").clicked()
            part("connect").clicked()
            tryVerify(() => flow.smbShares.length === 2)
            tryVerify(() => part("share0") !== null)
            verify(part("share0").text.indexOf("already added") > 0)
            part("share0").clicked()
            compare(JSON.stringify(root.events), JSON.stringify(["existing 5 backup on nas.local"]))
            compare(stub.created, null)
        }

        function test_typedServerAndBack() {
            part("protocol_nfs").clicked()
            part("hostField").text = "10.0.0.9"
            part("next").clicked()
            compare(flow.step, 2)
            verify(part("shareField").visible, "NFS asks for the export path")
            part("connect").clicked()
            verify(part("signInStatus").text !== "", "an export path is needed")
            part("shareField").text = "/export/media"
            flow.share = "/export/media"
            part("connect").clicked()
            tryCompare(flow, "step", 3)
            compare(stub.signIns[0].spec.protocol, "nfs")
            compare(stub.signIns[0].spec.share, "/export/media")
            // Step back twice (on step 1 the page's own Back takes over), then out: nothing created.
            verify(part("back").visible)
            part("back").clicked()
            compare(flow.step, 2)
            part("back").clicked()
            compare(flow.step, 1)
            verify(!part("back").visible, "step 1 has no step back: the page's Back button closes the flow")
            part("back").clicked()
            compare(JSON.stringify(root.events), JSON.stringify(["closed"]))
            compare(stub.created, null)
        }

        function test_serverWithoutShareList() {
            stub.refuseList = true
            part("server0").clicked()
            part("connect").clicked()
            tryVerify(() => flow.typeShare)
            verify(part("shareField").visible)
            flow.share = "media"
            part("connect").clicked()
            tryCompare(flow, "step", 3)
            compare(stub.signIns[1].spec.share, "media")
        }

        // Issue #196: the standard port is shown, a typed one is kept, and clearing brings it back.
        function typePort(text) {
            const f = part("portField")
            wait(20)  // the flow moves focus to the found servers once they arrive
            f.forceActiveFocus()
            tryVerify(() => f.activeFocus)
            f.selectAll()
            keyClick(Qt.Key_Backspace)
            for (const c of text) keyClick(c)
        }
        function test_standardPort() {
            compare(part("portField").text, "445", "SMB")
            part("protocol_sftp").clicked()
            compare(part("portField").text, "22")
            part("protocol_nfs").clicked()
            compare(part("portField").text, "2049")
            part("protocol_webdav").clicked()
            compare(part("portField").text, "80", "WebDAV without HTTPS")
            part("tlsBox").checked = true
            compare(part("portField").text, "443", "WebDAV with HTTPS")

            typePort("8443")
            part("protocol_ftp").clicked()
            compare(part("portField").text, "8443", "a typed port is kept")
            typePort("")
            part("portField").editingFinished()
            compare(part("portField").text, "21", "clearing brings back the standard port")

            part("hostField").text = "files.example.org"
            part("next").clicked()
            compare(flow.step, 2)
            compare(flow.port, 0, "the standard port is saved as standard")
        }
        // Issue #197: FTPS explicit or implicit, its standard port, and a certificate to trust.
        function test_ftpsTrustsACertificate() {
            part("protocol_ftps").clicked()
            compare(part("portField").text, "21", "explicit FTPS on the FTP port")
            verify(part("ftpsExplicit").primary)
            part("ftpsImplicit").clicked()
            compare(part("portField").text, "990", "implicit FTPS on its own port")
            part("hostField").text = "nas.local"
            part("next").clicked()
            compare(flow.step, 2)
            verify(part("caField").visible, "a CA file can be given")
            part("userField").text = "me"
            part("passwordField").text = "secret"
            part("connect").clicked()
            const note = part("certNote")
            tryVerify(() => note.visible)
            compare(flow.step, 2, "nothing goes on before the certificate is trusted")
            const s0 = stub.signIns[0].spec
            compare(s0.protocol, "ftp")
            verify(s0.tls && s0.implicit_tls)
            compare(s0.port, 0, "the standard port stays standard")
            compare(s0.cert_fingerprint, null)
            compare(findChild(note, "certFingerprint").text, "AB:CD:EF")
            compare(findChild(note, "certSubject").text, "CN=nas")
            verify(findChild(note, "certWhy").text.indexOf("self-signed") >= 0)
            tryVerify(() => findChild(note, "trustCertificate").activeFocus, 1000, "the trust button has focus")
            findChild(note, "trustCertificate").clicked()
            tryCompare(flow, "step", 3)
            compare(stub.signIns[1].spec.cert_fingerprint, "AB:CD:EF")
            compare(flow.spec().cert_fingerprint, "AB:CD:EF", "the folders step connects with it")
            // A new server forgets it.
            part("back").clicked()
            part("back").clicked()
            compare(flow.step, 1)
            compare(flow.spec().cert_fingerprint, null)
        }
        // Issue #198: a server that asks for a client certificate; the certificate described.
        function test_clientCertificate() {
            stub.needCert = true
            part("protocol_ftps").clicked()
            part("hostField").text = "nas.local"
            part("next").clicked()
            part("userField").text = "me"
            part("passwordField").text = "secret"
            verify(!part("clientKeyField").visible && !part("clientPassField").visible, "no certificate yet")
            part("connect").clicked()
            tryVerify(() => part("certNote").visible)
            findChild(part("certNote"), "trustCertificate").clicked()
            tryVerify(() => part("signInStatus").text.indexOf("asks for a client certificate") >= 0)
            compare(flow.step, 2)
            tryVerify(() => part("clientCertField").activeFocus, 1000, "the certificate field has focus")

            part("clientCertField").text = "/home/me/me.p12"
            verify(!part("clientKeyField").visible, "a PKCS#12 file holds its key")
            verify(part("clientPassField").visible)
            part("clientCertField").editingFinished()
            tryVerify(() => part("clientCertInfo").visible && part("clientCertInfo").text.indexOf("passphrase") >= 0)
            part("clientPassField").text = "pw"
            part("clientPassField").editingFinished()
            tryVerify(() => part("clientCertInfo").text.indexOf("Issued to CN=me by CN=Home CA") >= 0)
            compare(stub.certCalls[1].passphrase, "pw")

            part("connect").clicked()
            tryCompare(flow, "step", 3)
            const s = stub.signIns[stub.signIns.length - 1].spec
            compare(s.client_cert, "/home/me/me.p12")
            compare(s.client_key, null)
            compare(s.client_passphrase, "pw")
            compare(s.token, false)

            part("back").clicked()
            part("clientCertField").text = "/home/me/me.pem"
            verify(part("clientKeyField").visible, "a PEM certificate may keep its key in another file")
            part("clientKeyField").text = "/home/me/me.key"
            compare(flow.spec().client_key, "/home/me/me.key")
        }
        // Issue #198: WebDAV with an access token instead of a user name and password.
        function test_webdavToken() {
            part("protocol_webdav").clicked()
            part("hostField").text = "dav.local"
            part("next").clicked()
            compare(flow.step, 2)
            tryVerify(() => part("authPassword").activeFocus, 1000, "the sign-in choice comes first")
            verify(part("userField").visible)
            verify(!part("clientCertField").visible, "no client certificate over plain HTTP")
            part("authToken").clicked()
            verify(!part("userField").visible, "a token needs no user name")
            part("passwordField").text = "bad"
            part("connect").clicked()
            tryVerify(() => part("signInStatus").text.indexOf("Token refused") >= 0)
            compare(stub.signIns[0].spec.token, true)
            compare(stub.signIns[0].spec.user, "")
            tryVerify(() => part("passwordField").activeFocus)
            part("passwordField").text = "tok"
            part("connect").clicked()
            tryCompare(flow, "step", 3)
            compare(stub.signIns[1].password, "tok")
        }
        // Issue #199: S3 on HTTPS by default, the bucket and base folder as its share, the access
        // key ID and secret key, the region and path-style addressing (off for AWS).
        function test_s3() {
            part("protocol_s3").clicked()
            verify(part("tlsBox").checked, "S3 is on HTTPS")
            compare(part("portField").text, "443")
            part("tlsBox").checked = false
            compare(part("portField").text, "80")
            part("tlsBox").checked = true
            part("hostField").text = "storage.local"
            part("next").clicked()
            compare(flow.step, 2)
            verify(part("bucketField").visible && part("regionField").visible)
            verify(part("pathStyleBox").checked, "path-style for a server of one's own")
            verify(!part("authPassword").visible, "no access token for S3")
            part("connect").clicked()
            verify(part("signInStatus").text.indexOf("access key ID") >= 0)
            part("userField").text = "AKID"
            part("passwordField").text = "secret"
            part("connect").clicked()
            verify(part("signInStatus").text.indexOf("bucket") >= 0)
            compare(stub.signIns.length, 0, "nothing tried without a bucket")
            flow.bucket = "media"
            flow.share = "/Movies/"
            part("regionField").text = " eu-1 "
            part("connect").clicked()
            tryVerify(() => part("certNote").visible)
            findChild(part("certNote"), "trustCertificate").clicked()
            tryCompare(flow, "step", 3)
            const s = stub.signIns[stub.signIns.length - 1].spec
            compare(s.protocol, "s3")
            compare(s.share, "media/Movies")
            compare(s.user, "AKID")
            compare(s.region, "eu-1")
            verify(s.tls && s.path_style)
            compare(s.token, false)
            compare(stub.signIns[0].password, "secret")

            part("back").clicked()
            part("back").clicked()
            part("hostField").text = "s3.eu-central-1.amazonaws.com"
            part("next").clicked()
            verify(!part("pathStyleBox").checked, "AWS takes the bucket in the host name")
            part("back").clicked()
            part("protocol_webdav").clicked()
            verify(!part("tlsBox").checked, "WebDAV starts on plain HTTP")
            compare(flow.spec().region, null)
        }
        // Issue #200: an SFTP key's OpenSSH certificate, found next to it or chosen, and shown.
        function test_sftpCertificate() {
            part("protocol_sftp").clicked()
            part("hostField").text = "nas.local"
            part("next").clicked()
            verify(!part("sshCertField").visible, "a certificate goes with a key")
            part("userField").text = "me"
            part("keyField").text = "/home/me/.ssh/id_ed25519"
            part("keyField").editingFinished()
            verify(part("sshCertField").visible)
            tryVerify(() => part("sshCertInfo").visible)
            const info = part("sshCertInfo").text
            verify(info.indexOf("Found next to the key: /home/me/.ssh/id_ed25519-cert.pub") >= 0, info)
            verify(info.indexOf("Certificate for me, admin, valid until") >= 0, info)
            compare(flow.spec().ssh_cert, null, "the one next to the key is found again on each login")
            part("sshCertField").text = "/home/me/old-cert.pub"
            part("sshCertField").editingFinished()
            tryVerify(() => part("sshCertInfo").text.indexOf("expired on 2020-01-02") >= 0)
            compare(part("sshCertInfo").color, Theme.danger)
            compare(flow.spec().ssh_cert, "/home/me/old-cert.pub")
            part("keyField").text = "/home/me/.ssh/id_other"
            part("sshCertField").text = ""
            part("keyField").editingFinished()
            tryVerify(() => !part("sshCertInfo").visible, 1000, "no certificate: nothing shown")
            part("connect").clicked()
            tryVerify(() => stub.signIns.length === 1)
            compare(stub.signIns[0].spec.key_file, "/home/me/.ssh/id_other")
            tryCompare(flow, "step", 3)
            wait(20)  // the Folders step takes the focus
        }
        function test_customAndInvalidPort() {
            part("protocol_sftp").clicked()
            part("hostField").text = "files.example.org"
            typePort("70000")
            part("next").clicked()
            compare(flow.step, 1, "a port above 65535 is refused")
            verify(part("portError").visible)
            typePort("2222")
            verify(!part("portError").visible, "typing clears the message")
            part("next").clicked()
            compare(flow.step, 2)
            compare(flow.port, 2222)
        }
    }
}
