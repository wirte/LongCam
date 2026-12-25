import SwiftUI
import AVFoundation

final class Store:ObservableObject {
    @Published var data:Persist = AppFiles.read("settings.json") ?? Persist()
    @Published var cameras=[AVCaptureDevice]()
    @Published var mics=[AVCaptureDevice]()
    @Published var modes=[Mode]()
    @Published var phase=Phase.idle
    @Published var metrics=Metrics()
    @Published var current:Config?
    @Published var planEnd:Date?
    @Published var planName=""
    @Published var warning=""
    @Published var history:[String]=AppFiles.read("events.json") ?? []
    @Published var showPreview=true
    @Published var free:Int64?
    @Published var tab=0
    @Published var windowVisible=true
    var active:Bool {phase.active || current != nil}
    var selected:Config{current ?? data.settings}
    var timer:Timer?
    var prevent:NSObjectProtocol?
    var idleSleep=false
    var termination=false
    var tickCount=0
    var waiting=false
    private var queued:(Plan,DateInterval)?
    var token=UUID()
    var refreshStatus:()->Void={}
    var observer:[NSObjectProtocol]=[]
    let camera=Camera()
    let saveQueue=DispatchQueue(label:"app.longcam.settings")
    var next:(Plan,DateInterval)? {
        data.plans.compactMap{ p in p.next(after:Date()).map{(p,$0)} }.min{$0.1.start<$1.1.start}
    }
    var rule:Rule { data.rules[selected.folder?.key ?? ""] ?? Rule() }
    func log(_ text:String) {
        let line=timeText(Date(),"yyyy-MM-dd HH:mm:ss")+"   "+text
        history.insert(line,at:0)
        if history.count>500{history.removeLast(history.count-500)}
        let list=history
        saveQueue.async{try? AppFiles.save(list,"events.json")}
    }
    func alert(_ msg:String) {
        warning=msg;log("注意  "+msg)
        refreshStatus()
    }
    func save(){
        do{try AppFiles.save(data,"settings.json")}catch{warning="无法保存设置，请检查用户目录空间"}
    }
    func launch(){
        _=camera.previewLayer
        camera.receive={ [weak self] event in self?.handle(event) }
        for notification in [AVCaptureDevice.wasConnectedNotification,AVCaptureDevice.wasDisconnectedNotification] {
            observer.append(NotificationCenter.default.addObserver(forName:notification,object:nil,queue:.main){[weak self] _ in self?.devices()})
        }
        let bus=NSWorkspace.shared.notificationCenter
        observer.append(bus.addObserver(forName:NSWorkspace.willSleepNotification,object:nil,queue:.main){[weak self] _ in
            guard let self else{return}
            self.idleSleep=true;self.log("系统进入睡眠")
            if self.active {self.alert("系统睡眠中断了录像");self.stop()}
        })
        observer.append(bus.addObserver(forName:NSWorkspace.didWakeNotification,object:nil,queue:.main){[weak self] _ in
            self?.checkPlans(Date(),skip:true);self?.idleSleep=false;self?.devices()
        })
        devices();checkPlans(Date(),skip:true)
        updatePower()
        let interval=Timer(timeInterval:0.5,repeats:true){[weak self] _ in self?.tick()}
        RunLoop.main.add(interval,forMode:.common)
        timer=interval
    }
    func devices(){
        cameras=Devices.cameras;mics=Devices.mics
        if data.settings.camera.isEmpty,let first=cameras.first(where:{$0.deviceType == .builtInWideAngleCamera}) ?? cameras.first {
            chooseCamera(first.uniqueID)
        } else {
            modes=cameras.first(where:{$0.uniqueID==data.settings.camera}).map{Devices.items($0).map{$0.0}} ?? []
        }
        if data.settings.microphone.isEmpty,let mic=mics.first { chooseMic(mic.uniqueID) }
        updateFree()
    }
    func chooseCamera(_ id:String) {
        guard let dev=cameras.first(where:{$0.uniqueID==id}) else{return}
        modes=Devices.items(dev).map{$0.0}
        data.settings.camera=id;data.settings.cameraName=dev.localizedName
        if !modes.contains(data.settings.mode),let best=Devices.best(modes){data.settings.mode=best}
        save();refreshPreview()
    }
    func chooseMic(_ id:String){
        guard let dev=mics.first(where:{$0.uniqueID==id}) else{return}
        data.settings.microphone=id;data.settings.micName=dev.localizedName;save()
    }
    func chooseDirectory(){
        let panel=NSOpenPanel()
        panel.canChooseDirectories=true;panel.canChooseFiles=false;panel.allowsMultipleSelection=false
        panel.canCreateDirectories=true;panel.title="选择录像保存目录";panel.prompt="选择文件夹"
        guard panel.runModal() == .OK,let u=panel.url else{return}
        do{
            let folder=try Target.resolve(u)
            try folder.validate()
            data.settings.folder=folder
            save();updateFree()
        }catch{alert(error.localizedDescription)}
    }
    func updateFree(){
        guard let t=selected.folder else{free=nil;return}
        free=try? Vault.available(t)
    }
    func setRule(_ r:Rule) {
        guard let t=data.settings.folder,!active else{return}
        if r.recycle && !rule.recycle {
            guard ask("允许永久删除旧录像？","仅限 \(t.path) 下可核验的 LongCam 已完成录像。可用空间达到预留值时，软件会从最早的分段开始永久删除，无法撤销。","开启循环清理",destructive:true) else{return}
        }
        data.rules[t.key]=r;save()
        log("目录规则  "+t.path+"  "+(r.recycle ? "循环清理":"空间不足时停止")+"，预留 \(r.reserveGB) GB")
    }
    func checkPlan(_ p:Plan)->Bool{
        guard !p.days.isEmpty else{alert("请至少选择一天");return false}
        do{ try p.config.validate() }catch{alert(error.localizedDescription);return false}
        if let conflict=data.plans.first(where:{$0.id != p.id && p.overlaps($0)}) {
            guard ask("计划时间重叠","与“\(conflict.name)”时间重叠。到点已有录像时将跳过新任务，仍要保存吗？","仍然保存") else{return false}
        }
        return true
    }
    func savePlan(_ p:Plan) {
        if data.plans.isEmpty {data.checked=Date()}
        if let i=data.plans.firstIndex(where:{$0.id==p.id}) {data.plans[i]=p}else{data.plans.append(p)}
        save();updatePower()
        log("计划已更新  "+p.name+"  "+p.times)
    }
    func checkPlans(_ now:Date,skip:Bool=false){
        let last=data.checked
        data.checked=now
        guard !data.plans.isEmpty else{return}
        let cal=Calendar.current
        var didChange=false
        var fresh=[(Plan,DateInterval)]()
        for p in data.plans where p.enabled {
            var date=max(last,now.addingTimeInterval(-31*86400))
            while let slot=p.next(after:date,cal:cal),slot.start<=now {
                date=slot.start
                if let seen=data.lastStart[p.id.uuidString],seen>=slot.start{continue}
                data.lastStart[p.id.uuidString]=slot.start;didChange=true
                if skip || idleSleep || now.timeIntervalSince(slot.start)>5 || now>=slot.end {
                    log("已错过  "+p.name+"  "+timeText(slot.start))
                } else {fresh.append((p,slot))}
            }
        }
        for (p,slot) in fresh {
            if !termination && phase == .saving && queued == nil,let end=planEnd,slot.start>=end {
                queued=(p,slot);continue
            }
            guard !active && !termination else{log("已有录制任务，跳过  "+p.name);continue}
            var c=p.config;c.total=0
            start(c,plan:p.name,end:slot.end)
        }
        if didChange {save()}
    }
    func tick(){
        tickCount+=1
        let now=Date()
        if let end=planEnd,now>=end,phase != .saving {stop()}
        if !idleSleep && !termination && !data.plans.isEmpty {checkPlans(now)}
        if active {camera.tick()}
        if tickCount%10==0 && !active {updateFree()}
        if tickCount%120==0 {save()}
        if tickCount%2==0 {refreshStatus()}
    }
    func updatePower() {
        let desire=active || (data.hold && data.plans.contains(where:{$0.enabled}))
        guard desire != (prevent != nil) else{return}
        if desire {prevent=ProcessInfo.processInfo.beginActivity(options:[.idleSystemSleepDisabled,.userInitiated],reason:"LongCam 等待计划或录制中")}
        else if let prevent {ProcessInfo.processInfo.endActivity(prevent);self.prevent=nil}
    }
    func preview(){
        guard !active,!waiting else{return}
        if phase == .preview {camera.preview(nil);return}
        guard modes.contains(data.settings.mode) else {alert("请检查摄像头或选择支持的画质");return}
        warning=""
        Devices.access(.video){[weak self] allowed in
            guard let self,!self.active else{return}
            if allowed { self.showPreview=true;self.camera.preview(self.data.settings) }
            else {self.alert("摄像头授权未开启，请在“系统设置 → 隐私与安全性 → 摄像头”中允许 LongCam")}
        }
    }
    func refreshPreview() {if phase == .preview && !active {camera.preview(data.settings)}}
    func permission(_ c:Config,_ done:@escaping(Bool)->Void){
        Devices.access(.video){ok in
            guard ok else{done(false);return}
            if c.sound {Devices.access(.audio,done)}else{done(true)}
        }
    }
    func start(_ c:Config,plan:String="",end:Date?=nil){
        guard !active else{return}
        do{try c.validate();try c.folder?.validate()}catch{alert(error.localizedDescription);return}
        warning="";token=UUID()
        let key=token
        current=c;planName=plan;planEnd=end;phase = .preparing;waiting=true
        metrics=Metrics()
        updatePower()
        log("准备录像  "+(plan.isEmpty ? "手动":plan)+"  "+c.mode.title+"  "+(c.sound ? "有声":"无声"))
        permission(c){[weak self] ok in
            guard let self,self.token==key else{return}
            self.waiting=false
            guard ok else{
                self.alert("未获得必要权限，请在“系统设置 → 隐私与安全性”中检查摄像头和麦克风")
                self.stop();return
            }
            if let end,Date()>=end {self.stop();return}
            self.camera.start(c,rule:self.rule)
        }
    }
    func stop(){token=UUID();waiting=false;phase = .saving;camera.cancel()}
    func toggleSound(_ on:Bool) {
        if active {
            let c=current ?? data.settings
            let change={ [weak self] in self?.camera.setSound(on,id:c.microphone,name:c.micName) }
            if on {
                Devices.access(.audio){ [weak self] ok in if ok {change()}else{self?.alert("麦克风权限未开启，继续无声录像")} }
            }else{change()}
        } else {
            data.settings.sound=on;save()
        }
    }
    func handle(_ feedback:Feedback) {
        switch feedback {
        case .state(let s):
            if s == .preview && current != nil {return}
            if s == .idle && waiting {return}
            let before=phase
            phase=s
            if s == .recording, before != .recording {log(planName.isEmpty ? "正在录像":"计划录像  "+planName)}
            if s == .paused {log("暂停，已结束当前分段")}
            if s == .idle {
                if metrics.dropped>0 && current != nil && warning.isEmpty {warning="本次检测到 \(metrics.dropped) 帧缺口，可尝试降低帧率或画质"}
                if current != nil {log("任务结束  "+duration(Int(metrics.elapsed.rounded()))+"  已保存 \(metrics.saved) 段  丢帧计数 \(metrics.dropped)")}
                current=nil;planName="";planEnd=nil;updateFree()
                if termination {finalize();NSApp.reply(toApplicationShouldTerminate:true)}
                else if let pair=queued {
                    queued=nil
                    if Date()<pair.1.end {
                        var c=pair.0.config;c.total=0
                        start(c,plan:pair.0.name,end:pair.1.end)
                    }
                }
            }
            updatePower()
        case .metrics(let m):metrics=m;free=m.free
        case .problem(let s):alert(s)
        case .log(let s):log(s);if s.contains("预留值") || s.hasPrefix("警告") {warning=s}
        case .sound(let on):current?.sound=on;log(on ? "开启录音":"关闭录音")
        }
        refreshStatus()
    }
    func finalize() {
        timer?.invalidate();save();saveQueue.sync{}
        if let prevent{ProcessInfo.processInfo.endActivity(prevent);self.prevent=nil}
    }
    func openFolder(){
        if let folder=selected.folder,(try? folder.validate()) != nil {NSWorkspace.shared.open(folder.url)}
        else{alert("请先连接磁盘并选择有效的目录")}
    }
    func eta()->String {
        guard let free else{return "—"}
        let n=metrics.bytes+metrics.currentBytes
        let rate=active && metrics.elapsed>30 && n>0 ? Double(n)/metrics.elapsed : selected.bytesSecond
        let minutes=Int(Double(max(0, free-rule.bytes))/max(1,rate)/60)
        return "\(minutes/60) 小时 \(minutes%60) 分"
    }
}

@discardableResult func ask(_ title:String,_ detail:String,_ yes:String,destructive:Bool=false)->Bool {
    let a=NSAlert();a.messageText=title;a.informativeText=detail;a.alertStyle = .warning
    if destructive {
        a.addButton(withTitle:"取消");a.addButton(withTitle:yes).hasDestructiveAction=true
        return a.runModal() == .alertSecondButtonReturn
    }
    a.addButton(withTitle:yes);a.addButton(withTitle:"取消").keyEquivalent="\u{1b}"
    return a.runModal() == .alertFirstButtonReturn
}
