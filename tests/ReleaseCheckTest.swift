import Foundation

@main struct ReleaseCheckTest {
    @MainActor static func main() async throws {
        typealias Row = [String:Any]
        func row(_ tag: String, preview: Bool = false, draft: Bool = false, cpu: String = "Intel",
                 wrongURL: Bool = false, duplicate: Bool = false) -> Row {
            let name = "HuaiDJ-Toolbox-\(tag.dropFirst())-Mac-\(cpu).zip"
            let url = "https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/download/\(tag)/\(name)"
            let asset: Row = ["name":name, "state":"uploaded", "size":123, "browser_download_url":wrongURL ? "https://example.org/" : url]
            return ["tag_name":tag, "prerelease":preview, "draft":draft, "assets":duplicate ? [asset,asset] : [asset]]
        }
        func pack(_ rows:[Row]) throws -> Data { try JSONSerialization.data(withJSONObject: rows) }
        func select(_ rows:[Row], _ preview:Bool = true, _ arch:String = "x86_64") throws -> String? {
            try ReleaseCheck.select(pack(rows),preview:preview,architecture:arch)?.version.tag
        }
        var total = 0
        func expect(_ value:Bool, _ name:String) {
            precondition(value, name)
            total += 1
            print("PASS",name)
        }
        let stable = row("v2.3.1"), preview = row("v2.3.2-preview.10",preview:true)
        let mixed = [preview, stable, row("v2.3.2-preview.2",preview:true)]
        expect(try select(mixed,false) == "v2.3.1","stable outranks installed preview")
        expect(try select(mixed) == "v2.3.2-preview.10","numeric preview order")
        expect(try select(mixed,true,"arm64") == nil,"Intel excluded on arm64")
        expect(try select([row("v2.4.0",cpu:"Apple-Silicon")],true,"arm64") == "v2.4.0","arm64")
        expect(try select([row("v2.4.0",draft:true)]) == nil,"draft")
        expect(try select([row("v2.3.0-dj-usb-preview.2",preview:true)]) == nil,"222 legacy preview")
        expect(try select([row("v2.3.0"),row("v2.3.1-preview.1",preview:true)]) == nil,"older and same")
        expect(try select([row("v2.3.2-preview.1"),row("v2.3.4",preview:true)]) == nil,"invalid channels")
        expect(try select([row("v2.3.4",wrongURL:true)]) == nil,"foreign host")
        expect(try select([row("v2.3.4",duplicate:true)]) == nil,"duplicate asset")
        expect(try select([row("v2.03.4"),row("v3.0.0/../../x"),row("v3.0.0-preview.0",preview:true)]) == nil,"malformed")
        expect((try? select([stable,stable])) == nil,"ambiguous release")
        let data = try pack([stable,row("v2.3.1",cpu:"Apple-Silicon")].map { $0 })
        var busy = true, count = 0
        let service = UpdateCoordinator { count += 1; return data }
        func check() async { await service.check(preview:true, busy:{busy}, publish:{_ in}) }
        await check()
        expect(service.status == .deferred && count == 0,"defer before network")
        busy = false
        await check()
        guard case .available(let offer) = service.status else { fatalError("missing offer") }
        expect(offer.page.absoluteString == "https://github.com/huaidj/huaidj-toolbox-mac-ci/releases/tag/v2.3.1","manual link only")
        let race = UpdateCoordinator { busy = true; return data }
        await race.check(preview:true,busy:{busy},publish:{_ in})
        expect(race.status == .deferred,"busy during fetch")
        let offline = UpdateCoordinator { throw URLError(.notConnectedToInternet) }
        await offline.check(preview:true,busy:{false},publish:{_ in})
        expect(offline.status == .unavailable,"offline")
        let bad = UpdateCoordinator { Data("{}".utf8) }
        await bad.check(preview:true,busy:{false},publish:{_ in})
        expect(bad.status == .unavailable,"malformed response")
        print(total,"checks complete")
    }
}
