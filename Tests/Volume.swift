import Foundation
@main struct VolumeTest {
 static func main()throws{
    guard let home=ProcessInfo.processInfo.environment["LONGCAM_TEST_HOME"],CommandLine.arguments.count==3 else{throw Problem("仅用于隔离挂载测试")}
    let mount=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
    let check=CommandLine.arguments[2]
    if check=="write" {
        let target=try Target.resolve(mount)
        let testURL=URL(fileURLWithPath:home)
        precondition(mount.path.hasPrefix(testURL.path+"/"))
        try AppFiles.save(target,"volume.json")
        let store=Vault()
        let free=try Vault.available(target)
        print("free",free)
        var cfg=Config();cfg.folder=target
        let d=Date()
        let (u,v)=try store.paths(cfg,d)
        let data=Data(repeating:51,count:32768)
        try data.write(to:u,options:.withoutOverwriting)
        let clip=try store.commit(u,v,target,d)
        guard clip.belongs(to:target) != nil else{throw Problem("写入失败")}
        print("PASS 虚拟磁盘写入和分段提交")
        let available=try? store.ensure(target,Rule(reserveGB:5))
        guard available==nil,clip.belongs(to:target) != nil else{throw Problem("预留容量保护未生效")}
        print("PASS 低容量阻止开录，已写入文件保留")
    } else {
        guard let target:Target=AppFiles.read("volume.json"),(try? target.validate())==nil else{throw Problem("挂载点复用时错误认盘")}
        print("PASS 卸载后原挂载点拒绝写入")
    }
 }
}
