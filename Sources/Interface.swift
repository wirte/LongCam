import SwiftUI
import AVFoundation
import AppKit

typealias LocalState<T> = SwiftUI.State<T>
let canvasColor=Color(red:0.067,green:0.075,blue:0.092)
let surface=Color(red:0.109,green:0.121,blue:0.145)
let subtle=Color(white:0.70)
let highlight=Color(red:0.36,green:0.84,blue:0.76)
let coral=Color(red:0.97,green:0.27,blue:0.30)
extension View {
    func pane(_ padding:CGFloat=16)->some View {
        self.padding(padding).background(surface,in:RoundedRectangle(cornerRadius:16))
            .overlay(RoundedRectangle(cornerRadius:16).stroke(Color.white.opacity(0.055)))
    }
    func info()->some View {self.font(.system(size:12)).foregroundStyle(subtle)}
}
struct SoftButton:ButtonStyle {
    var tint:Color=Color.white.opacity(0.09)
    var prominent=false
    func makeBody(configuration:Configuration)->some View{
        configuration.label.font(.system(size:13,weight:.semibold)).padding(.horizontal,prominent ? 24:13)
            .frame(height:prominent ? 44:33).background(tint,in:RoundedRectangle(cornerRadius:prominent ? 13:9))
            .opacity(configuration.isPressed ? 0.7:1)
    }
}
struct PreviewSurface:NSViewRepresentable {
    let layer:AVCaptureVideoPreviewLayer
    func makeNSView(context:Context)->NSView {
        let v=NSView();v.wantsLayer=true

        layer.videoGravity = .resizeAspect;layer.backgroundColor=NSColor.black.cgColor
        v.layer=layer
        return v
    }
    func updateNSView(_ nsView:NSView,context:Context){}
    static func dismantleNSView(_ nsView:NSView,coordinator:()){
        nsView.layer=nil
    }
}
struct ClockInput:View {
    @Binding var value:Int
    var maximum=999
    func field(_ factor:Int,_ top:Int)->some View {
        TextField("",value:Binding(get:{value/factor % (top+1)},set:{v in
            let old=value/factor%(top+1)
            value=max(0,value+(min(top,max(0,v))-old)*factor)
        }),format:.number.grouping(.never).precision(.integerLength(2...(top>60 ? 3:2))))
        .multilineTextAlignment(.center).textFieldStyle(.roundedBorder).monospacedDigit().frame(width:top>60 ? 43:35)
    }
    var body:some View{
        HStack(spacing:3){field(3600,maximum);Text(":");field(60,59);Text(":");field(1,59)}
            .help("依次为小时、分钟、秒")
    }
}
struct SectionTitle:View {
    let icon:String;let title:String
    init(_ icon:String,_ title:String){self.icon=icon;self.title=title}
    var body:some View {HStack(spacing:7){Image(systemName:icon).foregroundStyle(highlight);Text(title).font(.system(size:14,weight:.semibold));Spacer()}}
}
struct SettingsPanel:View {
    @ObservedObject var s:Store
    @Binding var c:Config
    @LocalState private var editingDuration=false
    var sizes:[String] {Array(Set(s.modes.map{$0.resolution})).sorted{a,b in
        (s.modes.first{$0.resolution==a}?.w ?? 0) < (s.modes.first{$0.resolution==b}?.w ?? 0)
    }}
    func row<Content:View>(_ title:String,@ViewBuilder _ content:()->Content)->some View {
        HStack(spacing:6){Text(title).foregroundStyle(subtle).frame(width:64,alignment:.leading)
            Spacer(minLength:0);content().labelsHidden()}.font(.system(size:13))
    }
    var video:some View {
        VStack(spacing:12){
            SectionTitle("video","视频设置")
            row("摄像头"){
                Picker("摄像头",selection:Binding(get:{c.camera},set:s.chooseCamera)) {
                    if !s.cameras.contains(where:{$0.uniqueID==c.camera}) {Text("未连接").tag(c.camera)}
                    ForEach(s.cameras,id:\.uniqueID){dev in Text(dev.localizedName).tag(dev.uniqueID)}
                }
            }
            row("分辨率"){
                Picker("分辨率",selection:Binding(get:{c.mode.resolution},set:{ v in
                    let previous=c.mode.fps
                    c.mode=s.modes.filter{$0.resolution==v}.min{abs($0.fps-previous)<abs($1.fps-previous)} ?? c.mode
                })){
                    if !sizes.contains(c.mode.resolution){Text("暂不可用").tag(c.mode.resolution)}
                    ForEach(sizes,id:\.self){Text($0).tag($0)}
                }
            }
            row("帧率"){
                Picker("帧率",selection:$c.mode){
                    if !s.modes.contains(c.mode){Text("暂不可用").tag(c.mode)}
                    ForEach(s.modes.filter{$0.resolution==c.mode.resolution},id:\.self){m in Text("\(m.fps) fps").tag(m)}
                }
            }
            row("画质"){
                Picker("画质",selection:$c.quality){
                    ForEach(0..<5,id:\.self){n in Text(["经济","标准","高清","极高","自定义"][n]).tag(n)}
                }
            }
            if c.quality==4 {
                row("码率"){
                    TextField("4",value:$c.customRate,format:.number).textFieldStyle(.roundedBorder).frame(width:65)
                    Text("Mbps").info()
                }
            }
            row("编码"){
                Picker("编码",selection:$c.hevc){Text("H.265").tag(true);Text("H.264").tag(false)}.pickerStyle(.segmented)
            }
            row("格式"){
                Picker("格式",selection:$c.mov){Text("MP4").tag(false);Text("MOV").tag(true)}.pickerStyle(.segmented)
            }
            Text(String(format:"目标 %.2f Mbps   每小时约 %@",c.mbps,sizeText(Int64(c.bytesSecond*3600)))).info().frame(maxWidth:.infinity,alignment:.trailing)
        }
    }
    var timing:some View{
        VStack(spacing:12) {
            SectionTitle("timer","录像时长")
            row("总时长"){
                Picker("总时长",selection:Binding(get:{editingDuration || c.total>0},set:{editingDuration=$0;c.total=$0 ? 3600:0})){
                    Text("不限时").tag(false);Text("指定").tag(true)
                }.pickerStyle(.segmented)
            }
            if c.total>0 || editingDuration {
                row("时分秒"){ClockInput(value:$c.total)}
                if c.total==0 {Text("时长为零时不限时").info()}
            }
            row("每段时长"){ClockInput(value:$c.slice,maximum:24)}
            HStack{Spacer();ForEach([5,15,30,60],id:\.self){m in Button("\(m) 分"){c.slice=m*60}.controlSize(.small)}}
            row("时间水印"){Toggle("时间水印",isOn:$c.stamp).toggleStyle(.switch).controlSize(.small)}
            row("文件前缀"){TextField("可选",text:$c.prefix).textFieldStyle(.roundedBorder)}
        }
    }
    var disk:some View{
        VStack(spacing:12){
            SectionTitle("externaldrive","存储策略")
            if c.folder==nil {Text("选择目录后可设置此磁盘的清理规则。").info()}
            else {
                row("空间不足"){
                    Picker("空间不足",selection:Binding(get:{s.rule.recycle},set:{v in var r=s.rule;r.recycle=v;s.setRule(r)})){
                        Text("保存停止").tag(false);Text("循环清理").tag(true)
                    }.pickerStyle(.segmented)
                }
                row("预留空间"){
                    TextField("5",value:Binding(get:{s.rule.reserveGB},set:{v in var r=s.rule;r.reserveGB=min(100000,max(1,v));s.setRule(r)}),format:.number.grouping(.never)).textFieldStyle(.roundedBorder).frame(width:66)
                    Text("GB")
                }
                Text(s.rule.recycle ? "空间不足时将永久删除该目录中最早的已完成录像。":"达到预留值时结束录像，保留所有已存文件。").info().fixedSize(horizontal:false,vertical:true)
            }
        }
    }
    var body:some View {
        ScrollView {
            VStack(spacing:17) {
                video
                Divider()
                timing
                Divider()
                SectionTitle("mic","声音")
                row("麦克风"){
                    Picker("麦克风",selection:Binding(get:{c.microphone},set:s.chooseMic)){
                        if !s.mics.contains(where:{$0.uniqueID==c.microphone}){Text("未连接").tag(c.microphone)}
                        ForEach(s.mics,id:\.uniqueID){m in Text(m.localizedName).tag(m.uniqueID)}
                    }
                }
                Divider()
                disk
            }.padding(18).disabled(s.active)
        }.background(surface,in:RoundedRectangle(cornerRadius:16)).clipShape(RoundedRectangle(cornerRadius:16))
            .onChange(of:c.mode){_,_ in s.refreshPreview()}
    }
}
struct LivePanel:View {
    @ObservedObject var s:Store
    func metric(_ title:String,_ value:String)->some View {
        VStack(alignment:.leading,spacing:6){
            Text(title).info()
            Text(value).font(.system(size:17,weight:.medium,design:.rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.72)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    var live:some View{
        ZStack{
            Color.black.opacity(0.68)
            if s.showPreview && s.windowVisible && (s.phase == .recording || s.phase == .preview) {
                PreviewSurface(layer:s.camera.previewLayer)
            } else {
                RadialGradient(colors:[Color(red:0.098,green:0.13,blue:0.15),Color(red:0.041,green:0.05,blue:0.063)],center:.center,startRadius:0,endRadius:335)
                VStack(spacing:12) {
                    Image(systemName: s.phase == .paused ? "pause.circle":"viewfinder").font(.system(size:47,weight:.thin)).foregroundStyle(highlight)
                    if s.phase == .idle {
                        Text("预览取景").font(.system(size:17,weight:.semibold))
                        Text(s.selected.cameraName.isEmpty ? "等待摄像头连接":s.selected.cameraName).info()
                        Button("打开摄像头"){s.preview()}.buttonStyle(SoftButton()).padding(.top,4)
                    } else {
                        Text(s.phase == .recording ? "预览已关闭，录像继续":s.phase.rawValue).foregroundStyle(subtle)
                    }
                }
            }
            VStack{
                HStack{
                    HStack(spacing:6){Circle().fill(s.phase == .recording ? coral:highlight).frame(width:7,height:7);Text(s.phase.rawValue).font(.system(size:12,weight:.semibold))}
                        .padding(.horizontal,10).padding(.vertical,6).background(.black.opacity(0.56),in:Capsule())
                    Spacer()
                    if s.phase == .recording || s.phase == .preview {
                        Button {
                            if s.phase == .preview {s.preview()}else{s.showPreview.toggle()}
                        }label:{ Image(systemName:s.showPreview ? "eye.slash":"eye").padding(8).background(.black.opacity(0.5),in:Circle()) }.buttonStyle(.plain).help(s.phase == .preview ? "关闭摄像头":"显示或隐藏预览")
                    }
                }
                Spacer()
                HStack{
                    Text(s.selected.mode.title).font(.system(size:12,weight:.medium,design:.monospaced))
                    Spacer()
                    if s.planEnd != nil {Text(s.planName+"  "+timeText(s.planEnd!,"HH:mm")+" 结束").font(.caption)}
                    Text(s.selected.ext.uppercased()+"   "+(s.selected.hevc ? "H.265":"H.264")).font(.caption)
                }.shadow(radius:2)
            }.padding(16)
        }.clipShape(RoundedRectangle(cornerRadius:16))
    }
    var controls:some View {
        HStack(spacing:14){
            Button{ s.toggleSound(!s.selected.sound) }label:{
                HStack(spacing:7){
                    Image(systemName:s.selected.sound ? "mic.fill":"mic.slash.fill")
                    Text(s.selected.sound ? "有声":"静音")
                }.foregroundStyle(s.selected.sound ? highlight:subtle)
            }.buttonStyle(SoftButton()).disabled(s.active && s.phase != .paused && s.phase != .recording).help("切换录音")
            Spacer()
            if s.active{
                Button{ s.camera.pauseResume() }label:{Label(s.phase == .paused ? "继续":"暂停",systemImage:s.phase == .paused ? "play.fill":"pause.fill")}
                .buttonStyle(SoftButton()).disabled(s.phase != .paused && s.phase != .recording)
            }
            Button{
                if s.active {s.stop()}
                else if s.data.settings.folder == nil {s.chooseDirectory();if s.data.settings.folder != nil {s.start(s.data.settings)}}
                else {s.start(s.data.settings)}
            }label:{
                HStack{Image(systemName:s.active ? "stop.fill":"record.circle");Text(s.phase == .saving ? "保存中":s.active ? "停止录像":"开始录像")}
            }.buttonStyle(SoftButton(tint:coral,prominent:true)).disabled(s.phase == .saving)
        }
    }
    var body:some View {
        VStack(spacing:14){
            live.frame(maxWidth:.infinity,maxHeight:.infinity)
            VStack(spacing:16){
                HStack(spacing:14){
                    metric("总时长",duration(Int(s.metrics.elapsed)))
                    metric("当前分段",duration(Int(s.metrics.current)))
                    metric("已保存","\(s.metrics.saved) 段")
                    metric("本次写入",sizeText(s.metrics.bytes+s.metrics.currentBytes))
                }
                Divider()
                controls
            }.pane()
            VStack(alignment:.leading,spacing:11){
                HStack{
                    Image(systemName:"folder.fill").foregroundStyle(highlight)
                    Text(s.selected.folder?.path ?? "选择录像保存位置").lineLimit(1).truncationMode(.middle).help(s.selected.folder?.path ?? "")
                    Spacer()
                    if s.selected.folder != nil {Button("打开"){s.openFolder()}.buttonStyle(.link)}
                    Button("选择目录"){s.chooseDirectory()}.disabled(s.active)
                }
                HStack{
                    Text("可用 "+(s.free.map(sizeText) ?? "—"))
                    Spacer()
                    Text("预计可录 "+s.eta())
                    Spacer()
                    Text(s.rule.recycle ? "循环清理":"满盘停止").foregroundStyle(s.rule.recycle ? Color.orange:highlight)
                }.info()
            }.pane()
        }
    }
}
struct EditPlan:View {
    @ObservedObject var s:Store
    @LocalState var p:Plan
    @Environment(\.dismiss) var dismiss
    @LocalState var error=""
    func clock(_ m:Binding<Int>)->some View{
        DatePicker("",selection:Binding(get:{Calendar.current.date(bySettingHour:m.wrappedValue/60,minute:m.wrappedValue%60,second:0,of:Date()) ?? Date()},set:{t in m.wrappedValue=Calendar.current.component(.hour,from:t)*60+Calendar.current.component(.minute,from:t)}),displayedComponents:.hourAndMinute).labelsHidden()
    }
    var body:some View {
        VStack(alignment:.leading,spacing:20){
            Text("定时录像计划").font(.title2.bold())
            TextField("计划名称",text:$p.name).textFieldStyle(.roundedBorder)
            HStack{
                Text("开始");clock($p.start);Spacer()
                Text(p.end<=p.start ? "次日结束":"结束");clock($p.end)
            }
            HStack {
                ForEach([2,3,4,5,6,7,1],id:\.self){d in
                    Button(action:{if p.days.contains(d){p.days.remove(d)}else{p.days.insert(d)}}){
                        Text(["日","一","二","三","四","五","六"][d-1]).fontWeight(.medium).foregroundStyle(p.days.contains(d) ? Color.black:.white)
                            .frame(width:37,height:34).background(p.days.contains(d) ? highlight:surface,in:RoundedRectangle(cornerRadius:9))
                    }.buttonStyle(.plain)
                }
                Spacer();Button("每天"){p.days=Set(1...7)}
            }
            VStack(alignment:.leading,spacing:10) {
                HStack{Text("此计划的录像设置").fontWeight(.medium);Spacer();Button("使用当前设置"){p.config=s.data.settings}}
                Text(p.config.cameraName+"   "+p.config.mode.title).info()
                Text(p.config.folder?.path ?? "尚未设置保存目录").lineLimit(2).truncationMode(.middle).info()
                HStack{Text("每段");Spacer();ClockInput(value:$p.config.slice,maximum:24)}
                HStack{Toggle("录制声音",isOn:$p.config.sound);Spacer();Toggle("时间水印",isOn:$p.config.stamp)}
                Text("请先在录像页设置机位、画质和目录。计划按结束时间停止，忽略手动录像总时长。").info().fixedSize(horizontal:false,vertical:true)
            }.pane()
            if !error.isEmpty{Text(error).foregroundStyle(.orange).font(.caption)}
            HStack{
                Toggle("启用",isOn:$p.enabled);Spacer()
                Button("取消"){dismiss()}.keyboardShortcut(.cancelAction)
                Button("保存计划"){
                    if p.name.trimmingCharacters(in:.whitespaces).isEmpty{p.name="定时录像"}
                    if !s.checkPlan(p){error=s.warning.isEmpty ? "未保存，请检查设置":s.warning;return}
                    s.savePlan(p);dismiss()
                    if p.enabled {
                        s.permission(p.config){ ok in if !ok {s.alert("计划已保存，请先开启摄像头和所需麦克风权限")} }
                    }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(26).frame(width:465).background(canvasColor).preferredColorScheme(.dark).tint(highlight)
    }
}
struct Plans:View {
    @ObservedObject var s:Store
    @LocalState var editing:Plan?
    var body:some View{
        VStack(spacing:15){
            HStack{
                VStack(alignment:.leading,spacing:7){
                    Text("定时录像").font(.title2.weight(.semibold))
                    Text("关掉窗口后计划继续生效。完全退出或系统睡眠时不会执行，错过的场次不补录。").info()
                }
                Spacer()
                Button{editing=Plan(config:s.data.settings)}label:{Label("新建计划",systemImage:"plus")}.buttonStyle(SoftButton())
            }
            HStack {
                Toggle("等待计划时防止闲置睡眠",isOn:$s.data.hold).toggleStyle(.switch).controlSize(.small).onChange(of:s.data.hold){_,_ in s.updatePower()}
                Spacer()
                Text("可能增加耗电，建议接通电源并保持开盖。").info()
            }.pane()
            if s.data.plans.isEmpty {
                Spacer()
                Image(systemName:"calendar.badge.clock").font(.system(size:42,weight:.light)).foregroundStyle(highlight)
                Text("尚未创建计划").font(.title3)
                Text("先在录像页选择摄像头、画质与文件夹，再创建每天或每周执行的计划。").info()
                Spacer()
            } else {
                ScrollView{
                    VStack(spacing:12){
                        ForEach(s.data.plans){p in
                            HStack(spacing:22){
                                VStack(alignment:.leading,spacing:7){
                                    Text(p.times).font(.title2.monospacedDigit())
                                    Text(p.repeatText).info()
                                }.frame(width:205,alignment:.leading)
                                VStack(alignment:.leading,spacing:6){
                                    Text(p.name).font(.headline)
                                    Text(p.config.cameraName+"   "+p.config.mode.title+"   每段 "+duration(p.config.slice)).info()
                                    Text(p.config.folder?.path ?? "").info().lineLimit(1).truncationMode(.middle)
                                    if let next=p.next(after:Date()){Text("下次  "+timeText(next.start,"MM-dd HH:mm")+" – "+timeText(next.end,"MM-dd HH:mm")).font(.caption).foregroundStyle(highlight)}
                                }
                                Spacer()
                                Toggle("启用",isOn:Binding(get:{p.enabled},set:{v in var q=p;q.enabled=v;if !v || s.checkPlan(q){s.savePlan(q)}})).toggleStyle(.switch).labelsHidden()
                                Button("编辑"){editing=p}
                                Button{
                                    if ask("删除计划？",p.name+" 的已保存录像会保留。","删除",destructive:true){s.data.plans.removeAll{$0.id==p.id};s.save();s.updatePower()}
                                }label:{Image(systemName:"trash")}
                            }.pane()
                        }
                    }
                }
            }
        }.sheet(item:$editing){p in EditPlan(s:s,p:p)}
    }
}
struct Root:View {
    @ObservedObject var s:Store
    var body:some View {
        VStack(spacing:16){
            HStack(spacing:10){
                Image(systemName:"record.circle").font(.system(size:22,weight:.bold)).foregroundStyle(coral)
                Text("LongCam").font(.system(size:21,weight:.bold,design:.rounded))
                Spacer()
                Picker("页面",selection:$s.tab){
                    Text("录像").tag(0);Text("计划").tag(1);Text("日志").tag(2)
                }.pickerStyle(.segmented).labelsHidden().frame(width:225)
                Spacer()
                if let next=s.next {
                    Text("下次  "+timeText(next.1.start,"MM-dd HH:mm")).info().monospacedDigit()
                } else {
                    Text("手动模式").info()
                }
                Button {NSApp.keyWindow?.performClose(nil)} label:{Image(systemName:"menubar.arrow.up.rectangle")}.buttonStyle(SoftButton()).help("隐藏至菜单栏")
            }
            if !s.warning.isEmpty {
                HStack{
                    Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(s.warning).lineLimit(2).font(.callout)
                    Spacer()
                    if s.warning.contains("权限") || s.warning.contains("授权") {
                        Button("隐私设置"){ NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!) }
                    }
                    Button{ s.warning="" }label:{Image(systemName:"xmark")}.buttonStyle(.plain)
                }.pane(10)
            }
            if s.tab==0 {
                HStack(spacing:16){
                    LivePanel(s:s)
                    SettingsPanel(s:s,c:$s.data.settings).frame(width:328)
                }
            } else if s.tab==1 {Plans(s:s)}
            else {
                VStack(alignment:.leading,spacing:14){
                    SectionTitle("list.bullet.rectangle","本机运行日志")
                    Text("最近 500 条事件，包括开始、结束、分段保存、循环清理和异常。").info()
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:10){
                            ForEach(Array(s.history.enumerated()),id:\.offset){_,line in
                                Text(line).font(.system(size:12,design:.monospaced)).textSelection(.enabled)
                                Divider()
                            }
                        }
                    }
                }.pane()
            }
        }.padding(20).frame(minWidth:905,minHeight:610).background(canvasColor).preferredColorScheme(.dark)
            .tint(highlight)
            .onChange(of:s.data.settings){_,_ in s.save()}
            .onChange(of:s.data.hold){_,_ in s.save()}
    }
}
