pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import "MediaInfo.js" as MediaInfo

// Issue #207: how a movie's or episode's file is stored when it lies inside an archive. A
// badge ("In archive", "Split archive · 5 parts", or "Locked") opens the parts with their sizes,
// what is missing, the last check and whether the file is stored or compressed. An incomplete
// or damaged archive names its missing or broken parts beside the badge, with Check again.
// `backend` is the core or a test stub: libraryCall("archiveInfo" | "archiveRecheck",
// { fileId }), answered with musicDetailReady("archiveInfo", …). The page shows
// "Add password…" in place of Play while `locked`.
RowLayout {
    id: root
    property var backend: null
    // The file shown on the page ({ id, path }), or null.
    property var file: null
    signal upRequested()
    signal downRequested()
    signal leftRequested()

    property var info: null
    property int request: 0
    readonly property bool inArchive: isInArchive(file)
    // A path into an archive holds the archive's path, "//" and the path inside it.
    function isInArchive(f) { return !!f && String(f.path || "").indexOf("//") >= 0 }
    readonly property bool known: !!info && info.inArchive === true && !!file && info.fileId === file.id
    readonly property string state_: known ? info.state : ""
    readonly property bool locked: state_ === "locked"
    readonly property bool broken: state_ === "incomplete" || state_ === "damaged"
    readonly property int partCount: known ? Number(info.partCount || 1) : 0
    readonly property bool checking: known && info.checking === true

    visible: known
    spacing: 10

    function load() {
        // Read the file here: in onFileChanged, bindings on it may not have been updated yet.
        if (backend && isInArchive(file)) request = backend.libraryCall("archiveInfo", { fileId: file.id })
        else { request = 0; info = null }
    }
    onFileChanged: load()
    Component.onCompleted: load()
    function focusFirst() { badge.forceActiveFocus() }

    function badgeText() {
        if (locked) return qsTr("Locked")
        return partCount > 1 ? qsTr("Split archive · %n parts", "", partCount) : qsTr("In archive")
    }
    function when(s) { return s > 0 ? new Date(s * 1000).toLocaleDateString(Qt.locale(), Locale.ShortFormat) : "" }
    // "All 5 parts present, headers checked on …" and the other states.
    function checkLine() {
        if (!known) return ""
        const missing = info.missing || []
        switch (state_) {
        case "incomplete":
            return missing.length > 0 ? qsTr("Missing: %1").arg(missing.join(", "))
                                      : qsTr("Incomplete: %1").arg(info.reason || "")
        case "damaged":
            return qsTr("Damaged: %1").arg(info.reason || "")
        case "locked":
            return qsTr("Locked: a password is needed. Add it under Settings › Archives.")
        default:
            return info.thorough
                ? qsTr("All %n part(s) present, headers checked on %1", "", partCount).arg(when(info.checkedAt))
                : qsTr("All %n part(s) present, first part checked on %1", "", partCount).arg(when(info.checkedAt))
        }
    }
    function storedLine() {
        if (!known || info.stored === null || info.stored === undefined) return ""
        return info.stored ? qsTr("Stored: plays and seeks like a plain file.")
                           : qsTr("Compressed: seeking can be slow.")
    }
    function recheck() { request = backend.libraryCall("archiveRecheck", { fileId: file.id }) }

    Connections {
        target: root.backend
        ignoreUnknownSignals: true
        function onMusicDetailReady(requestId, kind, detail) {
            if (requestId === root.request && kind === "archiveInfo") root.info = detail
        }
        // After a scan (Check again, a new password) the state may have changed.
        function onLibraryChanged() { root.load() }
    }

    Button {
        id: badge
        objectName: "archiveBadge"
        focusPolicy: Qt.StrongFocus
        padding: 6
        horizontalPadding: 10
        Accessible.name: root.badgeText()
        Accessible.description: qsTr("Show the parts of the archive")
        Keys.onReturnPressed: clicked()
        Keys.onEnterPressed: clicked()
        Keys.onUpPressed: root.upRequested()
        Keys.onDownPressed: root.downRequested()
        Keys.onLeftPressed: root.leftRequested()
        KeyNavigation.right: checkAgain.visible ? checkAgain : null
        onClicked: partsDialog.open()
        contentItem: Row {
            spacing: 6
            Icon { visible: root.locked; name: "lock"; size: 14; lineWidth: 2; color: Theme.danger; anchors.verticalCenter: parent.verticalCenter }
            Label {
                text: root.badgeText()
                color: root.locked || root.broken ? Theme.danger : Theme.text
                font.pixelSize: 12
                font.bold: true
                anchors.verticalCenter: parent.verticalCenter
            }
        }
        background: Rectangle {
            radius: 4
            color: badge.activeFocus || badge.hovered ? Theme.surfaceHi : "transparent"
            border.width: badge.activeFocus ? Theme.focusWidth : 1
            border.color: badge.activeFocus ? Theme.focus : root.locked || root.broken ? Theme.danger : Theme.textDim
        }
    }
    Label {
        objectName: "archiveProblem"
        visible: root.broken
        Layout.fillWidth: true
        text: root.checking ? qsTr("Checking again…") : root.checkLine()
        color: root.checking ? Theme.textDim : Theme.danger
        font.pixelSize: Theme.fontSmall
        elide: Text.ElideRight
    }
    FocusButton {
        id: checkAgain
        objectName: "checkAgain"
        visible: root.broken
        enabled: !root.checking
        text: qsTr("Check again")
        font.pixelSize: Theme.fontSmall
        padding: 6
        KeyNavigation.left: badge
        Keys.onUpPressed: root.upRequested()
        Keys.onDownPressed: root.downRequested()
        onClicked: root.recheck()
    }
    Item { visible: !root.broken; Layout.fillWidth: true }

    Popup {
        id: partsDialog
        objectName: "archiveParts"
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(620, (parent ? parent.width : 800) - 80)
        height: Math.min(implicitHeight, (parent ? parent.height : 700) - 80)
        modal: true
        focus: true
        padding: 22
        closePolicy: Popup.CloseOnEscape
        background: Rectangle { radius: Theme.radius; color: Theme.surface; border.color: Theme.surfaceHi }
        onOpened: closeParts.forceActiveFocus()
        onClosed: badge.forceActiveFocus()
        contentItem: ColumnLayout {
            spacing: 10
            Label {
                Layout.fillWidth: true
                text: root.known ? root.info.name : ""
                color: Theme.text
                font.pixelSize: Theme.fontLarge
                font.bold: true
                elide: Text.ElideMiddle
                Accessible.role: Accessible.Heading
            }
            Label {
                objectName: "checkLine"
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                text: root.checkLine()
                color: root.locked || root.broken ? Theme.danger : Theme.text
            }
            Label {
                objectName: "storedLine"
                visible: text !== ""
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                text: root.storedLine()
                color: Theme.textDim
            }
            Label { text: qsTr("Parts"); color: Theme.textDim; font.pixelSize: Theme.fontSmall; Layout.topMargin: 6 }
            ListView {
                id: partList
                objectName: "partList"
                Layout.fillWidth: true
                Layout.preferredHeight: Math.min(contentHeight, 320)
                clip: true
                interactive: contentHeight > height
                model: {
                    if (!root.known) return []
                    const rows = (root.info.parts || []).map(p => ({ name: p.name, size: p.size, missing: false }))
                    for (const m of (root.info.missing || [])) rows.push({ name: m, size: -1, missing: true })
                    return rows
                }
                delegate: RowLayout {
                    id: partRow
                    required property var modelData
                    required property int index
                    objectName: "part" + index
                    width: ListView.view.width
                    spacing: 10
                    Label {
                        text: partRow.modelData.missing ? "✕" : "✓"
                        color: partRow.modelData.missing ? Theme.danger : Theme.accent
                        font.bold: true
                    }
                    Label {
                        Layout.fillWidth: true
                        text: partRow.modelData.name
                        color: partRow.modelData.missing ? Theme.danger : Theme.text
                        elide: Text.ElideMiddle
                    }
                    Label {
                        objectName: "partState"
                        text: partRow.modelData.missing ? qsTr("missing") : MediaInfo.size(partRow.modelData.size)
                        color: partRow.modelData.missing ? Theme.danger : Theme.textDim
                        font.pixelSize: Theme.fontSmall
                    }
                }
            }
            Label {
                objectName: "partsUnknown"
                visible: root.known && !root.info.parts
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                color: Theme.textDim
                font.pixelSize: Theme.fontSmall
                text: qsTr("The folder cannot be read right now: %n part(s) were found at the last check.", "", root.known ? Number(root.info.found || 0) : 0)
            }
            RowLayout {
                Layout.alignment: Qt.AlignRight
                spacing: 10
                FocusButton {
                    id: partsCheck
                    objectName: "partsCheckAgain"
                    visible: root.broken
                    enabled: !root.checking
                    text: qsTr("Check again")
                    KeyNavigation.right: closeParts
                    onClicked: { root.recheck(); partsDialog.close() }
                }
                FocusButton {
                    id: closeParts
                    objectName: "closeParts"
                    primary: true
                    text: qsTr("Close")
                    KeyNavigation.left: partsCheck.visible ? partsCheck : null
                    onClicked: partsDialog.close()
                }
            }
        }
    }
}
