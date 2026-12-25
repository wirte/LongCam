import SwiftUI
import AppKit

@main
final class AppDelegate:NSObject,NSApplicationDelegate,NSWindowDelegate,NSMenuDelegate {
    static func main(){
        let app=NSApplication.shared
        let delegate=AppDelegate()
        app.setActivationPolicy(.regular)
        app.delegate=delegate
        withExtendedLifetime(delegate){app.run()}
    }
    let s=Store()
    var window:NSWindow!
    var item:NSStatusItem!
    func applicationDidFinishLaunching(_ notification:Notification) {
        NSApp.appearance=NSAppearance(named:.darkAqua)
        if ProcessInfo.processInfo.environment["LONGCAM_TEST_HOME"] == nil,let id=Bundle.main.bundleIdentifier,
            let running=NSRunningApplication.runningApplications(withBundleIdentifier:id).first(where:{$0.processIdentifier != getpid() && !$0.isTerminated}) {
            running.activate(options:[.activateAllWindows]); NSApp.terminate(nil);return
        }
        mainMenu()
        item=NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        let m=NSMenu();m.delegate=self;item.menu=m
        let visible=NSScreen.main?.visibleFrame.size ?? NSSize(width:1200,height:830)
        let frame=NSRect(x:0,y:0,width:min(1080,visible.width-60),height:min(735,visible.height-45))
        window=NSWindow(contentRect:frame,styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        window.title="LongCam"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent=true
        window.backgroundColor=NSColor(canvasColor)
        window.isReleasedWhenClosed=false
        window.delegate=self
        window.contentView=NSHostingView(rootView:Root(s:s))
        window.setContentSize(frame.size)
        window.center();window.setFrameAutosaveName("LongCamMainWindow")
        s.refreshStatus={ [weak self] in self?.refresh() }
        s.launch();refresh();show()
    }
    @objc func show(){
        s.windowVisible=true
        if window.isMiniaturized{window.deminiaturize(nil)}
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
    }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool {show();return true}
    func windowShouldClose(_ sender:NSWindow)->Bool {
        if s.phase == .preview {s.camera.preview(nil)}
        s.windowVisible=false;sender.orderOut(nil);return false
    }
    func windowDidMiniaturize(_ notification:Notification){s.windowVisible=false}
    func windowDidDeminiaturize(_ notification:Notification){s.windowVisible=true}
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool{false}
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {
        if item==nil{return .terminateNow}
        if s.termination {return .terminateLater}
        if s.active || s.data.plans.contains(where:{$0.enabled}) {
            if !ask("退出 LongCam？","当前录像会结束并保存。退出期间不会执行定时计划。","退出"){return .terminateCancel}
        }
        if s.active || s.phase == .preview {
            s.termination=true;s.stop();return .terminateLater
        }
        s.finalize()
        return .terminateNow
    }
    func refresh() {
        guard let b=item?.button else{return}
        let recording=s.phase == .recording
        let ico = !s.warning.isEmpty ? "exclamationmark.triangle.fill" : recording ? "record.circle.fill" : s.phase == .paused ? "pause.circle" : "video"
        b.image=NSImage(systemSymbolName:ico,accessibilityDescription:s.phase.rawValue)
        b.image?.isTemplate=true
        b.contentTintColor = !s.warning.isEmpty ? .systemOrange:recording ? .systemRed:nil
        b.title=s.active ? " "+duration(Int(s.metrics.elapsed)):""
        b.font=NSFont.monospacedDigitSystemFont(ofSize:12,weight:.medium)
        b.imagePosition = .imageLeading
        b.toolTip=s.warning.isEmpty ? "LongCam   "+s.phase.rawValue:s.warning
    }
    func mainMenu(){
        let bar=NSMenu()
        func sub(_ name:String)->NSMenu {
            let n=NSMenu(title:name)
            let it=NSMenuItem(title:name,action:nil,keyEquivalent:"");it.submenu=n;bar.addItem(it)
            return n
        }
        let app=sub("LongCam")
        app.addItem(withTitle:"关于 LongCam",action:#selector(NSApplication.orderFrontStandardAboutPanel(_:)),keyEquivalent:"")
        app.addItem(.separator())
        app.addItem(withTitle:"隐藏 LongCam",action:#selector(NSApplication.hide(_:)),keyEquivalent:"h")
        app.addItem(withTitle:"退出 LongCam",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        let edit=sub("编辑")
        for (name,action,key) in [("撤销","undo:","z"),("剪切","cut:","x"),("复制","copy:","c"),("粘贴","paste:","v"),("全选","selectAll:","a")] {edit.addItem(withTitle:name,action:Selector(action),keyEquivalent:key)}
        let win=sub("窗口")
        win.addItem(withTitle:"显示主窗口",action:#selector(show),keyEquivalent:"1").target=self
        win.addItem(withTitle:"最小化",action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m")
        win.addItem(withTitle:"关闭窗口",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        NSApp.mainMenu=bar
    }
    @objc func reveal(){s.openFolder()}
    @objc func pause(){s.camera.pauseResume()}
    @objc func stop(){s.stop()}
    @objc func begin(){if s.selected.folder==nil{show();s.chooseDirectory()};if s.selected.folder != nil {s.start(s.data.settings)}}
    @objc func quit(){NSApp.terminate(nil)}
    func menuNeedsUpdate(_ menu:NSMenu){
        menu.removeAllItems()
        func add(_ title:String,_ action:Selector?=nil){
            let d=menu.addItem(withTitle:title,action:action,keyEquivalent:"");d.target=self
        }
        add("LongCam    "+s.phase.rawValue)
        if !s.warning.isEmpty {add(s.warning)}
        if s.active {
            add("已录 "+duration(Int(s.metrics.elapsed))+"   当前段 "+duration(Int(s.metrics.current)))
            add("已存 \(s.metrics.saved) 段    剩余 "+(s.free.map(sizeText) ?? "—"))
        }
        if let n=s.next {add("下次计划   "+timeText(n.1.start,"MM-dd HH:mm"))}
        menu.addItem(.separator())
        add("显示主窗口",#selector(show))
        if s.selected.folder != nil {add("打开录像目录",#selector(reveal))}
        if s.active{
            if s.phase == .recording || s.phase == .paused{add(s.phase == .paused ? "继续录像":"暂停录像",#selector(pause))}
            if s.phase != .saving {add("停止录像",#selector(stop))}
        } else {add("开始录像",#selector(begin))}
        menu.addItem(.separator());add("退出 LongCam",#selector(quit))
    }
}
