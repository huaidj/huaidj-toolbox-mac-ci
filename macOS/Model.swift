import SwiftUI
import AppKit
import UniformTypeIdentifiers
import CryptoKit
import Darwin

// Cache only successfully decoded, complete reports from the current helper set.
// Full-file hashing and cache I/O run outside the main actor. No source path or audio
// is serialized. Replacements, edits during inspection and changed tools miss safely.
struct InspectionStore:Sendable {
    struct Stamp:Equatable,Sendable {
        let device:Int32, inode:UInt64, bytes:Int64, modified:Int, nanos:Int, changed:Int, revision:Int
        init?(_ url:URL){
            var s=stat()
            guard lstat(url.path,&s)==0,(s.st_mode & 0o170000)==0o100000,s.st_size>0 else{return nil}
            device=Int32(s.st_dev);inode=UInt64(s.st_ino);bytes=Int64(s.st_size)
            modified=Int(s.st_mtimespec.tv_sec);nanos=Int(s.st_mtimespec.tv_nsec)
            changed=Int(s.st_ctimespec.tv_sec);revision=Int(s.st_ctimespec.tv_nsec)
        }
    }
    struct Identity:Sendable {
        let file:URL, stamp:Stamp, key:String
    }
    private struct Entry:Codable {
        let key:String, fields:[String], checksum:String
    }
    private let folder:URL
    private let dependencies:[URL:Stamp]
    private let version:String

    private static func hex(_ digest:SHA256.Digest)->String{
        digest.map{String(format:"%02x",$0)}.joined()
    }
    private static func digest(_ text:String)->String{
        hex(SHA256.hash(data:Data(text.utf8)))
    }
    private static func fingerprint(_ file:URL,audio:Bool)->(Stamp,String)?{
        guard let start=Stamp(file),let input=try? FileHandle(forReadingFrom:file) else{return nil}
        defer{try? input.close()}
        do{
            var hash=SHA256()
            var size:Int64=0
            if audio {
                // Match the native input guard before streaming more than a header.
                guard let head=try input.read(upToCount:64),head.count>=16,
                      !head.starts(with:Data("SQLite format 3\0".utf8)),
                      !head.allSatisfy({[UInt8(9),10,12,13].contains($0) || ($0>=32 && $0 != 127)}) else{return nil}
                hash.update(data:head);size=Int64(head.count)
            }
            while !Task.isCancelled,let block=try input.read(upToCount:1_048_576),!block.isEmpty {
                hash.update(data:block);size+=Int64(block.count)
            }
            guard !Task.isCancelled,size==start.bytes,Stamp(file)==start else{return nil}
            return (start,hex(hash.finalize()))
        }catch{return nil}
    }
    init?(folder:URL?,tools:URL){
        guard let folder=folder else{return nil}
        do{
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            let v=try folder.resourceValues(forKeys:[.isSymbolicLinkKey,.isDirectoryKey,.volumeIsLocalKey])
            guard v.isDirectory==true,v.isSymbolicLink != true,v.volumeIsLocal==true else{return nil}
        }catch{return nil}
        var versions=["mac-qc-v1"],files=[URL:Stamp]()
        for name in ["huaidj-check","ffprobe","ffmpeg"] {
            let location=tools.appendingPathComponent(name)
            guard FileManager.default.isExecutableFile(atPath:location.path),
                  let (stamp,sha)=Self.fingerprint(location,audio:false) else{return nil}
            files[location]=stamp;versions.append(sha)
        }
        self.folder=folder;dependencies=files;version=Self.digest(versions.joined(separator:"|"))
    }
    private func eligible(_ url:URL)->Bool{
        guard ["wav","aiff","aif","flac","m4a","ogg","opus","mp3","aac"].contains(url.pathExtension.lowercased()),
              ImportScanner.permitted(url),
              let v=try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.volumeIsLocalKey]),
              v.isRegularFile==true,v.isSymbolicLink != true,v.volumeIsLocal==true else{return false}
        return dependencies.allSatisfy{Stamp($0.key)==$0.value}
    }
    func identify(_ url:URL)->Identity?{
        guard eligible(url),let (stamp,sha)=Self.fingerprint(url,audio:true) else{return nil}
        let path=Self.digest(url.standardizedFileURL.path)
        let key=Self.digest([version,path,url.pathExtension.lowercased(),sha].joined(separator:"|"))
        return Identity(file:folder.appendingPathComponent(path+".json"),stamp:stamp,key:key)
    }
    static func complete(_ f:[String])->Bool{
        guard f.count==5,["需复核","未见异常"].contains(f[0]),
              f.allSatisfy({!$0.isEmpty && $0.utf8.count<4096 && !$0.contains("\\") && !$0.contains("\n")}),
              f[1].contains(" Hz · "),f[2].hasPrefix("前 / 中 / 后"),
              f[3].hasPrefix("完整解码 ") || f[3].hasPrefix("帧数吻合，已解码 "),
              f[3].contains("个满幅样本"),f[3].contains(" · 峰值 "),
              QualityBrief.from(f).status != "无法判断" else{return false}
        return f.enumerated().allSatisfy{!$0.element.contains("/") || $0.offset==2 && !$0.element.replacingOccurrences(of:"前 / 中 / 后",with:"").contains("/")}
    }
    private static func checksum(_ key:String,_ fields:[String])->String{
        digest(([key]+fields).joined(separator:"\n"))
    }
    func read(_ id:Identity,source:URL)->[String]?{
        guard !Task.isCancelled,let record=Stamp(id.file),record.bytes<32_768,
              let data=try? Data(contentsOf:id.file),let e=try? JSONDecoder().decode(Entry.self,from:data),
              e.key==id.key,e.checksum==Self.checksum(id.key,e.fields),Self.complete(e.fields),
              eligible(source),Stamp(source)==id.stamp else{return nil}
        return e.fields
    }
    func save(_ fields:[String],id:Identity,source:URL){
        guard !Task.isCancelled,Self.complete(fields),eligible(source),Stamp(source)==id.stamp else{return}
        let record=Entry(key:id.key,fields:fields,checksum:Self.checksum(id.key,fields))
        guard let data=try? JSONEncoder().encode(record) else{return}
        try? data.write(to:id.file,options:.atomic)
    }
}


