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
        expect(offline.status == .offline,"offline")
        let bad = UpdateCoordinator { Data("{}".utf8) }
        await bad.check(preview:true,busy:{false},publish:{_ in})
        expect(bad.status == .unavailable,"malformed response")
        let suite = "HuaiDJ.ReleaseTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        var requests = [String?]()
        var reply = ReleaseResponse(code:200,data:data,etag:"\"abc\"")
        func instance() -> UpdateCoordinator {
            UpdateCoordinator(store:defaults,clock:{now},fetch:{ tag in
                requests.append(tag)
                if reply.code == 0 { throw URLError(.notConnectedToInternet) }
                return reply
            })
        }
        var client = instance()
        func request(_ manual:Bool = true) async {
            await client.check(preview:true,manual:manual,busy:{false},publish:{_ in})
        }
        await request(false)
        expect(client.lastSuccess == now && !client.expired && requests.count == 1,"200 saves checked time")
        client = instance()
        await request(false)
        expect(client.status == .available(offer) && requests.count == 1,"restart uses fresh list")
        now.addTimeInterval(100)
        reply = ReleaseResponse(code:304)
        await request()
        expect(requests.last! == "\"abc\"" && client.lastSuccess == now && client.status == .available(offer),"manual conditional 304")
        let last = now
        now.addTimeInterval(86400)
        reply = ReleaseResponse(code:403,remaining:"0",reset:String(Int(now.timeIntervalSince1970)+120))
        await request(false)
        let until = now.addingTimeInterval(121)
        expect(client.status == .limited(until) && client.expired && client.lastSuccess == last,"403 reset preserves expired list")
        client = instance()
        await request()
        await request(false)
        expect(client.status == .limited(until) && requests.count == 3,"manual and automatic backoff after restart")
        now = until
        reply = ReleaseResponse(code:429,retry:"70")
        await request()
        expect(client.status == .limited(now.addingTimeInterval(70)),"429 Retry-After")
        now.addTimeInterval(70)
        reply = ReleaseResponse(code:403,data:Data("secondary rate limit".utf8))
        await request()
        expect(client.status == .limited(now.addingTimeInterval(240)),"secondary limit exponential fallback")
        now.addTimeInterval(240)
        reply = ReleaseResponse(code:403)
        await request()
        expect(client.status == .unavailable && client.lastSuccess == last,"ordinary 403 is not current")
        reply = ReleaseResponse(code:0)
        await request()
        expect(client.status == .offline && client.cachedOffer(preview:true) == offer && client.expired,"offline cached result")
        reply = ReleaseResponse(code:200,data:Data("[]".utf8))
        await request()
        expect(client.status == .current && !client.expired && client.lastSuccess == now,"200 no update")
        reply = ReleaseResponse(code:304)
        await request()
        expect(client.status == .unavailable,"304 without validator refused")
        let callsBefore = requests.count
        await request(false)
        expect(client.status == .unavailable && requests.count == callsBefore,"automatic failure backoff")
        let coalesced = UpdateCoordinator(store:nil,fetch:{ _ in
            requests.append(nil)
            try await Task.sleep(nanoseconds:20_000_000)
            return ReleaseResponse(code:200,data:data)
        })
        var events = [UpdateCoordinator.Status]()
        let first = Task { @MainActor in
            await coalesced.check(preview:true,manual:false,busy:{false},publish:{events.append($0)})
        }
        await Task.yield()
        await coalesced.check(preview:true,manual:true,busy:{false},publish:{events.append($0)})
        await first.value
        expect(events.filter{$0 == .available(offer)}.count == 2 && requests.count == callsBefore+1,"one request serves two callers")
        let epoch = Date(timeIntervalSince1970:0)
        let header = ReleaseResponse(code:429,retry:"Thu, 01 Jan 1970 00:02:00 GMT")
        expect(header.retryDate(now:epoch,failures:0) == epoch.addingTimeInterval(120),"HTTP-date retry header")
        let both = ReleaseResponse(code:403,remaining:"0",reset:"120",retry:"180")
        expect(both.retryDate(now:epoch,failures:0) == epoch.addingTimeInterval(180),"respect later deadline")
        reply = ReleaseResponse(code:200,data:data,remaining:"0",reset:String(Int(now.timeIntervalSince1970)+80))
        await request()
        expect(client.status == .available(offer),"last quota request still succeeds")
        let exhausted = requests.count
        await request()
        expect(client.status == .limited(now.addingTimeInterval(81)) && requests.count == exhausted,"manual respects exhausted quota")
        print(total,"checks complete")
    }
}
