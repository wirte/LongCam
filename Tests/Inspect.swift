import Foundation
import AVFoundation

@main struct Inspect {
 static func main() throws {
    var total=0,seconds=0.0
    for name in CommandLine.arguments.dropFirst(){
        try autoreleasepool{
            let url=URL(fileURLWithPath:name)
            let a=AVURLAsset(url:url)
            guard let v=a.tracks(withMediaType:.video).first else{throw NSError(domain:"no video",code:1)}
            let audio=a.tracks(withMediaType:.audio).first
            let r=try AVAssetReader(asset:a)
            let out=AVAssetReaderTrackOutput(track:v,outputSettings:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
            out.alwaysCopiesSampleData=false
            r.add(out)
            if !r.startReading(){throw r.error!}
            var previous=Double.nan, gap=0.0,n=0,changes=0,vary=0,black=0,last=0
            while let s=out.copyNextSampleBuffer(){
                let t=CMSampleBufferGetPresentationTimeStamp(s).seconds
                if previous.isFinite {gap=max(gap,t-previous)}
                previous=t;n+=1
                if let p=CMSampleBufferGetImageBuffer(s){
                    CVPixelBufferLockBaseAddress(p,.readOnly)
                    defer{CVPixelBufferUnlockBaseAddress(p,.readOnly)}
                    let ptr=CVPixelBufferGetBaseAddressOfPlane(p,0)!
                    var sum=0,minY=256,maxY=0
                    for y in stride(from:64,to:CVPixelBufferGetHeight(p)-64,by:64) {
                        for x in stride(from:100,to:CVPixelBufferGetWidth(p)-100,by:133){
                            let val=Int(ptr.load(fromByteOffset:y*CVPixelBufferGetBytesPerRowOfPlane(p,0)+x,as:UInt8.self))
                            sum+=val;minY=min(val,minY);maxY=max(val,maxY)
                        }
                    }
                    if last != sum{changes+=1};last=sum
                    if maxY-minY>18{vary+=1}
                    if maxY<28{black+=1}
                }
            }
            if r.status != .completed{throw r.error!}
            let len=v.timeRange.duration.seconds
            total+=n;seconds+=len
            print(url.lastPathComponent,v.naturalSize,String(format:"fps %.2f  duration %.3f  audio %.3f  maxFrameGap %.4f",v.nominalFrameRate,len,audio?.timeRange.duration.seconds ?? 0,gap),"frames",n,"changed",changes,"nonflat",vary,"black",black)
        }
    }
    print("frames=\(total) time=\(seconds)")
 }
}
