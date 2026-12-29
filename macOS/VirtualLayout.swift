import Foundation

enum USBFormat:String { case fat="FAT32", ex="exFAT" }
enum PartitionMap:String { case mbr="MBR", gpt="GPT" }
struct USBPlan:Equatable {
    let format:USBFormat, table:PartitionMap
    let sector:Int64, count:Int64, start:Int64, length:Int64, sectorsPerCluster:Int64
    static func choose(_ bytes:Int64)->USBFormat { bytes <= 2_000_000_000_000 ? .fat : .ex }
    init?(_ t:DiskTarget) {
        let b=t.logicalSector
        guard (b==512 || b==4096), t.size>0, t.size%b==0 else{return nil}
        sector=b; count=t.size/b
        format=Self.choose(t.size)
        // LBA 0 is the MBR. The last addressable LBA is UInt32.max.
        table=count<=4_294_967_296 ? .mbr : .gpt
        start=1_048_576/b
        length=count-start-(table == .gpt ? 1+16384/b : 0)
        guard length>0 else{return nil}
        if format == .fat {
            var spc=32768/b
            while spc>0 {
                let fat=((length/spc+2)*4+b-1)/b
                if (length-32-2*fat)/spc>=65525{break}
                spc/=2
            }
            guard spc>0 else{return nil}
            sectorsPerCluster=spc
        }else{
            sectorsPerCluster=131072/b
            guard length/sectorsPerCluster<=0xfffffff5 else{return nil}
        }
    }
    // Exclude partition tables, allocation metadata and the root directory.
    var usableFileBytes: Int64 {
        let spc = sectorsPerCluster
        let fat = ((length/spc+2)*4+sector-1)/sector
        let clusterBytes = spc*sector
        if format == .fat {
            let available = (length-32-2*fat)/spc - 1
            return min(4_294_967_295, max(0,available)*clusterBytes)
        }
        let heap = (128+fat+spc-1)/spc*spc
        let clusters = (length-heap)/spc
        let bitmap = ((clusters+7)/8+clusterBytes-1)/clusterBytes
        return max(0,clusters-bitmap-2)*clusterBytes
    }
    var label:String{"\(format.rawValue) · \(table.rawValue) · 单分区 · 非启动"}
}
private extension Data {
    mutating func put(_ at:Int,_ n:Int64,_ width:Int=4){
        for i in 0..<width {self[at+i]=UInt8(truncatingIfNeeded:n>>(i*8))}
    }
    mutating func bytes(_ at:Int,_ data:Data){replaceSubrange(at..<(at+data.count),with:data)}
    var crc:Int64{
        var c:UInt32=0xffffffff
        for v in self{
            c ^= UInt32(v)
            for _ in 0..<8{c=(c>>1) ^ (c&1==1 ? 0xedb88320:0)}
        }
        return Int64(~c)
    }
    func rotated(boot:Bool=false)->Int64{
        var c:UInt32=0
        for (i,v) in enumerated(){
            if boot && (i==106 || i==107 || i==112){continue}
            c=((c>>1)|(c<<31)) &+ UInt32(v)
        }
        return Int64(c)
    }
}
// Sparse RAM model. There is deliberately no file descriptor, device or host path API.
struct VirtualLayout:Equatable {
    let plan:USBPlan
    private(set) var blocks=[Int64:Data]()
    init(_ p:USBPlan)throws{
        plan=p
        let b=Int(p.sector), last=p.count-1
        var m=Data(count:b)
        m.put(510,0xaa55,2)
        m.put(447,0xfffffe,3);m.put(451,0xfffffe,3)
        if p.table == .mbr{
            m.put(450,p.format == .fat ? 12:7,1)
            m.put(454,p.start);m.put(458,p.length)
        }else{
            m.put(450,0xee,1);m.put(454,1);m.put(458,0xffffffff)
            var entries=Data(count:16384)
            entries.bytes(0,Data([0xa2,0xa0,0xd0,0xeb,0xe5,0xb9,0x33,0x44,0x87,0xc0,0x68,0xb6,0xb7,0x26,0x99,0xc7]))
            // Stable synthetic IDs for reproducible virtual fixtures only.
            entries.bytes(16,Data("HuaiDJ-TestPart1".utf8))
            entries.put(32,p.start,8);entries.put(40,p.start+p.length-1,8)
            entries.bytes(56,"HUAIDJ".data(using:.utf16LittleEndian)!)
            for i:Int64 in [1,last]{
                let lba:Int64=i==1 ? 2 : last-16384/p.sector
                var h=Data(count:b)
                h.bytes(0,Data("EFI PART".utf8));h.put(8,65536);h.put(12,92)
                h.put(24,i,8);h.put(32,i==1 ? last:1,8)
                h.put(40,2+16384/p.sector,8);h.put(48,p.start+p.length-1,8)
                h.bytes(56,Data("HuaiDJ-TestDisk1".utf8));h.put(72,lba,8)
                h.put(80,128);h.put(84,128);h.put(88,entries.crc)
                h.put(16,h.prefix(92).crc)
                blocks[i]=h;blocks[lba]=entries
            }
        }
        blocks[0]=m
        if p.format == .fat {try fat()} else {try exfat()}
        var end:Int64=0
        for lba in blocks.keys.sorted(){
            guard let d=blocks[lba],lba>=end,d.count%b==0 else{throw DiskFault.image}
            end=lba+Int64(d.count/b)
            guard end<=p.count else{throw DiskFault.image}
        }
    }
    private mutating func fat()throws{
        let p=plan,b=Int(p.sector),spc=p.sectorsPerCluster
        let fatSectors=((p.length/spc+2)*4+p.sector-1)/p.sector
        let clusters=(p.length-32-2*fatSectors)/spc
        guard clusters>=65525 && clusters<0x0ffffff5 else{throw DiskFault.image}
        var v=Data(count:b)
        v.bytes(0,Data([0xeb,0x58,0x90]));v.bytes(3,Data("MSWIN4.1".utf8))
        v.put(11,p.sector,2);v.put(13,spc,1);v.put(14,32,2);v[16]=2;v[21]=248
        v.put(24,63,2);v.put(26,255,2);v.put(28,p.start);v.put(32,p.length)
        v.put(36,fatSectors);v.put(44,2);v.put(48,1,2);v.put(50,6,2)
        v[64]=128;v[66]=41;v.put(67,42);v.bytes(71,Data("NO NAME    FAT32   ".utf8))
        v.put(510,0xaa55,2)
        var info=Data(count:b)
        info.put(0,0x41615252);info.put(484,0x61417272);info.put(488,clusters-1)
        info.put(492,3);info.put(508,0xaa550000)
        var f=Data(count:b)
        f.put(0,0xffffff8);f.put(4,0xfffffff);f.put(8,0xfffffff)
        for i:Int64 in [0,6]{blocks[p.start+i]=v;blocks[p.start+i+1]=info}
        for i:Int64 in [0,fatSectors]{blocks[p.start+32+i]=f}
        blocks[p.start+32+2*fatSectors]=Data(count:b)
    }
    private mutating func exfat()throws{
        let p=plan,b=Int(p.sector),spc=p.sectorsPerCluster
        let f:Int64=128
        let fatSectors=((p.length/spc+2)*4+p.sector-1)/p.sector
        let heap=(f+fatSectors+spc-1)/spc*spc
        let n=(p.length-heap)/spc
        guard n>16,n<=0xfffffff5 else{throw DiskFault.image}
        let mapBytes=(n+7)/8, maps=(mapBytes+131071)/131072
        let up=maps+2,root=up+1
        var v=Data(count:b*12)
        v.bytes(0,Data([0xeb,0x76,0x90]));v.bytes(3,Data("EXFAT   ".utf8))
        v.put(64,p.start,8);v.put(72,p.length,8);v.put(80,f);v.put(84,fatSectors)
        v.put(88,heap);v.put(92,n);v.put(96,root);v.put(100,42);v.put(104,256,2)
        v[108]=UInt8(b.trailingZeroBitCount);v[109]=UInt8(spc.trailingZeroBitCount)
        v[110]=1;v[111]=128;v[112]=0;v.put(510,0xaa55,2)
        for i in 2...9{v.put(b*i-2,0xaa55,2)}
        let sum=v.prefix(11*b).rotated(boot:true)
        for i in stride(from:11*b,to:12*b,by:4){v.put(i,sum)}
        blocks[p.start]=v;blocks[p.start+12]=v
        var fat=Data(count:((Int(root)+1)*4+b-1)/b*b)
        fat.put(0,0xfffffff8);fat.put(4,0xffffffff)
        for i:Int64 in 2...root{fat.put(Int(i)*4,i<up-1 ? i+1:0xffffffff)}
        blocks[p.start+f]=fat
        var bitmap=Data(count:((Int(maps)+2+7)/8+b-1)/b*b)
        for i in 0..<(Int(maps)+2){bitmap[i/8] |= 1<<(i%8)}
        blocks[p.start+heap]=bitmap
        // Microsoft exFAT recommended up-case mapping, table checksum E619D30D.
        guard let table=Data(base64Encoded:"AAABAAIAAwAEAAUABgAHAAgACQAKAAsADAANAA4ADwAQABEAEgATABQAFQAWABcAGAAZABoAGwAcAB0AHgAfACAAIQAiACMAJAAlACYAJwAoACkAKgArACwALQAuAC8AMAAxADIAMwA0ADUANgA3ADgAOQA6ADsAPAA9AD4APwBAAEEAQgBDAEQARQBGAEcASABJAEoASwBMAE0ATgBPAFAAUQBSAFMAVABVAFYAVwBYAFkAWgBbAFwAXQBeAF8AYABBAEIAQwBEAEUARgBHAEgASQBKAEsATABNAE4ATwBQAFEAUgBTAFQAVQBWAFcAWABZAFoAewB8AH0AfgB/AIAAgQCCAIMAhACFAIYAhwCIAIkAigCLAIwAjQCOAI8AkACRAJIAkwCUAJUAlgCXAJgAmQCaAJsAnACdAJ4AnwCgAKEAogCjAKQApQCmAKcAqACpAKoAqwCsAK0ArgCvALAAsQCyALMAtAC1ALYAtwC4ALkAugC7ALwAvQC+AL8AwADBAMIAwwDEAMUAxgDHAMgAyQDKAMsAzADNAM4AzwDQANEA0gDTANQA1QDWANcA2ADZANoA2wDcAN0A3gDfAMAAwQDCAMMAxADFAMYAxwDIAMkAygDLAMwAzQDOAM8A0ADRANIA0wDUANUA1gD3ANgA2QDaANsA3ADdAN4AeAEAAQABAgECAQQBBAEGAQYBCAEIAQoBCgEMAQwBDgEOARABEAESARIBFAEUARYBFgEYARgBGgEaARwBHAEeAR4BIAEgASIBIgEkASQBJgEmASgBKAEqASoBLAEsAS4BLgEwATEBMgEyATQBNAE2ATYBOAE5ATkBOwE7AT0BPQE/AT8BQQFBAUMBQwFFAUUBRwFHAUkBSgFKAUwBTAFOAU4BUAFQAVIBUgFUAVQBVgFWAVgBWAFaAVoBXAFcAV4BXgFgAWABYgFiAWQBZAFmAWYBaAFoAWoBagFsAWwBbgFuAXABcAFyAXIBdAF0AXYBdgF4AXkBeQF7AXsBfQF9AX8BQwKBAYIBggGEAYQBhgGHAYcBiQGKAYsBiwGNAY4BjwGQAZEBkQGTAZQB9gGWAZcBmAGYAT0CmwGcAZ0BIAKfAaABoAGiAaIBpAGkAaYBpwGnAakBqgGrAawBrAGuAa8BrwGxAbIBswGzAbUBtQG3AbgBuAG6AbsBvAG8Ab4B9wHAAcEBwgHDAcQBxQHEAccByAHHAcoBywHKAc0BzQHPAc8B0QHRAdMB0wHVAdUB1wHXAdkB2QHbAdsBjgHeAd4B4AHgAeIB4gHkAeQB5gHmAegB6AHqAeoB7AHsAe4B7gHwAfEB8gHxAfQB9AH2AfcB+AH4AfoB+gH8AfwB/gH+AQACAAICAgICBAIEAgYCBgIIAggCCgIKAgwCDAIOAg4CEAIQAhICEgIUAhQCFgIWAhgCGAIaAhoCHAIcAh4CHgIgAiECIgIiAiQCJAImAiYCKAIoAioCKgIsAiwCLgIuAjACMAIyAjICNAI1AjYCNwI4AjkCZSw7AjsCPQJmLD8CQAJBAkECQwJEAkUCRgJGAkgCSAJKAkoCTAJMAk4CTgJQAlECUgKBAYYBVQKJAYoBWAKPAVoCkAFcAl0CXgJfApMBYQJiApQBZAJlAmYCZwKXAZYBagJiLGwCbQJuApwBcAJxAp0BcwJ0Ap8BdgJ3AngCeQJ6AnsCfAJkLH4CfwKmAYECggKpAYQChQKGAocCrgFEArEBsgFFAo0CjgKPApACkQK3AZMClAKVApYClwKYApkCmgKbApwCnQKeAp8CoAKhAqICowKkAqUCpgKnAqgCqQKqAqsCrAKtAq4CrwKwArECsgKzArQCtQK2ArcCuAK5AroCuwK8Ar0CvgK/AsACwQLCAsMCxALFAsYCxwLIAskCygLLAswCzQLOAs8C0ALRAtIC0wLUAtUC1gLXAtgC2QLaAtsC3ALdAt4C3wLgAuEC4gLjAuQC5QLmAucC6ALpAuoC6wLsAu0C7gLvAvAC8QLyAvMC9AL1AvYC9wL4AvkC+gL7AvwC/QL+Av8CAAMBAwIDAwMEAwUDBgMHAwgDCQMKAwsDDAMNAw4DDwMQAxEDEgMTAxQDFQMWAxcDGAMZAxoDGwMcAx0DHgMfAyADIQMiAyMDJAMlAyYDJwMoAykDKgMrAywDLQMuAy8DMAMxAzIDMwM0AzUDNgM3AzgDOQM6AzsDPAM9Az4DPwNAA0EDQgNDA0QDRQNGA0cDSANJA0oDSwNMA00DTgNPA1ADUQNSA1MDVANVA1YDVwNYA1kDWgNbA1wDXQNeA18DYANhA2IDYwNkA2UDZgNnA2gDaQNqA2sDbANtA24DbwNwA3EDcgNzA3QDdQN2A3cDeAN5A3oD/QP+A/8DfgN/A4ADgQOCA4MDhAOFA4YDhwOIA4kDigOLA4wDjQOOA48DkAORA5IDkwOUA5UDlgOXA5gDmQOaA5sDnAOdA54DnwOgA6EDogOjA6QDpQOmA6cDqAOpA6oDqwOGA4gDiQOKA7ADkQOSA5MDlAOVA5YDlwOYA5kDmgObA5wDnQOeA58DoAOhA6MDowOkA6UDpgOnA6gDqQOqA6sDjAOOA48DzwPQA9ED0gPTA9QD1QPWA9cD2APYA9oD2gPcA9wD3gPeA+AD4APiA+ID5APkA+YD5gPoA+gD6gPqA+wD7APuA+4D8APxA/kD8wP0A/UD9gP3A/cD+QP6A/oD/AP9A/4D/wMABAEEAgQDBAQEBQQGBAcECAQJBAoECwQMBA0EDgQPBBAEEQQSBBMEFAQVBBYEFwQYBBkEGgQbBBwEHQQeBB8EIAQhBCIEIwQkBCUEJgQnBCgEKQQqBCsELAQtBC4ELwQQBBEEEgQTBBQEFQQWBBcEGAQZBBoEGwQcBB0EHgQfBCAEIQQiBCMEJAQlBCYEJwQoBCkEKgQrBCwELQQuBC8EAAQBBAIEAwQEBAUEBgQHBAgECQQKBAsEDAQNBA4EDwRgBGAEYgRiBGQEZARmBGYEaARoBGoEagRsBGwEbgRuBHAEcARyBHIEdAR0BHYEdgR4BHgEegR6BHwEfAR+BH4EgASABIIEgwSEBIUEhgSHBIgEiQSKBIoEjASMBI4EjgSQBJAEkgSSBJQElASWBJYEmASYBJoEmgScBJwEngSeBKAEoASiBKIEpASkBKYEpgSoBKgEqgSqBKwErASuBK4EsASwBLIEsgS0BLQEtgS2BLgEuAS6BLoEvAS8BL4EvgTABMEEwQTDBMMExQTFBMcExwTJBMkEywTLBM0EzQTABNAE0ATSBNIE1ATUBNYE1gTYBNgE2gTaBNwE3ATeBN4E4ATgBOIE4gTkBOQE5gTmBOgE6ATqBOoE7ATsBO4E7gTwBPAE8gTyBPQE9AT2BPYE+AT4BPoE+gT8BPwE/gT+BAAFAAUCBQIFBAUEBQYFBgUIBQgFCgUKBQwFDAUOBQ4FEAUQBRIFEgUUBRUFFgUXBRgFGQUaBRsFHAUdBR4FHwUgBSEFIgUjBSQFJQUmBScFKAUpBSoFKwUsBS0FLgUvBTAFMQUyBTMFNAU1BTYFNwU4BTkFOgU7BTwFPQU+BT8FQAVBBUIFQwVEBUUFRgVHBUgFSQVKBUsFTAVNBU4FTwVQBVEFUgVTBVQFVQVWBVcFWAVZBVoFWwVcBV0FXgVfBWAFMQUyBTMFNAU1BTYFNwU4BTkFOgU7BTwFPQU+BT8FQAVBBUIFQwVEBUUFRgVHBUgFSQVKBUsFTAVNBU4FTwVQBVEFUgVTBVQFVQVWBf//9hdjLH4dfx2AHYEdgh2DHYQdhR2GHYcdiB2JHYodix2MHY0djh2PHZAdkR2SHZMdlB2VHZYdlx2YHZkdmh2bHZwdnR2eHZ8doB2hHaIdox2kHaUdph2nHagdqR2qHasdrB2tHa4drx2wHbEdsh2zHbQdtR22HbcduB25Hbodux28Hb0dvh2/HcAdwR3CHcMdxB3FHcYdxx3IHckdyh3LHcwdzR3OHc8d0B3RHdId0x3UHdUd1h3XHdgd2R3aHdsd3B3dHd4d3x3gHeEd4h3jHeQd5R3mHecd6B3pHeod6x3sHe0d7h3vHfAd8R3yHfMd9B31HfYd9x34Hfkd+h37Hfwd/R3+Hf8dAB4AHgIeAh4EHgQeBh4GHggeCB4KHgoeDB4MHg4eDh4QHhAeEh4SHhQeFB4WHhYeGB4YHhoeGh4cHhweHh4eHiAeIB4iHiIeJB4kHiYeJh4oHigeKh4qHiweLB4uHi4eMB4wHjIeMh40HjQeNh42HjgeOB46HjoePB48Hj4ePh5AHkAeQh5CHkQeRB5GHkYeSB5IHkoeSh5MHkweTh5OHlAeUB5SHlIeVB5UHlYeVh5YHlgeWh5aHlweXB5eHl4eYB5gHmIeYh5kHmQeZh5mHmgeaB5qHmoebB5sHm4ebh5wHnAech5yHnQedB52HnYeeB54Hnoeeh58Hnwefh5+HoAegB6CHoIehB6EHoYehh6IHogeih6KHowejB6OHo4ekB6QHpIekh6UHpQelh6XHpgemR6aHpsenB6dHp4enx6gHqAeoh6iHqQepB6mHqYeqB6oHqoeqh6sHqwerh6uHrAesB6yHrIetB60HrYeth64Hrgeuh66HrwevB6+Hr4ewB7AHsIewh7EHsQexh7GHsgeyB7KHsoezB7MHs4ezh7QHtAe0h7SHtQe1B7WHtYe2B7YHtoe2h7cHtwe3h7eHuAe4B7iHuIe5B7kHuYe5h7oHuge6h7qHuwe7B7uHu4e8B7wHvIe8h70HvQe9h72Hvge+B76Hvse/B79Hv4e/x4IHwkfCh8LHwwfDR8OHw8fCB8JHwofCx8MHw0fDh8PHxgfGR8aHxsfHB8dHxYfFx8YHxkfGh8bHxwfHR8eHx8fKB8pHyofKx8sHy0fLh8vHygfKR8qHysfLB8tHy4fLx84HzkfOh87HzwfPR8+Hz8fOB85HzofOx88Hz0fPh8/H0gfSR9KH0sfTB9NH0YfRx9IH0kfSh9LH0wfTR9OH08fUB9ZH1IfWx9UH10fVh9fH1gfWR9aH1sfXB9dH14fXx9oH2kfah9rH2wfbR9uH28faB9pH2ofax9sH20fbh9vH7ofux/IH8kfyh/LH9of2x/4H/kf6h/rH/of+x9+H38fiB+JH4ofix+MH40fjh+PH4gfiR+KH4sfjB+NH44fjx+YH5kfmh+bH5wfnR+eH58fmB+ZH5ofmx+cH50fnh+fH6gfqR+qH6sfrB+tH64frx+oH6kfqh+rH6wfrR+uH68fuB+5H7IfvB+0H7Ufth+3H7gfuR+6H7sfvB+9H74fvx/AH8Efwh/DH8QfxR/GH8cfyB/JH8ofyx/DH80fzh/PH9gf2R/SH9Mf1B/VH9Yf1x/YH9kf2h/bH9wf3R/eH98f6B/pH+If4x/kH+wf5h/nH+gf6R/qH+sf7B/tH+4f7x/wH/Ef8h/zH/Qf9R/2H/cf+B/5H/of+x/zH/0f/h//HwAgASACIAMgBCAFIAYgByAIIAkgCiALIAwgDSAOIA8gECARIBIgEyAUIBUgFiAXIBggGSAaIBsgHCAdIB4gHyAgICEgIiAjICQgJSAmICcgKCApICogKyAsIC0gLiAvIDAgMSAyIDMgNCA1IDYgNyA4IDkgOiA7IDwgPSA+ID8gQCBBIEIgQyBEIEUgRiBHIEggSSBKIEsgTCBNIE4gTyBQIFEgUiBTIFQgVSBWIFcgWCBZIFogWyBcIF0gXiBfIGAgYSBiIGMgZCBlIGYgZyBoIGkgaiBrIGwgbSBuIG8gcCBxIHIgcyB0IHUgdiB3IHggeSB6IHsgfCB9IH4gfyCAIIEggiCDIIQghSCGIIcgiCCJIIogiyCMII0gjiCPIJAgkSCSIJMglCCVIJYglyCYIJkgmiCbIJwgnSCeIJ8goCChIKIgoyCkIKUgpiCnIKggqSCqIKsgrCCtIK4gryCwILEgsiCzILQgtSC2ILcguCC5ILoguyC8IL0gviC/IMAgwSDCIMMgxCDFIMYgxyDIIMkgyiDLIMwgzSDOIM8g0CDRINIg0yDUINUg1iDXINgg2SDaINsg3CDdIN4g3yDgIOEg4iDjIOQg5SDmIOcg6CDpIOog6yDsIO0g7iDvIPAg8SDyIPMg9CD1IPYg9yD4IPkg+iD7IPwg/SD+IP8gACEBIQIhAyEEIQUhBiEHIQghCSEKIQshDCENIQ4hDyEQIREhEiETIRQhFSEWIRchGCEZIRohGyEcIR0hHiEfISAhISEiISMhJCElISYhJyEoISkhKiErISwhLSEuIS8hMCExITIhMyE0ITUhNiE3ITghOSE6ITshPCE9IT4hPyFAIUEhQiFDIUQhRSFGIUchSCFJIUohSyFMIU0hMiFPIVAhUSFSIVMhVCFVIVYhVyFYIVkhWiFbIVwhXSFeIV8hYCFhIWIhYyFkIWUhZiFnIWghaSFqIWshbCFtIW4hbyFgIWEhYiFjIWQhZSFmIWchaCFpIWohayFsIW0hbiFvIYAhgSGCIYMhgyH//0sDtiS3JLgkuSS6JLskvCS9JL4kvyTAJMEkwiTDJMQkxSTGJMckyCTJJMokyyTMJM0kziTPJP//RgcALAEsAiwDLAQsBSwGLAcsCCwJLAosCywMLA0sDiwPLBAsESwSLBMsFCwVLBYsFywYLBksGiwbLBwsHSweLB8sICwhLCIsIywkLCUsJiwnLCgsKSwqLCssLCwtLC4sXyxgLGAsYixjLGQsZSxmLGcsZyxpLGksayxrLG0sbixvLHAscSxyLHMsdCx1LHUsdyx4LHkseix7LHwsfSx+LH8sgCyALIIsgiyELIQshiyGLIgsiCyKLIosjCyMLI4sjiyQLJAskiySLJQslCyWLJYsmCyYLJosmiycLJwsniyeLKAsoCyiLKIspCykLKYspiyoLKgsqiyqLKwsrCyuLK4ssCywLLIssiy0LLQstiy2LLgsuCy6LLosvCy8LL4svizALMAswizCLMQsxCzGLMYsyCzILMosyizMLMwszizOLNAs0CzSLNIs1CzULNYs1izYLNgs2izaLNws3CzeLN4s4CzgLOIs4izkLOUs5iznLOgs6SzqLOss7CztLO4s7yzwLPEs8izzLPQs9Sz2LPcs+Cz5LPos+yz8LP0s/iz/LKAQoRCiEKMQpBClEKYQpxCoEKkQqhCrEKwQrRCuEK8QsBCxELIQsxC0ELUQthC3ELgQuRC6ELsQvBC9EL4QvxDAEMEQwhDDEMQQxRD//xvSIf8i/yP/JP8l/yb/J/8o/yn/Kv8r/yz/Lf8u/y//MP8x/zL/M/80/zX/Nv83/zj/Of86/1v/XP9d/17/X/9g/2H/Yv9j/2T/Zf9m/2f/aP9p/2r/a/9s/23/bv9v/3D/cf9y/3P/dP91/3b/d/94/3n/ev97/3z/ff9+/3//gP+B/4L/g/+E/4X/hv+H/4j/if+K/4v/jP+N/47/j/+Q/5H/kv+T/5T/lf+W/5f/mP+Z/5r/m/+c/53/nv+f/6D/of+i/6P/pP+l/6b/p/+o/6n/qv+r/6z/rf+u/6//sP+x/7L/s/+0/7X/tv+3/7j/uf+6/7v/vP+9/77/v//A/8H/wv/D/8T/xf/G/8f/yP/J/8r/y//M/83/zv/P/9D/0f/S/9P/1P/V/9b/1//Y/9n/2v/b/9z/3f/e/9//4P/h/+L/4//k/+X/5v/n/+j/6f/q/+v/7P/t/+7/7//w//H/8v/z//T/9f/2//f/+P/5//r/+//8//3//v///w=="),table.count==5836,table.rotated()==0xe619d30d else{throw DiskFault.image}
        var padded=Data(count:(table.count+b-1)/b*b)
        padded.bytes(0,table);blocks[p.start+heap+maps*spc]=padded
        var dir=Data(count:b)
        dir[0]=0x83;dir[1]=6;dir.bytes(2,"HUAIDJ".data(using:.utf16LittleEndian)!)
        dir[32]=0x81;dir.put(52,2);dir.put(56,mapBytes,8)
        dir[64]=0x82;dir.put(68,table.rotated());dir.put(84,up);dir.put(88,5836,8)
        blocks[p.start+heap+(maps+1)*spc]=dir
    }
    #if QA
    mutating func corrupt(_ lba:Int64){blocks[lba]?[0] ^= 1}
    #endif
}
