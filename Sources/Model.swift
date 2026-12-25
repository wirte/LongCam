import Foundation
import Darwin

struct Problem: LocalizedError {
    let message: String
    init(_ text: String) { message = text }
    var errorDescription: String? { message }
}
struct Mode: Codable, Hashable {
    var w: Int
    var h: Int
    var fps: Int
    var resolution: String { "\(w) × \(h)" }
    var title: String { "\(resolution)  /  \(fps) fps" }
    static let standard = Mode(w: 1920, h: 1080, fps: 25)
}
struct Target: Codable, Equatable {
    var path: String
    var volume: String
    var inode: UInt64
    var key: String { "\(volume):\(inode):\(path)" }
    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
    static func resolve(_ u: URL) throws -> Self {
        let url = u.standardizedFileURL.resolvingSymlinksInPath()
        let v = try url.resourceValues(forKeys: [.volumeUUIDStringKey,.volumeURLKey,.isDirectoryKey,.volumeIsLocalKey])
        guard v.isDirectory == true, v.volumeIsLocal != false, let uuid = v.volumeUUIDString ?? v.volume?.path else { throw Problem("请选本机或外接硬盘上的文件夹") }
        let info = try fileStat(url, folder: true)
        return Self(path: url.path, volume: uuid, inode: UInt64(info.st_ino))
    }
    func validate() throws {
        guard (try? Target.resolve(url)) == self, access(path, W_OK|X_OK) == 0 else { throw Problem("原磁盘或目录不可用，请重新连接并检查写入权限") }
    }
}
func fileStat(_ u: URL, folder: Bool = false) throws -> stat {
    var st = stat()
    guard lstat(u.path, &st) == 0, (st.st_mode & S_IFMT) == (folder ? S_IFDIR : S_IFREG) else { throw Problem("无法确认文件身份或路径中含链接") }
    return st
}
struct Rule: Codable {
    var reserveGB = 5
    var recycle = false
    var bytes: Int64 { Int64(max(1,reserveGB))*1_000_000_000 }
}
struct Config: Codable, Equatable {
    var camera = ""
    var cameraName = ""
    var microphone = ""
    var micName = ""
    var mode = Mode.standard
    var quality = 1
    var customRate = 4.0
    var hevc = true
    var mov = false
    var sound = false
    var stamp = false
    var total = 0
    var slice = 1800
    var folder: Target?
    var prefix = ""
    var mbps: Double {
        if quality == 4 { return min(120,max(0.25,customRate)) }
        return min(120,max(0.5,[2.0,4,8,14][quality] * Double(mode.w * mode.h)/2073600 * max(0.5,Double(mode.fps)/25)))
    }
    var bytesSecond: Double { (mbps*1_000_000 + (sound ? 128000 : 0))/8*1.015 }
    var ext: String { mov ? "mov" : "mp4" }
    var safePrefix: String {
        let chars = prefix.filter { $0.isLetter || $0.isNumber || "-_".contains($0) }
        return chars.isEmpty ? "" : String(chars.prefix(32))+"_"
    }
    func validate() throws {
        guard folder != nil else { throw Problem("请先选择保存文件夹") }
        guard !camera.isEmpty else { throw Problem("请先连接并选择摄像头") }
        guard slice > 0, slice <= 86400, total >= 0 else { throw Problem("每段时长应在 1 秒到 24 小时之间") }
        if sound && microphone.isEmpty { throw Problem("请选择可用的麦克风") }
    }
}
func duration(_ n: Int) -> String {
    let s=max(n,0)
    return String(format:"%02d:%02d:%02d",s/3600,s/60%60,s%60)
}
func hm(_ mins: Int) -> String { String(format:"%02d:%02d",mins/60,mins%60) }
func timeText(_ date: Date, _ format: String = "MM-dd HH:mm:ss") -> String {
    let f=DateFormatter()
    f.locale=Locale(identifier:"en_US_POSIX")
    f.calendar=Calendar(identifier:.gregorian)
    f.dateFormat=format
    return f.string(from: date)
}
func sizeText(_ n: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: max(n,0),countStyle:.decimal)
}
struct Plan: Codable, Identifiable {
    var id = UUID()
    var name = "定时录像"
    var days: Set<Int> = Set(1...7)
    var start = 540
    var end = 1020
    var enabled = true
    var config: Config
    var times: String { hm(start)+" – "+(end<=start ? "次日 " : "")+hm(end) }
    var repeatText: String { days.count==7 ? "每天" : "每周"+[2,3,4,5,6,7,1].filter {days.contains($0)}.map{["日","一","二","三","四","五","六"][$0-1]}.joined(separator:"、") }
    func interval(on date: Date, cal: Calendar = .current) -> DateInterval? {
        guard enabled,days.contains(cal.component(.weekday,from:date)),
              let s=cal.date(bySettingHour:start/60,minute:start%60,second:0,of:date),
              let d=cal.date(byAdding:.day,value:end<=start ? 1 : 0,to:date),
              let e=cal.date(bySettingHour:end/60,minute:end%60,second:0,of:d),e>s else{return nil}
        return DateInterval(start:s,end:e)
    }
    func next(after date: Date, cal:Calendar = .current) -> DateInterval? {
        for i in 0...7 {
            if let d=cal.date(byAdding:.day,value:i,to:date),let r=interval(on:d,cal:cal),r.start>date{return r}
        }
        return nil
    }
    func overlaps(_ other: Plan) -> Bool {
        guard enabled,other.enabled else{return false}
        let a = (end-start+1439+1440)%1440+1, b=(other.end-other.start+1439+1440)%1440+1
        for day in days {
            let x = day*1440+start
            for j in other.days {
                for shift in [-10080,0,10080] {
                    let y=j*1440+other.start+shift
                    if x<y+b && y<x+a { return true }
                }
            }
        }
        return false
    }
}
struct Persist: Codable {
    var settings=Config()
    var rules=[String:Rule]()
    var plans=[Plan]()
    var hold=false
    var checked=Date()
    var lastStart=[String:Date]()
}
enum AppFiles {
    static var home: URL {
        if let u=ProcessInfo.processInfo.environment["LONGCAM_TEST_HOME"] { return URL(fileURLWithPath:u,isDirectory:true) }
        return FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("LongCam",isDirectory:true)
    }
    static func read<T:Decodable>(_ name:String) -> T? {
        guard let d=try? Data(contentsOf:home.appendingPathComponent(name)) else{return nil}
        return try? JSONDecoder().decode(T.self,from:d)
    }
    static func save<T:Encodable>(_ val:T,_ name:String) throws {
        try FileManager.default.createDirectory(at:home,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try JSONEncoder().encode(val).write(to:home.appendingPathComponent(name),options:.atomic)
    }
}
struct Record: Codable,Equatable {
    var key: String
    var name: String
    var date: Date
    var bytes: Int64
    var inode: UInt64
    var modified: String
    var birth: String
    static func stamp(_ t:timespec)->String { "\(t.tv_sec).\(t.tv_nsec)" }
    static func make(_ url: URL, _ target:Target,_ date:Date) throws -> Record {
        let st=try fileStat(url)
        let sub=url.deletingLastPathComponent()
        let rel=sub.lastPathComponent+"/"+url.lastPathComponent
        guard sub.deletingLastPathComponent().standardizedFileURL.path == target.path, st.st_size>0, st.st_nlink==1 else {throw Problem("文件身份异常") }
        return Record(key:target.key,name:rel,date:date,bytes:st.st_size,inode:UInt64(st.st_ino),modified:stamp(st.st_mtimespec),birth:stamp(st.st_birthtimespec))
    }
    func belongs(to target:Target) -> URL? {
        let parts=name.split(separator:"/")
        guard key==target.key,parts.count==2, !parts.contains(".."), !parts.contains("."), !name.hasPrefix("/"),
              ["mov","mp4"].contains((name as NSString).pathExtension) else{return nil}
        let url=target.url.appendingPathComponent(name)
        guard (try? target.validate()) != nil, (try? fileStat(url.deletingLastPathComponent(),folder:true)) != nil,
              url.resolvingSymlinksInPath().path==url.path,
              (try? Record.make(url,target,date))==self else{return nil}
        return url
    }
}
final class Vault {
    private var ledger:[Record] = AppFiles.read("clips.json") ?? []
    var report: (String)->Void={_ in}
    var remaining: ((Target)throws->Int64) = Vault.available
    static func available(_ t:Target) throws -> Int64 {
        try t.validate()
        var stat=statfs()
        guard statfs(t.path,&stat)==0 else {throw Problem("无法读取磁盘余量")}
        return Int64(stat.f_bavail)*Int64(stat.f_bsize)
    }
    func ensure(_ target:Target, _ rule:Rule) throws -> Int64 {
        try target.validate()
        var free=try remaining(target)
        if free > rule.bytes {return free}
        if rule.recycle {
            for item in ledger.filter({$0.key==target.key}).sorted(by:{$0.date<$1.date}) {
                guard let url=item.belongs(to:target) else {continue}
                try FileManager.default.removeItem(at:url)
                ledger.removeAll{$0==item}
                try AppFiles.save(ledger,"clips.json")
                report("循环清理  "+item.name)
                let now=try remaining(target)
                if now>rule.bytes {return now}
                guard now>free else {throw Problem("清理后未释放空间，已停止删除")}
                free=now
            }
        }
        throw Problem("可用空间已达预留值，无法继续录制")
    }
    func paths(_ c:Config, _ date:Date) throws -> (URL,URL) {
        guard let t=c.folder else{throw Problem("未选目录")}
        try t.validate()
        let sub=t.url.appendingPathComponent(timeText(date,"yyyy-MM-dd"),isDirectory:true)
        if mkdir(sub.path,0o755) != 0 && errno != EEXIST {throw Problem("创建日期目录失败")}
        _=try fileStat(sub,folder:true)
        guard sub.resolvingSymlinksInPath().path==sub.path else {throw Problem("日期目录不能是链接")}
        let name=c.safePrefix+timeText(date,"yyyy-MM-dd_HH-mm-ss")
        let temp=sub.appendingPathComponent(".LongCam-\(UUID().uuidString).partial."+c.ext)
        return (temp,sub.appendingPathComponent(name+"."+c.ext))
    }
    func commit(_ temp:URL,_ dest:URL,_ t:Target,_ date:Date)throws->Record {
        try t.validate()
        guard temp.resolvingSymlinksInPath().path==temp.path else{ throw Problem("存储路径已改变") }
        var dst=dest, index=1
        while renamex_np(temp.path, dst.path, UInt32(RENAME_EXCL)) != 0 {
            guard errno==EEXIST,index<100000 else{throw Problem("无法保存分段，已保留临时文件")}
            index+=1
            dst=dest.deletingPathExtension().appendingPathExtension("\(index)."+dest.pathExtension)
        }
        let r=try Record.make(dst,t,date)
        ledger.append(r)
        if ledger.count>40000{ ledger.removeFirst(ledger.count-40000) }
        try AppFiles.save(ledger,"clips.json")
        return r
    }
}
