import AppKit
import AVFoundation
import CoreImage
import CoreText
import VideoToolbox

final class BurnIn {
    let context = CIContext(options:[.cacheIntermediates:false])
    private var key=""
    private var layer: CIImage?
    private let cs=CGColorSpaceCreateDeviceRGB()
    func draw(_ input: CVPixelBuffer, into dest:CVPixelBuffer, when date:Date, mode:Mode) throws {
        let id="\(Int(date.timeIntervalSince1970)):\(mode.w)"
        let size=max(14,CGFloat(mode.w)*0.019)
        let h=Int(size*1.7),w=Int(size*12.1)
        if layer==nil || id != key {
            guard let gc=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:cs,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else{throw Problem("水印渲染失败")}
            gc.setFillColor(gray:0,alpha:0.6)
            gc.fill(CGRect(x:0,y:0,width:w,height:h))
            let font=CTFontCreateWithName("Menlo-Bold" as CFString,size,nil)
            let attrs:[NSAttributedString.Key:Any]=[.font:font,.foregroundColor:CGColor(gray:1,alpha:1)]
            let text=NSAttributedString(string:timeText(date,"yyyy-MM-dd HH:mm:ss"),attributes:attrs)
            gc.textPosition=CGPoint(x:size*0.31,y:size*0.49)
            CTLineDraw(CTLineCreateWithAttributedString(text),gc)
            guard let image=gc.makeImage() else {throw Problem("无法生成水印")}
            layer=CIImage(cgImage:image)
            key=id
        }
        let base=CIImage(cvPixelBuffer:input)
        let margin=CGFloat(mode.w)*0.017
        let mark=layer!.transformed(by:CGAffineTransform(translationX:CGFloat(mode.w-w)-margin,y:CGFloat(mode.h-h)-margin))
        context.render(mark.composited(over:base),to:dest,bounds:base.extent,colorSpace:cs)
    }
}
final class Segment {
    let file:AVAssetWriter
    let video:AVAssetWriterInput
    let audio:AVAssetWriterInput?
    let pixels:AVAssetWriterInputPixelBufferAdaptor
    let config:Config
    let start:CMTime
    let date:Date
    let dst:URL
    let temp:URL
    let mark:BurnIn
    var frames=0
    var samples=0
    var lastVideo=CMTime.invalid
    var lastAudio=CMTime.invalid
    init(config c:Config, start:CMTime, date:Date, paths:(URL,URL), mark:BurnIn)throws {
        self.config=c; self.start=start; self.date=date; self.dst=paths.1; self.temp=paths.0; self.mark=mark
        file=try AVAssetWriter(outputURL:paths.0,fileType:c.mov ? .mov:.mp4)
        let m=c.mode
        let compression:[String:Any]=[
            AVVideoAverageBitRateKey:Int(c.mbps*1_000_000),
            AVVideoExpectedSourceFrameRateKey:m.fps, AVVideoMaxKeyFrameIntervalKey:2*m.fps,
            AVVideoAllowFrameReorderingKey:false
        ]
        let settings:[String:Any]=[
            AVVideoCodecKey:c.hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey:m.w,AVVideoHeightKey:m.h,AVVideoCompressionPropertiesKey:compression,
            AVVideoEncoderSpecificationKey:[kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String:true]
        ]
        guard file.canApply(outputSettings:settings, forMediaType:.video) else{throw Problem("设备不支持所选编码或画质")}
        video=AVAssetWriterInput(mediaType:.video,outputSettings:settings)
        video.expectsMediaDataInRealTime=true
        video.mediaTimeScale=60000
        let pixelAttributes:[String:Any]=[
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String:m.w,kCVPixelBufferHeightKey as String:m.h,
            kCVPixelBufferIOSurfacePropertiesKey as String:[:] as [String:Int]]
        pixels=AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:video,sourcePixelBufferAttributes:pixelAttributes)
        guard file.canAdd(video) else{throw Problem("无法建立视频轨道")}
        file.add(video)
        if c.sound {
            let a=AVAssetWriterInput(mediaType:.audio,outputSettings:[
                AVFormatIDKey:kAudioFormatMPEG4AAC,AVNumberOfChannelsKey:1,AVSampleRateKey:48000,AVEncoderBitRateKey:128000])
            guard file.canAdd(a) else{throw Problem("无法建立音频轨道")}
            a.expectsMediaDataInRealTime=true
            file.add(a);audio=a
        } else {audio=nil}
        file.movieFragmentInterval=CMTime(seconds:10,preferredTimescale:600)
        guard file.startWriting() else {throw file.error ?? Problem("无法开始编码")}
        file.startSession(atSourceTime:start)
    }
    func write(_ image:CVPixelBuffer, _ at:CMTime, _ now:Date)throws -> Bool {
        guard file.status == .writing else{throw file.error ?? Problem("写入中断")}
        if !video.isReadyForMoreMediaData {
            for _ in 0..<12 where !video.isReadyForMoreMediaData {usleep(1000)}
        }
        guard video.isReadyForMoreMediaData else{return false}
        guard CVPixelBufferGetWidth(image)==config.mode.w,CVPixelBufferGetHeight(image)==config.mode.h else {throw Problem("设备输出分辨率发生变化，请重新选择")}
        var output=image
        if config.stamp {
            var next:CVPixelBuffer?
            guard let pool=pixels.pixelBufferPool,CVPixelBufferPoolCreatePixelBuffer(nil,pool,&next)==kCVReturnSuccess, let next else{throw Problem("水印缓冲不足")}
            try mark.draw(image,into:next,when:now,mode:config.mode)
            output=next
        }
        guard pixels.append(output,withPresentationTime:at) else {throw file.error ?? Problem("无法写入画面")}
        lastVideo=at
        frames+=1
        return true
    }
    func pushSound(_ sample:CMSampleBuffer)throws {
        let ts=CMSampleBufferGetPresentationTimeStamp(sample)
        guard let audio, ts>=start, (!lastAudio.isValid || ts>lastAudio), audio.isReadyForMoreMediaData else{return}
        guard audio.append(sample) else {throw file.error ?? Problem("无法写入音频")}
        lastAudio=ts; samples+=1
    }
    func finish(at time:CMTime?, done:@escaping (Error?)->Void) {
        guard file.status == .writing,frames>0 else {
            if file.status == .writing { file.cancelWriting() }
            done(file.error ?? Problem("未收到有效画面"));return
        }
        let end=lastVideo+CMTime(value:1,timescale:CMTimeScale(config.mode.fps))
        let limit = time.flatMap{$0>lastVideo ? $0 : nil} ?? end
        file.endSession(atSourceTime:limit)
        video.markAsFinished();audio?.markAsFinished()
        file.finishWriting { [self] in
            done(file.status == .completed ? nil : file.error ?? Problem("分段保存失败"))
        }
    }
}
struct Metrics {
    var elapsed=0.0
    var current=0.0
    var saved=0
    var bytes:Int64=0
    var currentBytes:Int64=0
    var free:Int64=0
    var dropped=0
    var frames=0
}
// All methods, including asynchronous file commits, run on the capture queue.
final class Film {
    let queue:DispatchQueue
    let vault:Vault
    let mark=BurnIn()
    var config:Config
    let rule:Rule
    var metrics=Metrics()
    var event:(String)->Void={_ in}
    var failure:(Error)->Void={_ in}
    var segment:Segment?
    var basePTS:CMTime?
    var carried=0.0
    var pending=0
    var draining:[Segment]=[]
    var complete:(()->Void)?
    var day=Date.distantPast
    var nextCut=0.0
    var firstWall:Date?
    var lastPTS:CMTime?
    var warned=false
    init(queue:DispatchQueue,config:Config,rule:Rule,vault:Vault)throws {
        self.queue=queue; self.config=config;self.rule=rule;self.vault=vault
        try config.validate()
        metrics.free=try vault.ensure(config.folder!,rule)
    }
    func video(_ buffer:CVPixelBuffer, pts:CMTime, now:Date)throws -> Bool {
        if let previous=lastPTS, pts<=previous{return false}
        if basePTS==nil {basePTS=pts}
        let t=carried+(pts-basePTS!).seconds
        if config.total>0,t>=Double(config.total)-0.0002 {metrics.elapsed=Double(config.total);return true}
        if let part=segment,(t>=nextCut-0.0002 || now>=day || now<part.date.addingTimeInterval(-2)) {
            let boundary = now>=day || t<nextCut-0.0002 ? t : nextCut
            close(pts)
            nextCut=boundary+Double(config.slice)
        }
        if segment==nil {
            guard pending<4 else{throw Problem("磁盘响应过慢，未完成的分段过多")}
            if nextCut<=t {nextCut=t+Double(config.slice)}
            day=Calendar.current.startOfDay(for:now.addingTimeInterval(0))
            day=Calendar.current.date(byAdding:.day,value:1,to:day)!
            segment=try Segment(config:config,start:pts,date:now,paths:vault.paths(config,now),mark:mark)
        }
        guard let part=segment else{return false}
        if try part.write(buffer,pts,now) {
            metrics.frames+=1
            lastPTS=pts
            if firstWall==nil {firstWall=now}
        } else {
            metrics.dropped+=1
            if part.frames==0 {throw Problem("编码器未就绪，请降低画质后重试")}
        }
        metrics.current=(pts-part.start).seconds
        metrics.elapsed=t
        return false
    }
    func check()throws {
        metrics.free=try vault.ensure(config.folder!,rule)
        if !warned && metrics.free<rule.bytes+Int64(config.bytesSecond*120) {
            warned=true
            event("可用空间已接近预留值")
        }
        if let s=segment {
            metrics.currentBytes=(try? fileStat(s.temp).st_size) ?? 0
        }
    }
    func sound(_ sample:CMSampleBuffer)throws {
        let at=CMSampleBufferGetPresentationTimeStamp(sample)
        if let s=segment,at>=s.start {try s.pushSound(sample)}
        else if let s=draining.last(where:{$0.start<=at}) {try s.pushSound(sample)}
    }
    func close(_ pts:CMTime?=nil) {
        guard let part=segment else{return}
        segment=nil; pending+=1
        metrics.current=0; metrics.currentBytes=0
        // Microphone buffers often arrive slightly later than the video at a cut.
        if pts != nil && part.config.sound {
            draining.append(part)
            queue.asyncAfter(deadline:.now()+0.35){[self] in
                draining.removeAll{$0===part}
                seal(part,pts)
            }
        } else {seal(part,pts)}
    }
    private func seal(_ part:Segment, _ pts:CMTime?) {
        part.finish(at:pts) { [self] err in
            queue.async { [self] in
                do {
                    if let err {throw err}
                    let item=try vault.commit(part.temp,part.dst,part.config.folder!,part.date)
                    metrics.saved+=1;metrics.bytes+=item.bytes
                    event("已保存  "+item.name+"  ·  "+sizeText(item.bytes))
                    if part.config.sound,part.samples==0 { event("警告：本段未检测到音频数据") }
                } catch {failure(error)}
                pending-=1
                if pending==0 {let closure=complete;complete=nil;closure?()}
            }
        }
    }
    func split() {
        close()
        carried=metrics.elapsed+(lastPTS==nil ? 0 : 1/Double(config.mode.fps))
        basePTS=nil;lastPTS=nil;nextCut=0
    }
    func end(_ done:@escaping ()->Void) {
        close()
        if pending==0 {done()} else{complete=done}
    }
}
