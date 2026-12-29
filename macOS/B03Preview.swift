import Foundation

@MainActor func b03Preview(_ work:URL,baseline:Bool=false) async throws {
    let limit=4_294_967_296
    let cases:[(String,MediaAction,Bool,Int,String,Bool)]=[
        ("blank",.format,false,0,"",true),
        ("linked-max",.format,false,limit-1,"4096.000",true),
        ("manual-max",.format,false,0,"4095.99999904632568359375",true),
        ("eject",.eject,false,limit,"NaN",true),
        ("selected-max",.format,true,limit-1,"",true),
        ("selected-limit",.format,true,limit,"",false),
        ("fraction",.format,false,0,"0.0000001",true),
        ("linked-limit",.format,false,limit,"",false),
        ("linked-over",.format,false,limit+1,"1",false),
        ("manual-limit",.format,false,0,"4096",false),
        ("manual-ceil",.format,false,0,"4095.9999999",false),
        ("nan",.format,false,0,"NaN",false),
        ("zero",.format,false,0,"0",false)
    ]
    var rows=[[String:Any]](),failures=[String]()
    for (id,action,selected,linked,size,want) in cases{
        let d=DiskModel()
        precondition(!d.live && d.gate.port.origin == .image)
        await d.refresh()
        d.target=d.candidates.first
        precondition(d.target == DiskTarget.mock())
        d.action=action
        if selected{d.selected=["xdj-rx2"]}
        d.linked=linked
        d.size=size
        let eligible=d.eligible
        await d.preview()
        let ticket=d.ticket != nil
        rows.append(["id":id,"want":want,"eligible":eligible,"ticket":ticket,"linked":linked,"size":size,"selected":selected])
        if eligible != want || ticket != want{failures.append(id)}
        d.invalidate()
    }
    if !baseline{
        for invalid in ["inf","-inf","1e308","-1","abc"," ","4097"]{
            let d=DiskModel()
            d.action = .format
            d.target = .mock()
            d.size=invalid
            precondition(!d.eligible)
        }
        let d=DiskModel()
        d.action = .format
        d.target = .mock()
        await d.preview()
        guard let shown=d.ticket else{throw DiskFault.denied}
        d.linked=limit
        await d.apply(shown)
        precondition(d.ticket==nil && !d.busy)
        d.invalidate()
        d.leave()
        precondition(!d.live && d.gate.port.origin == .image)
    }
    let data=try JSONSerialization.data(withJSONObject:["rows":rows,"failures":failures],options:[.prettyPrinted,.sortedKeys])
    try data.write(to:work.appendingPathComponent("report/b03-preview.json"))
    print("USB preview",cases.count-failures.count,"/",cases.count,failures)
    precondition(failures == (baseline ? Array(cases.suffix(6).map{$0.0}) : []))
}
