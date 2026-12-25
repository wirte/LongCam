import Foundation
import AVFoundation
@main struct Setup {
 static func main() throws {
    guard ProcessInfo.processInfo.environment["LONGCAM_TEST_HOME"] != nil else{throw Problem("isolated test directory required")}
    print("AVAuthorization",AVCaptureDevice.authorizationStatus(for:.video).rawValue)
    for dev in Devices.cameras {print(dev.localizedName,Devices.items(dev).map{$0.0.title}.joined(separator:", "))}
    for mic in Devices.mics {print("麦克风",mic.localizedName)}
    guard let cam=Devices.cameras.first(where:{$0.deviceType == .builtInWideAngleCamera}) else{throw Problem("no camera")}
    var c=Config()
    c.camera=cam.uniqueID;c.cameraName=cam.localizedName
    if let m=Devices.mics.first {c.microphone=m.uniqueID;c.micName=m.localizedName}
    c.mode=Devices.best(Devices.items(cam).map{$0.0})!
    c.total=22;c.slice=5;c.sound=true;c.stamp=true
    let u=AppFiles.home.appendingPathComponent("Clips")
    try FileManager.default.createDirectory(at:u,withIntermediateDirectories:true)
    c.folder=try Target.resolve(u)
    var data=Persist()
    data.settings=c
    try AppFiles.save(data,"settings.json")
 }
}
