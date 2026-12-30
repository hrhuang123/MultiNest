// Run from the repository root with Swift on macOS.
import Foundation
import CoreGraphics
import ImageIO

func render(_ size: Int, mobile: Bool = false, mac: Bool = false) -> Data {
    let space = CGColorSpaceCreateDeviceRGB()
    let alpha: CGImageAlphaInfo = mobile ? .noneSkipLast : .premultipliedLast
    let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                      bytesPerRow: size * 4, space: space, bitmapInfo: alpha.rawValue)!
    let scale = CGFloat(size) / 100
    c.scaleBy(x: scale, y: scale)
    if mac {
        c.translateBy(x: 9, y: 9)
        c.scaleBy(x: 0.82, y: 0.82)
    }
    c.addPath(CGPath(roundedRect: CGRect(x:0,y:0,width:100,height:100),
                     cornerWidth: mobile ? 0 : 23, cornerHeight: mobile ? 0 : 23, transform:nil))
    c.clip()
    let colors = [CGColor(red:0.48,green:0.41,blue:1,alpha:1),
                  CGColor(red:0.23,green:0.14,blue:0.72,alpha:1)]
    let gradient = CGGradient(colorsSpace:space,colors:colors as CFArray,locations:nil)!
    c.drawLinearGradient(gradient,start:CGPoint(x:16,y:98),end:CGPoint(x:82,y:2),
                         options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
    c.setLineJoin(.round)
    c.setLineCap(.round)
    c.setLineWidth(7)
    for y in [36,50] {
        c.setStrokeColor(CGColor(gray:1,alpha:y == 36 ? 0.66 : 0.86))
        c.addLines(between:[CGPoint(x:20,y:y),CGPoint(x:50,y:y-15),CGPoint(x:80,y:y)])
        c.strokePath()
    }
    c.setFillColor(CGColor(gray:1,alpha:1))
    c.setStrokeColor(CGColor(gray:1,alpha:1))
    c.addLines(between:[CGPoint(x:20,y:64),CGPoint(x:50,y:79),CGPoint(x:80,y:64),CGPoint(x:50,y:49)])
    c.closePath()
    c.drawPath(using:.fillStroke)
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data,"public.png" as CFString,1,nil)!
    CGImageDestinationAddImage(dest,c.makeImage()!,nil)
    precondition(CGImageDestinationFinalize(dest))
    return data as Data
}

for platform in ["macos","ios"] {
    let root = URL(fileURLWithPath:platform+"/Runner/Assets.xcassets/AppIcon.appiconset")
    let json = try Data(contentsOf:root.appendingPathComponent("Contents.json"))
    let catalog = try JSONSerialization.jsonObject(with:json) as! [String:Any]
    for item in catalog["images"] as! [[String:String]] {
        let points = Double(item["size"]!.split(separator:"x")[0])!
        let scale = Double(item["scale"]!.dropLast())!
        try render(Int(points*scale), mobile:platform=="ios", mac:platform=="macos")
            .write(to:root.appendingPathComponent(item["filename"]!))
    }
}
for (density,size) in ["mdpi":48,"hdpi":72,"xhdpi":96,"xxhdpi":144,"xxxhdpi":192] {
    let path = "android/app/src/main/res/mipmap-"+density+"/ic_launcher.png"
    try render(size).write(to:URL(fileURLWithPath:path))
}
let sizes = [16,24,32,48,64,128,256]
var header = Data([0,0,1,0,UInt8(sizes.count),0])
var payload = Data()
for size in sizes {
    let image = render(size)
    let side = UInt8(size % 256)
    header.append(contentsOf:[side,side,0,0,1,0,32,0])
    for value in [image.count,6 + sizes.count*16 + payload.count] {
        withUnsafeBytes(of: UInt32(value).littleEndian) { header.append(contentsOf:$0) }
    }
    payload.append(image)
}
try (header+payload).write(to:URL(fileURLWithPath:"windows/runner/resources/app_icon.ico"))
