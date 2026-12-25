import AVFoundation
import Foundation

enum Devices {
    static var cameras:[AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes:[.builtInWideAngleCamera,.external,.continuityCamera],mediaType:.video,position:.unspecified).devices
    }
    static var mics:[AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes:[.microphone,.external],mediaType:.audio,position:.unspecified).devices
    }
    static func items(_ camera:AVCaptureDevice)->[(Mode,AVCaptureDevice.Format)] {
        var results:[(Mode,AVCaptureDevice.Format)]=[]
        var seen=Set<Mode>()
        for f in camera.formats {
            let d=CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            guard d.width>=320,d.width<=4096,d.height>=240,d.height<=3072 else{continue}
            for range in f.videoSupportedFrameRateRanges {
                let fps=[10,15,20,24,25,30,48,50,60,Int(range.maxFrameRate.rounded())]
                for rate in fps where rate>0 && rate<=60 && range.minFrameRate-0.005<=Double(rate) && range.maxFrameRate+0.005>=Double(rate) {
                    let m=Mode(w:Int(d.width),h:Int(d.height),fps:rate)
                    if seen.insert(m).inserted {results.append((m,f))}
                }
            }
        }
        return results.sorted {($0.0.w,$0.0.h,$0.0.fps)<($1.0.w,$1.0.h,$1.0.fps)}
    }
    static func best(_ modes:[Mode])->Mode? {
        func rank(_ m:Mode)->Int { abs(m.w-1920)*10+abs(m.h-1080)*10+abs(m.fps-25)*2+(m.fps<25 ? 10:0) }
        return modes.min{rank($0)<rank($1)}
    }
    static func access(_ media:AVMediaType, _ done:@escaping(Bool)->Void) {
        switch AVCaptureDevice.authorizationStatus(for:media) {
        case .authorized: done(true)
        case .notDetermined: AVCaptureDevice.requestAccess(for:media){ok in DispatchQueue.main.async {done(ok)}}
        default:done(false)
        }
    }
}
enum Phase:String {
    case idle="待机", preview="预览", preparing="准备中", recording="录像中", paused="已暂停", recovering="重连中", saving="保存中"
    var active:Bool { self != .idle && self != .preview }
}
enum Feedback {
    case state(Phase), log(String), problem(String), metrics(Metrics), sound(Bool)
}
// Camera buffers can start with an old cached frame, especially after pause.
// Establish a new clock only after several adjacent fresh samples. Never fill a
// camera interruption with copies of the last frame.
struct FrameClock {
    var prev: CMTime?
    var zero: CMTime?
    var run=0
    var index:Int64 = -1
    mutating func output(_ pts:CMTime, fps:Int)->(CMTime,Int)? {
        guard pts.isNumeric else{return nil}
        let gap=prev.map{(pts-$0).seconds} ?? 99
        guard gap>0 else{return nil}
        prev=pts
        if zero==nil {
            run=(gap<=1.9/Double(fps)) ? run+1 : 0
            if run<3{return nil}
            zero=pts
        }
        let position=(pts-zero!).seconds*Double(fps)
        // Accept a small amount of timestamp jitter around an expected frame.
        let next=Int64(position.rounded())
        guard next>index else{return nil}
        let missing=Int(next-index-1)
        index=next
        return (zero!+CMTime(value:index,timescale:CMTimeScale(fps)),missing)
    }
}
final class Camera:NSObject,AVCaptureVideoDataOutputSampleBufferDelegate,AVCaptureAudioDataOutputSampleBufferDelegate {
    let session=AVCaptureSession()
    lazy var previewLayer=AVCaptureVideoPreviewLayer(session:session)
    private let q=DispatchQueue(label:"app.longcam.camera",qos:.userInitiated)
    private var film:Film?
    private let vault=Vault()
    private var phase:Phase = .idle
    private var configured:Config?
    private var clock=FrameClock()
    private var lastFrame=Date()
    private var lastAudio=Date()
    private var retryUntil=Date()
    private var nextRetry=Date()
    private var lastCheck=Date.distantPast
    private var lastMicWarning=false
    var receive: (Feedback)->Void = {_ in}
    private func emit(_ msg:Feedback) { DispatchQueue.main.async{[weak self] in self?.receive(msg)} }
    private func state(_ p:Phase){phase=p;emit(.state(p))}
    private func error(_ err:Error) {
        emit(.problem(err.localizedDescription))
        if phase != .saving {finish()}
    }
    private func reset() {
        if session.isRunning {session.stopRunning()}
        configured=nil
        session.beginConfiguration()
        session.inputs.forEach{session.removeInput($0)}
        session.outputs.forEach{session.removeOutput($0)}
        session.commitConfiguration()
    }
    private func addSound(_ c:Config)throws {
        guard let mic=Devices.mics.first(where:{$0.uniqueID==c.microphone}) else{throw Problem("已选择的麦克风不可用")}
        let input=try AVCaptureDeviceInput(device:mic)
        let output=AVCaptureAudioDataOutput()
        guard session.canAddInput(input) else{throw Problem("无法连接麦克风")}
        session.addInput(input)
        guard session.canAddOutput(output) else {session.removeInput(input);throw Problem("无法打开音频输出")}
        output.setSampleBufferDelegate(self,queue:q)
        session.addOutput(output)
    }
    private func configure(_ c:Config)throws {
        if let old=configured,old.camera==c.camera,old.mode==c.mode,old.sound==c.sound,old.microphone==c.microphone,session.isRunning{return}
        clock=FrameClock()
        reset()
        guard let device=Devices.cameras.first(where:{$0.uniqueID==c.camera}) else{throw Problem("所选摄像头未连接，未切换到其他设备")}
        guard let pair=Devices.items(device).first(where:{$0.0==c.mode}) else{throw Problem("摄像头不支持当前画质，请重新选择")}
        let input=try AVCaptureDeviceInput(device:device)
        let out=AVCaptureVideoDataOutput()
        // Allow AVFoundation to absorb short encoder startup and rollover delays.
        // Only the system buffer pool holds queued images, never a growing frame array.
        out.alwaysDiscardsLateVideoFrames=false
        session.beginConfiguration()
        do {
            guard session.canAddInput(input) else{throw Problem("无法打开摄像头")}
            session.addInput(input)
            let targetPreset:AVCaptureSession.Preset?
            switch (c.mode.w,c.mode.h) {
            case (1920,1080):targetPreset = .hd1920x1080
            case (1280,720):targetPreset = .hd1280x720
            case (3840,2160):targetPreset = .hd4K3840x2160
            default:targetPreset = nil
            }
            if let targetPreset,session.canSetSessionPreset(targetPreset) {session.sessionPreset=targetPreset}
            guard session.canAddOutput(out) else{throw Problem("摄像头输出不可用")}
            session.addOutput(out)
            if c.sound {try addSound(c)}
            try device.lockForConfiguration()
            defer{device.unlockForConfiguration()}
            device.activeFormat=pair.1
            let frame=CMTime(value:1,timescale:Int32(c.mode.fps))
            device.activeVideoMinFrameDuration=frame
            device.activeVideoMaxFrameDuration=frame
            out.videoSettings=[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,kCVPixelBufferWidthKey as String:c.mode.w,kCVPixelBufferHeightKey as String:c.mode.h]
            out.setSampleBufferDelegate(self,queue:q)
        } catch {session.commitConfiguration();throw error}
        session.commitConfiguration()
        session.startRunning()
        guard session.isRunning else{throw Problem("摄像头启动失败，检查权限或设备占用情况")}
        configured=c
    }
    func preview(_ c:Config?) {
        q.async{ [self] in
            guard !phase.active else{return}
            guard var c else{reset();state(.idle);return}
            c.sound=false
            do{try configure(c);lastFrame=Date();state(.preview)} catch {self.error(error)}
        }
    }
    func start(_ c:Config,rule:Rule) {
        q.async{ [self] in
            guard !phase.active else{return}
            state(.preparing)
            do{
                try configure(c)
                clock=FrameClock()
                vault.report={ [weak self] s in self?.emit(.log(s)) }
                let f=try Film(queue:q,config:c,rule:rule,vault:vault)
                f.event=vault.report
                f.failure={ [weak self] e in self?.error(e) }
                lastFrame=Date();lastAudio=lastFrame;lastMicWarning=false;film=f
            } catch {self.error(error)}
        }
    }
    func cancel(){q.async{[self] in finish()}}
    private func finish(){
        guard phase != .saving else{return}
        state(.saving)
        reset()
        guard let f=film else{state(.idle);return}
        f.end{ [weak self] in
            self?.emit(.metrics(f.metrics))
            self?.film=nil
            self?.state(.idle)
        }
    }
    func pauseResume(){
        q.async{[self] in
            guard let f=film else{return}
            if phase == .recording {
                state(.paused);f.split();reset()
            } else if phase == .paused {
                do{ try f.check();try configure(f.config);lastFrame=Date();lastAudio=lastFrame;state(.preparing) }catch{self.error(error)}
            }
        }
    }
    func setSound(_ on:Bool, id:String, name:String) {
        q.async{[self] in
            guard let f=film, (phase == .recording || phase == .paused), on != f.config.sound else{return}
            var copy=f.config;copy.sound=on;copy.microphone=id;copy.micName=name
            if phase == .recording {
                session.beginConfiguration()
                do {
                    if on {try addSound(copy)}
                    else{
                        session.outputs.filter{$0 is AVCaptureAudioDataOutput}.forEach{session.removeOutput($0)}
                        session.inputs.compactMap{$0 as? AVCaptureDeviceInput}.filter{$0.device.hasMediaType(.audio) && !$0.device.hasMediaType(.video)}.forEach{session.removeInput($0)}
                    }
                } catch {session.commitConfiguration();emit(.problem(error.localizedDescription));return}
                session.commitConfiguration()
                f.split();configured=copy
            }
            lastAudio=Date();lastMicWarning=false
            f.config=copy;emit(.sound(on))
        }
    }
    func tick(){
        q.async{[self] in
            let now=Date()
            guard let f=film,phase != .saving else{return}
            if now.timeIntervalSince(lastCheck)>=1 && phase != .paused {
                lastCheck=now
                do{try f.check()}catch{self.error(error);return}
            }
            emit(.metrics(f.metrics))
            if phase == .recording && f.config.sound && now.timeIntervalSince(lastAudio)>5 && !lastMicWarning {
                lastMicWarning=true
                emit(.problem("未收到麦克风数据，视频仍在录制，请检查麦克风"))
            }
            if (phase == .recording || phase == .preparing) && now.timeIntervalSince(lastFrame)>5 {
                if f.metrics.frames==0 {error(Problem("未收到有效画面，请检查权限或锁屏状态"));return}
                f.split();reset();state(.recovering);retryUntil=now.addingTimeInterval(60);nextRetry=now
                emit(.log("视频信号中断，尝试重连原机位"))
            }
            if phase == .recovering {
                if now>=retryUntil {error(Problem("60 秒内未恢复摄像头，已终止录制"));return}
                if now>=nextRetry {
                    nextRetry=now.addingTimeInterval(5)
                    reset()
                    try? configure(f.config)
                }
            }
        }
    }
    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let f=film,phase == .recording || phase == .preparing || phase == .recovering,
              session.outputs.contains(where:{$0===output}) else{return}
        let now=Date()
        do {
            if output is AVCaptureAudioDataOutput {
                if f.config.sound {try f.sound(sample);lastAudio=now}
            } else if let frame=CMSampleBufferGetImageBuffer(sample) {
                let dw=CVPixelBufferGetWidth(frame), dh=CVPixelBufferGetHeight(frame)
                if dw != f.config.mode.w || dh != f.config.mode.h {
                    if Date().timeIntervalSince(lastFrame)>2 {throw Problem("摄像头返回了 \(dw) × \(dh) 画面，请重新选择分辨率")}
                    return
                }
                let raw=CMSampleBufferGetPresentationTimeStamp(sample)
                guard let (stamp,lost)=clock.output(raw,fps:f.config.mode.fps) else{return}
                if lost>0 && f.lastPTS != nil {
                    f.metrics.dropped+=lost
                    if lost>f.config.mode.fps/2 {
                        emit(.log("视频时间戳出现间断，已新建分段"))
                        f.split()
                    }
                }
                if try f.video(frame,pts:stamp,now:now) {finish();return}
                if phase == .recovering {emit(.log("摄像头已恢复，已另起一段"))}
                if phase != .recording {state(.recording)}
                lastFrame=now
            }
        } catch{self.error(error)}
    }
    func captureOutput(_ output:AVCaptureOutput,didDrop sampleBuffer:CMSampleBuffer,from connection:AVCaptureConnection){
        // Gaps are measured on the output timeline to avoid double counting.
    }
}