struct Recommendation:Decodable {
    let action:String
    let note:String
}
struct AudioMeta:Decodable {
    let Title,Artist,Album,Label,Producer,ReleaseDate,Format,Warning:String
    let Channels,SampleRate,Bits:Int
    let seconds:Double
    let thumbnail:Data?
    let plans:[String:Recommendation]
}
struct Artwork:Decodable {let Cover:Data?; let peaks:[Float]}
struct Item: Identifiable {
    let id = UUID()
    let url: URL
    let relative: String
    var alias = ""
    var meta:AudioMeta?
    var image:NSImage?
    var brief:QualityBrief?
    var reused=false
    var bytes=0
    var player=""
    var title:String{alias.isEmpty ? (meta?.Title ?? url.deletingPathExtension().lastPathComponent):alias}
    var artist:String{meta?.Artist.isEmpty == false ? meta!.Artist:"未知艺人"}
    var codec:String{meta?.Format ?? url.pathExtension.uppercased()}
    var spec:String{
        guard let m=meta, m.SampleRate>0 else{return ""}
        let hz=Double(m.SampleRate)/1000
        return hz.formatted(.number.precision(.fractionLength(0...3)))+" kHz"+(m.Bits>0 ? " · \(m.Bits) bit":"")
    }
    var duration:String{let n=Int(meta?.seconds ?? 0);return n>0 ? String(format:"%d:%02d",n/60,n%60):"—"}

    var state = "等待"
    var note = ""
    var output = ""
    var name:String { alias.isEmpty ? url.lastPathComponent : alias }
}

struct Profile: Decodable { let id: String; let label: String }
struct Catalog: Decodable { let devices: [Profile] }
let modes = ["Aiff24","Aiff16","Wav24","Wav16","Flac","Mp3","M4a"]
let modeLabels = ["AIFF 24 位","AIFF 16 位","WAV 24 位","WAV 16 位","FLAC","MP3 320 kbps","M4A 256 kbps"]
let rates = ["keep","44100","48000","88200","96000"]

