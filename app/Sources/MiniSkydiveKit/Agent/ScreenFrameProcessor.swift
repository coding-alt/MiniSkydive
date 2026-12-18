import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Frame/image helpers used by the closed-loop agent.
///
/// Native Swift port of `src/skydive_agent/agent/runtime.py`:
/// - `_annotate_pointer_marker` -> `annotatePointerMarker(frame:stepResults:coordSpace:)`
/// - `_downscale_frame`        -> `downscaleFrame(_:maxEdge:)`
/// - `_visual_diff_ratio`      -> `visualDiffRatio(prevJpg:currJpg:)`
/// plus `_catmull_rom_smooth` from `src/skydive_agent/actions/executor.py`
/// -> `catmullRomSmooth(_:)`.
///
/// Geometry, colors, stroke widths, JPEG quality (0.65) and the diff grid/mask
/// follow the Python source exactly. The only intentional difference is that
/// Core Graphics anti-aliases strokes where PIL draws hard pixels.
public enum ScreenFrameProcessor {

    // MARK: - Constants (mirrors runtime.py / executor.py)

    private static let jpegQuality: CGFloat = 0.65
    private static let inkStrokeWidth: CGFloat = 5

    private static let inkAmber: (Int, Int, Int) = (252, 199, 46)   // circle
    private static let inkGreen: (Int, Int, Int) = (46, 209, 122)   // ellipse (lower) / vertical stroke
    private static let inkPink: (Int, Int, Int) = (245, 76, 138)    // ellipse (default)
    private static let inkBlue: (Int, Int, Int) = (56, 189, 248)    // horizontal-ish stroke
    private static let pointerRed: (Int, Int, Int) = (255, 32, 32)
    private static let pointerWhite: (Int, Int, Int) = (255, 255, 255)

    private static let diffGridWidth = 64
    private static let diffGridHeight = 36
    private static let diffPixelThreshold = 15

    // MARK: - Pointer marker + overlay ink

