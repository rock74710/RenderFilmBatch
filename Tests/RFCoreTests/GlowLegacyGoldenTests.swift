import XCTest
import CoreImage
@testable import RFCore

/// A-165 INV-1：只有舊 `glow` 欄位的 sidecar，渲染結果必須與改版前逐像素相同。
/// 期望值於改版前以現版 `applyGlow` 取得後固定下來。
final class GlowLegacyGoldenTests: XCTestCase {
    private var gpu: GPUContext!
    private var renderer: SpatialRenderer!

    override func setUpWithError() throws {
        gpu = try XCTUnwrap(GPUContext.shared, "此測試需要 Metal 裝置")
        renderer = try SpatialRenderer()
    }

    private func pattern(width: Int, height: Int) -> CIImage {
        var pixels = [Float](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let wave = 0.5 + 0.3 * sin(Double(x) * 0.21) * cos(Double(y) * 0.17)
                let spot = (x / 37 + y / 29) % 5 == 0 ? 0.45 : 0
                let ramp = Double(x) / Double(width) * 0.2
                pixels[i] = Float(min(wave + spot + ramp, 1.4))
                pixels[i + 1] = Float(min(wave * 0.9 + spot, 1.4))
                pixels[i + 2] = Float(min(wave * 0.7 + ramp, 1.4))
                pixels[i + 3] = 1
            }
        }
        let data = pixels.withUnsafeBytes { Data($0) }
        return CIImage(bitmapData: data, bytesPerRow: width * 4 * MemoryLayout<Float>.size,
                       size: CGSize(width: width, height: height), format: .RGBAf,
                       colorSpace: gpu.workingColorSpace)
    }

    private func pixels(_ image: CIImage, _ rect: CGRect) -> [Float] {
        var out = [Float](repeating: 0, count: Int(rect.width) * Int(rect.height) * 4)
        gpu.ciContext.render(image, toBitmap: &out, rowBytes: Int(rect.width) * 4 * MemoryLayout<Float>.size,
                             bounds: rect, format: .RGBAf, colorSpace: gpu.workingColorSpace)
        return out
    }

    func testLegacyGlowSidecarRendersLikeBefore() throws {
        let json = #"{"glow":{"amount":0.6,"radius":0.5,"threshold":0.6}}"#
        let p = try JSONDecoder().decode(SpatialFinishingParameters.self, from: Data(json.utf8))
        let rect = CGRect(x: 0, y: 0, width: 256, height: 192)
        let out = try renderer.apply(p, to: pattern(width: 256, height: 192))
        let values = pixels(out, rect)
        var total: Double = 0
        for v in values { total += Double(v) }
        XCTAssertEqual(total, 138351.911342, accuracy: 0.05, "全圖總和")

        // 改版前取得的黃金值（RGB），位置涵蓋亮斑旁與遠離亮斑處。
        let golden: [(x: Int, y: Int, rgb: [Double])] = [
            (10, 10, [1.105208, 1.039453, 0.405062]),
            (100, 50, [0.439546, 0.324417, 0.330414]),
            (200, 150, [1.009736, 0.799412, 0.401212]),
            (128, 96, [0.392400, 0.261208, 0.298174]),
            (64, 32, [0.714432, 0.597313, 0.515323]),
            (230, 20, [0.989213, 0.722424, 0.743198]),
        ]
        for point in golden {
            for c in 0..<3 {
                let v = Double(values[(point.y * 256 + point.x) * 4 + c])
                XCTAssertEqual(v, point.rgb[c], accuracy: 1e-4, "(\(point.x),\(point.y)) channel \(c)")
            }
        }
    }
}
