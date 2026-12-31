import Foundation
import Darwin

func qaLog(_ text: String) {}

// QA assertions fail with a normal non-zero exit, never SIGTRAP/precondition crash dialogs.
// Same-name shadow of Swift's standard precondition; call-site semantics and exit code 133 stay unchanged.
func precondition(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String = "",
                  file: StaticString = #fileID, line: UInt = #line) {
    guard condition() else {
        let detail = message()
        FileHandle.standardError.write(Data("FAIL \(file):\(line)\(detail.isEmpty ? "" : " — \(detail)")\n".utf8))
        fflush(stdout)
        exit(133)
    }
}

@main struct UpdateNotesQA {
    @MainActor static func main() async {
        guard Bundle.main.bundleIdentifier == "club.huaidj.qa.p01.notes231017" else { exit(64) }
        let state = StudioState(history: OutputHistory(storage: nil))
        let zh = ToolboxNotes.route(language: "zh-Hans")
        let en = ToolboxNotes.route(language: "en-US")
        precondition(zh.absoluteString == "https://huaidj.club/updates/toolbox/")
        precondition(en.absoluteString == "https://huaidj.club/updates/toolbox/en/")
        precondition(!ToolboxNotes.accepts(en, language: "zh"))
        precondition(ToolboxNotes.isNotesPage(Data(#"<meta name="huaidj-product" content="toolbox">"#.utf8)))
        precondition(!ToolboxNotes.isNotesPage(Data("<html>404</html>".utf8)))
        precondition(ToolboxNotes.isNotesPage(Data(#"<article id="v23101-5"></article><article id="v23101-6"></article>"#.utf8)))
        precondition(!ToolboxNotes.isNotesPage(Data(#"<article id="v23101-5"></article>"#.utf8)))
        var opened = [URL]()
        func record(_ url: URL) -> Bool { opened.append(url); return true }
        await state.showVersionNotes(language: "zh", resolve: { _ in zh }, open: record)
        precondition(opened == [zh])
        state.downloads.setLoadingForTest(true)
        await state.showVersionNotes(language: "en", resolve: { _ in en }, open: record)
        await state.openOfficialSite(resolve: { en }, open: record)
        state.downloads.setLoadingForTest(false)
        await state.showVersionNotes(language: "en", resolve: { _ in
            state.downloads.setLoadingForTest(true)
            return en
        }, open: record)
        precondition(opened == [zh] && state.updateBusy)
        state.downloads.setLoadingForTest(false)
        state.convert.running = true
        await state.showVersionNotes(language: "en", resolve: { _ in en }, open: record)
        state.convert.running = false
        await state.showVersionNotes(language: "en", resolve: { _ in state.check.running = true; return en }, open: record)
        state.check.running = false
        precondition(opened == [zh] && !state.openingWebsite)
        await state.showVersionNotes(language: "zh", resolve: { _ in nil }, open: record)
        precondition(state.notesUnavailable)
        await state.showVersionNotes(language: "zh", resolve: { _ in URL(string:"https://example.org/") }, open: record)
        precondition(opened == [zh] && state.notesUnavailable)
        await state.showVersionNotes(language: "en", resolve: { _ in en }, open: { _ in false })
        precondition(state.notesUnavailable)
        await state.showVersionNotes(language: "en", resolve: { _ in en }, open: record)
        precondition(opened == [zh,en] && !state.notesUnavailable)
        print("PASS injected update actions; no network or browser opened")
    }
}
