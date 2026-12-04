pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import "SharePorts.js" as SharePorts

// Issue #122: edit a network share. Connection: server and port, share (or export path, or
// base folder), user, the password ("Stored in the keystore", Change… to enter a new one), the
// key file (SFTP, with its OpenSSH certificate, issue #200), HTTPS (WebDAV) and FTPS (FTP: none, explicit or implicit, issue #197) with the
// trusted certificate (Forget) and a CA certificate file, under Security with the client certificate
// (issue #198: its file, key file and passphrase, and who it was issued to and until when);
// WebDAV signs in with a password or an access token. S3 (issue #199): the bucket and the base
// folder in it, the access key ID and secret key, HTTPS, the region and path-style addressing.
// Test connection checks that every folder is found at the
// new place, Save connection stores it (a new password only when it works; a share that turns
// out to be the same server is joined). Folders: what each holds (changing it rescans the folder
// as the new type, after a confirmation), Remove… with a confirmation in the row, + Add folders.
// Remove share… names how many folders and files go.
// `backend` is the core or a test stub: shares(), shareEdit(share, spec, password, save),
// shareFolderContent(source, content), removeLibrary(source), shareRemove(share),
// libraryCall("clientCertificate", {cert, key, passphrase, share}).
FocusScope {
    id: editor
    property var backend: null
    property var shareId: 0
    signal addFoldersRequested(var share, string name)
    signal closed()

    property var info: null
    property bool changePassword: false
    property bool portTyped: false      // issue #196: a port of its own, kept when HTTPS changes
    property bool busy: false
    property string status: ""
    property bool statusBad: false
    property int confirmRow: -1         // the folder row asking to confirm
    property string confirmWhat: ""     // "remove" or a new content type
    property bool confirmShare: false
    // Issue #197: FTP encryption ("none", "explicit", "implicit"), the certificate trusted for the
    // share, and one the server showed that the system does not trust.
    property string ftpsMode: "none"
    property string certFingerprint: ""
    property var certificate: null
    property bool lastSave: false
    // Issue #198: WebDAV with an access token; what the client certificate says.
    property bool token: false
    property var clientInfo: null
    property var sshInfo: null          // issue #200: the SFTP key's OpenSSH certificate
    property var pending: ({ load: 0, edit: 0, action: 0, cert: 0, ssh: 0 })
    function describeSshCertificate() {
        const key = keyField.text.trim()
        if (protocol !== "sftp" || key === "" || !backend) { sshInfo = null; pending.ssh = 0; return }
        pending.ssh = backend.libraryCall("sshCertificate", { key: key, cert: sshCertField.text.trim() })
    }

    readonly property var folders: info ? info.folders : []
    readonly property string protocol: info ? info.protocol : ""
    readonly property int totalFiles: folders.reduce((n, f) => n + (f.files || 0), 0)
    // WebDAV and S3 run over HTTP, with HTTPS a choice.
    readonly property bool overHttp: protocol === "webdav" || protocol === "s3"
    readonly property bool secure: (overHttp && tlsBox.checked) || (protocol === "ftp" && ftpsMode !== "none")
    function useTls() { return overHttp ? tlsBox.checked : protocol === "ftp" && ftpsMode !== "none" }
    // Issue #199: S3's share is the bucket, then the base folder in it.
    function shareOf() {
        if (protocol !== "s3") return shareField.text.trim()
        const prefix = shareField.text.trim().replace(/^\/+|\/+$/g, "")
        return bucketField.text.trim() + (prefix !== "" ? "/" + prefix : "")
    }
    readonly property string passwordLabel: usesToken() ? qsTr("Access token")
        : protocol === "s3" ? qsTr("Secret key")
        : protocol === "sftp" && keyField.text.trim() !== "" ? qsTr("Key passphrase") : qsTr("Password")
    function usesToken() { return protocol === "webdav" && token }
    function isPkcs12(path) { return /\.(p12|pfx)$/i.test(path.trim()) }
    function describeCertificate() {
        const cert = clientCertField.text.trim()
        if (cert === "" || !backend) { clientInfo = null; pending.cert = 0; return }
        pending.cert = backend.libraryCall("clientCertificate", {
            cert: cert,
            key: clientKeyField.visible ? clientKeyField.text.trim() : "",
            passphrase: clientPassField.text,
            share: shareId
        })
    }
    // A password is not a token: switching asks for the new one.
    function setToken(on) {
        if (token === on) return
        token = on
        changePassword = true
        passwordField.text = ""
    }
    function standardPortText() { return SharePorts.text(0, protocol, useTls(), ftpsMode === "implicit") }

    function contentLabel(c) {
        return c === "music" ? qsTr("Music") : c === "audiobooks" ? qsTr("Audiobooks") : qsTr("Movies & shows")
    }
    function nextContent(c) { return c === "video" ? "music" : c === "music" ? "audiobooks" : "video" }
    function load() { if (backend) pending.load = backend.shares() }
    function fill() {
        if (!info) return
        hostField.text = info.host || ""
        tlsBox.checked = !!info.tls
        ftpsMode = info.protocol === "ftp" && info.tls ? (info.implicitTls ? "implicit" : "explicit") : "none"
        certFingerprint = info.certFingerprint || ""
        certificate = null
        caField.text = info.caFile || ""
        portTyped = !!info.port
        portField.text = SharePorts.text(info.port, info.protocol, !!info.tls, !!info.implicitTls)
        const share = info.share || ""
        const slash = share.indexOf("/")
        bucketField.text = info.protocol === "s3" ? (slash < 0 ? share : share.slice(0, slash)) : ""
        shareField.text = info.protocol === "s3" ? (slash < 0 ? "" : share.slice(slash + 1)) : share
        regionField.text = info.region || ""
        pathStyleBox.checked = !!info.pathStyle
        userField.text = info.user || ""
        keyField.text = info.keyFile || ""
        sshCertField.text = info.sshCert || ""
        sshInfo = null
        describeSshCertificate()
        passwordField.text = ""
        changePassword = false
        token = !!info.token
        clientCertField.text = info.clientCert || ""
        clientKeyField.text = info.clientKey || ""
        clientPassField.text = ""
        clientInfo = null
        describeCertificate()
    }
    function spec() {
        return {
            protocol: protocol,
            host: hostField.text.trim(),
            port: SharePorts.parse(portField.text, protocol, useTls(), ftpsMode === "implicit").port,
            share: shareOf(),
            user: protocol === "nfs" || usesToken() ? "" : userField.text.trim(),
            tls: useTls(),
            implicit_tls: protocol === "ftp" && ftpsMode === "implicit",
            cert_fingerprint: secure && certFingerprint !== "" ? certFingerprint : null,
            ca_file: secure && caField.text.trim() !== "" ? caField.text.trim() : null,
            key_file: protocol === "sftp" && keyField.text.trim() !== "" ? keyField.text.trim() : null,
            ssh_cert: protocol === "sftp" && keyField.text.trim() !== "" && sshCertField.text.trim() !== "" ? sshCertField.text.trim() : null,
            client_cert: secure && clientCertField.text.trim() !== "" ? clientCertField.text.trim() : null,
            client_key: secure && clientKeyField.visible && clientKeyField.text.trim() !== "" ? clientKeyField.text.trim() : null,
            // Empty keeps the stored passphrase.
            client_passphrase: secure ? clientPassField.text : "",
            token: usesToken(),
            region: protocol === "s3" && regionField.text.trim() !== "" ? regionField.text.trim() : null,
            path_style: protocol === "s3" && pathStyleBox.checked
        }
    }
    function run(save) {
        if (hostField.text.trim() === "") { status = qsTr("Please enter a server name or address."); statusBad = true; return }
        if (!SharePorts.parse(portField.text, protocol, useTls(), ftpsMode === "implicit").valid) {
            status = qsTr("Please enter a port from 1 to 65535."); statusBad = true; portField.forceActiveFocus(); return
        }
        if (protocol === "s3" && bucketField.text.trim() === "") { status = qsTr("Please enter the bucket."); statusBad = true; bucketField.forceActiveFocus(); return }
        if (protocol === "s3" && userField.text.trim() === "") { status = qsTr("Please enter the access key ID."); statusBad = true; userField.forceActiveFocus(); return }
        busy = true
        statusBad = false
        lastSave = save
        certificate = null
        status = save ? qsTr("Saving…") : qsTr("Testing the connection…")
        pending.edit = backend.shareEdit(shareId, spec(), changePassword ? passwordField.text : "", save)
    }
    function edited(d) {
        busy = false
        // Issue #198: a client certificate or token refused, or the key's passphrase missing.
        if (d.refused) {
            statusBad = true
            status = certInfo.refusalText(d.refused, d.detail) + " " + qsTr("Nothing was saved.")
            const field = d.refused === "token" ? (changePassword ? passwordField : changeButton)
                        : d.refused.indexOf("passphrase") === 0 ? clientPassField : clientCertField
            Qt.callLater(() => field.forceActiveFocus())
            return
        }
        // Issue #197: a certificate the system does not trust: shown, nothing saved.
        if (d.certificate) {
            certificate = d.certificate
            statusBad = true
            status = qsTr("Nothing was saved.")
            Qt.callLater(() => certNote.focusTrust())
            return
        }
        if (d.missing && d.missing.length > 0) {
            statusBad = true
            status = qsTr("Not found at the new place: %1. Nothing was saved.").arg(d.missing.join(", "))
            return
        }
        statusBad = false
        const join = d.joins ? qsTr("“%1” is the same server: saving joins its folders into this share.").arg(d.joins.name) : ""
        if (d.saved) {
            status = d.joins ? qsTr("Saved. The folders of “%1” are now in this share.").arg(d.joins.name) : qsTr("Saved.")
            load()
        } else {
            status = [qsTr("The connection works and every folder is there."), join].filter(s => s !== "").join(" ")
        }
    }
    // Down from the password row, the TLS choice and up to them: the rows that are there.
    function focusBelowPassword() {
        if (protocol === "sftp") keyField.forceActiveFocus()
        else if (overHttp) tlsBox.forceActiveFocus()
        else if (protocol === "ftp") ftpsButtons.itemAt(["none", "explicit", "implicit"].indexOf(ftpsMode)).forceActiveFocus()
        else testButton.forceActiveFocus()
    }
    // Down from HTTPS: S3's region and addressing, then the rest.
    function focusBelowHttps() { if (protocol === "s3") regionField.forceActiveFocus(); else focusBelowTls() }
    function focusBelowTls() { (secure ? (forgetButton.visible ? forgetButton : caField) : testButton).forceActiveFocus() }
    function focusAboveCertificate() {
        if (protocol === "s3") pathStyleBox.forceActiveFocus()
        else if (protocol === "webdav") tlsBox.forceActiveFocus()
        else ftpsButtons.itemAt(["none", "explicit", "implicit"].indexOf(ftpsMode)).forceActiveFocus()
    }
    function focusAboveTest() {
        if (protocol === "nfs") shareField.forceActiveFocus()
        else if (secure) lastSecurityField().forceActiveFocus()
        else if (protocol === "s3") pathStyleBox.forceActiveFocus()
        else if (protocol === "webdav") tlsBox.forceActiveFocus()
        else if (protocol === "ftp") focusAboveCertificate()
        else if (protocol === "sftp") (sshCertField.visible ? sshCertField : keyField).forceActiveFocus()
        else (changePassword ? passwordField : changeButton).forceActiveFocus()
    }
    function lastSecurityField() { return clientPassField.visible ? clientPassField : clientKeyField.visible ? clientKeyField : clientCertField }
    // The rows between the share field and the password: the WebDAV sign-in choice, the user.
    function focusBelowShare() {
        if (protocol === "nfs") testButton.forceActiveFocus()
        else if (protocol === "webdav") (token ? authToken : authPassword).forceActiveFocus()
        else userField.forceActiveFocus()
    }
    function focusPassword() { (changePassword ? passwordField : changeButton).forceActiveFocus() }
    function focusAbovePassword() {
        if (userField.visible) userField.forceActiveFocus()
        else (token ? authToken : authPassword).forceActiveFocus()
    }
    function trustCertificate() {
        certFingerprint = certificate.fingerprint
        certificate = null
        run(lastSave)
    }
    function setFtps(mode) {
        ftpsMode = mode
        if (!portTyped) portField.text = standardPortText()
    }
    function ask(row, what) { confirmShare = false; confirmRow = row; confirmWhat = what }
    function confirm() {
        const f = folders[confirmRow]
        if (!f) return
        busy = true
        pending.action = confirmWhat === "remove" ? backend.removeLibrary(f.sourceId) : backend.shareFolderContent(f.sourceId, confirmWhat)
        confirmRow = -1
    }

    Component.onCompleted: load()

    Connections {
        target: editor.backend
        function onMusicDetailReady(requestId, kind, detail) {
            if (requestId === editor.pending.load && kind === "shares") {
                editor.info = (detail.shares || []).find(s => s.id === editor.shareId) || null
                if (editor.info === null && editor.pending.action !== 0) { editor.closed(); return }
                editor.fill()
            } else if (requestId === editor.pending.edit && kind === "shareEdit") {
                editor.edited(detail)
            } else if (requestId === editor.pending.cert && kind === "clientCertificate") {
                editor.clientInfo = detail
            } else if (requestId === editor.pending.ssh && kind === "sshCertificate") {
                editor.sshInfo = detail
            } else if (requestId === editor.pending.action) {
                editor.busy = false
                editor.load()
            }
        }
        function onLibrariesListed(requestId) {
            if (requestId !== editor.pending.action) return
            editor.busy = false
            editor.load()
        }
        function onRequestFailed(requestId, kind, message) {
            if (requestId === editor.pending.cert) { editor.clientInfo = { refused: "certificateFile", detail: message }; return }
            if (requestId === editor.pending.ssh) { editor.sshInfo = { refused: "certificateFile", detail: message }; return }
            if (requestId !== editor.pending.edit && requestId !== editor.pending.action) return
            editor.busy = false
            editor.statusBad = true
            // A key or certificate refused says why (issue #200); a password just that it was not.
            const withKey = editor.protocol === "sftp" && keyField.text.trim() !== ""
            editor.status = requestId === editor.pending.edit && kind === 1 && !withKey
                ? (editor.protocol === "s3" ? qsTr("The access key ID or secret key was not accepted. The stored secret key stays.")
                                            : qsTr("The password or user name was not accepted. The stored password stays.")) : message
        }
    }

    // The page follows the keyboard focus, so a control reached with the arrows is on screen.
    Connections {
        target: editor.Window.window
        function onActiveFocusItemChanged() {
            const it = editor.Window.activeFocusItem
            let p = it
            while (p && p !== flick.contentItem) p = p.parent
            if (!p) return
            const y = it.mapToItem(flick.contentItem, 0, 0).y
            if (y < flick.contentY) flick.contentY = Math.max(0, y - 16)
            else if (y + it.height > flick.contentY + flick.height)
                flick.contentY = Math.min(flick.contentHeight - flick.height, y + it.height - flick.height + 16)
        }
    }

    Flickable {
        id: flick
        anchors.fill: parent
        contentHeight: col.implicitHeight + 32
        clip: true
        ScrollBar.vertical: ScrollBar {}

        ColumnLayout {
            id: col
            width: Math.min(parent.width, 920)
            spacing: 14

            RowLayout {
                spacing: 12
                Label {
                    Layout.fillWidth: true
                    text: editor.info ? qsTr("Edit %1").arg(editor.info.name) : qsTr("Edit share")
                    color: Theme.text
                    font.pixelSize: Theme.fontTitle
                    font.bold: true
                    elide: Text.ElideRight
                }
            }

            // ---- connection
            Label { text: qsTr("Connection"); color: Theme.textDim; font.pixelSize: Theme.fontLarge }
            GridLayout {
                columns: 2
                columnSpacing: 12
                rowSpacing: 10
                Layout.fillWidth: true

                Label { text: qsTr("Server"); color: Theme.text }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8
                    TextField {
                        id: hostField
                        objectName: "hostField"
                        Layout.fillWidth: true
                        Accessible.name: qsTr("Server")
                        inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhUrlCharactersOnly
                        KeyNavigation.right: portField
                        KeyNavigation.down: editor.protocol === "s3" ? bucketField : shareField
                    }
                    TextField {
                        id: portField
                        objectName: "portField"
                        Layout.preferredWidth: 110
                        placeholderText: qsTr("Port")
                        Accessible.name: qsTr("Port")
                        inputMethodHints: Qt.ImhDigitsOnly
                        validator: RegularExpressionValidator { regularExpression: /[0-9]{0,5}/ }
                        // Typing keeps the port; clearing the field brings back the standard one.
                        onTextEdited: editor.portTyped = text.trim() !== ""
                        onEditingFinished: if (text.trim() === "") text = editor.standardPortText()
                        KeyNavigation.left: hostField
                        KeyNavigation.down: editor.protocol === "s3" ? bucketField : shareField
                    }
                }
                // Issue #199: S3, the bucket.
                Label { visible: bucketField.visible; text: qsTr("Bucket"); color: Theme.text }
                TextField {
                    id: bucketField
                    objectName: "bucketField"
                    visible: editor.protocol === "s3"
                    Layout.fillWidth: true
                    Accessible.name: qsTr("Bucket")
                    inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText
                    KeyNavigation.up: hostField
                    KeyNavigation.down: shareField
                }
                Label {
                    text: editor.protocol === "smb" ? qsTr("Share") : editor.protocol === "nfs" ? qsTr("Export path") : qsTr("Base folder (optional)")
                    color: Theme.text
                }
                TextField {
                    id: shareField
                    objectName: "shareField"
                    Layout.fillWidth: true
                    Accessible.name: editor.protocol === "smb" ? qsTr("Share") : editor.protocol === "nfs" ? qsTr("Export path") : qsTr("Base folder")
                    placeholderText: editor.protocol === "s3" ? qsTr("A folder in the bucket, e.g. Movies") : ""
                    inputMethodHints: Qt.ImhNoAutoUppercase
                    KeyNavigation.up: editor.protocol === "s3" ? bucketField : hostField
                    Keys.onDownPressed: editor.focusBelowShare()
                }
                // Issue #198: WebDAV signs in with a password or an access token.
                Label { visible: editor.protocol === "webdav"; text: qsTr("Sign in with"); color: Theme.text }
                RowLayout {
                    visible: editor.protocol === "webdav"
                    spacing: 8
                    FocusButton {
                        id: authPassword
                        objectName: "authPassword"
                        text: qsTr("Password")
                        primary: !editor.token
                        Accessible.name: qsTr("Sign in with a password")
                        KeyNavigation.up: shareField
                        KeyNavigation.right: authToken
                        Keys.onDownPressed: editor.token ? editor.focusPassword() : userField.forceActiveFocus()
                        onClicked: editor.setToken(false)
                    }
                    FocusButton {
                        id: authToken
                        objectName: "authToken"
                        text: qsTr("Access token")
                        primary: editor.token
                        Accessible.name: qsTr("Sign in with an access token")
                        KeyNavigation.up: shareField
                        KeyNavigation.left: authPassword
                        Keys.onDownPressed: editor.token ? editor.focusPassword() : userField.forceActiveFocus()
                        onClicked: editor.setToken(true)
                    }
                }
                Label { visible: userField.visible; text: editor.protocol === "s3" ? qsTr("Access key ID") : qsTr("User name"); color: Theme.text }
                TextField {
                    id: userField
                    objectName: "userField"
                    visible: editor.protocol !== "nfs" && !editor.usesToken()
                    Layout.fillWidth: true
                    Accessible.name: editor.protocol === "s3" ? qsTr("Access key ID") : qsTr("User name")
                    inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText
                    Keys.onUpPressed: editor.protocol === "webdav" ? authPassword.forceActiveFocus() : shareField.forceActiveFocus()
                    Keys.onDownPressed: editor.focusPassword()
                }
                Label {
                    visible: editor.protocol !== "nfs"
                    text: editor.passwordLabel
                    color: Theme.text
                }
                RowLayout {
                    visible: editor.protocol !== "nfs"
                    Layout.fillWidth: true
                    spacing: 10
                    Label {
                        visible: !editor.changePassword
                        text: qsTr("Stored in the keystore")
                        color: Theme.textDim
                    }
                    FocusButton {
                        id: changeButton
                        objectName: "changePassword"
                        visible: !editor.changePassword
                        text: qsTr("Change…")
                        Keys.onUpPressed: editor.focusAbovePassword()
                        Keys.onDownPressed: editor.focusBelowPassword()
                        onClicked: { editor.changePassword = true; passwordField.forceActiveFocus() }
                    }
                    TextField {
                        id: passwordField
                        objectName: "passwordField"
                        visible: editor.changePassword
                        Layout.fillWidth: true
                        echoMode: TextInput.Password
                        placeholderText: editor.usesToken() ? qsTr("New access token; kept only when it works")
                                       : editor.protocol === "s3" ? qsTr("New secret key; kept only when it works") : qsTr("New password; kept only when it works")
                        Accessible.name: editor.usesToken() ? qsTr("New access token") : editor.protocol === "s3" ? qsTr("New secret key") : qsTr("New password")
                        inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText
                        Keys.onUpPressed: editor.focusAbovePassword()
                        Keys.onDownPressed: editor.focusBelowPassword()
                        onAccepted: editor.run(false)
                    }
                }
                Label { visible: editor.protocol === "sftp"; text: qsTr("Key file (optional)"); color: Theme.text }
                TextField {
                    id: keyField
                    objectName: "keyField"
                    visible: editor.protocol === "sftp"
                    Layout.fillWidth: true
                    Accessible.name: qsTr("Key file")
                    inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText
                    KeyNavigation.up: editor.changePassword ? passwordField : changeButton
                    KeyNavigation.down: sshCertField.visible ? sshCertField : testButton
                    onEditingFinished: editor.describeSshCertificate()
                }
                // Issue #200: an OpenSSH user certificate for the key.
                Label { visible: sshCertField.visible; text: qsTr("Certificate (optional)"); color: Theme.text }
                TextField {
                    id: sshCertField
                    objectName: "sshCertField"
                    visible: editor.protocol === "sftp" && keyField.text.trim() !== ""
                    Layout.fillWidth: true
                    placeholderText: qsTr("The key's -cert.pub next to it is used by itself; or choose one")
                    Accessible.name: qsTr("SSH certificate file")
                    inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText
                    KeyNavigation.up: keyField
                    KeyNavigation.down: testButton
                    onEditingFinished: editor.describeSshCertificate()
                }
                ClientCertificateInfo {
                    objectName: "sshCertInfo"
                    Layout.columnSpan: 2
                    info: sshCertField.visible ? editor.sshInfo : null
                    chosen: sshCertField.text.trim() !== ""
                }
                Item { visible: editor.overHttp; Layout.preferredWidth: 1 }
                CheckBox {
                    id: tlsBox
                    visible: editor.overHttp
                    text: qsTr("Use HTTPS")
                    KeyNavigation.up: editor.changePassword ? passwordField : changeButton
                    Keys.onDownPressed: editor.focusBelowHttps()
                    objectName: "tlsBox"
                    onCheckedChanged: if (!editor.portTyped) portField.text = editor.standardPortText()
                    contentItem: Label { text: tlsBox.text; color: Theme.text; leftPadding: tlsBox.indicator.width + 8; verticalAlignment: Text.AlignVCenter }
                }
                // Issue #199: S3's region and addressing.
                Label { visible: regionField.visible; text: qsTr("Region (optional)"); color: Theme.text }
                TextField {
                    id: regionField
                    objectName: "regionField"
                    visible: editor.protocol === "s3"
                    Layout.fillWidth: true
                    placeholderText: qsTr("us-east-1 when empty; most servers of your own take any")
                    Accessible.name: qsTr("Region")
                    inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText
                    KeyNavigation.up: tlsBox
                    KeyNavigation.down: pathStyleBox
                }
                Item { visible: pathStyleBox.visible; Layout.preferredWidth: 1 }
                CheckBox {
                    id: pathStyleBox
                    objectName: "pathStyleBox"
                    visible: editor.protocol === "s3"
                    text: qsTr("Path-style addressing (most servers; not AWS)")
                    Accessible.description: qsTr("The bucket goes in the path (server/bucket) instead of the server name (bucket.server).")
                    KeyNavigation.up: regionField
                    Keys.onDownPressed: editor.focusBelowTls()
                    contentItem: Label { text: pathStyleBox.text; color: Theme.text; leftPadding: pathStyleBox.indicator.width + 8; verticalAlignment: Text.AlignVCenter }
                }
                // Issue #197: FTP without encryption, or FTPS explicit or implicit.
                Label { visible: editor.protocol === "ftp"; text: qsTr("Encryption"); color: Theme.text }
                RowLayout {
                    visible: editor.protocol === "ftp"
                    spacing: 8
                    Repeater {
                        id: ftpsButtons
                        model: [{ key: "none", label: qsTr("None") }, { key: "explicit", label: qsTr("FTPS explicit") },
                                { key: "implicit", label: qsTr("FTPS implicit") }]
                        FocusButton {
                            required property var modelData
                            required property int index
                            objectName: "ftps_" + modelData.key
                            text: modelData.label
                            primary: editor.ftpsMode === modelData.key
                            Accessible.role: Accessible.RadioButton
                            Accessible.checked: primary
                            KeyNavigation.left: index > 0 ? ftpsButtons.itemAt(index - 1) : null
                            KeyNavigation.right: index < 2 ? ftpsButtons.itemAt(index + 1) : null
                            Keys.onUpPressed: (editor.changePassword ? passwordField : changeButton).forceActiveFocus()
                            Keys.onDownPressed: editor.focusBelowTls()
                            onClicked: editor.setFtps(modelData.key)
                        }
                    }
                }
                // Issues #197, #198: the certificate trusted for this share, a CA file and the client
                // certificate.
                Label {
                    visible: editor.secure
                    Layout.columnSpan: 2
                    Layout.topMargin: 6
                    text: qsTr("Security")
                    color: Theme.textDim
                    font.bold: true
                    Accessible.role: Accessible.Heading
                }
                Label { visible: editor.secure; text: qsTr("Certificate"); color: Theme.text }
                RowLayout {
                    visible: editor.secure
                    Layout.fillWidth: true
                    spacing: 10
                    Label {
                        objectName: "trustedCertificate"
                        Layout.fillWidth: true
                        wrapMode: Text.WrapAnywhere
                        color: Theme.textDim
                        font.pixelSize: Theme.fontSmall
                        text: editor.certFingerprint !== "" ? qsTr("Trusted for this share: %1").arg(editor.certFingerprint)
                                                           : qsTr("Checked by your system")
                    }
                    FocusButton {
                        id: forgetButton
                        objectName: "forgetCertificate"
                        visible: editor.certFingerprint !== ""
                        text: qsTr("Forget")
                        Accessible.description: qsTr("Stop trusting this certificate; Save connection to keep the change")
                        Keys.onUpPressed: editor.focusAboveCertificate()
                        KeyNavigation.down: caField
                        onClicked: {
                            editor.certFingerprint = ""
                            editor.statusBad = false
                            editor.status = qsTr("The certificate is no longer trusted once you save the connection.")
                            caField.forceActiveFocus()
                        }
                    }
                }
                Label { visible: editor.secure; text: qsTr("CA certificate (optional)"); color: Theme.text }
                TextField {
                    id: caField
                    objectName: "caField"
                    visible: editor.secure
                    Layout.fillWidth: true
                    placeholderText: qsTr("For a server signed by your own authority: a PEM file")
                    Accessible.name: qsTr("CA certificate file")
                    inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText
                    Keys.onUpPressed: forgetButton.visible ? forgetButton.forceActiveFocus() : editor.focusAboveCertificate()
                    KeyNavigation.down: clientCertField
                }
                Label { visible: editor.secure; text: qsTr("Client certificate (optional)"); color: Theme.text }
                TextField {
                    id: clientCertField
                    objectName: "clientCertField"
                    visible: editor.secure
                    Layout.fillWidth: true
                    placeholderText: qsTr("For a server that asks who you are: a PEM file with its key, or .p12/.pfx")
                    Accessible.name: qsTr("Client certificate file")
                    inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText
                    KeyNavigation.up: caField
                    Keys.onDownPressed: (clientKeyField.visible ? clientKeyField : clientPassField.visible ? clientPassField : testButton).forceActiveFocus()
                    onEditingFinished: editor.describeCertificate()
                }
                Label { visible: clientKeyField.visible; text: qsTr("Key file (optional)"); color: Theme.text }
                TextField {
                    id: clientKeyField
                    objectName: "clientKeyField"
                    visible: editor.secure && clientCertField.text.trim() !== "" && !editor.isPkcs12(clientCertField.text)
                    Layout.fillWidth: true
                    placeholderText: qsTr("When the key is not in the certificate's file")
                    Accessible.name: qsTr("Client certificate key file")
                    inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText
                    KeyNavigation.up: clientCertField
                    KeyNavigation.down: clientPassField
                    onEditingFinished: editor.describeCertificate()
                }
                Label { visible: clientPassField.visible; text: qsTr("Passphrase"); color: Theme.text }
                TextField {
                    id: clientPassField
                    objectName: "clientPassField"
                    visible: editor.secure && clientCertField.text.trim() !== ""
                    Layout.fillWidth: true
                    echoMode: TextInput.Password
                    placeholderText: editor.info && editor.info.clientCert ? qsTr("Empty keeps the stored passphrase") : qsTr("Empty if the key has none")
                    Accessible.name: qsTr("Client certificate passphrase")
                    inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText
                    Keys.onUpPressed: (clientKeyField.visible ? clientKeyField : clientCertField).forceActiveFocus()
                    KeyNavigation.down: testButton
                    onEditingFinished: editor.describeCertificate()
                    onAccepted: editor.run(false)
                }
                ClientCertificateInfo {
                    id: certInfo
                    objectName: "clientCertInfo"
                    Layout.columnSpan: 2
                    info: editor.secure && clientCertField.text.trim() !== "" ? editor.clientInfo : null
                }
            }
            RowLayout {
                spacing: 12
                FocusButton {
                    id: testButton
                    objectName: "test"
                    text: qsTr("Test connection")
                    enabled: !editor.busy
                    KeyNavigation.right: saveButton
                    Keys.onUpPressed: editor.focusAboveTest()
                    Keys.onDownPressed: editor.folders.length > 0 ? folderRows.itemAt(0).forceActiveFocus() : addButton.forceActiveFocus()
                    onClicked: editor.run(false)
                }
                FocusButton {
                    id: saveButton
                    objectName: "save"
                    primary: true
                    text: qsTr("Save connection")
                    enabled: !editor.busy
                    KeyNavigation.left: testButton
                    KeyNavigation.right: cancelButton
                    Keys.onDownPressed: editor.folders.length > 0 ? folderRows.itemAt(0).forceActiveFocus() : addButton.forceActiveFocus()
                    onClicked: editor.run(true)
                }
                FocusButton {
                    id: cancelButton
                    objectName: "cancel"
                    text: qsTr("Cancel")
                    KeyNavigation.left: saveButton
                    Keys.onDownPressed: editor.folders.length > 0 ? folderRows.itemAt(0).forceActiveFocus() : addButton.forceActiveFocus()
                    onClicked: { editor.fill(); editor.status = "" }
                }
            }
            CertificateNote {
                id: certNote
                objectName: "certNote"
                Layout.fillWidth: true
                certificate: editor.certificate
                onUpRequested: testButton.forceActiveFocus()
                onTrust: editor.trustCertificate()
            }
            Label {
                objectName: "status"
                visible: editor.status !== ""
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                text: editor.status
                color: editor.statusBad ? Theme.focus : Theme.textDim
                Accessible.role: Accessible.StaticText
                Accessible.name: text
            }

            // ---- folders
            RowLayout {
                Layout.topMargin: 12
                spacing: 12
                Label { text: qsTr("Folders"); color: Theme.textDim; font.pixelSize: Theme.fontLarge; Layout.fillWidth: true }
                FocusButton {
                    id: addButton
                    objectName: "addFolders"
                    glyph: "+"
                    text: qsTr("Add folders")
                    KeyNavigation.up: testButton
                    Keys.onDownPressed: editor.folders.length > 0 ? folderRows.itemAt(0).forceActiveFocus() : removeShareButton.forceActiveFocus()
                    onClicked: editor.addFoldersRequested(editor.shareId, editor.info ? editor.info.name : "")
                }
            }
            Repeater {
                id: folderRows
                model: editor.folders
                FocusScope {
                    id: row
                    required property var modelData
                    required property int index
                    readonly property bool asking: editor.confirmRow === index
                    Layout.fillWidth: true
                    implicitHeight: rowBox.implicitHeight
                    Rectangle {
                        id: rowBox
                        width: parent.width
                        implicitHeight: rowCol.implicitHeight + 16
                        radius: 8
                        color: row.activeFocus ? Theme.surfaceHi : Theme.surface
                        ColumnLayout {
                            id: rowCol
                            x: 12; y: 8
                            width: parent.width - 24
                            spacing: 8
                            RowLayout {
                                spacing: 12
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 1
                                    Label { text: row.modelData.name; color: Theme.text; font.pixelSize: Theme.fontBody; elide: Text.ElideRight; Layout.fillWidth: true }
                                    Label {
                                        text: (row.modelData.root || "/") + "  ·  " + (row.modelData.scanning ? qsTr("scanning…") : qsTr("%n file(s)", "", row.modelData.files || 0))
                                        color: Theme.textDim
                                        font.pixelSize: Theme.fontSmall
                                        elide: Text.ElideMiddle
                                        Layout.fillWidth: true
                                    }
                                }
                                FocusButton {
                                    id: typeButton
                                    objectName: "type" + row.index
                                    focus: true
                                    enabled: !editor.busy
                                    text: editor.contentLabel(row.modelData.content)
                                    Accessible.description: qsTr("What %1 holds; press to change").arg(row.modelData.name)
                                    KeyNavigation.right: removeButton
                                    Keys.onUpPressed: row.index === 0 ? addButton.forceActiveFocus() : folderRows.itemAt(row.index - 1).forceActiveFocus()
                                    Keys.onDownPressed: row.index === folderRows.count - 1 ? removeShareButton.forceActiveFocus() : folderRows.itemAt(row.index + 1).forceActiveFocus()
                                    onClicked: editor.ask(row.index, editor.nextContent(row.asking && editor.confirmWhat !== "remove" ? editor.confirmWhat : row.modelData.content))
                                }
                                FocusButton {
                                    id: removeButton
                                    objectName: "remove" + row.index
                                    enabled: !editor.busy
                                    text: qsTr("Remove…")
                                    Accessible.description: row.modelData.name
                                    KeyNavigation.left: typeButton
                                    Keys.onUpPressed: row.index === 0 ? addButton.forceActiveFocus() : folderRows.itemAt(row.index - 1).forceActiveFocus()
                                    Keys.onDownPressed: row.index === folderRows.count - 1 ? removeShareButton.forceActiveFocus() : folderRows.itemAt(row.index + 1).forceActiveFocus()
                                    onClicked: { editor.ask(row.index, "remove"); keepButton.forceActiveFocus() }
                                }
                            }
                            RowLayout {
                                visible: row.asking
                                spacing: 10
                                Label {
                                    objectName: "question" + row.index
                                    Layout.fillWidth: true
                                    wrapMode: Text.Wrap
                                    color: Theme.text
                                    text: editor.confirmWhat === "remove"
                                          ? qsTr("Remove “%1”? Its titles leave the library and saved copies of its files on this computer are deleted. The files on the server stay.").arg(row.modelData.name)
                                          : qsTr("Treat “%1” as %2? It is scanned again; its titles move there, and their play state and saved copies go.").arg(row.modelData.name).arg(editor.contentLabel(editor.confirmWhat))
                                }
                                FocusButton {
                                    id: keepButton
                                    objectName: "keep" + row.index
                                    text: qsTr("Keep")
                                    KeyNavigation.right: confirmButton
                                    onClicked: { editor.confirmRow = -1; typeButton.forceActiveFocus() }
                                }
                                FocusButton {
                                    id: confirmButton
                                    objectName: "confirm" + row.index
                                    primary: true
                                    text: editor.confirmWhat === "remove" ? qsTr("Remove folder") : qsTr("Change to %1").arg(editor.contentLabel(editor.confirmWhat))
                                    KeyNavigation.left: keepButton
                                    onClicked: editor.confirm()
                                }
                            }
                        }
                    }
                }
            }
            Label {
                visible: editor.folders.length === 0 && editor.info !== null
                text: qsTr("No folders yet.")
                color: Theme.textDim
            }

            // ---- removing the share
            FocusButton {
                id: removeShareButton
                objectName: "removeShare"
                Layout.topMargin: 12
                text: qsTr("Remove share…")
                enabled: !editor.busy && editor.info !== null
                KeyNavigation.up: editor.folders.length > 0 ? folderRows.itemAt(editor.folders.length - 1) : addButton
                onClicked: { editor.confirmRow = -1; editor.confirmShare = true; keepShareButton.forceActiveFocus() }
            }
            RowLayout {
                visible: editor.confirmShare
                spacing: 10
                Label {
                    objectName: "shareQuestion"
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    color: Theme.text
                    text: qsTr("Remove “%1”? Its %2 and %3 leave the library, saved copies on this computer are deleted, and its password leaves the keystore. The files on the server stay.")
                          .arg(editor.info ? editor.info.name : "")
                          .arg(qsTr("%n folder(s)", "", editor.folders.length))
                          .arg(qsTr("%n file(s)", "", editor.totalFiles))
                }
                FocusButton {
                    id: keepShareButton
                    objectName: "keepShare"
                    text: qsTr("Keep")
                    KeyNavigation.right: confirmShareButton
                    onClicked: { editor.confirmShare = false; removeShareButton.forceActiveFocus() }
                }
                FocusButton {
                    id: confirmShareButton
                    objectName: "confirmRemoveShare"
                    primary: true
                    text: qsTr("Remove share")
                    KeyNavigation.left: keepShareButton
                    onClicked: { editor.confirmShare = false; editor.busy = true; editor.pending.action = editor.backend.shareRemove(editor.shareId) }
                }
            }
        }
    }
}
