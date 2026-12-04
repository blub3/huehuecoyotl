import QtQuick
import QtTest
import CoyotlUi

// Issue #207: the archive badge with a stub core: in an archive or a split one, the parts list
// with sizes, stored or compressed, and the Locked, Incomplete and Damaged states with Check
// again; nothing for a file outside archives.
Item {
    id: root
    width: 1000
    height: 800
    QtObject {
        id: stub
        signal musicDetailReady(var requestId, string kind, var detail)
        signal requestFailed(var requestId, int kind, string message)
        signal libraryChanged()
        property int next: 0
        property var calls: []
        property var answer: ({})
        function libraryCall(action, args) {
            const id = ++next
            calls = calls.concat([{ action: action, args: args }])
            const d = Object.assign({ fileId: args.fileId }, answer)
            if (action === "archiveRecheck") d.checking = true
            Qt.callLater(() => stub.musicDetailReady(id, "archiveInfo", d))
            return id
        }
    }
    ArchiveBadge { id: badge; width: 900; backend: stub }

    function ok(extra) {
        return Object.assign({ inArchive: true, name: "Heat.part1.rar", format: "rar", state: "ok", reason: null,
            partCount: 3, found: 3, missing: [], checkedAt: 1790000000, thorough: true, stored: true, encrypted: false,
            parts: [{ name: "Heat.part1.rar", size: 104857600 }, { name: "Heat.part2.rar", size: 104857600 }, { name: "Heat.part3.rar", size: 52428800 }] }, extra || {})
    }
    property int fileNo: 0
    function show(answer, path) {
        stub.answer = answer
        badge.file = { id: ++fileNo, path: path || "Movies/Heat.part1.rar//Heat/Heat.mkv" }
    }

    TestCase {
        name: "ArchiveBadge"
        when: windowShown
        function dialog() { return findChild(badge, "archiveParts") }
        function init() { stub.calls = [] }
        function cleanup() { if (dialog().opened) { dialog().close(); tryCompare(dialog(), "visible", false) } }

        function test_notInArchive() {
            root.show(root.ok(), "Movies/Heat (1995).mkv")
            wait(20)
            compare(stub.calls.length, 0)
            verify(!badge.visible)
            verify(!badge.locked)
        }
        function test_splitArchiveBadgeAndParts() {
            root.show(root.ok())
            tryCompare(badge, "visible", true)
            compare(stub.calls[0].action, "archiveInfo")
            const b = findChild(badge, "archiveBadge")
            verify(b.Accessible.name.indexOf("Split archive") === 0)
            verify(b.Accessible.name.indexOf("3") > 0)
            verify(!findChild(badge, "checkAgain").visible)
            b.clicked()
            tryCompare(dialog(), "opened", true)
            const c = dialog().contentItem
            verify(findChild(c, "checkLine").text.indexOf("headers checked on") > 0)
            verify(findChild(c, "storedLine").text.indexOf("Stored") === 0)
            const list = findChild(c, "partList")
            compare(list.count, 3)
            compare(findChild(c, "partState") !== null, true)
            verify(!findChild(c, "partsCheckAgain").visible)
        }
        function test_singleArchiveCompressed() {
            root.show(root.ok({ partCount: 1, found: 1, stored: false, thorough: false, parts: [{ name: "Heat.zip", size: 1000 }] }), "Heat.zip//Heat.mkv")
            tryCompare(badge, "visible", true)
            compare(findChild(badge, "archiveBadge").Accessible.name, "In archive")
            findChild(badge, "archiveBadge").clicked()
            tryCompare(dialog(), "opened", true)
            const c = dialog().contentItem
            verify(findChild(c, "storedLine").text.indexOf("Compressed: seeking can be slow") === 0)
            verify(findChild(c, "checkLine").text.indexOf("first part checked") > 0)
        }
        function test_locked() {
            root.show(root.ok({ state: "locked", reason: "a password is needed", stored: null, encrypted: null }))
            tryCompare(badge, "locked", true)
            compare(findChild(badge, "archiveBadge").Accessible.name, "Locked")
            verify(!findChild(badge, "checkAgain").visible)
        }
        function test_incompleteNamesMissingAndChecksAgain() {
            root.show(root.ok({ state: "incomplete", reason: "2 part(s) missing", found: 3, partCount: 5,
                                missing: ["Heat.part4.rar", "Heat.part5.rar"], stored: null }))
            tryCompare(badge, "visible", true)
            verify(!badge.locked)
            const problem = findChild(badge, "archiveProblem")
            verify(problem.visible)
            verify(problem.text.indexOf("Heat.part4.rar, Heat.part5.rar") > 0)
            findChild(badge, "archiveBadge").clicked()
            tryCompare(dialog(), "opened", true)
            const list = findChild(dialog().contentItem, "partList")
            compare(list.count, 5)
            dialog().close()
            tryCompare(dialog(), "visible", false)
            const again = findChild(badge, "checkAgain")
            verify(again.visible)
            again.clicked()
            tryVerify(() => stub.calls[stub.calls.length - 1].action === "archiveRecheck")
            tryCompare(badge, "checking", true)
            verify(!again.enabled)
            compare(problem.text, "Checking again…")
        }
        function test_damaged() {
            root.show(root.ok({ state: "damaged", reason: "Heat.part2.rar: broken header" }))
            tryCompare(badge, "visible", true)
            verify(findChild(badge, "archiveProblem").text.indexOf("Damaged: Heat.part2.rar") === 0)
            verify(findChild(badge, "checkAgain").visible)
        }
        function test_reloadsAfterAScan() {
            root.show(root.ok())
            tryCompare(badge, "visible", true)
            const n = stub.calls.length
            stub.libraryChanged()
            tryVerify(() => stub.calls.length === n + 1)
        }
        function test_keyboard() {
            root.show(root.ok({ state: "damaged", reason: "x" }))
            tryCompare(badge, "visible", true)
            badge.focusFirst()
            const b = findChild(badge, "archiveBadge")
            verify(b.activeFocus)
            keyClick(Qt.Key_Right)
            verify(findChild(badge, "checkAgain").activeFocus)
            keyClick(Qt.Key_Left)
            verify(b.activeFocus)
            keyClick(Qt.Key_Return)
            tryCompare(dialog(), "opened", true)
            verify(findChild(dialog().contentItem, "closeParts").activeFocus)
            keyClick(Qt.Key_Left)
            verify(findChild(dialog().contentItem, "partsCheckAgain").activeFocus)
        }
    }
}
