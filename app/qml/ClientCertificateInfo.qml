import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts

// Issue #198: the client certificate chosen for a share, in the Security section of Add network
// share's Sign in step and of Edit share: who it was issued to and until when, or why it cannot
// be used. `info` is the core's {subject, issuer, notBefore, notAfter, fingerprint} or
// {refused, detail}, or null. `refusalText()` also words the refusals of a sign-in or test.
// Issue #200: for an SFTP key, the OpenSSH certificate's {path, keyId, principals, validAfter,
// validBefore, problem} (validBefore 0: forever); `chosen` false says it was found next to the key.
Label {
    id: note
    property var info: null
    property bool chosen: true

    function when(s) { return s > 0 ? new Date(s * 1000).toLocaleDateString(Qt.locale(), Locale.ShortFormat) : "?" }
    // The words for a refusal the core answers (`refused`, with its English `detail`).
    function refusalText(why, detail) {
        switch (why) {
        case "clientCertificate": return qsTr("Client certificate refused. The server does not accept this certificate.")
        case "clientCertificateMissing": return qsTr("The server asks for a client certificate. Choose one under Security.")
        case "passphraseNeeded": return qsTr("The certificate's key needs its passphrase.")
        case "passphraseWrong": return qsTr("The passphrase does not open the certificate's key.")
        case "certificateFile": return qsTr("The certificate cannot be used: %1").arg(detail || "")
        case "token": return qsTr("Token refused. Check the access token.")
        default: return detail || ""
        }
    }
    readonly property bool ssh: !!info && info.principals !== undefined
    readonly property bool problem: !!info && (!!info.refused || (ssh && !!info.problem))
    readonly property bool expired: !!info && !info.refused && !ssh && info.notAfter > 0 && info.notAfter * 1000 < Date.now()
    function sshText() {
        const who = info.principals.length > 0 ? info.principals.join(", ") : qsTr("any user")
        const line = info.validBefore > 0 ? qsTr("Certificate for %1, valid until %2").arg(who).arg(when(info.validBefore))
                                          : qsTr("Certificate for %1, valid without end").arg(who)
        return chosen ? line : qsTr("Found next to the key: %1").arg(info.path) + "\n" + line
    }

    visible: !!info && !info.none
    Layout.fillWidth: true
    wrapMode: Text.Wrap
    font.pixelSize: Theme.fontSmall
    color: problem || expired ? Theme.danger : Theme.textDim
    text: !info ? ""
        : info.none ? ""
        : ssh && info.problem ? qsTr("The certificate cannot be used: %1").arg(info.problem)
        : ssh ? sshText()
        : problem ? refusalText(info.refused, info.detail)
        : (expired ? qsTr("Issued to %1 by %2, expired on %3") : qsTr("Issued to %1 by %2, valid until %3"))
              .arg(info.subject || "?").arg(info.issuer || "?").arg(when(info.notAfter))
    Accessible.role: Accessible.StaticText
    Accessible.name: text
}
