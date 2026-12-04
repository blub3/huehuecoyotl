import QtQuick
import QtTest
import CoyotlUi

// Issue #206: Settings → Archives with a stub core: the passwords without their text, the eye
// that shows one only while its row has focus, adding one, removing one that opened archives
// (asked first, naming the items), and the options.
Item {
    id: root
    width: 1000
    height: 900
    QtObject {
        id: stub
        signal musicDetailReady(var requestId, string kind, var detail)
        signal requestFailed(var requestId, int kind, string message)
        property int next: 0
        property var calls: []
        property var status: ({ passwords: [{ id: 1, label: "Old", opens: 0 }, { id: 2, label: "Films", opens: 2 }],
                                bufferMb: 64, bufferMin: 16, bufferMax: 1024, scanDepth: "quick", skipDamaged: false })
        function libraryCall(action, args) {
            const id = ++next
            calls = calls.concat([{ action: action, args: args }])
            let kind = "archives", d = status
            if (action === "archivePassword") { kind = "archivePassword"; d = { id: args.id, password: "secret-" + args.id } }
            if (action === "archivePasswordRemovePreview") { kind = "archivePasswordRemovePreview"; d = { id: args.id, items: ["Heat", "Ronin"] } }
            if (action === "archiveSettings") d = Object.assign({}, status, args)
            if (action === "archivePasswordAdd" && args.password === "") {
                Qt.callLater(() => stub.requestFailed(id, 3, "Please enter a password."))
                return id
            }
            Qt.callLater(() => stub.musicDetailReady(id, kind, d))
            return id
        }
    }
    ArchiveSettings { id: page; width: 900; backend: stub }
    TestCase {
        name: "ArchiveSettings"
        when: windowShown
        function row(i) { return findChild(page, "password" + i) }
        function lastCall() { return stub.calls[stub.calls.length - 1] }
        function init() {
            stub.calls = []
            tryVerify(() => page.passwords.length === 2)
        }
        function test_rowsHideThePasswords() {
            compare(findChild(row(0), "secret").text, "••••••••")
            verify(findChild(row(1), "opens").text.indexOf("2") >= 0)
            verify(!stub.calls.some(c => c.action === "archivePassword"))
        }
        function test_eyeShowsWhileFocused() {
            const eye = findChild(row(1), "eye")
            eye.forceActiveFocus()
            eye.clicked()
            tryCompare(findChild(row(1), "secret"), "text", "secret-2")
            compare(lastCall().args.id, 2)
            // The eye again hides it.
            eye.clicked()
            compare(findChild(row(1), "secret").text, "••••••••")
            // Shown, then focus leaves the row: hidden again.
            eye.clicked()
            tryCompare(findChild(row(1), "secret"), "text", "secret-2")
            findChild(page, "addPassword").forceActiveFocus()
            compare(findChild(row(1), "secret").text, "••••••••")
            compare(page.shown[2], undefined)
        }
        function test_addPassword() {
            findChild(page, "addPassword").clicked()
            const ed = findChild(page, "passwordEditor")
            tryCompare(ed, "opened", true)
            const save = findChild(ed.contentItem, "savePassword")
            verify(!save.enabled)
            findChild(ed.contentItem, "labelField").text = "New"
            findChild(ed.contentItem, "secretField").text = "pw"
            save.clicked()
            tryCompare(ed, "visible", false)
            compare(lastCall().action, "archivePasswordAdd")
            compare(lastCall().args.label, "New")
            compare(lastCall().args.password, "pw")
        }
        function test_removeUnusedAsksNothing() {
            findChild(row(0), "remove").clicked()
            tryVerify(() => lastCall().action === "archivePasswordRemove")
            compare(lastCall().args.id, 1)
            verify(!findChild(page, "removeDialog").opened)
        }
        function test_removeInUseNamesTheItems() {
            findChild(row(1), "remove").clicked()
            const dlg = findChild(page, "removeDialog")
            tryCompare(dlg, "opened", true)
            compare(stub.calls[0].action, "archivePasswordRemovePreview")
            compare(findChild(dlg.contentItem, "removeItems").text, "Heat\nRonin")
            // Keep: nothing removed.
            findChild(dlg.contentItem, "keepPassword").clicked()
            tryCompare(dlg, "visible", false)
            verify(!stub.calls.some(c => c.action === "archivePasswordRemove"))
            findChild(row(1), "remove").clicked()
            tryCompare(dlg, "opened", true)
            findChild(dlg.contentItem, "confirmRemove").clicked()
            tryVerify(() => lastCall().action === "archivePasswordRemove")
            compare(lastCall().args.id, 2)
            tryCompare(dlg, "visible", false)
        }
        function test_options() {
            findChild(page, "depthThorough").clicked()
            tryVerify(() => lastCall().action === "archiveSettings")
            compare(lastCall().args.scanDepth, "thorough")
            tryCompare(findChild(page, "depthThorough"), "primary", true)
            const skip = findChild(page, "skipDamaged")
            skip.toggle(); skip.toggled()
            tryVerify(() => lastCall().args.skipDamaged === true)
            const buf = findChild(page, "bufferMb")
            compare(buf.value, 64)
            compare(buf.from, 16)
            compare(buf.to, 1024)
            buf.increase(); buf.valueModified()
            tryVerify(() => lastCall().args.bufferMb === 80)
        }
    }
}
