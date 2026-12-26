import AppKit
import ScreenCaptureKit
import ImageIO

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ text:String) { description = text }
}

// Snapshot all pasteboard representations in RAM. Leave concurrent writes alone.
@MainActor
final class SavedContents {
    let board = NSPasteboard.general
    let before: Int
    let target: CGSize
    var items = [[(NSPasteboard.PasteboardType,Data)]]()
    var ownRevision: Int?
    var result: Data?
    init(target: CGSize) throws {
        self.target=target
        before = board.changeCount
        for item in board.pasteboardItems ?? [] {
            var fields = [(NSPasteboard.PasteboardType,Data)]()
            for type in item.types {
                guard let payload = item.data(forType:type) else { throw Failure("Pasteboard could not be preserved") }
                fields.append((type,payload))
            }
            guard !fields.isEmpty else {throw Failure("Empty representation")}
            items.append(fields)
        }
        guard board.changeCount == before else {throw Failure("Pasteboard changed during backup")}
        print("Clipboard snapshot complete (RAM only)")
    }
    func unchanged() throws {
        guard board.changeCount == before else {throw Failure("Clipboard changed, cancelled before drag")}
    }
    func receive() async throws -> Data {
        for _ in 0..<90 {
            if board.changeCount != before,
               let list=board.pasteboardItems, list.count == 1, list[0].types.contains(.png),
               let data=list[0].data(forType:.png) {
                let rev=board.changeCount
                guard rev == before+1 || rev == before+2 else {throw Failure("Concurrent clipboard update")}
                guard let imageSource=CGImageSourceCreateWithData(data as CFData,nil),
                      let image=CGImageSourceCreateImageAtIndex(imageSource,0,nil),
                      abs(CGFloat(image.width)-target.width) <= 2,
                      abs(CGFloat(image.height)-target.height) <= 2
                else {throw Failure("Unexpected clipboard image, left untouched")}
                ownRevision=rev
                result=data
                return data
            }
            try await Task.sleep(for:.milliseconds(25))
        }
        throw Failure("No fresh PNG")
    }
    func restore() -> Bool {
        guard let ownRevision, let result else {return board.changeCount == before}
        guard board.changeCount == ownRevision, board.data(forType:.png) == result else {
            print("Intervening clipboard change preserved")
            return false
        }
        var original=[NSPasteboardItem]()
        for fields in items {
            let item=NSPasteboardItem()
            for (type,data) in fields {
                guard item.setData(data, forType:type) else {return false}
            }
            original.append(item)
        }
        guard board.changeCount == ownRevision else {return false}
        board.clearContents()
        if !original.isEmpty && !board.writeObjects(original) {return false}
        let current=board.pasteboardItems ?? []
        guard current.count == items.count else {return false}
        for (i,fields) in items.enumerated() {
            for (type,data) in fields where current[i].data(forType:type) != data {return false}
        }
        return true
    }
}

