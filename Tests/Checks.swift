import Foundation
import AVFoundation
import Darwin

var checks=0
func expect(_ result:Bool,_ msg:String) throws {
    guard result else {throw Problem("FAIL "+msg)}
    checks+=1;print("PASS  "+msg)
}
func buffer(_ n:Int,_ w:Int,_ h:Int)->CVPixelBuffer {
    var pix:CVPixelBuffer?
    CVPixelBufferCreate(nil,w,h,kCVPixelFormatType_32BGRA,[kCVPixelBufferIOSurfacePropertiesKey as String:[:] as [String:Int]] as CFDictionary,&pix)
    let image=pix!
    CVPixelBufferLockBaseAddress(image,[])
    let stride=CVPixelBufferGetBytesPerRow(image)
    let ptr=CVPixelBufferGetBaseAddress(image)!
    memset(ptr,64,stride*h)
    for i in 0..<16 where n & (1<<i) != 0 {
        for y in 40..<72 {memset(ptr.advanced(by:stride*y+4*i*16),224,64)}
    }
    CVPixelBufferUnlockBaseAddress(image,[])
    return image
}
func number(_ pix:CVPixelBuffer)->Int {
    CVPixelBufferLockBaseAddress(pix,.readOnly);defer{CVPixelBufferUnlockBaseAddress(pix,.readOnly)}
    let bytes=CVPixelBufferGetBaseAddress(pix)!
    var n=0
    for b in 0..<16 {
        let value=bytes.load(fromByteOffset:56*CVPixelBufferGetBytesPerRow(pix)+(b*16+8)*4,as:UInt8.self)
        if value>145 {n|=1<<b}
    }
    return n
}
func tone(_ pts:CMTime,_ samples:Int)throws -> CMSampleBuffer {
    let fmt=AVAudioFormat(standardFormatWithSampleRate:48000,channels:1)!
    let pcm=AVAudioPCMBuffer(pcmFormat:fmt,frameCapacity:UInt32(samples))!
    pcm.frameLength=UInt32(samples)
    for i in 0..<samples {pcm.floatChannelData![0][i]=Float(sin(Double(i)*Double.pi*2/120))*0.1}
    var timing=CMSampleTimingInfo(duration:CMTime(value:1,timescale:48000),presentationTimeStamp:pts,decodeTimeStamp:.invalid)
    var out:CMSampleBuffer?
    guard CMSampleBufferCreate(allocator:kCFAllocatorDefault,dataBuffer:nil,dataReady:false,makeDataReadyCallback:nil,refcon:nil,formatDescription:fmt.formatDescription,sampleCount:samples,sampleTimingEntryCount:1,sampleTimingArray:&timing,sampleSizeEntryCount:0,sampleSizeArray:nil,sampleBufferOut:&out)==noErr,
    let sb=out,CMSampleBufferSetDataBufferFromAudioBufferList(sb,blockBufferAllocator:kCFAllocatorDefault,blockBufferMemoryAllocator:kCFAllocatorDefault,flags:0,bufferList:pcm.audioBufferList)==noErr else{ throw Problem("tone buffer") }
    CMSampleBufferSetDataReady(sb)
    return sb
}
func verify(_ folder:URL,expected:[Int],fps:Int,withSound:Bool,stamp:Bool,ordinal:Bool=true)throws {
    let urls=FileManager.default.enumerator(at:folder,includingPropertiesForKeys:nil)!.compactMap{$0 as? URL}.filter{["mp4","mov"].contains($0.pathExtension)}.sorted{$0.path<$1.path}
    try expect(urls.count==expected.count,"\(folder.lastPathComponent) 文件数 \(urls.count)，预期 \(expected.count)")
    var ordinalID=0, countList=[Int](),markOK=false
    for (i,url) in urls.enumerated() {
        let asset=AVURLAsset(url:url)
        let tracks=asset.tracks(withMediaType:.video)
        guard let track=tracks.first else{throw Problem("视频轨道缺失")}
        let audio=asset.tracks(withMediaType:.audio)
        guard (audio.count==1)==withSound else {throw Problem("音轨数量错误")}
        if let sound=audio.first, abs(sound.timeRange.duration.seconds-track.timeRange.duration.seconds)>0.12 {throw Problem("音视频长度偏差")}
        let reader=try AVAssetReader(asset:asset)
        let output=AVAssetReaderTrackOutput(track:track,outputSettings:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA])
        output.alwaysCopiesSampleData=false
        reader.add(output)
        guard reader.startReading() else{throw reader.error ?? Problem("读取失败")}
        var count=0
        while let sample=output.copyNextSampleBuffer(),let image=CMSampleBufferGetImageBuffer(sample) {
            if ordinal && number(image) != ordinalID {throw Problem("帧号不连续，期望 \(ordinalID) 实际 \(number(image))")}
            if stamp && count==0 {
                CVPixelBufferLockBaseAddress(image,.readOnly)
                let mem=CVPixelBufferGetBaseAddress(image)!
                for row in 0..<32 {for x in 145..<310 where mem.load(fromByteOffset:row*CVPixelBufferGetBytesPerRow(image)+x*4,as:UInt8.self)>180{markOK=true}}
                CVPixelBufferUnlockBaseAddress(image,.readOnly)
            }
            ordinalID+=1;count+=1
        }
        guard reader.status == .completed, count==expected[i],abs(track.timeRange.duration.seconds-Double(count)/Double(fps))<0.05 else{throw Problem("第 \(i) 段帧数或时长错误 \(count) / \(track.timeRange.duration.seconds)")}
        countList.append(count)
    }
    try expect(!stamp || markOK,"水印检查及音轨检查通过，音频 \(withSound)，水印 \(stamp)")
    try expect(countList==expected,"逐段解码连续帧 \(countList)，总计 \(ordinalID) 帧")
}
func media(_ root:URL, _ name:String, _ secs:Int, _ slice:Int, _ rate:Int, _ sound:Bool, _ stamp:Bool, _ hevc:Bool, _ mov:Bool, midnight:Bool=false, pause:Bool=false, _ expected:[Int])throws {
    let folder=root.appendingPathComponent(name)
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    let q=DispatchQueue(label:"checks")
    var cfg=Config();cfg.mode=Mode(w:320,h:240,fps:rate);cfg.slice=slice;cfg.total=secs;cfg.sound=sound;cfg.stamp=stamp;cfg.hevc=hevc;cfg.mov=mov;cfg.camera="synthetic";cfg.microphone="tone"
    cfg.folder=try Target.resolve(folder)
    let f=try Film(queue:q,config:cfg,rule:Rule(),vault:Vault())
    var failure:Error?
    f.failure={failure=$0}
    let start=Calendar.current.startOfDay(for:Date()).addingTimeInterval(midnight ? 86398 : 3600)
    for n in 0...secs*rate {
        let limit=Date().addingTimeInterval(10)
        while q.sync(execute:{f.segment?.video.isReadyForMoreMediaData==false || f.segment?.audio?.isReadyForMoreMediaData==false || f.pending>=2}) {
            if Date()>limit {throw Problem("编码超时")}
            usleep(1000)
        }
        let reached=try q.sync{
            try autoreleasepool { () throws -> Bool in
                if let fail=failure{throw fail}
                if pause && n==3*rate {f.split()}
                let frame=buffer(n,320,240)
                let t=CMTime(value:Int64(n+rate*120+(pause && n>=3*rate ? 30*rate : 0)),timescale:Int32(rate))
                let stop=try f.video(frame,pts:t,now:start.addingTimeInterval(Double(n)/Double(rate)))
                if sound && !stop {try f.segment?.pushSound(tone(t,48000/rate))}
                return stop
            }
        }
        if reached != (n==secs*rate) {throw Problem("到时停止错误：\(n)")}
    }
    let sem=DispatchSemaphore(value:0)
    q.async {f.end{sem.signal()}}
    guard sem.wait(timeout:.now()+20) == .success else{throw Problem("封装等待超时")}
    if let fail=failure {throw fail}
    try verify(folder,expected:expected,fps:rate,withSound:sound,stamp:stamp)
}
func unit(_ base:URL)throws {
    var clock=FrameClock()
    let stale=clock.output(CMTime(seconds:5,preferredTimescale:600),fps:25)
    var accepted=[CMTime]()
    for i in 0..<303 {
        let value=CMTime(value:Int64(i+600),timescale:30)
        if let pair=clock.output(value,fps:25){accepted.append(pair.0)}
    }
    try expect(stale==nil && accepted.first?.seconds==20.1,"恢复时舍弃过期首帧")
    try expect(accepted.count==250 && abs((accepted.last!-accepted.first!).seconds-9.96)<0.00001,"30 fps 输入按 25 fps 输出")
    let fm=FileManager.default
    let root=base.appendingPathComponent("isolated")
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    let t=try Target.resolve(root)
    let v=Vault()
    var c=Config();c.folder=t;c.prefix="../测/试";let d=Date()
    let paths=try v.paths(c,d)
    let external=paths.1.deletingLastPathComponent().appendingPathComponent("other.mp4")
    try Data("outside".utf8).write(to:external)
    func add(_ n:Int)throws->URL{
        let p=try v.paths(c,d)
        try Data(repeating:UInt8(n),count:100).write(to:p.0)
        return root.appendingPathComponent(try v.commit(p.0,p.1,t,d.addingTimeInterval(Double(n))).name)
    }
    let a=try add(1),b=try add(2),e=try add(3)
    try expect(a != b && a.path.hasPrefix(root.path+"/"),"同名不覆盖，前缀路径过滤")
    v.remaining={_ in 0}
    var failed=false
    do{_=try v.ensure(t,Rule())}catch{failed=true}
    try expect(failed && fm.fileExists(atPath:a.path),"低容量普通模式零删除")
    try fm.removeItem(at:a);try fm.createSymbolicLink(at:a,withDestinationURL:external)
    try Data("replaced".utf8).write(to:b,options:.atomic)
    v.remaining={ _ in fm.fileExists(atPath:e.path) ? 1 : 9_000_000_000 }
    _=try v.ensure(t,Rule(reserveGB:5,recycle:true))
    try expect(fm.fileExists(atPath:a.path) && fm.fileExists(atPath:b.path) && fm.fileExists(atPath:external.path) && !fm.fileExists(atPath:e.path),"循环仅清理合格文件，跳过链接、替换文件和外来文件")
    try fm.moveItem(at:root,to:base.appendingPathComponent("removed"))
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    try expect((try? t.validate())==nil,"原目录移除并被同名目录替换后拒录")
    var p=Plan(config:c);p.days=[7];p.start=22*60;p.end=120
    var conflict=Plan(config:c);conflict.days=[1];conflict.start=90;conflict.end=120
    try expect(p.overlaps(conflict),"每周跨星期冲突判断")
    conflict.start=120;conflict.end=180
    try expect(!p.overlaps(conflict),"相邻定时计划不重叠")
    let day=Calendar.current.date(from:DateComponents(year:2026,month:12,day:19,hour:21))!
    try expect(p.next(after:day)?.duration==14400,"跨午夜计划 4 小时")
    let daily=Plan(config:c)
    try expect(daily.next(after:day)?.start==Calendar.current.date(byAdding:.hour,value:12,to:day),"每日计划计算下次开录时间")
    var inactive=daily;inactive.enabled=false
    try expect(inactive.next(after:day)==nil,"停用计划不再触发")
    var store=Persist();store.plans=[p];store.settings=c
    try AppFiles.save(store,"sample.json")
    let saved:Persist?=AppFiles.read("sample.json")
    try expect(saved?.plans.first?.config.folder==t,"计划、目录与参数本机持久化")
}
@main struct Checks {
 static func main() {
    setbuf(stdout,nil)
    do {
        guard let path=ProcessInfo.processInfo.environment["LONGCAM_TEST_HOME"] else {throw Problem("必须指定隔离的测试目录")}
        let root=URL(fileURLWithPath:path)
        guard !FileManager.default.fileExists(atPath:root.path) else {throw Problem("目录必须是全新的")}
        try unit(root)
        try media(root,"aac-hevc",7,3,25,true,true,true,false,[75,75,25])
        try media(root,"muted-h264-midnight",5,10,30,false,false,false,true,midnight:true,[60,90])
        try media(root,"pause",6,30,25,false,false,false,false,pause:true,[75,75])
        try media(root,"65min",3900,1800,1,false,false,false,false,[1800,1800,300])
        if CommandLine.arguments.contains("--long"){try media(root,"8h-fast",28800,1800,1,false,false,true,false,Array(repeating:1800,count:16))}
        print("ALL PASS  \(checks)")
    } catch {print(error.localizedDescription);exit(1)}
 }
}
