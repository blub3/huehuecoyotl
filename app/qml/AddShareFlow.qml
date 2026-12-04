pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import "SharePorts.js" as SharePorts

// Issue #121: adding a network share in three steps.
//  1 Server: the servers found on the network (a note on those already added), or a protocol
//    and a server typed by hand.
//  2 Sign in: user and password (SFTP: or a key, Ed25519, ECDSA or RSA, with an optional OpenSSH
//    certificate, found next to the key or chosen, issue #200; empty for a guest); an SMB server then lists
//    its shares, NFS asks for the export path, the others take an optional base folder. The
//    connection is tested here. SFTP shows the server's key fingerprint to trust; FTPS and
//    WebDAV over HTTPS show a certificate the system does not trust, to trust for this share
//    (issue #197). Their Security section takes an optional CA certificate file and a client
//    certificate with its key's passphrase (issue #198, which shows who it was issued to and
//    until when); WebDAV signs in with a password or an access token. S3 (issue #199) takes an
//    access key ID and secret key, the bucket, an optional base folder in it (the share is
//    "bucket/prefix"), the region and path-style addressing; HTTPS is on unless turned off.
//  3 Folders: ShareFolderBrowser; the share is created with the first folders added, so
//    leaving earlier keeps nothing, no password either.
// A server and share already in the library leads to that share's "Add folders" instead
// (`openExisting`). `backend` is the core or a test stub: discover(), shares(),
// shareSignIn(spec, password), shareBrowse(...), shareCreate(...), and libraryCall
// ("clientCertificate", {cert, key, passphrase}) for a client certificate (issue #198).
FocusScope {
    id: flow
    property var backend: null
    signal openExisting(var share, string name)
    signal finished()
    signal closed()

    property int step: 1
    property string protocol: "smb"
    property string host: ""
    property int port: 0
    property bool tls: false
    property bool implicitTls: false   // issue #197: FTPS implicit (990) instead of explicit
    property string certFingerprint: "" // a certificate trusted in the Sign in step
    property var certificate: null      // the certificate the server showed, not yet trusted
    property bool token: false          // issue #198: WebDAV signs in with an access token
    property var clientInfo: null       // issue #198: what the chosen client certificate says
    property var sshInfo: null          // issue #200: the SFTP key's OpenSSH certificate
    property bool portTyped: false  // issue #196: a port the user typed survives protocol changes
    property string portError: ""
    property var servers: []
    property bool searching: false
    property var known: []          // Core.shares().shares
    property var smbShares: []      // step 2 on an SMB server: [{name, existing}]
    property bool typeShare: false  // the server did not list its shares: type one
    property string share: ""       // SMB share, NFS export, base folder of the others
    property string bucket: ""      // issue #199: S3, the bucket (`share` is the base folder in it)
    property string hostKey: ""
    property bool busy: false
    property string status: ""
    property var pending: ({ discover: 0, shares: 0, signIn: 0, cert: 0, ssh: 0 })

    readonly property var protocols: [
        { key: "smb", label: "SMB" }, { key: "nfs", label: "NFS" }, { key: "webdav", label: "WebDAV" },
        { key: "ftp", label: "FTP" }, { key: "ftps", label: "FTPS" }, { key: "sftp", label: "SFTP" },
        { key: "s3", label: "S3" }
    ]
    // FTPS is FTP with TLS for the core. (A function too: in onProtocolChanged the property may
    // not have been updated yet.)
    function coreOf(p) { return p === "ftps" ? "ftp" : p }
    readonly property string coreProtocol: coreOf(protocol)
    // WebDAV and S3 run over HTTP, with HTTPS a choice.
    function overHttp(p) { return p === "webdav" || p === "s3" }
    readonly property bool secure: protocol === "ftps" || (overHttp(protocol) && tls)
    // Issue #199: S3's share is the bucket, then the base folder in it.
    function shareOf() {
        if (protocol !== "s3") return share.trim()
        const prefix = share.trim().replace(/^\/+|\/+$/g, "")
        return bucket.trim() + (prefix !== "" ? "/" + prefix : "")
    }
    readonly property string protocolLabel: (protocols.find(p => p.key === protocol) || { label: "" }).label

    function spec() {
        return {
            protocol: coreOf(protocol),
            host: host.trim(),
            port: port,
            share: shareOf(),
            user: protocol === "nfs" || usesToken() ? "" : userField.text.trim(),
            tls: (overHttp(protocol) && tls) || protocol === "ftps",
            implicit_tls: protocol === "ftps" && implicitTls,
            cert_fingerprint: secure && certFingerprint !== "" ? certFingerprint : null,
            ca_file: secure && caField.text.trim() !== "" ? caField.text.trim() : null,
            key_file: protocol === "sftp" && keyField.text.trim() !== "" ? keyField.text.trim() : null,
            ssh_cert: protocol === "sftp" && keyField.text.trim() !== "" && sshCertField.text.trim() !== "" ? sshCertField.text.trim() : null,
            client_cert: secure && clientCertField.text.trim() !== "" ? clientCertField.text.trim() : null,
            client_key: secure && clientKeyField.visible && clientKeyField.text.trim() !== "" ? clientKeyField.text.trim() : null,
            client_passphrase: secure && clientCertField.text.trim() !== "" ? clientPassField.text : "",
            token: usesToken(),
            region: protocol === "s3" && regionField.text.trim() !== "" ? regionField.text.trim() : null,
            path_style: protocol === "s3" && pathStyleBox.checked,
            path: "",
            name: "",
            content: "video"
        }
    }
    function password() { return protocol === "nfs" ? "" : passwordField.text }
    readonly property string passwordLabel: usesToken() ? qsTr("Access token")
        : protocol === "s3" ? qsTr("Secret key")
        : protocol === "sftp" && keyField.text.trim() !== "" ? qsTr("Key passphrase") : qsTr("Password")
    function usesToken() { return protocol === "webdav" && token }
    // Issue #198: a PKCS#12 file holds its key; a PEM certificate may keep it in a file of its own.
    function isPkcs12(path) { return /\.(p12|pfx)$/i.test(path.trim()) }
    function describeCertificate() {
        const cert = clientCertField.text.trim()
        if (cert === "" || !backend) { clientInfo = null; pending.cert = 0; return }
        pending.cert = backend.libraryCall("clientCertificate", {
            cert: cert,
            key: clientKeyField.visible ? clientKeyField.text.trim() : "",
            passphrase: clientPassField.text
        })
    }
    // Issue #200: the OpenSSH certificate the key would log in with (chosen, or next to the key).
    function describeSshCertificate() {
        const key = keyField.text.trim()
        if (protocol !== "sftp" || key === "" || !backend) { sshInfo = null; pending.ssh = 0; return }
        pending.ssh = backend.libraryCall("sshCertificate", { key: key, cert: sshCertField.text.trim() })
    }
    // Up and down through the visible fields of step 2.
    function step2Move(item, delta, e) {
        const list = [authPassword, userField, passwordField, keyField, sshCertField, bucketField, shareField, regionField, pathStyleBox, caField,
                      clientCertField, clientKeyField, clientPassField, connectButton].filter(i => i.visible)
        const i = list.indexOf(item === authToken ? authPassword : item)
        if (i + delta < 0) { upFromTop(e); return }
        if (i + delta >= list.length) { e.accepted = false; return }
        const to = list[i + delta]
        ;(to === authPassword && flow.token ? authToken : to).forceActiveFocus()
    }
    // Issue #196: the port field shows the standard port of the protocol (and HTTPS for WebDAV).
    function showStandardPort() {
        if (!portTyped) portField.text = SharePorts.text(0, coreOf(protocol), stepTls(), implicitTls)
    }
    // The TLS choice of step 1 (HTTPS for WebDAV; FTPS always).
    function stepTls() { return protocol === "ftps" || (overHttp(protocol) && tlsBox.checked) }
    // S3 is on HTTPS unless turned off (WebDAV leaves it off, as servers at home mostly are).
    onProtocolChanged: { tlsBox.checked = protocol === "s3"; showStandardPort() }
    onImplicitTlsChanged: showStandardPort()
    function knownName(id) {
        const s = known.find(k => k.id === id)
        return s ? s.name : ""
    }
    function alreadyAdded(server) {
        const h = (server.host || "").toLowerCase()
        return known.some(k => k.protocol === server.protocol && (k.host || "").toLowerCase() === h)
    }

    function goTo(n) {
        step = n
        status = ""
        busy = false
        if (n <= 2) { hostKey = ""; certificate = null }
        if (n === 1) { smbShares = []; typeShare = false; share = ""; bucket = ""; certFingerprint = "" }
        if (n === 3) { folders.chosen = []; folders.browse("/") }
        Qt.callLater(focusStep)
    }
    function focusStep() {
        if (step === 1) (servers.length > 0 ? serverList : protoRow).forceActiveFocus()
        else if (step === 2) (protocol === "nfs" ? shareField : protocol === "webdav" ? (token ? authToken : authPassword) : userField).forceActiveFocus()
        else folders.focusFirst()
    }
    // Up from the top of a step: the step back button, else on to the page (its Back button).
    function upFromTop(e) {
        if (backButton.visible) backButton.forceActiveFocus()
        else e.accepted = false
    }
    function back() {
        if (step === 1) flow.closed()
        else goTo(step - 1)
    }

    // Step 1
    function useServer(s) {
        protocol = s.protocol
        host = s.host
        implicitTls = false
        const def = SharePorts.standard(s.protocol, !!s.tls, false)
        port = s.port && s.port !== def ? s.port : 0
        tls = !!s.tls
        goTo(2)
    }
    function next() {
        if (hostField.text.trim() === "") { status = qsTr("Please enter a server name or address."); return }
        const p = SharePorts.parse(portField.text, coreOf(protocol), stepTls(), implicitTls)
        if (!p.valid) { portError = qsTr("Please enter a port from 1 to 65535."); portField.forceActiveFocus(); return }
        host = hostField.text.trim()
        port = p.port
        tls = overHttp(protocol) && tlsBox.checked
        // Issue #199: AWS takes the bucket in the host name; most other servers in the path.
        if (protocol === "s3") pathStyleBox.checked = !/(^|\.)amazonaws\.com$/i.test(host)
        goTo(2)
    }

    // Step 2
    function signIn() {
        if (protocol === "nfs" && share.trim() === "") { status = qsTr("Please enter the export path."); return }
        if (protocol === "smb" && typeShare && share.trim() === "") { status = qsTr("Please enter the name of the share."); return }
        if (protocol === "s3" && userField.text.trim() === "") { status = qsTr("Please enter the access key ID."); userField.forceActiveFocus(); return }
        if (protocol === "s3" && bucket.trim() === "") { status = qsTr("Please enter the bucket."); bucketField.forceActiveFocus(); return }
        busy = true
        status = qsTr("Connecting…")
        pending.signIn = backend.shareSignIn(spec(), password())
    }
    function trustCertificate() {
        certFingerprint = certificate.fingerprint
        certificate = null
        signIn()
    }
    function chooseShare(s) {
        if (s.existing !== null && s.existing !== undefined) { flow.openExisting(s.existing, knownName(s.existing)); return }
        share = s.name
        signIn()
    }
    function signedIn(d) {
        busy = false
        if (d.shares !== undefined) {
            smbShares = d.shares
            status = d.shares.length === 0 ? qsTr("This server offers no shares to this user.") : ""
            Qt.callLater(() => (d.shares.length > 0 ? shareList : userField).forceActiveFocus())
            return
        }
        // Issue #198: a client certificate or token refused, or the key's passphrase missing.
        if (d.refused) {
            status = certInfo.refusalText(d.refused, d.detail)
            const field = d.refused === "token" ? passwordField
                        : d.refused.indexOf("passphrase") === 0 ? clientPassField : clientCertField
            Qt.callLater(() => field.forceActiveFocus())
            return
        }
        // Issue #197: a certificate the system does not trust, to trust or not.
        if (d.certificate) {
            certificate = d.certificate
            status = ""
            Qt.callLater(() => certNote.focusTrust())
            return
        }
        if (d.existing !== null && d.existing !== undefined) { flow.openExisting(d.existing, knownName(d.existing)); return }
        hostKey = d.hostKey || ""
        if (hostKey === "") goTo(3)
        else { status = ""; Qt.callLater(() => trustButton.forceActiveFocus()) }
    }

    Component.onCompleted: {
        showStandardPort()
        if (!backend) return
        searching = true
        pending.discover = backend.discover()
        pending.shares = backend.shares()
        Qt.callLater(focusStep)
    }
    onActiveFocusChanged: if (activeFocus) Qt.callLater(focusStep)

    Connections {
        target: flow.backend
        function onServersDiscovered(requestId, list) {
            if (requestId !== flow.pending.discover) return
            flow.searching = false
            flow.servers = list
            if (flow.step === 1 && !hostField.activeFocus) Qt.callLater(flow.focusStep)
        }
        function onMusicDetailReady(requestId, kind, detail) {
            if (requestId === flow.pending.shares && kind === "shares") flow.known = detail.shares || []
            else if (requestId === flow.pending.signIn && kind === "shareSignIn") flow.signedIn(detail)
            else if (requestId === flow.pending.cert && kind === "clientCertificate") flow.clientInfo = detail
            else if (requestId === flow.pending.ssh && kind === "sshCertificate") flow.sshInfo = detail
        }
        function onRequestFailed(requestId, kind, message) {
            if (requestId === flow.pending.discover) { flow.searching = false; return }
            if (requestId === flow.pending.cert) { flow.clientInfo = { refused: "certificateFile", detail: message }; return }
            if (requestId === flow.pending.ssh) { flow.sshInfo = { refused: "certificateFile", detail: message }; return }
            if (requestId !== flow.pending.signIn) return
            flow.busy = false
            flow.status = message
            // An SMB server that would not list its shares (not a password or network problem):
            // the share is typed instead.
            if (flow.protocol === "smb" && flow.share === "" && kind !== 1 && kind !== 2) {
                flow.typeShare = true
                flow.status = qsTr("The server did not list its shares. Enter the name of the share.")
                Qt.callLater(() => shareField.forceActiveFocus())
            }
            if (flow.protocol === "smb" && !flow.typeShare) flow.share = ""
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 14

        Label { text: qsTr("Add network share"); color: Theme.text; font.pixelSize: Theme.fontTitle; font.bold: true }

        // ---- the stepper, with Back
        RowLayout {
            spacing: 10
            FocusButton {
                id: backButton
                objectName: "back"
                glyph: "←"
                visible: flow.step > 1
                tip: qsTr("Previous step")
                KeyNavigation.down: flow.step === 1 ? (flow.servers.length > 0 ? serverList : protoRow) : flow.step === 2 ? (flow.protocol === "nfs" ? shareField : userField) : folders
                onClicked: flow.back()
            }
            Repeater {
                model: [qsTr("Server"), qsTr("Sign in"), qsTr("Folders")]
                RowLayout {
                    id: stepItem
                    required property string modelData
                    required property int index
                    spacing: 8
                    Rectangle {
                        Layout.preferredWidth: 26; Layout.preferredHeight: 26; radius: 13
                        color: flow.step === stepItem.index + 1 ? Theme.accent : flow.step > stepItem.index + 1 ? Theme.surfaceHi : "transparent"
                        border.width: 1
                        border.color: flow.step >= stepItem.index + 1 ? Theme.accent : Theme.textDim
                        Text {
                            anchors.centerIn: parent
                            text: flow.step > stepItem.index + 1 ? "✓" : String(stepItem.index + 1)
                            color: flow.step === stepItem.index + 1 ? Theme.bg : Theme.text
                            font.pixelSize: Theme.fontSmall
                            font.bold: true
                        }
                    }
                    Label {
                        objectName: "step" + (stepItem.index + 1)
                        text: stepItem.modelData
                        color: flow.step === stepItem.index + 1 ? Theme.text : Theme.textDim
                        font.pixelSize: Theme.fontBody
                        font.bold: flow.step === stepItem.index + 1
                    }
                    Rectangle { visible: stepItem.index < 2; Layout.preferredWidth: 40; Layout.preferredHeight: 1; color: Theme.surfaceHi }
                }
            }
            Item { Layout.fillWidth: true }
            Label {
                visible: flow.step > 1
                text: flow.protocolLabel + "  ·  " + flow.host + (flow.step === 3 && flow.shareOf() !== "" ? "  ·  " + flow.shareOf() : "")
                color: Theme.textDim
                font.pixelSize: Theme.fontSmall
                elide: Text.ElideMiddle
            }
        }

        // ---- step 1: the server
        ColumnLayout {
            visible: flow.step === 1
            Layout.fillWidth: true
            Layout.maximumWidth: 880
            spacing: 12
            RowLayout {
                Label { text: qsTr("Found on your network"); color: Theme.textDim; font.pixelSize: Theme.fontLarge; Layout.fillWidth: true }
                Label {
                    visible: flow.searching
                    text: qsTr("Searching…")
                    color: Theme.textDim
                    font.pixelSize: Theme.fontSmall
                }
            }
            Label {
                visible: flow.servers.length === 0
                text: flow.searching ? qsTr("Looking for file servers…") : qsTr("No servers announced themselves. Enter the address below.")
                color: Theme.textDim
                Layout.fillWidth: true
                wrapMode: Text.Wrap
            }
            ListView {
                id: serverList
                objectName: "serverList"
                visible: flow.servers.length > 0
                Layout.fillWidth: true
                Layout.preferredHeight: Math.min(contentHeight, 260)
                clip: true
                spacing: 6
                model: flow.servers
                keyNavigationEnabled: true
                Keys.onUpPressed: (e) => { if (currentIndex <= 0) flow.upFromTop(e); else e.accepted = false }
                Keys.onDownPressed: (e) => { if (currentIndex === count - 1) protoRow.forceActiveFocus(); else e.accepted = false }
                delegate: FocusButton {
                    id: serverButton
                    required property var modelData
                    required property int index
                    objectName: "server" + index
                    width: ListView.view.width
                    focus: ListView.isCurrentItem
                    text: modelData.name + "  ·  " + modelData.protocol.toUpperCase() + (flow.alreadyAdded(modelData) ? "  ·  " + qsTr("already added") : "")
                    tip: modelData.host
                    onClicked: flow.useServer(modelData)
                }
            }

            Label { text: qsTr("Or enter a server"); color: Theme.textDim; font.pixelSize: Theme.fontLarge; Layout.topMargin: 8 }
            Row {
                id: protoRow
                spacing: 8
                onActiveFocusChanged: if (activeFocus) protoRepeater.itemAt(Math.max(0, flow.protocols.findIndex(p => p.key === flow.protocol))).forceActiveFocus()
                Repeater {
                    id: protoRepeater
                    model: flow.protocols
                    delegate: FocusButton {
                        required property var modelData
                        required property int index
                        objectName: "protocol_" + modelData.key
                        text: modelData.label
                        primary: flow.protocol === modelData.key
                        Accessible.role: Accessible.RadioButton
                        Accessible.checked: primary
                        KeyNavigation.left: index > 0 ? protoRepeater.itemAt(index - 1) : null
                        KeyNavigation.right: index < flow.protocols.length - 1 ? protoRepeater.itemAt(index + 1) : null
                        Keys.onUpPressed: (e) => { if (flow.servers.length > 0) serverList.forceActiveFocus(); else flow.upFromTop(e) }
                        KeyNavigation.down: hostField
                        onClicked: flow.protocol = modelData.key
                    }
                }
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                TextField {
                    id: hostField
                    objectName: "hostField"
                    Layout.fillWidth: true
                    placeholderText: qsTr("Name or address, e.g. nas.local")
                    Accessible.name: qsTr("Server")
                    inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhUrlCharactersOnly
                    KeyNavigation.up: protoRow
                    KeyNavigation.right: portField
                    KeyNavigation.down: flow.overHttp(flow.protocol) ? tlsBox : flow.protocol === "ftps" ? explicitButton : nextButton
                    onAccepted: flow.next()
                }
                TextField {
                    id: portField
                    objectName: "portField"
                    Layout.preferredWidth: 110
                    placeholderText: qsTr("Port")
                    Accessible.name: qsTr("Port")
                    Accessible.description: flow.portError
                    inputMethodHints: Qt.ImhDigitsOnly
                    validator: RegularExpressionValidator { regularExpression: /[0-9]{0,5}/ }
                    KeyNavigation.left: hostField
                    KeyNavigation.up: protoRow
                    KeyNavigation.down: flow.overHttp(flow.protocol) ? tlsBox : flow.protocol === "ftps" ? explicitButton : nextButton
                    // Typing keeps the port; clearing the field brings back the standard one.
                    onTextEdited: { flow.portTyped = text.trim() !== ""; flow.portError = "" }
                    onEditingFinished: if (text.trim() === "") flow.showStandardPort()
                    onAccepted: flow.next()
                }
            }
            Label {
                objectName: "portError"
                visible: flow.portError !== ""
                text: flow.portError
                color: Theme.focus
                Layout.alignment: Qt.AlignRight
                Accessible.role: Accessible.StaticText
            }
            CheckBox {
                id: tlsBox
                objectName: "tlsBox"
                visible: flow.overHttp(flow.protocol)
                text: qsTr("Use HTTPS")
                KeyNavigation.up: hostField
                KeyNavigation.down: nextButton
                onCheckedChanged: flow.showStandardPort()
                contentItem: Label { text: tlsBox.text; color: Theme.text; leftPadding: tlsBox.indicator.width + 8; verticalAlignment: Text.AlignVCenter }
            }
            // Issue #197: explicit FTPS (AUTH TLS on the FTP port) or implicit (TLS from the start).
            RowLayout {
                visible: flow.protocol === "ftps"
                spacing: 8
                FocusButton {
                    id: explicitButton
                    objectName: "ftpsExplicit"
                    text: qsTr("Explicit (port 21)")
                    primary: !flow.implicitTls
                    Accessible.role: Accessible.RadioButton
                    Accessible.checked: primary
                    Accessible.description: qsTr("The connection starts plain and switches to TLS (AUTH TLS). Most servers offer this.")
                    KeyNavigation.up: hostField
                    KeyNavigation.right: implicitButton
                    KeyNavigation.down: nextButton
                    onClicked: flow.implicitTls = false
                }
                FocusButton {
                    id: implicitButton
                    objectName: "ftpsImplicit"
                    text: qsTr("Implicit (port 990)")
                    primary: flow.implicitTls
                    Accessible.role: Accessible.RadioButton
                    Accessible.checked: primary
                    Accessible.description: qsTr("TLS from the first byte, on its own port.")
                    KeyNavigation.up: hostField
                    KeyNavigation.left: explicitButton
                    KeyNavigation.down: nextButton
                    onClicked: flow.implicitTls = true
                }
            }
            RowLayout {
                spacing: 12
                FocusButton {
                    id: nextButton
                    objectName: "next"
                    primary: true
                    text: qsTr("Next")
                    KeyNavigation.up: flow.overHttp(flow.protocol) ? tlsBox : flow.protocol === "ftps" ? explicitButton : hostField
                    onClicked: flow.next()
                }
                Label { text: flow.step === 1 ? flow.status : ""; color: Theme.textDim; Layout.fillWidth: true; wrapMode: Text.Wrap }
            }
        }

        // ---- step 2: signing in
        ColumnLayout {
            visible: flow.step === 2
            Layout.fillWidth: true
            Layout.maximumWidth: 880
            spacing: 12
            GridLayout {
                columns: 2
                columnSpacing: 12
                rowSpacing: 10
                Layout.fillWidth: true

                // Issue #198: WebDAV signs in with a password or an access token.
                Label { visible: flow.protocol === "webdav"; text: qsTr("Sign in with"); color: Theme.text }
                RowLayout {
                    visible: flow.protocol === "webdav"
                    spacing: 8
                    FocusButton {
                        id: authPassword
                        objectName: "authPassword"
                        text: qsTr("Password")
                        primary: !flow.token
                        Accessible.name: qsTr("Sign in with a password")
                        Keys.onUpPressed: (e) => flow.step2Move(authPassword, -1, e)
                        Keys.onDownPressed: (e) => flow.step2Move(authPassword, 1, e)
                        KeyNavigation.right: authToken
                        onClicked: flow.token = false
                    }
                    FocusButton {
                        id: authToken
                        objectName: "authToken"
                        text: qsTr("Access token")
                        primary: flow.token
                        Accessible.name: qsTr("Sign in with an access token")
                        Keys.onUpPressed: (e) => flow.step2Move(authToken, -1, e)
                        Keys.onDownPressed: (e) => flow.step2Move(authToken, 1, e)
                        KeyNavigation.left: authPassword
                        onClicked: flow.token = true
                    }
                }
                Label { visible: userField.visible; text: flow.protocol === "s3" ? qsTr("Access key ID") : qsTr("User name"); color: Theme.text }
                TextField {
                    id: userField
                    objectName: "userField"
                    visible: flow.protocol !== "nfs" && !flow.usesToken()
                    Layout.fillWidth: true
                    placeholderText: flow.protocol === "smb" ? qsTr("Empty for guest access") : flow.coreProtocol === "ftp" ? qsTr("Empty for anonymous") : ""
                    Accessible.name: flow.protocol === "s3" ? qsTr("Access key ID") : qsTr("User name")
                    inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText
                    Keys.onUpPressed: (e) => flow.step2Move(userField, -1, e)
                    Keys.onDownPressed: (e) => flow.step2Move(userField, 1, e)
                    onTextEdited: flow.smbShares = []
                    onAccepted: passwordField.forceActiveFocus()
                }
                Label {
                    visible: flow.protocol !== "nfs"
                    text: flow.passwordLabel
                    color: Theme.text
                }
                TextField {
                    id: passwordField
                    objectName: "passwordField"
                    visible: flow.protocol !== "nfs"
                    Layout.fillWidth: true
                    echoMode: TextInput.Password
                    placeholderText: flow.protocol === "sftp" && keyField.text.trim() !== "" ? qsTr("Empty if the key has none") : ""
                    Accessible.name: flow.passwordLabel
                    inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText
                    Keys.onUpPressed: (e) => flow.step2Move(passwordField, -1, e)
                    Keys.onDownPressed: (e) => flow.step2Move(passwordField, 1, e)
                    onTextEdited: flow.smbShares = []
                    onAccepted: flow.signIn()
                }
                Label { visible: flow.protocol === "sftp"; text: qsTr("Key file (optional)"); color: Theme.text }
                TextField {
                    id: keyField
                    objectName: "keyField"
                    visible: flow.protocol === "sftp"
                    Layout.fillWidth: true
                    placeholderText: qsTr("Log in with a key instead of a password, e.g. ~/.ssh/id_ed25519")
                    Accessible.name: qsTr("Key file")
                    inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText
                    Keys.onUpPressed: (e) => flow.step2Move(keyField, -1, e)
                    Keys.onDownPressed: (e) => flow.step2Move(keyField, 1, e)
                    onEditingFinished: flow.describeSshCertificate()
                    onAccepted: flow.signIn()
                }
                // Issue #200: an OpenSSH user certificate for the key.
                Label { visible: sshCertField.visible; text: qsTr("Certificate (optional)"); color: Theme.text }
                TextField {
                    id: sshCertField
                    objectName: "sshCertField"
                    visible: flow.protocol === "sftp" && keyField.text.trim() !== ""
                    Layout.fillWidth: true
                    placeholderText: qsTr("The key's -cert.pub next to it is used by itself; or choose one")
                    Accessible.name: qsTr("SSH certificate file")
                    inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText
                    Keys.onUpPressed: (e) => flow.step2Move(sshCertField, -1, e)
                    Keys.onDownPressed: (e) => flow.step2Move(sshCertField, 1, e)
                    onEditingFinished: flow.describeSshCertificate()
                    onAccepted: flow.signIn()
                }
                ClientCertificateInfo {
                    objectName: "sshCertInfo"
                    Layout.columnSpan: 2
                    info: sshCertField.visible ? flow.sshInfo : null
                    chosen: sshCertField.text.trim() !== ""
                }
                // Issue #199: S3, the bucket.
                Label { visible: bucketField.visible; text: qsTr("Bucket"); color: Theme.text }
                TextField {
                    id: bucketField
                    objectName: "bucketField"
                    visible: flow.protocol === "s3"
                    Layout.fillWidth: true
                    text: flow.bucket
                    placeholderText: qsTr("e.g. media")
                    Accessible.name: qsTr("Bucket")
                    inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText
                    Keys.onUpPressed: (e) => flow.step2Move(bucketField, -1, e)
                    Keys.onDownPressed: (e) => flow.step2Move(bucketField, 1, e)
                    onTextEdited: flow.bucket = text
                    onAccepted: flow.signIn()
                }
                Label {
                    visible: shareField.visible
                    text: flow.protocol === "smb" ? qsTr("Share") : flow.protocol === "nfs" ? qsTr("Export path") : qsTr("Base folder (optional)")
                    color: Theme.text
                }
                TextField {
                    id: shareField
                    objectName: "shareField"
                    visible: flow.protocol !== "smb" || flow.typeShare
                    Layout.fillWidth: true
                    text: flow.share
                    placeholderText: flow.protocol === "smb" ? qsTr("e.g. media") : flow.protocol === "nfs" ? qsTr("e.g. /volume1/media")
                                   : flow.protocol === "sftp" ? qsTr("e.g. /srv/media") : flow.protocol === "s3" ? qsTr("A folder in the bucket, e.g. Movies") : qsTr("e.g. /dav")
                    Accessible.name: flow.protocol === "smb" ? qsTr("Share") : flow.protocol === "nfs" ? qsTr("Export path") : qsTr("Base folder")
                    inputMethodHints: Qt.ImhNoAutoUppercase
                    Keys.onUpPressed: (e) => flow.step2Move(shareField, -1, e)
                    Keys.onDownPressed: (e) => flow.step2Move(shareField, 1, e)
                    onTextEdited: flow.share = text
                    onAccepted: flow.signIn()
                }
                Label { visible: regionField.visible; text: qsTr("Region (optional)"); color: Theme.text }
                TextField {
                    id: regionField
                    objectName: "regionField"
                    visible: flow.protocol === "s3"
                    Layout.fillWidth: true
                    placeholderText: qsTr("us-east-1 when empty; most servers of your own take any")
                    Accessible.name: qsTr("Region")
                    inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText
                    Keys.onUpPressed: (e) => flow.step2Move(regionField, -1, e)
                    Keys.onDownPressed: (e) => flow.step2Move(regionField, 1, e)
                    onAccepted: flow.signIn()
                }
                Item { visible: pathStyleBox.visible; Layout.preferredWidth: 1; Layout.preferredHeight: 1 }
                CheckBox {
                    id: pathStyleBox
                    objectName: "pathStyleBox"
                    visible: flow.protocol === "s3"
                    checked: true
                    text: qsTr("Path-style addressing (most servers; not AWS)")
                    Accessible.description: qsTr("The bucket goes in the path (server/bucket) instead of the server name (bucket.server).")
                    Keys.onUpPressed: (e) => flow.step2Move(pathStyleBox, -1, e)
                    Keys.onDownPressed: (e) => flow.step2Move(pathStyleBox, 1, e)
                    contentItem: Label { text: pathStyleBox.text; color: Theme.text; leftPadding: pathStyleBox.indicator.width + 8; verticalAlignment: Text.AlignVCenter }
                }
                // Issues #197, #198: how the server and this computer show who they are.
                Label {
                    visible: flow.secure
                    Layout.columnSpan: 2
                    Layout.topMargin: 6
                    text: qsTr("Security")
                    color: Theme.textDim
                    font.bold: true
                    Accessible.role: Accessible.Heading
                }
                Label { visible: flow.secure; text: qsTr("CA certificate (optional)"); color: Theme.text }
                TextField {
                    id: caField
                    objectName: "caField"
                    visible: flow.secure
                    Layout.fillWidth: true
                    placeholderText: qsTr("For a server signed by your own authority: a PEM file, e.g. ~/nas-ca.pem")
                    Accessible.name: qsTr("CA certificate file")
                    inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText
                    Keys.onUpPressed: (e) => flow.step2Move(caField, -1, e)
                    Keys.onDownPressed: (e) => flow.step2Move(caField, 1, e)
                    onAccepted: flow.signIn()
                }
                Label { visible: flow.secure; text: qsTr("Client certificate (optional)"); color: Theme.text }
                TextField {
                    id: clientCertField
                    objectName: "clientCertField"
                    visible: flow.secure
                    Layout.fillWidth: true
                    placeholderText: qsTr("For a server that asks who you are: a PEM file with its key, or .p12/.pfx")
                    Accessible.name: qsTr("Client certificate file")
                    inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText
                    Keys.onUpPressed: (e) => flow.step2Move(clientCertField, -1, e)
                    Keys.onDownPressed: (e) => flow.step2Move(clientCertField, 1, e)
                    onEditingFinished: flow.describeCertificate()
                    onAccepted: flow.signIn()
                }
                Label { visible: clientKeyField.visible; text: qsTr("Key file (optional)"); color: Theme.text }
                TextField {
                    id: clientKeyField
                    objectName: "clientKeyField"
                    visible: flow.secure && clientCertField.text.trim() !== "" && !flow.isPkcs12(clientCertField.text)
                    Layout.fillWidth: true
                    placeholderText: qsTr("When the key is not in the certificate's file")
                    Accessible.name: qsTr("Client certificate key file")
                    inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText
                    Keys.onUpPressed: (e) => flow.step2Move(clientKeyField, -1, e)
                    Keys.onDownPressed: (e) => flow.step2Move(clientKeyField, 1, e)
                    onEditingFinished: flow.describeCertificate()
                    onAccepted: flow.signIn()
                }
                Label { visible: clientPassField.visible; text: qsTr("Passphrase"); color: Theme.text }
                TextField {
                    id: clientPassField
                    objectName: "clientPassField"
                    visible: flow.secure && clientCertField.text.trim() !== ""
                    Layout.fillWidth: true
                    echoMode: TextInput.Password
                    placeholderText: qsTr("Empty if the key has none")
                    Accessible.name: qsTr("Client certificate passphrase")
                    inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText
                    Keys.onUpPressed: (e) => flow.step2Move(clientPassField, -1, e)
                    Keys.onDownPressed: (e) => flow.step2Move(clientPassField, 1, e)
                    onEditingFinished: flow.describeCertificate()
                    onAccepted: flow.signIn()
                }
                ClientCertificateInfo {
                    id: certInfo
                    objectName: "clientCertInfo"
                    Layout.columnSpan: 2
                    info: flow.secure && clientCertField.text.trim() !== "" ? flow.clientInfo : null
                }
            }
            RowLayout {
                spacing: 12
                FocusButton {
                    id: connectButton
                    objectName: "connect"
                    primary: true
                    enabled: !flow.busy
                    text: flow.protocol === "smb" && !flow.typeShare ? qsTr("Show shares") : qsTr("Connect")
                    Keys.onUpPressed: (e) => flow.step2Move(connectButton, -1, e)
                    Keys.onDownPressed: {
                        if (flow.smbShares.length > 0) shareList.forceActiveFocus()
                        else if (certNote.visible) certNote.focusTrust()
                        else if (trustButton.visible) trustButton.forceActiveFocus()
                    }
                    onClicked: { if (flow.protocol === "smb" && !flow.typeShare) flow.share = ""; flow.signIn() }
                }
                Label {
                    objectName: "signInStatus"
                    text: flow.step === 2 ? flow.status : ""
                    color: Theme.textDim
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    Accessible.role: Accessible.StaticText
                    Accessible.name: text
                }
            }

            // The shares of an SMB server.
            Label {
                visible: flow.smbShares.length > 0
                text: qsTr("Shares on %1").arg(flow.host)
                color: Theme.textDim
                font.pixelSize: Theme.fontLarge
            }
            ListView {
                id: shareList
                objectName: "shareList"
                visible: flow.smbShares.length > 0
                Layout.fillWidth: true
                Layout.preferredHeight: Math.min(contentHeight, 300)
                clip: true
                spacing: 6
                model: flow.smbShares
                keyNavigationEnabled: true
                Keys.onUpPressed: (e) => { if (currentIndex <= 0) connectButton.forceActiveFocus(); else e.accepted = false }
                delegate: FocusButton {
                    required property var modelData
                    required property int index
                    readonly property bool added: modelData.existing !== null && modelData.existing !== undefined
                    objectName: "share" + index
                    width: ListView.view.width
                    focus: ListView.isCurrentItem
                    enabled: !flow.busy
                    text: modelData.name + (added ? "  ·  " + qsTr("already added: add folders") : "")
                    onClicked: flow.chooseShare(modelData)
                }
            }

            // FTPS and WebDAV over HTTPS (issue #197): a certificate the system does not trust.
            CertificateNote {
                id: certNote
                objectName: "certNote"
                Layout.fillWidth: true
                certificate: flow.certificate
                onUpRequested: connectButton.forceActiveFocus()
                onTrust: flow.trustCertificate()
            }

            // SFTP: the server's key, trusted on first use.
            Label {
                visible: flow.hostKey !== ""
                Layout.fillWidth: true
                wrapMode: Text.WrapAnywhere
                color: Theme.text
                text: qsTr("Server key fingerprint: %1").arg(flow.hostKey)
            }
            Label {
                visible: flow.hostKey !== ""
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                color: Theme.textDim
                text: qsTr("Compare it with the server's own fingerprint before adding (on the server: ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub). Adding the library trusts this key; if the server later presents a different key, the connection is refused.")
            }
            FocusButton {
                id: trustButton
                objectName: "trust"
                visible: flow.hostKey !== ""
                primary: true
                text: qsTr("Trust and continue")
                KeyNavigation.up: connectButton
                onClicked: flow.goTo(3)
            }
            Label {
                Layout.fillWidth: true
                Layout.topMargin: 6
                wrapMode: Text.Wrap
                color: Theme.textDim
                font.pixelSize: Theme.fontSmall
                text: flow.secure && clientCertField.text.trim() !== ""
                      ? qsTr("The password and the certificate's passphrase are kept in your system's keyring once the first folders are added, never in the library. The certificate stays where it is; the share remembers its place.")
                      : flow.usesToken() ? qsTr("The access token is kept in your system's keyring once the first folders are added, never in the library.")
                      : flow.protocol === "s3" ? qsTr("The secret key is kept in your system's keyring once the first folders are added, never in the library. The access key ID is kept with the share.")
                      : qsTr("The password is kept in your system's keyring once the first folders are added, never in the library.")
            }
        }

        // ---- step 3: the folders
        ShareFolderBrowser {
            id: folders
            visible: flow.step === 3
            Layout.fillWidth: true
            Layout.fillHeight: true
            showTitle: false
            autoBrowse: false
            backend: flow.backend
            target: flow.step === 3 ? flow.spec() : ({})
            password: flow.step === 3 ? flow.password() : ""
            shareName: flow.shareOf()
            onAdded: flow.finished()
            onCancelled: flow.goTo(2)
        }
        Item { visible: flow.step < 3; Layout.fillHeight: true }
    }
}
