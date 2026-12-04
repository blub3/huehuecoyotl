pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts

// Issue #197: a server certificate that the system does not trust (FTPS, WebDAV over HTTPS), in
// the Sign in step of Add network share and in Edit share: why it failed, its fingerprint, who
// it was issued to and by, and when it is valid. Trusting it is for this share only.
// `certificate` is the core's {issue, fingerprint, subject, issuer, notBefore, notAfter,
// detail}, or null.
ColumnLayout {
    id: note
    property var certificate: null
    signal trust()
    signal upRequested()
    readonly property bool changed: !!certificate && certificate.issue === "changed"

    visible: !!certificate
    spacing: 8
    function focusTrust() { trustButton.forceActiveFocus() }
    function when(s) { return s > 0 ? new Date(s * 1000).toLocaleDateString(Qt.locale(), Locale.ShortFormat) : "?" }
    function why() {
        if (!certificate) return ""
        switch (certificate.issue) {
        case "unknownIssuer": return qsTr("It is self-signed or signed by an authority your system does not know, as on many NAS.")
        case "expired": return qsTr("It has expired.")
        case "notYetValid": return qsTr("It is not valid yet.")
        case "wrongName": return qsTr("It was issued for another server name.")
        case "changed": return qsTr("It is not the certificate you trusted for this share. The server may have a new certificate, or someone may be in between.")
        default: return qsTr("It could not be checked: %1").arg(certificate.detail || "")
        }
    }

    Label {
        objectName: "certHeading"
        Layout.fillWidth: true
        wrapMode: Text.Wrap
        text: note.changed ? qsTr("The server's certificate changed") : qsTr("The server's certificate is not trusted")
        color: Theme.text
        font.bold: true
        Accessible.role: Accessible.Heading
    }
    Label { objectName: "certWhy"; Layout.fillWidth: true; wrapMode: Text.Wrap; text: note.why(); color: note.changed ? Theme.danger : Theme.text }
    GridLayout {
        columns: 2
        columnSpacing: 12
        rowSpacing: 4
        Layout.fillWidth: true
        Label { text: qsTr("Fingerprint (SHA-256)"); color: Theme.textDim; font.pixelSize: Theme.fontSmall }
        Label {
            objectName: "certFingerprint"
            Layout.fillWidth: true
            wrapMode: Text.WrapAnywhere
            text: note.certificate ? note.certificate.fingerprint : ""
            color: Theme.text
            font.family: "monospace"
            font.pixelSize: Theme.fontSmall
        }
        Label { text: qsTr("Issued to"); color: Theme.textDim; font.pixelSize: Theme.fontSmall }
        Label { objectName: "certSubject"; Layout.fillWidth: true; wrapMode: Text.Wrap; text: note.certificate ? (note.certificate.subject || "?") : ""; color: Theme.text; font.pixelSize: Theme.fontSmall }
        Label { text: qsTr("Issued by"); color: Theme.textDim; font.pixelSize: Theme.fontSmall }
        Label { objectName: "certIssuer"; Layout.fillWidth: true; wrapMode: Text.Wrap; text: note.certificate ? (note.certificate.issuer || "?") : ""; color: Theme.text; font.pixelSize: Theme.fontSmall }
        Label { text: qsTr("Valid"); color: Theme.textDim; font.pixelSize: Theme.fontSmall }
        Label {
            objectName: "certValid"
            Layout.fillWidth: true
            text: note.certificate ? qsTr("%1 to %2").arg(note.when(note.certificate.notBefore)).arg(note.when(note.certificate.notAfter)) : ""
            color: Theme.text
            font.pixelSize: Theme.fontSmall
        }
    }
    Label {
        Layout.fillWidth: true
        wrapMode: Text.Wrap
        color: Theme.textDim
        font.pixelSize: Theme.fontSmall
        text: qsTr("Compare the fingerprint with the one your server shows in its certificate settings before you trust it. It is trusted for this share only; if the server later shows another certificate, the connection is refused.")
    }
    FocusButton {
        id: trustButton
        objectName: "trustCertificate"
        primary: true
        text: note.changed ? qsTr("Trust the new certificate") : qsTr("Trust this certificate")
        Keys.onUpPressed: note.upRequested()
        onClicked: note.trust()
    }
}