func rgba(_ image: CGImage) throws -> [UInt8] {
    let w=image.width, h=image.height
    var data=[UInt8](repeating:0,count:w*h*4)
    try data.withUnsafeMutableBytes { base in
        guard let c=CGContext(data:base.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
            space:CGColorSpace(name:CGColorSpace.sRGB)!,
            bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        else {throw Failure("Bitmap failed")}
        c.setBlendMode(.copy)
        c.interpolationQuality = .none
        c.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
    }
    return data
}

@main @MainActor
struct DragCheck {
    static let directory = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
    static let pid = CommandLine.arguments.last ?? ""
    static let driver = directory.appendingPathComponent("dist/ElementShotKeyCheck.app")
    static let logs = directory.appendingPathComponent(".build/drag/" + UUID().uuidString)

    static func launch(_ operation: String) throws -> URL {
        let log = logs.appendingPathComponent(operation + "-" + UUID().uuidString + ".log")
        let runner = Process()
        runner.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        runner.arguments = ["-n","-g","--stdout",log.path,"--stderr",log.path+".err",
                            driver.path,"--args",operation,pid]
        try runner.run()
        runner.waitUntilExit()
        guard runner.terminationStatus == 0 else {throw Failure("Launch failed for " + operation)}
        return log
    }

    static func wait(_ log: URL, until marker: String = "DONE") async throws -> String {
        for _ in 0..<350 {
            if let s = try? String(contentsOf:log, encoding:.utf8) {
                if s.contains("STOP") || s.contains("ABORT") {throw Failure(s)}
                if s.contains(marker) {return s}
            }
            try await Task.sleep(for:.milliseconds(25))
        }
        throw Failure("Timeout waiting for " + marker)
    }

    static func send(_ operation: String, expectPanels: Bool) async throws -> String {
        let result = try await wait(launch(operation))
        guard result.contains("fullScreen=true"),
              result.contains("DONE active=true panels=\(expectPanels)") else {throw Failure(result)}
        return result
    }

    static func getPanel(_ display:CGRect) async throws -> CGImage? {
        let c=try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
        guard let panel=c.windows.first(where:{ $0.owningApplication?.bundleIdentifier=="local.elementshot.app" &&
                $0.windowLayer==NSWindow.Level.screenSaver.rawValue && $0.frame==display }) else {return nil}
        let filter=SCContentFilter(desktopIndependentWindow:panel)
        let conf=SCStreamConfiguration()
        conf.width=Int(panel.frame.width*CGFloat(filter.pointPixelScale))
        conf.height=Int(panel.frame.height*CGFloat(filter.pointPixelScale))
        conf.showsCursor=false
        conf.ignoreShadowsSingleWindow=true
        return try await SCScreenshotManager.captureImage(contentFilter:filter,configuration:conf)
    }
    static func panelBorder(_ image:CGImage, near target:CGRect) throws -> CGRect {
        let search = target.insetBy(dx:-18,dy:-18).intersection(CGRect(x:0,y:0,width:image.width,height:image.height)).integral
        guard let area=image.cropping(to:search) else {throw Failure("Area outside panel")}
        let bytes=try rgba(area)
        var xs=[Int](repeating:0,count:area.width), ys=[Int](repeating:0,count:area.height)
        for y in 0..<area.height {
            for x in 0..<area.width {
                let i=4*(y*area.width+x)
                if bytes[i]<142 && bytes[i+1]>=175 && bytes[i+2]>=225 && Int(bytes[i+2])-Int(bytes[i+1])>=18 {
                    xs[x]+=1
                    ys[y]+=1
                }
            }
        }
        let mx=xs.max()!, my=ys.max()!
        guard mx>7,my>9,let x1=xs.firstIndex(where:{$0*5>=mx*4}),let x2=xs.lastIndex(where:{$0*5>=mx*4}),
              let y1=ys.firstIndex(where:{$0*5>=my*4}),let y2=ys.lastIndex(where:{$0*5>=my*4}) else {
            throw Failure("Missing or incomplete border around drag selection")
        }
        guard Double(mx)/Double(y2-y1+1)>0.88,Double(my)/Double(x2-x1+1)>0.88 else {throw Failure("Broken border")}
        return CGRect(x:Int(search.minX)+x1,y:Int(search.minY)+y1,width:x2-x1+1,height:y2-y1+1)
    }
    static func delivery(_ result: String, to recipient: String, shouldReceive: Bool) throws {
        guard let line = result.split(separator:"\n").first(where: { $0.hasPrefix(recipient + " down=") }) else {
            throw Failure("Missing delivery counts for " + recipient)
        }
        print(line)
        let values = line.split(separator:" ").dropFirst().compactMap { Int($0.split(separator:"=")[1]) }
        guard values.count == 3 else {throw Failure("Bad delivery counts")}
        // macOS may coalesce adjacent motion events on their way to the client.
        let ok = shouldReceive ? values[0] == 1 && values[1] > 0 && values[2] == 1 : values == [0,0,0]
        if !ok {throw Failure("Unexpected delivery to " + recipient)}
    }

    static func difference(_ first: [UInt8], _ second: [UInt8], width: Int) -> (Int, CGRect) {
        var count = 0, region = CGRect.null
        for i in stride(from: 0, to: first.count, by: 4) {
            if first[i] != second[i] || first[i+1] != second[i+1] ||
                first[i+2] != second[i+2] || first[i+3] != second[i+3] {
                count += 1
                region = region.union(CGRect(x: i/4 % width, y: i/4 / width, width: 1, height: 1))
            }
        }
        return (count, region)
    }

    static func compare(_ png: Data, expected: CGRect, references: [[UInt8]], marked: CGImage, scale: CGFloat) throws {
        guard png.starts(with:[137,80,78,71,13,10,26,10]),
              let decoder = CGImageSourceCreateWithData(png as CFData,nil),
              let image = CGImageSourceCreateImageAtIndex(decoder,0,nil)
        else {throw Failure("Not a PNG")}
        print("General pasteboard PNG \(image.width) x \(image.height)")
        guard image.width == Int(expected.width), image.height == Int(expected.height),
              let overlay = marked.cropping(to:expected)
        else {throw Failure("Wrong PNG size or missing held frame")}
        let b = try rgba(image), c = try rgba(overlay)
        // A caret can blink between the independent observation and the
        // capture. Require a byte-for-byte match to one complete observation.
        let comparisons = references.map { difference($0,b,width:image.width) }
        print("Differences from individual pre-capture frames",comparisons)
        guard let match = references.firstIndex(of:b) else {
            throw Failure("No exact reference match")
        }
        let a = references[match]
        var diff=0, edgeDiff=0, markedDiff=0, maxError=0
        let band = Int(2*scale)
        for y in 0..<image.height {
            for x in 0..<image.width {
                let offset = 4*(y*image.width+x)
                var error=0, tint=0
                for i in offset..<(offset+4) {
                    error=max(error,abs(Int(a[i])-Int(b[i])))
                    tint=max(tint,abs(Int(a[i])-Int(c[i])))
                }
                if error>0 {diff+=1}
                if tint>20 {markedDiff+=1}
                if error>0 && min(x,y,image.width-1-x,image.height-1-y)<band {edgeDiff+=1}
                maxError=max(maxError,error)
            }
        }
        print("pixels=\(image.width*image.height) differing=\(diff) borderBandDifferences=\(edgeDiff) maxChannelDelta=\(maxError) visibleOverlayDifferences=\(markedDiff)")
        guard diff==0, markedDiff>30 else {throw Failure("Pixel comparison failed")}
    }

    static func run() async throws {
        _=NSApplication.shared
        let args=CommandLine.arguments
        guard args.count==4, ["primary","secondary"].contains(args[1]),
              ["forward","reverse"].contains(args[2]), Int32(pid) != nil else {
            throw Failure("Usage: DragCheck primary|secondary forward|reverse PID")
        }
        guard CGPreflightScreenCaptureAccess() else {throw Failure("Screen capture access required for pixel comparison")}
        try FileManager.default.createDirectory(at:logs,withIntermediateDirectories:true)
        print("Logs",logs.path)
        let direction=args[2]
        let setup=try await send(args[1],expectPanels:false)
        print(setup,terminator:"")
        let position=try await send("point-"+direction,expectPanels:false)
        guard let coordinates=position.split(separator:"\n").first(where:{$0.hasPrefix("Endpoints ")}) else {
            throw Failure("Missing drag coordinates")
        }
        let p=coordinates.split(separator:" ").compactMap{Double($0)}
        guard p.count==4 else {throw Failure("Invalid drag coordinates")}
        let area=CGRect(x:min(p[0],p[2]),y:min(p[1],p[3]),width:abs(p[0]-p[2]),height:abs(p[1]-p[3]))
        let wantSize = direction=="forward" ? CGSize(width:447,height:137) : CGSize(width:603,height:128)
        guard area.size==wantSize, let screen=NSScreen.screens.first(where:{s in
            let id=(s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber).uint32Value
            return CGDisplayBounds(id).contains(area)
        }) else {throw Failure("Check expected endpoints and screen")}
        let display=CGDisplayBounds((screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber).uint32Value)
        let scale=screen.backingScaleFactor
        let expected=CGRect(x:(area.minX-display.minX)*scale,y:(area.minY-display.minY)*scale,
                            width:wantSize.width*scale,height:wantSize.height*scale)
        print(direction,coordinates,"scale",scale,"expected pixel bounds",expected)
        let config=SCScreenshotConfiguration()
        config.width=Int(display.width*scale)
        config.height=Int(display.height*scale)
        config.showsCursor=false
        config.dynamicRange = .sdr
        var references = [[UInt8]]()
        for index in 0..<4 {
            if index > 0 { try await Task.sleep(for:.milliseconds(210)) }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == Int32(pid),
                  let reference=try await SCScreenshotManager.captureScreenshot(rect:display,configuration:config).sdrImage,
                  let rectangle=reference.cropping(to:expected) else {throw Failure("No reference frame")}
            references.append(try rgba(rectangle))
        }
        print("Pre-capture variation",references.dropFirst().map {
            difference(references[0],$0,width:Int(expected.width))
        })
        do {
            _=try await send("start-"+direction,expectPanels:true)
            // Measure while the button is still down. The immutable reference
            // above is independent of the app's selection and crop routines.
            let saved=try SavedContents(target:expected.size)
            var restored=false
            do {
                defer {restored=saved.restore();print("clipboard restoration verified=\(restored)")}
                try saved.unchanged()
                let drag=try launch("drag-"+direction)
                _=try await wait(drag,until:"HELD")
                let held=try? await getPanel(display)
                let unchangedWhileHeld = saved.board.changeCount == saved.before
                let result=try await wait(drag)
                let png=try await saved.receive()
                guard unchangedWhileHeld else {throw Failure("Clipboard changed before the frame could be measured")}
                try delivery(result,to:"Postman",shouldReceive:false)
                try delivery(result,to:"ElementShot",shouldReceive:true)
                guard let held else {throw Failure("Did not observe manual selection")}
                let border=try panelBorder(held,near:expected)
                print("Measured held border in pixels",border)
                guard border==expected, result.contains("DONE active=true panels=false")
                else {throw Failure("Border, focus, or overlay mismatch")}
                try compare(png,expected:expected,references:references,marked:held,scale:scale)
            }
            guard restored else {throw Failure("Clipboard changed concurrently or restore was incomplete")}
            guard try await getPanel(display)==nil else {throw Failure("Panel still visible after release")}
        } catch {
            if let state=try? await wait(launch("preflight")), state.contains("panels=true") {
                _=try? await send("cancel",expectPanels:false)
            }
            throw error
        }

        // Positive control in the same position, without the overlay.
        _=try await send("point-"+direction,expectPanels:false)
        let changeCount=NSPasteboard.general.changeCount
        let control=try await send("control-"+direction,expectPanels:false)
        print("Control without overlay")
        try delivery(control,to:"Postman",shouldReceive:true)
        try delivery(control,to:"ElementShot",shouldReceive:false)
        guard NSPasteboard.general.changeCount==changeCount else {throw Failure("Clipboard changed during control")}
        print("PASS exact manual crop, no passthrough, control delivered, focus preserved")
    }
    static func main() async {
        do {try await run()} catch {print("FAIL",error);exit(1)}
    }
}