    /// Draw a crisp red crosshair at the last pointer target and mirror desktop
    /// overlay ink strokes, so closed-loop verification sees `OverlayPanel`
    /// drawings that ScreenCaptureKit excludes.
    ///
    /// - Parameter coordSpace: `"pixel"` (default) or anything else for the
    ///   normalized 0...1000 space used by overlay commands.
    /// - Returns: the annotated frame (re-encoded JPEG q65) and the pixel target,
    ///   or the untouched frame when nothing had to be drawn.
    public static func annotatePointerMarker(
        frame: ScreenFrame?,
        stepResults: [ActionResult],
        coordSpace: String = "pixel"
    ) -> (ScreenFrame?, (Int, Int)?) {
        guard let frame else { return (nil, nil) }

        var pt: (Int, Int)? = nil
        for r in stepResults.reversed() {
            let v = r.command.verb.lowercased()
            let a = r.command.args
            if v == "click" || v == "double_click" || v == "right_click" || v == "move" || v == "scroll" {
                if a["x"] != nil, a["y"] != nil {
                    if let x = pythonInt(a["x"]), let y = pythonInt(a["y"]) {
                        pt = (x, y)
                        break
                    }
                    continue
                }
            }
            if v == "drag", a["x2"] != nil, a["y2"] != nil {
                if let x = pythonInt(a["x2"]), let y = pythonInt(a["y2"]) {
                    pt = (x, y)
                    break
                }
                continue
            }
        }

        let inkCommands: [ActionCommand] = stepResults
            .filter { $0.ok && isInkVerb($0.command.verb) }
            .map(\.command)

        if pt == nil && inkCommands.isEmpty { return (frame, nil) }

        guard let source = decodeJPEG(frame.jpegBytes) else { return (frame, pt) }
        let w = source.width
        let h = source.height
        guard w > 0, h > 0, let ctx = makeBitmapContext(width: w, height: h) else { return (frame, pt) }

        // Rasterize the source upright, then flip the CTM so overlay coordinates
        // are top-left origin (y grows downward) exactly like PIL's ImageDraw.
        ctx.draw(source, in: CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)))

        let wMinus1 = Double(w - 1)
        let hMinus1 = Double(h - 1)
        let normW = Double(max(1, w - 1))
        let normH = Double(max(1, h - 1))

        let mapXY: (Double, Double) -> (Double, Double) = { x, y in
            if coordSpace == "pixel" {
                return (min(max(0.0, x), wMinus1), min(max(0.0, y), hMinus1))
            }
            let nx = min(max(0.0, x), 1000.0) / 1000.0 * normW
            let ny = min(max(0.0, y), 1000.0) / 1000.0 * normH
            return (nx, ny)
        }

        ctx.saveGState()
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.setShouldAntialias(true)

        for cmd in inkCommands {
            let cv = cmd.verb.lowercased()
            let ca = cmd.args

            if cv == "circle" {
                guard let cxArg = numeric(ca["cx"]),
                      let cyArg = numeric(ca["cy"]),
                      let rArg = numeric(ca["r"]) else { return (frame, pt) }
                let (cxF, cyF) = mapXY(cxArg, cyArg)
                let (rxF, _) = mapXY(cxArg + rArg, cyArg)
                let radF = max(2.0, abs(rxF - cxF))
                let segs = max(16, min(72, segmentsArg(ca)))
                var points: [CGPoint] = []
                points.reserveCapacity(segs + 1)
                for i in 0...(segs) {
                    let theta = 2.0 * Double.pi * Double(i) / Double(segs)
                    points.append(CGPoint(x: cxF + radF * cos(theta), y: cyF + radF * sin(theta)))
                }
                strokePolyline(ctx, points: points, color: inkAmber, width: inkStrokeWidth)

            } else if cv == "ellipse" {
                guard let cxArg = numeric(ca["cx"]),
                      let cyArg = numeric(ca["cy"]),
                      let rxArg = numeric(ca["rx"]),
                      let ryArg = numeric(ca["ry"]) else { return (frame, pt) }
                let (cxF, cyF) = mapXY(cxArg, cyArg)
                let (rxF, _) = mapXY(cxArg + rxArg, cyArg)
                let (_, ryF) = mapXY(cxArg, cyArg + ryArg)
                let rxV = max(2.0, abs(rxF - cxF))
                let ryV = max(2.0, abs(ryF - cyF))
                let ang = (numeric(ca["angle"]) ?? 0.0) * Double.pi / 180.0
                let cs = cos(ang)
                let sn = sin(ang)
                let segs = max(16, min(72, segmentsArg(ca)))
                var points: [CGPoint] = []
                points.reserveCapacity(segs + 1)
                for i in 0...(segs) {
                    let theta = 2.0 * Double.pi * Double(i) / Double(segs)
                    let lx = rxV * cos(theta)
                    let ly = ryV * sin(theta)
                    points.append(CGPoint(x: cxF + lx * cs - ly * sn, y: cyF + lx * sn + ly * cs))
                }
                let color = (cyF > Double(h) * 0.56 && max(rxV, ryV) < Double(min(w, h)) * 0.11)
                    ? inkGreen
                    : inkPink
                strokePolyline(ctx, points: points, color: color, width: inkStrokeWidth)

            } else if cv == "stroke" {
                let rawPoints: [(Double, Double)] = cmd.points("points").map { ($0[0], $0[1]) }
                guard let first = rawPoints.first, let last = rawPoints.last else { continue }
                let mapped: [(Double, Double)] = rawPoints.map { mapXY($0.0, $0.1) }
                let smooth = catmullRomSmooth(mapped)
                if smooth.count >= 2 {
                    let dx = abs(last.0 - first.0)
                    let dy = last.1 - first.1
                    let color = (dy > max(40.0, dx * 1.1)) ? inkGreen : inkBlue
                    let cgPoints = smooth.map { CGPoint(x: $0.0, y: $0.1) }
                    strokePolyline(ctx, points: cgPoints, color: color, width: inkStrokeWidth)
                }
            }
        }

        if let pt {
            let (mx, my) = mapXY(Double(pt.0), Double(pt.1))
            let cxI = Int(mx.rounded(.toNearestOrEven))
            let cyI = Int(my.rounded(.toNearestOrEven))
            let rad = 14

            // White halo ring.
            ctx.setLineWidth(2)
            ctx.setStrokeColor(rgb: pointerWhite)
            ctx.strokeEllipse(in: CGRect(
                x: CGFloat(cxI - rad - 1),
                y: CGFloat(cyI - rad - 1),
                width: CGFloat(2 * (rad + 1)),
                height: CGFloat(2 * (rad + 1))
            ))

            // Red ring.
            ctx.setLineWidth(3)
            ctx.setStrokeColor(rgb: pointerRed)
            ctx.strokeEllipse(in: CGRect(
                x: CGFloat(cxI - rad),
                y: CGFloat(cyI - rad),
                width: CGFloat(2 * rad),
                height: CGFloat(2 * rad)
            ))

            // Crosshair arms.
            ctx.setLineWidth(2)
            ctx.setStrokeColor(rgb: pointerRed)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: CGFloat(cxI - rad - 7), y: CGFloat(cyI)))
            ctx.addLine(to: CGPoint(x: CGFloat(cxI + rad + 7), y: CGFloat(cyI)))
            ctx.move(to: CGPoint(x: CGFloat(cxI), y: CGFloat(cyI - rad - 7)))
            ctx.addLine(to: CGPoint(x: CGFloat(cxI), y: CGFloat(cyI + rad + 7)))
            ctx.strokePath()

            // Center dot.
            ctx.setFillColor(rgb: pointerRed)
            ctx.fillEllipse(in: CGRect(
                x: CGFloat(cxI - 3),
                y: CGFloat(cyI - 3),
                width: 6,
                height: 6
            ))
        }

        ctx.restoreGState()

        guard let image = ctx.makeImage(),
              let data = encodeJPEG(image, quality: jpegQuality) else { return (frame, pt) }

        return (
            ScreenFrame(
                jpegBytes: data,
                width: w,
                height: h,
                seq: frame.seq,
                ts: frame.ts,
                mimeType: "image/jpeg"
            ),
            pt
        )
    }

    // MARK: - Downscale

    /// LANCZOS-style downscale so `max(width, height) <= maxEdge`, re-encoded as JPEG q65.
    /// Returns the original frame when `maxEdge <= 0`, it already fits, or anything fails.
    public static func downscaleFrame(_ frame: ScreenFrame, maxEdge: Int) -> ScreenFrame {
        if maxEdge <= 0 || max(frame.width, frame.height) <= maxEdge { return frame }
        guard let source = decodeJPEG(frame.jpegBytes) else { return frame }
        let w = source.width
        let h = source.height
        if max(w, h) <= maxEdge { return frame }

        let scale = Double(maxEdge) / Double(max(w, h))
        let newW = max(1, truncatingInt(Double(w) * scale))
        let newH = max(1, truncatingInt(Double(h) * scale))

        guard let ctx = makeBitmapContext(width: newW, height: newH) else { return frame }
        ctx.interpolationQuality = .high
        ctx.draw(source, in: CGRect(x: 0, y: 0, width: CGFloat(newW), height: CGFloat(newH)))

        guard let scaled = ctx.makeImage(),
              let data = encodeJPEG(scaled, quality: jpegQuality) else { return frame }

        return ScreenFrame(
            jpegBytes: data,
            width: newW,
            height: newH,
            seq: frame.seq,
            ts: frame.ts,
            mimeType: "image/jpeg"
        )
    }

    // MARK: - Visual diff

    /// True changed-tile fraction (0.0...1.0) on a 64x36 luma grid, masking the
    /// macOS menu bar (top row) and the bottom Floating Bar zone.
    ///
    /// Returns `1.0` when there is no previous frame, `0.0` for identical bytes,
    /// and `1.0` on any decode/render failure (same as the Python fallback).
    public static func visualDiffRatio(prevJpg: Data?, currJpg: Data) -> Double {
        guard let prevJpg else { return 1.0 }
        if prevJpg == currJpg { return 0.0 }
        guard let a = grayscaleGrid(prevJpg), let b = grayscaleGrid(currJpg) else { return 1.0 }

        let gw = diffGridWidth
        let gh = diffGridHeight
        let barYCut = truncatingInt(Double(gh) * 0.76)  // 27
        let barXLo = truncatingInt(Double(gw) * 0.22)   // 14
        let barXHi = truncatingInt(Double(gw) * 0.78)   // 49

        var changed = 0
        for y in 0..<gh {
            if y == 0 { continue }  // mask menu-bar clock / network meter
            let row = y * gw
            for x in 0..<gw {
                if y >= barYCut && x >= barXLo && x < barXHi { continue }  // mask floating bar
                let delta = abs(Int(b[row + x]) - Int(a[row + x]))
                if delta >= diffPixelThreshold { changed += 1 }
            }
        }
        // Fixed denominator in the Python source: 35 * 64 (masked cells never count).
        return Double(changed) / Double(35 * 64)
    }

    // MARK: - Catmull-Rom smoothing

    /// Interpolate a polyline with centripetal Catmull-Rom smoothing for natural brush curves.
    public static func catmullRomSmooth(_ pts: [(Double, Double)]) -> [(Double, Double)] {
        if pts.count < 3 {
            if pts.count == 2 {
                let (ax, ay) = pts[0]
                let (bx, by) = pts[1]
                let n = max(2, min(24, truncatingInt(hypot(bx - ax, by - ay) / 8.0)))
                return (0...n).map { i in
                    let t = Double(i) / Double(n)
                    return (ax + (bx - ax) * t, ay + (by - ay) * t)
                }
            }
            return pts
        }

        let m = pts.count
        let closed = hypot(pts[0].0 - pts[m - 1].0, pts[0].1 - pts[m - 1].1) < 4.0
        var out: [(Double, Double)] = [pts[0]]

        for i in 0..<(m - 1) {
            let p0: (Double, Double)
            if closed && i == 0 {
                p0 = pts[(i - 1 + (m - 1)) % (m - 1)]
            } else {
                p0 = pts[max(0, i - 1)]
            }
            let p1 = pts[i]
            let p2 = pts[i + 1]
            let p3 = (closed && i == m - 2) ? pts[1] : pts[min(m - 1, i + 2)]

            let dist = hypot(p2.0 - p1.0, p2.1 - p1.1)
            let steps = max(3, min(18, truncatingInt(dist / 8.0)))

            for s in 1...steps {
                let t = Double(s) / Double(steps)
                let t2 = t * t
                let t3 = t2 * t
                let x = 0.5 * (
                    (2.0 * p1.0)
                    + (-p0.0 + p2.0) * t
                    + (2.0 * p0.0 - 5.0 * p1.0 + 4.0 * p2.0 - p3.0) * t2
                    + (-p0.0 + 3.0 * p1.0 - 3.0 * p2.0 + p3.0) * t3
                )
                let y = 0.5 * (
                    (2.0 * p1.1)
                    + (-p0.1 + p2.1) * t
                    + (2.0 * p0.1 - 5.0 * p1.1 + 4.0 * p2.1 - p3.1) * t2
                    + (-p0.1 + 3.0 * p1.1 - 3.0 * p2.1 + p3.1) * t3
                )
                out.append((x, y))
            }
        }
        return out
    }

    // MARK: - Image plumbing

    private static func makeBitmapContext(width: Int, height: Int) -> CGContext? {
        guard width > 0, height > 0 else { return nil }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        return CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        )
    }

    private static func decodeJPEG(_ data: Data) -> CGImage? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func encodeJPEG(_ image: CGImage, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            data,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        let options = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(dest, image, options)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// Draws a 64x36 luma grid; row 0 is the top scanline (matches PIL).
    ///
    /// The 64x36 RGBA render plus an explicit ITU-R 601 luma pass reproduces
    /// PIL's `convert("L")` (same integer coefficients) and keeps the changed-tile
    /// counts within ~1 tile of `_visual_diff_ratio` in practice. Core Graphics'
    /// DeviceGray conversion alone drifts by ~10% on the same frames.
    private static func grayscaleGrid(_ jpeg: Data) -> [UInt8]? {
        guard let image = decodeJPEG(jpeg) else { return nil }
        let width = diffGridWidth
        let height = diffGridHeight
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let ok = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ) else { return false }
            ctx.interpolationQuality = .medium  // Image.Resampling.BILINEAR
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            return true
        }
        guard ok else { return nil }

        var luma = [UInt8](repeating: 0, count: width * height)
        for i in 0..<(width * height) {
            let r = Int(rgba[i * 4])
            let g = Int(rgba[i * 4 + 1])
            let b = Int(rgba[i * 4 + 2])
            // PIL ImagingConvertRGB2L: (R*19595 + G*38470 + B*7471 + 32768) >> 16
            luma[i] = UInt8(truncatingIfNeeded: (r * 19595 + g * 38470 + b * 7471 + 32768) >> 16)
        }
        return luma
    }

    private static func strokePolyline(
        _ ctx: CGContext,
        points: [CGPoint],
        color: (Int, Int, Int),
        width: CGFloat
    ) {
        guard points.count >= 2 else { return }
        ctx.setStrokeColor(rgb: color)
        ctx.setLineWidth(width)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.beginPath()
        ctx.move(to: points[0])
        for p in points.dropFirst() { ctx.addLine(to: p) }
        ctx.strokePath()
    }

    // MARK: - Small value helpers

    private static func isInkVerb(_ verb: String) -> Bool {
        let v = verb.lowercased()
        return v == "circle" || v == "ellipse" || v == "stroke"
    }

    /// `int(ca.get("segments", 36))` from the Python source.
    private static func segmentsArg(_ args: [String: Any]) -> Int {
        guard let value = numeric(args["segments"]) else { return 36 }
        return truncatingInt(value)
    }

    /// Python `float(value)` for JSON-ish values; `nil` where Python would raise.
    private static func numeric(_ value: Any?) -> Double? {
        switch value {
        case let d as Double: return d
        case let i as Int: return Double(i)
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s)
        default: return nil
        }
    }

    /// Python `int(value)`: truncation toward zero, never trapping.
    private static func truncatingInt(_ value: Double) -> Int {
        guard value.isFinite else { return 0 }
        return Int(min(max(value, -9.0e15), 9.0e15))
    }

    private static func pythonInt(_ value: Any?) -> Int? {
        guard let value = numeric(value) else { return nil }
        return truncatingInt(value)
    }
}

// MARK: - Color convenience

private extension CGContext {
    func setStrokeColor(rgb: (Int, Int, Int)) {
        setStrokeColor(
            red: CGFloat(rgb.0) / 255.0,
            green: CGFloat(rgb.1) / 255.0,
            blue: CGFloat(rgb.2) / 255.0,
            alpha: 1.0
        )
    }

    func setFillColor(rgb: (Int, Int, Int)) {
        setFillColor(
            red: CGFloat(rgb.0) / 255.0,
            green: CGFloat(rgb.1) / 255.0,
            blue: CGFloat(rgb.2) / 255.0,
            alpha: 1.0
        )
    }
}
