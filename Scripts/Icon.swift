import AppKit
for n in [16,32,128,256,512] {
    for zoom in [1,2] {
        let w = n*zoom
        let image = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:w,pixelsHigh:w,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        let ctx = NSGraphicsContext(bitmapImageRep:image)!
        NSGraphicsContext.current = ctx
        ctx.cgContext.scaleBy(x:CGFloat(w)/1024,y:CGFloat(w)/1024)
        func color(_ r:CGFloat,_ g:CGFloat,_ b:CGFloat)->NSColor { NSColor(srgbRed:r/255,green:g/255,blue:b/255,alpha:1) }
        let base = NSBezierPath(roundedRect:NSRect(x:88,y:88,width:848,height:848),xRadius:192,yRadius:192)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowOffset = NSSize(width:0,height:-20)
        shadow.shadowBlurRadius = 31
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.set()
        color(18,53,163).setFill();base.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGradient(colors:[color(20,208,240),color(16,123,246),color(55,46,181)])!.draw(in:base,angle:-75)
        let cloud = NSBezierPath()
        cloud.move(to:NSPoint(x:344,y:384))
        cloud.curve(to:NSPoint(x:320,y:635),controlPoint1:NSPoint(x:180,y:384),controlPoint2:NSPoint(x:175,y:602))
        cloud.curve(to:NSPoint(x:704,y:616),controlPoint1:NSPoint(x:376,y:850),controlPoint2:NSPoint(x:659,y:822))
        cloud.curve(to:NSPoint(x:678,y:384),controlPoint1:NSPoint(x:844,y:590),controlPoint2:NSPoint(x:823,y:384))
        cloud.close()
        NSGradient(starting:.white,ending:color(192,234,255))!.draw(in:cloud,angle:-90)
        let disk = NSBezierPath(roundedRect:NSRect(x:235,y:236,width:554,height:120),xRadius:60,yRadius:60)
        NSGradient(starting:color(44,59,162),ending:color(17,29,100))!.draw(in:disk,angle:-90)
        color(75,255,204).setFill()
        NSBezierPath(ovalIn:NSRect(x:680,y:275,width:42,height:42)).fill()
        let arrow = NSBezierPath()
        arrow.move(to:NSPoint(x:512,y:642));arrow.line(to:NSPoint(x:512,y:452))
        arrow.move(to:NSPoint(x:419,y:529));arrow.line(to:NSPoint(x:512,y:436));arrow.line(to:NSPoint(x:605,y:529))
        arrow.lineWidth = 58;arrow.lineJoinStyle = .round;arrow.lineCapStyle = .round
        color(16,113,237).setStroke();arrow.stroke()
        ctx.flushGraphics()
        let path = ".build/AppIcon.iconset/icon_\(n)x\(n)"+(zoom==2 ? "@2x":"")+".png"
        try image.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:path))
    }
}
