import AppKit
let path="Build/LongCam.iconset"
try FileManager.default.createDirectory(atPath:path,withIntermediateDirectories:true)
for base in [16,32,128,256,512] {
 for scale in [1,2] {
    let n=base*scale
    let img=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:n,pixelsHigh:n,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:img)
    let ctx=NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x:CGFloat(n)/1024,y:CGFloat(n)/1024)
    let box=NSBezierPath(roundedRect:NSMakeRect(93,93,838,838),xRadius:195,yRadius:195)
    ctx.saveGState()
    ctx.setShadow(offset:CGSize(width:0,height:-15),blur:23,color:NSColor.black.withAlphaComponent(0.26).cgColor)
    NSColor.black.setFill();box.fill();ctx.restoreGState()
    func col(_ r:CGFloat,_ g:CGFloat,_ b:CGFloat)->NSColor {NSColor(srgbRed:r,green:g,blue:b,alpha:1)}
    NSGradient(starting:col(0.07,0.09,0.13),ending:col(0.20,0.25,0.32))!.draw(in:box,angle:83)
    NSColor.white.withAlphaComponent(0.18).setStroke();box.lineWidth=5;box.stroke()
    ctx.setLineCap(.round)
    ctx.setLineWidth(39)
    ctx.setStrokeColor(col(0.64,0.98,0.88).cgColor)
    for x:CGFloat in [-1,1] {for y:CGFloat in [-1,1]{
        ctx.move(to:CGPoint(x:512+x*152,y:512+y*253))
        ctx.addArc(tangent1End:CGPoint(x:512+x*290,y:512+y*253),tangent2End:CGPoint(x:512+x*290,y:512+y*100),radius:86)
        ctx.addLine(to:CGPoint(x:512+x*290,y:512+y*115))
        ctx.strokePath()
    }}
    let ring=NSBezierPath(ovalIn:NSMakeRect(329,329,366,366))
    NSColor.black.withAlphaComponent(0.4).setFill();ring.fill()
    NSColor.white.withAlphaComponent(0.96).setStroke();ring.lineWidth=27;ring.stroke()
    let rec=NSBezierPath(ovalIn:NSMakeRect(383,383,258,258))
    NSGradient(starting:col(0.91,0.13,0.18),ending:col(1,0.41,0.39))!.draw(in:rec,angle:70)
    NSGraphicsContext.restoreGraphicsState()
    let file="\(path)/icon_\(base)x\(base)"+(scale==2 ? "@2x":"")+".png"
    try img.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:file))
 }
}