private struct ImportFile: Sendable {
    let url: URL
    let relative: String
}
private struct ImportResult: Sendable {
    var files: [ImportFile] = []
    var skipped = 0
}
private enum ImportScanner {
    private static let protectedExtensions:Set<String>=["db","edb","pdb","sqlite","sqlite3","csv"]
    private static let audioFileExtensions:Set<String>=["aiff","aif","wav","mp3","m4a","flac","aac","opus","ogg","wma","ncm"]
    private static let libraryMarkers:Set<String>=["master.db","master.db-wal","master.db-shm","rekordbox.xml","export.pdb"]
    private static func isExistingAudioFile(_ url:URL)->Bool{
        guard Self.audioFileExtensions.contains(url.pathExtension.lowercased()) else{return false}
        var isDir:ObjCBool=false
        return FileManager.default.fileExists(atPath:url.path,isDirectory:&isDir) && !isDir.boolValue
    }
    // Boundary v2: directory components are strict; an existing ordinary audio file may contain
    // "rekordbox" in its own name (e.g. "my rekordbox mix.wav"). Links are resolved, not blanket
    // rejected; both spellings are checked so /tmp and symlinked music folders work.
    private static func cleanComponents(_ url:URL,leafAudio:Bool)->Bool{
        let parts=url.pathComponents
        for (i,p) in parts.enumerated(){
            let k=p.lowercased().trimmingCharacters(in:CharacterSet(charactersIn:" ."))
            if k.isEmpty{continue}
            let leaf=i==parts.count-1
            if !(leaf && leafAudio){
                if k.contains("rekordbox"){return false}
                if ["pioneer","pioneer dj","pioneerdj","alphatheta"].contains(k){return false}
            }
            if Self.protectedExtensions.contains((k as NSString).pathExtension){return false}
        }
        return true
    }
    // Name-only signature of a renamed library root: master.db / rekordbox.xml / export.pdb
    // (also -wal/-shm) in the item's folder or any ancestor. The databases are never opened.
    private static func libraryMarkerNear(_ url:URL)->Bool{
        let std=url.standardizedFileURL
        var isDir:ObjCBool=false
        let exists=FileManager.default.fileExists(atPath:std.path,isDirectory:&isDir)
        // Walk NSString paths: URL.deletingLastPathComponent() on macOS turns "/" into "/.."
        // and never equals its parent, which made the old URL-based walk loop forever.
        var cur=(exists && isDir.boolValue) ? std.path : (std.path as NSString).deletingLastPathComponent
        let fm=FileManager.default
        var steps=0
        while !cur.isEmpty && steps<1024{
            steps+=1
            if let names=try? fm.contentsOfDirectory(atPath:cur){
                for n in names{
                    let k=n.lowercased().trimmingCharacters(in:CharacterSet(charactersIn:" ."))
                    if Self.libraryMarkers.contains(k){return true}
                }
            }
            let parent=(cur as NSString).deletingLastPathComponent
            if parent==cur || parent.isEmpty{break}
            cur=parent
        }
        return false
    }
    static func permitted(_ u:URL)->Bool{
        guard u.isFileURL else{return false}
        #if QA
        qaLog("permit begin \(u.path)")
        #endif
        // standardizedFileURL only removes ./..; resolvingSymlinksInPath canonicalises an
        // ancestor alias (e.g. /tmp/lib-link/sub -> .../rekordbox/sub) before the name check.
        let raw=u.standardizedFileURL
        let resolved=u.resolvingSymlinksInPath().standardizedFileURL
        #if QA
        qaLog("permit resolved \(resolved.path)")
        #endif
        for url in (raw.path == resolved.path ? [raw] : [raw,resolved]) {
            #if QA
            qaLog("permit name check \(url.path)")
            #endif
            if !cleanComponents(url,leafAudio:isExistingAudioFile(url)){return false}
        }
        #if QA
        qaLog("permit markers raw")
        #endif
        if libraryMarkerNear(raw) || (raw.path != resolved.path && libraryMarkerNear(resolved)){return false}
        #if QA
        qaLog("permit allowed \(u.lastPathComponent)")
        #endif
        return true
    }
    // This is non-actor-isolated: directory listing, resource lookups and path guards
    // must not block the main actor, even on a slow disk. Publish rows only after this work.
    static func collect(_ urls:[URL],existing:Set<String>,capacity:Int,scan:Bool)->ImportResult {
        let exts=Set(["aiff","aif","wav","mp3","m4a","flac","aac","opus","ogg"]+(scan ? [] : ["wma","ncm"]))
        var seen=existing
        var result=ImportResult()
        var count=0
        func canContinue()->Bool {
            !Task.isCancelled && result.files.count<capacity && count<50000
        }
        func one(_ u:URL,_ relative:String,alreadyPermitted:Bool=false) {
            let key=u.standardizedFileURL.path
            guard exts.contains(u.pathExtension.lowercased()),!seen.contains(key),
                  (alreadyPermitted || permitted(u)),
                  let v=try? u.resourceValues(forKeys:[.isSymbolicLinkKey,.isRegularFileKey,.volumeIsLocalKey]),
                  v.isSymbolicLink != true,v.isRegularFile == true,v.volumeIsLocal != false
            else {result.skipped+=1;return}
            seen.insert(key)
            result.files.append(ImportFile(url:u.standardizedFileURL,relative:relative))
        }
        for raw in urls {
            guard canContinue() else{break}
            count+=1
            guard permitted(raw) else{result.skipped+=1;continue}
            let rawAttr=try? raw.resourceValues(forKeys:[.isSymbolicLinkKey,.volumeIsLocalKey])
            if rawAttr?.isSymbolicLink == true || rawAttr?.volumeIsLocal == false {result.skipped+=1;continue}
            // Enumerate canonical targets; keep the original spelling check above.
            let u=raw.resolvingSymlinksInPath().standardizedFileURL
            let attr=try? u.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey,.volumeIsLocalKey])
            if attr?.isSymbolicLink == true || attr?.volumeIsLocal == false {result.skipped+=1;continue}
            if attr?.isDirectory == true {
                guard let it=FileManager.default.enumerator(at:u,includingPropertiesForKeys:[.isRegularFileKey,.isDirectoryKey,.isSymbolicLinkKey],options:[.skipsHiddenFiles,.skipsPackageDescendants]) else{result.skipped+=1;continue}
                let depth=u.pathComponents.count
                while canContinue(),let f=it.nextObject() as? URL {
                    count+=1
                    if !permitted(f){it.skipDescendants();continue}
                    let v=try? f.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
                    if v?.isSymbolicLink == true {it.skipDescendants();continue}
                    if v?.isDirectory == true {continue}
                    let rel=f.deletingLastPathComponent().pathComponents.dropFirst(depth).joined(separator:"/")
                    one(f,rel,alreadyPermitted:true)
                }
            } else {one(u,"")}
        }
        return result
    }
}

