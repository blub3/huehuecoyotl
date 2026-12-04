pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts

// Issue #206: Settings → Archives. Passwords for encrypted archives (kept in the system's
// keystore, never shown in a list), the buffer for compressed archives, the scan depth and
// whether damaged archives are checked again. `backend` is the core or a test stub:
// libraryCall(action, args), answered with musicDetailReady ("archives", "archivePassword",
// "archivePasswordRemovePreview") or requestFailed. A password is shown with the eye button
// only while its row has focus. Up from the first control emits `leaveUp`, Left `leaveLeft`.
ColumnLayout {
    id: root
    property var backend: null
    signal leaveUp()
    signal leaveLeft()

    property var status: ({ passwords: [], bufferMb: 64, bufferMin: 16, bufferMax: 1024, scanDepth: "quick", skipDamaged: false })
    property string error: ""
    property string warning: ""
    // The password shown, by id; dropped as soon as its row loses focus.
    property var shown: ({})
    property var pending: ({ load: 0, change: 0, show: 0, preview: 0 })
    readonly property var passwords: status.passwords || []

    spacing: 14

    function load() { if (backend) pending.load = backend.libraryCall("archives", {}) }
    function change(action, args) {
        error = ""
        pending.change = backend.libraryCall(action, args)
    }
    function reveal(id) { pending.show = backend.libraryCall("archivePassword", { id: id }) }
    function hide(id) {
        if (shown[id] === undefined) return
        const s = Object.assign({}, shown)
        delete s[id]
        shown = s
    }
    function remove(p) {
        if (Number(p.opens || 0) > 0) pending.preview = backend.libraryCall("archivePasswordRemovePreview", { id: p.id })
        else change("archivePasswordRemove", { id: p.id })
    }

    // Arrow keys walk the controls of this tab in order.
    function step(forward, leave) {
        const now = root.Window.activeFocusItem
        if (!now) return
        const next = now.nextItemInFocusChain(forward)
        let p = next
        while (p && p !== root) p = p.parent
        if (p === root) next.forceActiveFocus()
        else leave()
    }
    Keys.onUpPressed: step(false, root.leaveUp)
    Keys.onDownPressed: step(true, () => {})
    Keys.onLeftPressed: step(false, root.leaveLeft)
    Keys.onRightPressed: step(true, () => {})
    function focusFirst() { addButton.forceActiveFocus() }

    Component.onCompleted: load()

    Connections {
        target: root.backend
        function onMusicDetailReady(requestId, kind, detail) {
            if (kind === "archives" && (requestId === root.pending.load || requestId === root.pending.change)) {
                root.status = detail
                if (requestId === root.pending.change) {
                    root.warning = detail.warning || ""
                    editor.close()
                    removeDialog.close()
                }
            } else if (kind === "archivePassword" && requestId === root.pending.show) {
                const s = Object.assign({}, root.shown)
                s[detail.id] = detail.password
                root.shown = s
            } else if (kind === "archivePasswordRemovePreview" && requestId === root.pending.preview) {
                removeDialog.target = root.passwords.find(p => p.id === detail.id) || null
                removeDialog.items = detail.items || []
                removeDialog.open()
            }
        }
        function onRequestFailed(requestId, kind, message) {
            if (Object.values(root.pending).indexOf(requestId) >= 0) {
                root.error = message
                if (editor.opened) editor.error = message
            }
        }
    }

    component Tick: CheckBox {
        id: tick
        Layout.fillWidth: true
        focusPolicy: Qt.StrongFocus
        Keys.onReturnPressed: toggle(), toggled()
        Keys.onEnterPressed: toggle(), toggled()
        contentItem: Label { leftPadding: tick.indicator.width + 8; text: tick.text; color: tick.enabled ? Theme.text : Theme.textDim; wrapMode: Text.Wrap; verticalAlignment: Text.AlignVCenter }
        background: Rectangle { radius: 8; color: "transparent"; border.width: tick.activeFocus ? Theme.focusWidth : 0; border.color: Theme.focus }
    }

    // ---- passwords ------------------------------------------------------------------------------
    Label { text: qsTr("Passwords"); color: Theme.text; font.pixelSize: Theme.fontLarge; font.bold: true; Accessible.role: Accessible.Heading }
    Label {
        Layout.fillWidth: true
        wrapMode: Text.Wrap
        color: Theme.textDim
        text: qsTr("Encrypted archives open with these passwords. Each one is tried on locked archives in the background, and the one that fits is remembered. The passwords are kept in your system's keystore.")
    }
    Label {
        objectName: "noPasswords"
        visible: root.passwords.length === 0
        Layout.fillWidth: true
        wrapMode: Text.Wrap
        color: Theme.textDim
        text: qsTr("No passwords yet.")
    }
    Repeater {
        model: root.passwords
        RowLayout {
            id: row
            required property var modelData
            required property int index
            objectName: "password" + index
            readonly property bool focused: eye.activeFocus || editButton.activeFocus || removeButton.activeFocus
            readonly property bool visibleNow: root.shown[modelData.id] !== undefined
            Layout.fillWidth: true
            spacing: 10
            onFocusedChanged: if (!focused) root.hide(modelData.id)
            Label {
                Layout.preferredWidth: 200
                text: row.modelData.label !== "" ? row.modelData.label : qsTr("Password %1").arg(row.index + 1)
                color: Theme.text
                font.bold: true
                elide: Text.ElideRight
            }
            Label {
                objectName: "secret"
                Layout.fillWidth: true
                text: row.visibleNow ? root.shown[row.modelData.id] : "••••••••"
                color: row.visibleNow ? Theme.accent : Theme.textDim
                font.family: "monospace"
                elide: Text.ElideRight
                Accessible.name: row.visibleNow ? text : qsTr("Hidden password")
            }
            Button {
                id: eye
                objectName: "eye"
                focusPolicy: Qt.StrongFocus
                padding: 10
                Accessible.name: row.visibleNow ? qsTr("Hide password") : qsTr("Show password")
                Keys.onReturnPressed: clicked()
                Keys.onEnterPressed: clicked()
                onClicked: row.visibleNow ? root.hide(row.modelData.id) : root.reveal(row.modelData.id)
                contentItem: Icon { name: row.visibleNow ? "eyeOff" : "eye"; size: 22 }
                background: Rectangle {
                    implicitWidth: 44
                    implicitHeight: 44
                    radius: Theme.radius
                    color: eye.activeFocus || eye.hovered ? Theme.surfaceHi : Qt.rgba(1, 1, 1, 0.06)
                    border.width: eye.activeFocus ? Theme.focusWidth : 0
                    border.color: Theme.focus
                }
                ToolTip.visible: hovered
                ToolTip.text: Accessible.name
            }
            Label {
                objectName: "opens"
                text: qsTr("opens %n archive(s)", "", Number(row.modelData.opens || 0))
                color: Theme.textDim
                font.pixelSize: Theme.fontSmall
            }
            FocusButton { id: editButton; objectName: "edit"; text: qsTr("Edit"); onClicked: editor.edit(row.modelData) }
            FocusButton { id: removeButton; objectName: "remove"; text: qsTr("Remove"); onClicked: root.remove(row.modelData) }
        }
    }
    FocusButton { id: addButton; objectName: "addPassword"; text: qsTr("Add password…"); onClicked: editor.add() }
    Label {
        objectName: "archiveWarning"
        visible: root.warning !== ""
        Layout.fillWidth: true
        wrapMode: Text.Wrap
        color: Theme.danger
        text: root.warning
    }
    Label {
        objectName: "archiveError"
        visible: root.error !== "" && !editor.opened
        Layout.fillWidth: true
        wrapMode: Text.Wrap
        color: Theme.danger
        text: root.error
    }

    // ---- options --------------------------------------------------------------------------------
    Label { text: qsTr("Reading archives"); color: Theme.text; font.pixelSize: Theme.fontLarge; font.bold: true; Layout.topMargin: 10; Accessible.role: Accessible.Heading }
    RowLayout {
        spacing: 10
        Label { text: qsTr("Buffer for compressed archives"); color: Theme.text }
        SpinBox {
            id: bufferBox
            objectName: "bufferMb"
            from: Number(root.status.bufferMin || 16)
            to: Number(root.status.bufferMax || 1024)
            stepSize: 16
            value: Number(root.status.bufferMb || 64)
            editable: true
            Accessible.name: qsTr("Buffer for compressed archives in MB")
            onValueModified: root.change("archiveSettings", { bufferMb: value })
        }
        Label { text: qsTr("MB"); color: Theme.textDim }
    }
    Label {
        Layout.fillWidth: true
        wrapMode: Text.Wrap
        color: Theme.textDim
        font.pixelSize: Theme.fontSmall
        text: qsTr("More makes seeking back in a compressed archive faster and uses more memory.")
    }
    Label { text: qsTr("Checking archives during a scan"); color: Theme.text }
    RowLayout {
        spacing: 6
        FocusButton {
            objectName: "depthQuick"
            text: qsTr("Quick")
            primary: root.status.scanDepth !== "thorough"
            Accessible.role: Accessible.RadioButton
            Accessible.checked: primary
            onClicked: root.change("archiveSettings", { scanDepth: "quick" })
        }
        FocusButton {
            objectName: "depthThorough"
            text: qsTr("Thorough")
            primary: root.status.scanDepth === "thorough"
            Accessible.role: Accessible.RadioButton
            Accessible.checked: primary
            onClicked: root.change("archiveSettings", { scanDepth: "thorough" })
        }
    }
    Label {
        Layout.fillWidth: true
        wrapMode: Text.Wrap
        color: Theme.textDim
        font.pixelSize: Theme.fontSmall
        text: root.status.scanDepth === "thorough"
              ? qsTr("Every part of a split archive is read, so a damaged or short part is found during the scan.")
              : qsTr("Only the first part is read, and the other parts are checked by name and size. Faster on large shares.")
    }
    Tick {
        objectName: "skipDamaged"
        text: qsTr("Skip damaged archives until they change")
        checked: root.status.skipDamaged === true
        onToggled: root.change("archiveSettings", { skipDamaged: checked })
    }

    // ---- add or edit a password -----------------------------------------------------------------
    Popup {
        id: editor
        objectName: "passwordEditor"
        property int editing: 0
        property string error: ""
        function add() { editing = 0; labelField.text = ""; secretField.text = ""; error = ""; open() }
        function edit(p) { editing = p.id; labelField.text = p.label; secretField.text = ""; error = ""; open() }
        function save() {
            if (editing === 0) root.change("archivePasswordAdd", { label: labelField.text, password: secretField.text })
            else root.change("archivePasswordEdit", { id: editing, label: labelField.text, password: secretField.text })
        }
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(560, (parent ? parent.width : 800) - 80)
        modal: true
        focus: true
        padding: 22
        closePolicy: Popup.CloseOnEscape
        background: Rectangle { radius: Theme.radius; color: Theme.surface; border.color: Theme.surfaceHi }
        onOpened: labelField.forceActiveFocus()
        onClosed: { secretField.text = ""; addButton.forceActiveFocus() }
        contentItem: ColumnLayout {
            spacing: 10
            Label { Layout.fillWidth: true; text: editor.editing === 0 ? qsTr("Add a password") : qsTr("Edit password"); color: Theme.text; font.pixelSize: Theme.fontLarge; font.bold: true; Accessible.role: Accessible.Heading }
            TextField {
                id: labelField
                objectName: "labelField"
                Layout.fillWidth: true
                placeholderText: qsTr("Name (optional)")
                Accessible.name: qsTr("Name")
                KeyNavigation.down: secretField
            }
            TextField {
                id: secretField
                objectName: "secretField"
                Layout.fillWidth: true
                echoMode: TextInput.Password
                placeholderText: editor.editing === 0 ? qsTr("Password") : qsTr("New password (empty keeps the old one)")
                Accessible.name: qsTr("Password")
                KeyNavigation.up: labelField
                KeyNavigation.down: saveButton
                onAccepted: saveButton.clicked()
            }
            Label { objectName: "editorError"; visible: editor.error !== ""; Layout.fillWidth: true; wrapMode: Text.Wrap; color: Theme.danger; text: editor.error }
            RowLayout {
                Layout.alignment: Qt.AlignRight
                spacing: 10
                FocusButton { id: cancelEdit; text: qsTr("Cancel"); KeyNavigation.right: saveButton; KeyNavigation.up: secretField; onClicked: editor.close() }
                FocusButton {
                    id: saveButton
                    objectName: "savePassword"
                    primary: true
                    text: qsTr("Save")
                    enabled: editor.editing !== 0 || secretField.text !== ""
                    KeyNavigation.left: cancelEdit
                    KeyNavigation.up: secretField
                    onClicked: editor.save()
                }
            }
        }
    }

    // ---- removing a password that opened archives -----------------------------------------------
    Popup {
        id: removeDialog
        objectName: "removeDialog"
        property var target: null
        property var items: []
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(620, (parent ? parent.width : 800) - 80)
        modal: true
        focus: true
        padding: 22
        closePolicy: Popup.CloseOnEscape
        background: Rectangle { radius: Theme.radius; color: Theme.surface; border.color: Theme.surfaceHi }
        onOpened: keepButton.forceActiveFocus()
        onClosed: addButton.forceActiveFocus()
        contentItem: ColumnLayout {
            spacing: 10
            Label {
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                text: qsTr("Remove this password?")
                color: Theme.text
                font.pixelSize: Theme.fontLarge
                font.bold: true
                Accessible.role: Accessible.Heading
            }
            Label {
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                color: Theme.text
                text: removeDialog.items.length > 0
                      ? qsTr("It opens %n archive(s). These can no longer play until the password is added again:", "", Number(removeDialog.target ? removeDialog.target.opens : 0))
                      : qsTr("It opens %n archive(s). They are locked again until the password is added again.", "", Number(removeDialog.target ? removeDialog.target.opens : 0))
            }
            Label {
                objectName: "removeItems"
                visible: removeDialog.items.length > 0
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                color: Theme.accent
                text: removeDialog.items.slice(0, 12).join("\n")
                      + (removeDialog.items.length > 12 ? "\n" + qsTr("and %n more", "", removeDialog.items.length - 12) : "")
            }
            RowLayout {
                Layout.alignment: Qt.AlignRight
                spacing: 10
                FocusButton { id: keepButton; objectName: "keepPassword"; text: qsTr("Keep"); KeyNavigation.right: confirmRemove; onClicked: removeDialog.close() }
                FocusButton {
                    id: confirmRemove
                    objectName: "confirmRemove"
                    text: qsTr("Remove")
                    KeyNavigation.left: keepButton
                    onClicked: root.change("archivePasswordRemove", { id: removeDialog.target.id })
                }
            }
        }
    }
}
