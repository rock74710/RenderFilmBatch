import XCTest
import CoreImage
@testable import RFCore

/// A-165 M1：光效層的參數模型、舊檔遷移、中性與上限、五種風格的渲染方向、預設。
final class GlowLayerTests: XCTestCase {
    private var gpu: GPUContext!
    private var renderer: SpatialRenderer!

    override func setUpWithError() throws {
        gpu = try XCTUnwrap(GPUContext.shared, "此測試需要 Metal 裝置")
        renderer = try SpatialRenderer()
    }

    /// 生成測試影像。`value(x, y)` 回傳 0…1 的灰階值（三通道相同）。
    private func image(size: Int = 128, _ value: (Int, Int) -> Double) -> CIImage {
        var pixels = [Float](repeating: 0, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let i = (y * size + x) * 4
                let v = Float(value(x, y))
                pixels[i] = v; pixels[i + 1] = v; pixels[i + 2] = v; pixels[i + 3] = 1
            }
        }
        let data = pixels.withUnsafeBytes { Data($0) }
        return CIImage(bitmapData: data, bytesPerRow: size * 4 * MemoryLayout<Float>.size,
                       size: CGSize(width: size, height: size), format: .RGBAf,
                       colorSpace: gpu.workingColorSpace)
    }

    /// 背景 0，畫面中心一個半徑 8 的亮斑（值 1）。
    private func spot() -> CIImage {
        image(size: 256) { x, y in
            let dx = Double(x - 128), dy = Double(y - 128)
            return sqrt(dx * dx + dy * dy) <= 8 ? 1.0 : 0.0
        }
    }

    /// 讀出單一像素的 RGB（工作色彩空間）。
    private func rgb(_ image: CIImage, _ x: Int, _ y: Int) -> [Double] {
        var out = [Float](repeating: 0, count: 4)
        gpu.ciContext.render(image, toBitmap: &out, rowBytes: 4 * MemoryLayout<Float>.size,
                             bounds: CGRect(x: x, y: y, width: 1, height: 1),
                             format: .RGBAf, colorSpace: gpu.workingColorSpace)
        return [Double(out[0]), Double(out[1]), Double(out[2])]
    }

    private func layer(_ style: GlowLayer.Style, amount: Double = 1) -> GlowLayer {
        var l = GlowLayer()
        l.style = style
        l.amount = amount
        return l
    }

    private func parameters(_ layers: [GlowLayer]) -> SpatialFinishingParameters {
        var p = SpatialFinishingParameters()
        p.glowLayers = layers
        return p
    }

    private func legacyGlowJSON(_ p: SpatialFinishingParameters) throws -> [String: Any] {
        let data = try JSONEncoder().encode(p)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try XCTUnwrap(root["glow"] as? [String: Any])
    }

    // MARK: - 參數與舊檔

    func testLegacyGlowMigratesToOneBloomLayer() throws {
        let json = #"{"glow":{"amount":0.6,"radius":0.5,"threshold":0.6}}"#
        let p = try JSONDecoder().decode(SpatialFinishingParameters.self, from: Data(json.utf8))
        XCTAssertEqual(p.glowLayers.count, 1)
        let l = try XCTUnwrap(p.glowLayers.first)
        XCTAssertEqual(l.style, .bloom)
        XCTAssertTrue(l.enabled)
        XCTAssertEqual(l.amount, 0.6, accuracy: 1e-12)
        XCTAssertEqual(l.radius, 0.5, accuracy: 1e-12)
        XCTAssertEqual(l.threshold, 0.6, accuracy: 1e-12)
    }

    func testNeutralLegacyGlowMigratesToNoLayers() throws {
        let json = #"{"glow":{"amount":0,"radius":0.5,"threshold":0.6}}"#
        let p = try JSONDecoder().decode(SpatialFinishingParameters.self, from: Data(json.utf8))
        XCTAssertTrue(p.glowLayers.isEmpty)
        XCTAssertTrue(p.isNeutral)
    }

    func testNonEmptyGlowLayersWinOverLegacyGlow() throws {
        let json = #"{"glowLayers":[{"style":"halation","amount":0.3}],"glow":{"amount":0.9,"radius":0.4,"threshold":0.75}}"#
        let p = try JSONDecoder().decode(SpatialFinishingParameters.self, from: Data(json.utf8))
        XCTAssertEqual(p.glowLayers.map(\.style), [.halation])
        XCTAssertEqual(p.glowLayers.first?.amount ?? -1, 0.3, accuracy: 1e-12)
    }

    func testEmptyGlowLayersStillMigrateLegacyGlow() throws {
        let json = #"{"glowLayers":[],"glow":{"amount":0.4,"radius":0.4,"threshold":0.75}}"#
        let p = try JSONDecoder().decode(SpatialFinishingParameters.self, from: Data(json.utf8))
        XCTAssertEqual(p.glowLayers.map(\.style), [.bloom])
        XCTAssertEqual(p.glowLayers.first?.amount ?? -1, 0.4, accuracy: 1e-12)
    }

    func testGlowLayerDecodesMissingFieldsWithDefaults() throws {
        let l = try JSONDecoder().decode(GlowLayer.self, from: Data(#"{"style":"motion"}"#.utf8))
        XCTAssertEqual(l.style, .motion)
        XCTAssertTrue(l.enabled)
        XCTAssertEqual(l.amount, 0)
        XCTAssertEqual(l.radius, 0.4, accuracy: 1e-12)
        XCTAssertEqual(l.threshold, 0.75, accuracy: 1e-12)
        XCTAssertEqual(l.length, 0.3, accuracy: 1e-12)
        XCTAssertEqual(l.streakCount, 2)
        XCTAssertTrue(l.isNeutral)
    }

    func testEncodeWritesLayersAndFirstActiveBloomAsLegacyGlow() throws {
        let halation = layer(.halation, amount: 0.5)
        var bloom = layer(.bloom, amount: 0.4)
        bloom.radius = 0.3
        bloom.threshold = 0.6
        let p = parameters([halation, bloom])
        let glow = try legacyGlowJSON(p)
        XCTAssertEqual(glow["amount"] as? Double, 0.4)
        XCTAssertEqual(glow["radius"] as? Double, 0.3)
        XCTAssertEqual(glow["threshold"] as? Double, 0.6)
        let back = try JSONDecoder().decode(SpatialFinishingParameters.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(back.glowLayers, p.glowLayers)
    }

    func testLegacyGlowIsNeutralWithoutActiveBloomLayer() throws {
        var disabled = layer(.bloom, amount: 0.7)
        disabled.enabled = false
        XCTAssertEqual(try legacyGlowJSON(parameters([layer(.halation, amount: 0.5)]))["amount"] as? Double, 0)
        XCTAssertEqual(try legacyGlowJSON(parameters([disabled]))["amount"] as? Double, 0)
    }

    /// 舊的 `glow` 寫入介面必須還在：外部呼叫端（RFCore 是 library product）可能直接設定它。
    /// 寫入會更新第一層有效的 bloom，沒有就新增一層。
    func testLegacyGlowRemainsWritable() {
        var p = SpatialFinishingParameters()
        p.glow.amount = 0.5
        p.glow.radius = 0.25
        p.glow.threshold = 0.6
        XCTAssertEqual(p.glowLayers.count, 1)
        XCTAssertEqual(p.glowLayers.first?.style, .bloom)
        XCTAssertEqual(p.glow.amount, 0.5)
        XCTAssertEqual(p.effectiveGlowLayers.count, 1)

        // 已經有其他風格時，只動 bloom 那一層，不影響別層。
        var q = parameters([layer(.halation, amount: 0.8), layer(.bloom, amount: 0.3)])
        q.glow.amount = 0.9
        XCTAssertEqual(q.glowLayers.count, 2)
        XCTAssertEqual(q.glowLayers[0].amount, 0.8)
        XCTAssertEqual(q.glowLayers[1].amount, 0.9)

        // 寫入中性值且原本沒有 bloom 層時，不要無謂地加一層。
        var r = SpatialFinishingParameters()
        r.glow = GlowParameters()
        XCTAssertTrue(r.glowLayers.isEmpty)
    }

    /// 四層都滿且沒有 bloom 時，舊介面寫入要取代最後一層，不能產生渲染不到的第五層
    /// （否則新版渲染與投影回舊格式的結果會不一致）。
    func testLegacyGlowWriteAtLayerLimitReplacesLastLayer() {
        var p = parameters([layer(.halation, amount: 0.5), layer(.diffusion, amount: 0.5),
                            layer(.motion, amount: 0.5), layer(.streak, amount: 0.5)])
        p.glow.amount = 0.6
        XCTAssertEqual(p.glowLayers.count, SpatialFinishingParameters.glowLayerLimit)
        XCTAssertEqual(p.effectiveGlowLayers.count, SpatialFinishingParameters.glowLayerLimit)
        XCTAssertEqual(p.glowLayers.last?.style, .bloom)
        XCTAssertEqual(p.glowLayers.last?.amount, 0.6)
        // 投影回舊格式讀到的，就是實際會渲染的那一層。
        XCTAssertEqual(p.glow.amount, 0.6)
        XCTAssertTrue(p.effectiveGlowLayers.contains { $0.style == .bloom && $0.amount == 0.6 })
    }

    /// 手改過的 sidecar 可能有超過四個有效層。舊介面寫入時必須落在實際會渲染的前四層內，
    /// 否則新版渲染不到、舊版卻會渲染投影出來的那層。
    func testLegacyGlowWriteAboveLayerLimitStaysInRenderedPrefix() {
        var p = parameters([layer(.halation, amount: 0.5), layer(.diffusion, amount: 0.5),
                            layer(.motion, amount: 0.5), layer(.streak, amount: 0.5),
                            layer(.halation, amount: 0.5)])
        p.glow.amount = 0.7
        XCTAssertEqual(p.glowLayers.count, 5)
        XCTAssertEqual(p.glowLayers[3].style, .bloom)
        XCTAssertTrue(p.effectiveGlowLayers.contains { $0.style == .bloom && $0.amount == 0.7 })
        XCTAssertEqual(p.glow.amount, 0.7)
    }

    func testNeutralityFollowsGlowLayers() {
        XCTAssertTrue(SpatialFinishingParameters().isNeutral)
        XCTAssertTrue(parameters([layer(.bloom, amount: 0)]).isNeutral)
        var disabled = layer(.halation, amount: 0.8)
        disabled.enabled = false
        XCTAssertTrue(parameters([disabled]).isNeutral)
        XCTAssertFalse(parameters([layer(.streak, amount: 0.2)]).isNeutral)
    }

    func testOnlyFourActiveLayersAreEffective() {
        XCTAssertEqual(SpatialFinishingParameters.glowLayerLimit, 4)
        let layers = [layer(.bloom, amount: 0), layer(.halation), layer(.motion), layer(.streak),
                      layer(.diffusion), layer(.bloom)]
        XCTAssertEqual(parameters(layers).effectiveGlowLayers.map(\.style),
                       [.halation, .motion, .streak, .diffusion],
                       "中性層不計入上限，超過四層的有效層不渲染")
    }

    // MARK: - 中性零成本（INV-2）

    func testNeutralGlowLayersReturnSameImage() throws {
        let source = image { _, _ in 0.5 }
        for style in GlowLayer.Style.allCases {
            var off = layer(style, amount: 0)
            off.radius = 1; off.threshold = 0; off.tintAmount = 1; off.angle = 30
            off.length = 1; off.streakCount = 8; off.liftBlacks = 1
            let p = parameters([off])
            let out = try renderer.apply(p, to: source)
            XCTAssertTrue(out === source, "\(style) 強度為 0 時不應掛任何 filter")
            XCTAssertEqual(renderer.sampleMargin(p, extent: source.extent), 0)

            var disabled = off
            disabled.amount = 1
            disabled.enabled = false
            let outDisabled = try renderer.apply(parameters([disabled]), to: source)
            XCTAssertTrue(outDisabled === source, "\(style) 停用時不應掛任何 filter")
        }
    }

    // MARK: - 五種風格的渲染方向

    func testHalationRedSpreadsWiderThanBlue() throws {
        let source = spot()
        var l = layer(.halation)
        l.radius = 0.5
        l.threshold = 0
        l.tintAmount = 0
        let out = try renderer.apply(parameters([l]), to: source)
        // 亮斑外 28 px：紅通道半徑最寬，藍通道幾乎擴散不到。
        let base = rgb(source, 156, 128), glow = rgb(out, 156, 128)
        let red = glow[0] - base[0], blue = glow[2] - base[2]
        XCTAssertGreaterThan(red, 0.01, "亮斑外應有紅色光暈")
        XCTAssertGreaterThan(red, blue * 3, "紅通道擴散應比藍通道寬")
    }

    func testHalationTintColorsTheGlow() throws {
        let source = spot()
        var l = layer(.halation)
        l.radius = 0.5
        l.threshold = 0
        l.tintHue = 210
        l.tintAmount = 1
        let out = try renderer.apply(parameters([l]), to: source)
        // 亮斑外 12 px：藍通道的光暈在這裡量得到。
        let base = rgb(source, 140, 128), glow = rgb(out, 140, 128)
        XCTAssertEqual(glow[0] - base[0], 0, accuracy: 1e-3, "藍色調不應加亮紅通道")
        XCTAssertGreaterThan(glow[2] - base[2], 0.001, "藍色調應加亮藍通道")
    }

    func testDiffusionIgnoresThresholdAndSpreads() throws {
        let source = spot()
        var bloom = layer(.bloom)
        bloom.radius = 1.0
        bloom.threshold = 1.0
        var diffusion = layer(.diffusion)
        diffusion.radius = 1.0
        diffusion.threshold = 1.0
        let bloomOut = try renderer.apply(parameters([bloom]), to: source)
        let diffusionOut = try renderer.apply(parameters([diffusion]), to: source)
        let base = rgb(source, 156, 128)
        XCTAssertEqual(rgb(bloomOut, 156, 128)[0] - base[0], 0, accuracy: 1e-4, "門檻擋住所有高光時，bloom 不擴散")
        XCTAssertGreaterThan(rgb(diffusionOut, 156, 128)[0] - base[0], 0.01, "diffusion 不用門檻，仍會擴散")
    }

    func testDiffusionLiftsBlacks() throws {
        let black = image { _, _ in 0 }
        var lifted = layer(.diffusion)
        lifted.liftBlacks = 1
        let liftedOut = try renderer.apply(parameters([lifted]), to: black)
        XCTAssertGreaterThan(rgb(liftedOut, 10, 10)[0], 0.01, "黑位抬升後，純黑應變亮")

        var none = layer(.diffusion)
        none.liftBlacks = 0
        let noneOut = try renderer.apply(parameters([none]), to: black)
        XCTAssertEqual(rgb(noneOut, 10, 10)[0], 0, accuracy: 1e-4, "黑位抬升為 0 時，純黑不變")
    }

    func testMotionStretchesOnlyAlongItsAngle() throws {
        let source = spot()
        var horizontal = layer(.motion)
        horizontal.threshold = 0
        horizontal.length = 1
        horizontal.angle = 0
        let outH = try renderer.apply(parameters([horizontal]), to: source)
        // 水平方向：亮斑右側 12 px 有光；垂直方向同距離沒有光。
        XCTAssertGreaterThan(rgb(outH, 140, 128)[0], 0.05, "角度 0 應往水平拖曳")
        XCTAssertEqual(rgb(outH, 128, 140)[0], 0, accuracy: 1e-3, "角度 0 不應往垂直拖曳")

        var vertical = horizontal
        vertical.angle = 90
        let outV = try renderer.apply(parameters([vertical]), to: source)
        XCTAssertGreaterThan(rgb(outV, 128, 140)[0], 0.05, "角度 90 應往垂直拖曳")
        XCTAssertEqual(rgb(outV, 140, 128)[0], 0, accuracy: 1e-3, "角度 90 不應往水平拖曳")
    }

    func testStreakCountSetsSymmetricDirections() throws {
        let source = spot()
        var two = layer(.streak)
        two.threshold = 0
        two.length = 1
        two.angle = 0
        two.streakCount = 2
        let outTwo = try renderer.apply(parameters([two]), to: source)
        XCTAssertGreaterThan(rgb(outTwo, 140, 128)[0], 0.02, "兩道應有水平線")
        XCTAssertGreaterThan(rgb(outTwo, 128, 140)[0], 0.02, "兩道應有垂直線")
        XCTAssertEqual(rgb(outTwo, 137, 137)[0], 0, accuracy: 1e-3, "兩道時對角線沒有光")

        var four = two
        four.streakCount = 4
        let outFour = try renderer.apply(parameters([four]), to: source)
        XCTAssertGreaterThan(rgb(outFour, 137, 137)[0], 0.01, "四道時對角線（45°）應有光")
    }

    func testStreakCountIsClampedToTwoToEight() throws {
        let source = spot()
        var low = layer(.streak)
        low.threshold = 0
        low.length = 1
        low.streakCount = 1
        var two = low
        two.streakCount = 2
        var high = low
        high.streakCount = 20
        var eight = low
        eight.streakCount = 8
        let outLow = try renderer.apply(parameters([low]), to: source)
        let outTwo = try renderer.apply(parameters([two]), to: source)
        let outHigh = try renderer.apply(parameters([high]), to: source)
        let outEight = try renderer.apply(parameters([eight]), to: source)
        XCTAssertGreaterThan(rgb(outTwo, 140, 128)[0], 0.02, "道數 2 應有光，比較才有意義")
        XCTAssertEqual(rgb(outLow, 140, 128)[0], rgb(outTwo, 140, 128)[0], accuracy: 1e-6, "道數低於 2 時以 2 計")
        XCTAssertEqual(rgb(outHigh, 140, 128)[0], rgb(outEight, 140, 128)[0], accuracy: 1e-6, "道數高於 8 時以 8 計")
    }

    func testStreakUsesOneTintForAllDirections() throws {
        let source = spot()
        var l = layer(.streak)
        l.threshold = 0
        l.length = 1
        l.streakCount = 2
        l.tintHue = 210
        l.tintAmount = 1
        let out = try renderer.apply(parameters([l]), to: source)
        for point in [(140, 128), (128, 140)] {
            let glow = rgb(out, point.0, point.1)
            XCTAssertEqual(glow[0], 0, accuracy: 1e-3, "藍色調的光條不應有紅色 \(point)")
            XCTAssertGreaterThan(glow[2], 0.005, "藍色調的光條應有藍色 \(point)")
        }
    }

    // MARK: - 局部渲染邊界（INV-3、INV-4）

    func testMarginSumsLayersAndUsesLengthForDirectionalStyles() {
        let extent = CGRect(x: 0, y: 0, width: 256, height: 256)
        var shortLength = layer(.motion)
        shortLength.radius = 1.0
        shortLength.length = 0.1
        var longLength = layer(.motion)
        longLength.radius = 0
        longLength.length = 1.0
        let marginShort = renderer.sampleMargin(parameters([shortLength]), extent: extent)
        let marginLong = renderer.sampleMargin(parameters([longLength]), extent: extent)
        XCTAssertGreaterThan(marginLong, marginShort * 3, "方向性光效的邊界看 length，不看 radius")

        let bloom = layer(.bloom)
        let marginBloom = renderer.sampleMargin(parameters([bloom]), extent: extent)
        let marginBoth = renderer.sampleMargin(parameters([bloom, longLength]), extent: extent)
        XCTAssertEqual(marginBoth, marginBloom + marginLong - 2, accuracy: 1, "多層的邊界逐層加總")
    }

    func testMotionMarginScalesWithShortSide() {
        var l = layer(.motion)
        l.length = 0.5
        let small = renderer.sampleMargin(parameters([l]), extent: CGRect(x: 0, y: 0, width: 600, height: 400))
        let large = renderer.sampleMargin(parameters([l]), extent: CGRect(x: 0, y: 0, width: 6000, height: 4000))
        XCTAssertGreaterThan(large, small * 5, "長度依短邊換算（INV-4）")
    }

    // MARK: - 預設（T-4）

    func testSixPresetsLoadWithAtMostFourLayers() {
        let presets = GlowPreset.all
        XCTAssertEqual(presets.map(\.name), ["柔和人像", "電影感", "底片翻拍", "夢境柔焦", "變形鏡頭", "光跡"])
        for preset in presets {
            XCTAssertFalse(preset.layers.isEmpty, preset.name)
            XCTAssertLessThanOrEqual(preset.layers.count, SpatialFinishingParameters.glowLayerLimit, preset.name)
            XCTAssertTrue(preset.layers.allSatisfy { !$0.isNeutral }, "\(preset.name) 每一層都應有作用")
        }
        XCTAssertEqual(presets[0].layers.map(\.style), [.bloom, .diffusion])
        XCTAssertEqual(presets[1].layers.map(\.style), [.halation])
        XCTAssertEqual(presets[2].layers.map(\.style), [.halation])
        XCTAssertEqual(presets[3].layers.map(\.style), [.diffusion])
        XCTAssertEqual(presets[3].layers.first?.liftBlacks ?? -1, 0.3, accuracy: 1e-12)
        XCTAssertEqual(presets[4].layers.map(\.style), [.streak])
        XCTAssertEqual(presets[4].layers.first?.streakCount, 2)
        XCTAssertEqual(presets[4].layers.first?.angle ?? -1, 0, accuracy: 1e-12)
        XCTAssertEqual(presets[5].layers.map(\.style), [.motion])
        XCTAssertEqual(presets[5].layers.first?.length ?? -1, 0.6, accuracy: 1e-12)
    }
}