@MainActor
final class QueueModel: ObservableObject {
    @Published var items = [Item]()
    @Published var selected:UUID?
    @Published var running = false
    @Published var progress = "等待添加文件"
    @Published var review = false
    @Published var device = ""
    @Published var manual = false
    @Published var mode = 0
    @Published var rate = "keep"
    @Published var preserve = true
    @Published var destination:URL?
    @Published var planned = ""
    @Published var filter=""
    @Published var peaks=[Float]()
    @Published var artwork:NSImage?
    @Published var detail=true
    @Published var forceDetail=false
    @Published var complete=0
    @Published var batchSize=0
    @Published var reading=false
    @Published var lastReport:URL?
    var artTask:Task<Void,Never>?
    var executableCount:Int{items.filter{["等待","失败","取消"].contains($0.state) && canRun($0)}.count}
    func canRun(_ t:Item)->Bool{
        if scan{return true}
        if manual{return true}
        if !device.isEmpty, let m=t.meta, m.Format.hasPrefix("NCM"), m.SampleRate==0{return true}
        guard !device.isEmpty,let a=t.meta?.plans[device]?.action else{return false}
        return ["keep","convert"].contains(a)
    }
    func plan(_ t:Item)->String{
        if !t.output.isEmpty{return URL(fileURLWithPath:t.output).pathExtension.uppercased()}
        if manual{return modeLabels[mode]}
        if device.isEmpty{return "自动"}
        if !canRun(t){return "需核对"}
        return t.meta?.plans[device]?.note.components(separatedBy:" · ").first ?? "—"
    }
    func advice(_ t:Item)->String{
        if t.state=="成功"{return t.note}
        if manual{return modeLabels[mode]+" · "+(rate=="keep" ? "跟随源采样率":rate+" Hz")}
        if device.isEmpty{return "选择机器后匹配输出规格。"}
        return t.meta?.plans[device]?.note ?? t.note
    }

    let scan:Bool
    var halted = false
    private var importTask:Task<ImportResult,Never>?
    private var jobs:[ObjectIdentifier:(Process,Pipe)]=[:]
    private var cancelIO=[UUID:()->Void]()
    private(set) var reusedCount=0
    #if QA
    static var qaCache:URL?
    #endif
    private func cacheIO<T:Sendable>(_ operation:@escaping @Sendable ()->T) async -> T {
        let id=UUID()
        let worker=Task.detached(priority:.utility){operation()}
        cancelIO[id]={worker.cancel()}
        defer{cancelIO.removeValue(forKey:id)}
        return await worker.value
    }
    private func openStore() async -> InspectionStore? {
        guard scan && !halted else{return nil}
        #if QA
        let folder=Self.qaCache
        #else
        let folder=FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask).first?.appendingPathComponent("com.huaidj.toolbox.offline/inspection-v1",isDirectory:true)
        #endif
        let tools=Self.tool("tools")
        return await cacheIO{InspectionStore(folder:folder,tools:tools)}
    }
    private func inspect(_ url:URL,store:InspectionStore?,force:Bool) async throws -> ([String],Bool) {
        let id=await cacheIO{store?.identify(url)}
        guard !halted else{throw CancellationError()}
        if !force,let id=id,let store=store,
           let hit=await cacheIO({store.read(id,source:url)}) {return (hit,true)}
        guard !halted else{throw CancellationError()}
        let (rc,data)=try await invoke("tools/huaidj-check",["--inspect-gui",url.path])
        guard !halted else{throw CancellationError()}
        let values=try JSONDecoder().decode([String].self,from:data)
        guard rc==0,values.count==5 else{throw CocoaError(.fileReadCorruptFile)}
        if let id=id,let store=store {
            await cacheIO {store.save(values,id:id,source:url)}
        }
        return (values,false)
    }
    private var waiting=[URL]()
    private var waitingKeys=Set<String>()
    private var overflow=false
    @Published private(set) var pendingInfo=""
    #if QA
    private(set) var launched=[String:Int]()
    private(set) var highWater=0
    #endif
    var report:URL?

    var current:Item? { items.first{ $0.id == selected } }
    var visible:[Item] {
        items.filter{ t in (!review || ["需复核","无法判断"].contains(t.state)) && (filter.isEmpty || (t.title+" "+t.artist+" "+t.name).localizedCaseInsensitiveContains(filter))}
    }
    let profiles:[Profile]
    init(_ scan:Bool) {
        self.scan=scan
        if !scan{destination=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/HuaiDJ Converted")}
        let u=Bundle.main.resourceURL!.appendingPathComponent("devices.json")
        profiles=(try? JSONDecoder().decode(Catalog.self,from:Data(contentsOf:u)))?.devices ?? []
    }
    static func tool(_ name:String)->URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/"+name)
    }
    func addPanel(_ folders:Bool) {
        let p=NSOpenPanel();p.canChooseFiles = !folders;p.canChooseDirectories=folders;p.allowsMultipleSelection=true
        if p.runModal() == .OK { add(p.urls) }
    }
    // Each helper owns one pipe. All queue mutation stays on the main actor;
    // work overlaps while the subprocesses read and process independent files.
    private func bounded(_ indexes:[Int],width:Int,writing:Bool=false,
                         _ work:@escaping @MainActor (Int) async -> Void) async {
        let parallel=min(width,max(1,ProcessInfo.processInfo.activeProcessorCount/2))
        let ordinary:Set<String>=["aiff","aif","wav","mp3","m4a","flac","aac","opus","ogg","wma"]
        var next=0
        while next<indexes.count && !halted {
            var lanes=[Task<Void,Never>]()
            var names=Set<String>()
            while next<indexes.count && lanes.count<parallel {
                let i=indexes[next],item=items[i]
                let plain=ordinary.contains(item.url.pathExtension.lowercased())
                if !plain && !lanes.isEmpty {break}
                // Keep same-name outputs (including numbered fallback names) in source order.
                if writing && !names.insert(outputFamily(item)).inserted {break}
                next+=1
                lanes.append(Task { @MainActor in
                    if !self.halted {await work(i)}
                })
                if !plain {break}
            }
            for lane in lanes {await lane.value}
        }
    }
    private func outputFamily(_ item:Item)->String {
        let base=item.alias.isEmpty ? item.url.deletingPathExtension().lastPathComponent : item.alias
        return base.folding(options:[.caseInsensitive,.diacriticInsensitive,.widthInsensitive],locale:Locale(identifier:"en_US_POSIX"))
            .replacingOccurrences(of:#"( \([0-9]+\))+$"#,with:"",options:.regularExpression)
    }
    func add(_ urls:[URL]) {
        guard !urls.isEmpty else{return}
        if running {
            let cap=scan ? 500 : 5000
            for url in urls where url.isFileURL {
                let key=url.standardizedFileURL.path
                if waitingKeys.contains(key){continue}
                if waiting.count>=cap {overflow=true;break}
                waiting.append(url);waitingKeys.insert(key)
            }
            pendingInfo=overflow ? "已暂存 \(waiting.count) 项，超出部分请分批添加":"待追加 \(waiting.count) 项"
            return
        }
        startImport(urls)
    }
    private func finish() {
        guard !waiting.isEmpty else{running=false;return}
        let next=waiting
        waiting.removeAll();waitingKeys.removeAll()
        let notice=overflow ? " · 超出暂存上限，请分批添加":""
        overflow=false;pendingInfo=""
        startImport(next,previous:progress+notice)
    }
    private func startImport(_ urls:[URL],previous:String="") {
        let limit=scan ? 500 : 10000
        let existing=Set(items.map{$0.url.path})
        let original=items.count,scanOnly=scan,capacity=max(0,limit-items.count)
        filter="";running=true;halted=false;review=false;batchSize=0;complete=0
        progress="正在添加…"
        let job=Task.detached(priority:.utility) {
            ImportScanner.collect(urls,existing:existing,capacity:capacity,scan:scanOnly)
        }
        importTask=job
        Task {
            let imported=await job.value
            importTask=nil
            items.append(contentsOf:imported.files.map{Item(url:$0.url,relative:$0.relative)})
            if selected==nil {selected=items.first?.id}
            if !scan {
                let indexes=items.indices.filter{items[$0].meta==nil && items[$0].output.isEmpty}
                batchSize=indexes.count
                await bounded(indexes,width:4){ [self] i in
                    progress="读取音频   \(complete+1) / \(indexes.count)"
                    defer{if !halted{complete+=1}}
                    do {
                        let (rc,data)=try await invoke("HuaiDJ",["--track",items[i].url.path])
                        guard !halted else{return}
                        guard rc==0 else{items[i].note="无法读取，请核对源文件。";items[i].state="失败";return}
                        let meta=try JSONDecoder().decode(AudioMeta.self,from:data)
                        if i<500,let source=meta.thumbnail,let img=NSImage(data:source){items[i].image=Self.thumb(img)}
                        items[i].meta=AudioMeta(Title:meta.Title,Artist:meta.Artist,Album:meta.Album,Label:meta.Label,Producer:meta.Producer,ReleaseDate:meta.ReleaseDate,Format:meta.Format,Warning:meta.Warning,Channels:meta.Channels,SampleRate:meta.SampleRate,Bits:meta.Bits,seconds:meta.seconds,thumbnail:nil,plans:meta.plans)
                        if items[i].state=="失败"{items[i].state="等待";items[i].note=""}
                    }catch{if !halted{items[i].state="失败";items[i].note="请检查本地读取权限。"}}
                }
            }
            let message=(halted ? "已停止 · ":"")+"添加 \(items.count-original) 首 · 跳过 \(imported.skipped) 项"+(items.count>=limit ? " · 已达到 \(limit) 首上限":"")
            progress=previous.isEmpty ? message : previous+" · "+message
            finish()
        }
    }
    func choose(){
        guard !running else{return}
        let p=NSOpenPanel();p.canChooseFiles=false;p.canChooseDirectories=true;p.canCreateDirectories=true
        if p.runModal() == .OK,let u=p.url?.resolvingSymlinksInPath(),ImportScanner.permitted(u){destination=u}
    }
    func rename() {
        guard !running,let i=items.firstIndex(where:{$0.id==selected}), items[i].state != "成功" else{return}
        let a=NSAlert();a.messageText="改输出名";a.informativeText="不含扩展名，原文件不变。"
        let t=NSTextField(frame:NSRect(x:0,y:0,width:330,height:25))
        t.stringValue=items[i].alias.isEmpty ? items[i].url.deletingPathExtension().lastPathComponent : items[i].alias
        a.accessoryView=t;a.addButton(withTitle:"确定");a.addButton(withTitle:"取消");a.window.initialFirstResponder=t
        guard a.runModal() == .alertFirstButtonReturn else{return}
        let s=t.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !s.isEmpty,!s.hasSuffix("."),!s.contains("/"),!s.contains("\\"),!s.contains(":") else{progress="文件名不可用";return}
        items[i].alias=s
    }
    func clear(_ all:Bool){
        guard !running else{return}
        let id=selected
        if all {items.removeAll();review=false}else{items.removeAll{$0.id==id}}
        selected=visible.first?.id;progress="剩余 \(items.count) 首"
    }
    func stop(){
        guard running && !halted else{return}
        halted=true;importTask?.cancel()
        for cancel in cancelIO.values {cancel()}
        for (proc,input) in jobs.values {
            if proc.arguments?.first=="--track" && proc.isRunning {proc.terminate()}
            try? input.fileHandleForWriting.close()
        }
        progress="正在停止…"
    }
    func invoke(_ name:String,_ args:[String],preview:Bool=false,line:String?=nil) async throws -> (Int32,Data) {
        #if QA
        qaLog("invoke start \(name) \(args.joined(separator: " "))")
        #endif
        let proc=Process(),pipe=Pipe(),input=Pipe()
        proc.executableURL=Self.tool(name);proc.arguments=args;proc.standardOutput=pipe
        proc.standardError=FileHandle.nullDevice;proc.standardInput=input
        try proc.run()
        if let line=line {try input.fileHandleForWriting.write(contentsOf:Data((line+"\n").utf8));try input.fileHandleForWriting.close()}
        let key=ObjectIdentifier(proc)
        if !preview {
            jobs[key]=(proc,input)
            #if QA
            launched[args.first ?? name,default:0]+=1
            highWater=max(highWater,jobs.count)
            #endif
        }
        defer{if !preview{jobs.removeValue(forKey:key)}}
        let watchdog=Task {try? await Task.sleep(nanoseconds:1_020_000_000_000);if !Task.isCancelled && proc.isRunning {proc.terminate()}}
        defer{watchdog.cancel()}
        let result:(Int32,Data) = await withCheckedContinuation{ cont in
            DispatchQueue.global(qos:.utility).async{
                let data=pipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit();cont.resume(returning:(proc.terminationStatus,data))
            }
        }
        #if QA
        qaLog("invoke end \(name) rc=\(result.0) bytes=\(result.1.count)")
        #endif
        return result
    }
    func preview() async {
        planned="";peaks=[];artwork=nil
        guard !scan,!running,let item=current else{return}
        let id=item.id
        planned=advice(item)
        do{
            try await Task.sleep(nanoseconds:220_000_000);try Task.checkCancellation()
            reading=true;defer{reading=false}
            let (rc,result)=try await invoke("HuaiDJ",["--art",item.url.path],preview:true)
            guard rc==0,!Task.isCancelled,selected==id else{return}
            let art=try JSONDecoder().decode(Artwork.self,from:result)
            peaks=art.peaks
            if let data=art.Cover,let picture=NSImage(data:data) {
                artwork=picture
                if let i=items.firstIndex(where:{$0.id==id}){items[i].image=Self.thumb(picture)}
            }
        }catch{}
    }
    static func thumb(_ image:NSImage)->NSImage{
        let small=NSImage(size:NSSize(width:72,height:72));small.lockFocus()
        image.draw(in:NSRect(x:0,y:0,width:72,height:72));small.unlockFocus();return small
    }
    func begin(retry:Bool=false,force:Bool=false){
        guard !running,!items.isEmpty else{return}
        if !scan && destination==nil{choose();if destination==nil{return}}
        guard !running else{return}
        let indexes=items.indices.filter{scan || (canRun(items[$0]) && (retry ? items[$0].state=="失败" : ["等待","取消","失败"].contains(items[$0].state)))}
        guard !indexes.isEmpty else{progress="没有待处理的文件";return}
        complete=0;batchSize=indexes.count
        let previous=items
        let previousHits=reusedCount
        reusedCount=0
        let dir=destination
        running=true;halted=false;review=false;planned=""
        Task {
            var total=0
            var results=[Int:[String:Any]]()
            defer {finish()}
            let store=await openStore()
            await bounded(indexes,width:scan ? 3 : 2,writing:!scan){ [self] i in
                let item=items[i]
                items[i].state=scan ? "检测中":"转换中";progress="\(total+1) / \(indexes.count)   \(item.name)"
                do {
                    if scan {
                        let (vals,hit)=try await inspect(item.url,store:store,force:force)
                        if halted {items[i]=item;return}
                        items[i].reused=hit
                        if hit{reusedCount+=1}
                        let summary=QualityBrief.from(vals);items[i].brief=summary;items[i].state=summary.status;items[i].note=summary.title
                    } else if let dir=dir {
                        let target=preserve && !item.relative.isEmpty ? dir.appendingPathComponent(item.relative) : dir
                        if manual,let m=item.meta {
                            if (m.Bits>0 && m.Bits<24 && [0,2].contains(mode)) || (Int(rate) ?? 0)>m.SampleRate {
                                throw NSError(domain:"HuaiDJ",code:1,userInfo:[NSLocalizedDescriptionKey:"不能增加源位深或升采样。"])
                            }
                        }
                        let args=manual ? ["--convert",item.url.path,target.path,modes[mode],rate] : ["--device",item.url.path,target.path,device]
                        let (_,data)=try await invoke("HuaiDJ",["--queued",item.alias]+args)
                        guard let result=try JSONSerialization.jsonObject(with:data)as? [String:Any],
                          let status=result["Status"] as? String else{throw CocoaError(.fileReadCorruptFile)}
                        results[i]=result;items[i].state=status;items[i].note=result["Message"] as? String ?? ""
                        items[i].output=result["OutputPath"] as? String ?? ""
                        items[i].bytes=result["ExportBytes"] as? Int ?? 0
                        items[i].player=manual ? "":device
                    }
                } catch {
                    if scan && halted {items[i]=item;return}
                    items[i].state=scan ? "无法判断":"失败";items[i].note=error.localizedDescription
                    if !scan{results[i]=["SourcePath":item.url.path,"Status":"失败","Message":error.localizedDescription]}else{items[i].brief=nil;items[i].reused=false}
                }
                total+=1;complete=total
            }
            let rows=indexes.compactMap{results[$0]}
            if scan && halted && previous.contains(where:{$0.state != "等待"}) {items=previous;reusedCount=previousHits}
            progress=(halted ? "已停止":"已完成")+"   \(total) / \(indexes.count)"
            if scan && !halted {progress+="   复用 \(reusedCount) 首"}
            if scan {progress+="   需复核 \(items.filter{$0.state=="需复核"}.count)   无法判断 \(items.filter{$0.state=="无法判断"}.count)"}
            if !scan,let dir=dir,!rows.isEmpty {
                let url=dir.appendingPathComponent("HuaiDJ-\(UUID().uuidString).json")
                do {
                    let good=rows.filter{$0["Status"] as? String=="成功"}.count
                    let bad=rows.filter{$0["Status"] as? String=="失败"}.count
                    let json:[String:Any]=["schema":"huaidj.converter.report.4","items":rows,"attempted":rows.count,"success":good,"failed":bad,"cancelled":rows.count-good-bad,"utc":ISO8601DateFormatter().string(from:Date())]
                    try JSONSerialization.data(withJSONObject:json,options:.prettyPrinted).write(to:url,options:.withoutOverwriting)
                    report=url;lastReport=url;progress+="   成功 \(good)   失败 \(bad)"
                } catch {progress+="   报告未保存"}
            }
        }
    }
}
