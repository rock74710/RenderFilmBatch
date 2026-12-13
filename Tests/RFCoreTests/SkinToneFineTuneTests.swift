import XCTest
import CoreImage
@testable import RFCore

final class SkinToneFineTuneTests: XCTestCase {
    private let space = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!
    private let working = RGBColorSpace.workingRec2020
    private let transform = SceneTransform(layerA: LayerATechnical(), colorEngine: ColorEngineParameters())
    private let whole = CGRect(x: 0, y: 0, width: 400, height: 400)

    private func context() -> CIContext {
        CIContext(options: [.workingColorSpace: space, .workingFormat: NSNumber(value: CIFormat.RGBAf.rawValue)])
    }

    private func solid(_ c: SIMD3<Double>, _ rect: CGRect) -> CIImage {
        CIImage(color: CIColor(red: c.x, green: c.y, blue: c.z, colorSpace: space)!).cropped(to: rect)
    }

    /// 依 OKLCH 造一個膚色（working 線性 RGB）。
    private func skin(hue: Double = 55, chroma: Double = 0.07, lightness: Double = 0.7) -> SIMD3<Double> {
        working.fromXYZ(OKLab.toXYZ(OKLab.fromLCH(SIMD3(lightness, chroma, hue))))
    }

    /// 和現有膚色測試相同：先過場景轉換，再換算成 OKLCH 量測。
    private func lch(_ rgb: SIMD3<Double>) -> SIMD3<Double> {
        OKLab.toLCH(OKLab.fromXYZ(working.toXYZ(transform.apply(rgb))))
    }

    private func render(_ image: CIImage, _ ctx: CIContext) -> [Float] {
        var out = [Float](repeating: 0, count: 400 * 400 * 4)
        out.withUnsafeMutableBytes {
            ctx.render(image, toBitmap: $0.baseAddress!, rowBytes: 400 * 16,
                       bounds: whole, format: .RGBAf, colorSpace: space)
        }
        return out
    }

    private func pixel(_ px: [Float], _ x: Int, _ y: Int) -> SIMD3<Double> {
        let i = (y * 400 + x) * 4
        return SIMD3(Double(px[i]), Double(px[i + 1]), Double(px[i + 2]))
    }

    private func settings(hue: Double = 0, chroma: Double = 0, lightness: Double = 0, warmth: Double = 0,
                          range: Double = 0.5, amount: Double = 1) -> SkinToneFineTune {
        var s = SkinToneFineTune()
        s.enabled = true
        s.hue = hue
        s.chroma = chroma
        s.lightness = lightness
        s.warmth = warmth
        s.range = range
        s.amount = amount
        return s
    }

    /// 整張都是臉（遮罩全白）的情況。
    private func wholeFace() -> [(mask: CIImage, bounds: CGRect)] {
        [(solid(SIMD3(1, 1, 1), whole), whole)]
    }

    // MARK: - 零改變與無臉

    func testDisabledOrNeutralFineTuneLeavesPixelsUntouched() {
        let ctx = context()
        let image = solid(skin(), whole)
        let before = render(image, ctx)

        var off = settings(hue: 10, chroma: 0.5, lightness: 0.3, warmth: 1)
        off.enabled = false
        XCTAssertEqual(render(PortraitRetouch.applyFineTune(image, faces: wholeFace(), settings: off,
                                                            transform: transform, context: ctx), ctx), before,
                       "停用時逐像素相同")
        XCTAssertEqual(render(PortraitRetouch.applyFineTune(image, faces: wholeFace(), settings: settings(),
                                                            transform: transform, context: ctx), ctx), before,
                       "四項調整全為 0 時逐像素相同")
        XCTAssertEqual(render(PortraitRetouch.applyFineTune(image, faces: wholeFace(),
                                                            settings: settings(hue: 10, amount: 0),
                                                            transform: transform, context: ctx), ctx), before,
                       "總強度為 0 時逐像素相同")
        XCTAssertFalse(SkinToneFineTune().isActive)
        XCTAssertFalse(settings(hue: 10, amount: 0).isActive)
    }

    func testFineTuneWithoutAFaceDoesNothing() {
        let ctx = context()
        let image = solid(skin(), whole)
        let out = PortraitRetouch.applyFineTune(image, faces: [], settings: settings(hue: 10, warmth: 1),
                                                transform: transform, context: ctx)
        XCTAssertEqual(render(out, ctx), render(image, ctx), "沒有臉時不改像素，也不失敗")
    }

    // MARK: - 各項調整的方向（OKLCH 量測）

    func testEachAdjustmentMovesSkinTheRightWay() {
        let ctx = context()
        let base = skin()
        let image = solid(base, whole)
        let start = lch(base)
        func measured(_ s: SkinToneFineTune) -> SIMD3<Double> {
            lch(pixel(render(PortraitRetouch.applyFineTune(image, faces: wholeFace(), settings: s,
                                                           transform: transform, context: ctx), ctx), 200, 200))
        }

        let hueUp = measured(settings(hue: 10))
        XCTAssertEqual(hueUp.z - start.z, 10, accuracy: 2, "正的色相偏移往黃色方向")
        XCTAssertEqual(hueUp.x, start.x, accuracy: 0.01, "色相不動明度")
        XCTAssertLessThan(measured(settings(hue: -10)).z, start.z, "負的色相偏移往紅色方向")

        let chromaUp = measured(settings(chroma: 0.5))
        XCTAssertGreaterThan(chromaUp.y, start.y * 1.3, "正的彩度偏移加深")
        XCTAssertEqual(chromaUp.z, start.z, accuracy: 2, "彩度不改色相")
        XCTAssertLessThan(measured(settings(chroma: -0.5)).y, start.y * 0.7, "負的彩度偏移變淡")

        XCTAssertGreaterThan(measured(settings(lightness: 0.3)).x, start.x + 0.02, "正的明度偏移變亮")
        XCTAssertLessThan(measured(settings(lightness: -0.3)).x, start.x - 0.02, "負的明度偏移變暗")

        let warmer = measured(settings(warmth: 1))
        XCTAssertEqual(warmer.x, start.x, accuracy: 0.01, "冷暖不動明度")
        XCTAssertGreaterThan(warmer.z, start.z, "暖的方向往黃色移動")
        let cooler = measured(settings(warmth: -1))
        XCTAssertEqual(cooler.x, start.x, accuracy: 0.01, "冷暖不動明度")
        XCTAssertLessThan(cooler.z, start.z, "冷的方向往紅色移動")
    }

    // MARK: - 上限與夾值

    func testAdjustmentsStopAtTheirLimits() {
        let ctx = context()
        var over = settings(hue: 40, chroma: 5, lightness: 2, warmth: -3, range: 9, amount: 4)
        over.enabled = true
        let clamped = over.clamped
        XCTAssertEqual(clamped.hue, 15, accuracy: 1e-12)
        XCTAssertEqual(clamped.chroma, 1, accuracy: 1e-12)
        XCTAssertEqual(clamped.lightness, 0.5, accuracy: 1e-12)
        XCTAssertEqual(clamped.warmth, -1, accuracy: 1e-12)
        XCTAssertEqual(clamped.range, 1, accuracy: 1e-12)
        XCTAssertEqual(clamped.amount, 1, accuracy: 1e-12)

        let image = solid(skin(), whole)
        let limit = settings(hue: 15, chroma: 1, lightness: 0.5, warmth: -1, range: 1, amount: 1)
        XCTAssertEqual(
            render(PortraitRetouch.applyFineTune(image, faces: wholeFace(), settings: over, transform: transform, context: ctx), ctx),
            render(PortraitRetouch.applyFineTune(image, faces: wholeFace(), settings: limit, transform: transform, context: ctx), ctx),
            "超出上限的值與夾到上限的值輸出相同")
    }

    // MARK: - 範圍與遮罩

    /// 臉在 x 100–200；x 200–220 是臉旁的頸部或手臂；x 300 以後在範圍外；x 0–100 是藍色背景。
    func testRangeWidensTheGateButNeverReachesOutsideIt() {
        let ctx = context()
        let face = CGRect(x: 100, y: 0, width: 100, height: 400)
        let mask = solid(SIMD3(1, 1, 1), face).composited(over: solid(.zero, whole))
        let blue = SIMD3(0.0, 0.1, 0.8)
        let image = solid(skin(), CGRect(x: 100, y: 0, width: 300, height: 400)).composited(over: solid(blue, whole))
        let before = render(image, ctx)
        let start = lch(skin()).z

        func hueAt(_ px: [Float], _ x: Int) -> Double { lch(pixel(px, x, 200)).z }
        func fine(_ range: Double) -> [Float] {
            render(PortraitRetouch.applyFineTune(image, faces: [(mask, face)], settings: settings(hue: 10, range: range),
                                                 transform: transform, context: ctx), ctx)
        }

        for range in [0.0, 0.5, 1.0] {
            let out = fine(range)
            XCTAssertEqual(hueAt(out, 150), start + 10, accuracy: 2, "臉上在任何範圍都修正（範圍 \(range)）")
            XCTAssertEqual(hueAt(out, 350), hueAt(before, 350), accuracy: 0.01, "範圍外不動（範圍 \(range)）")
            XCTAssertEqual(pixel(out, 50, 200).x, pixel(before, 50, 200).x, accuracy: 1e-4, "藍色背景不是膚色，不動（範圍 \(range)）")
        }
        XCTAssertEqual(hueAt(fine(0), 210), hueAt(before, 210), accuracy: 0.01, "範圍 0 只有臉")
        XCTAssertGreaterThan(hueAt(fine(1), 210) - hueAt(before, 210), 5, "範圍 1 時頸部與手臂也被包含")
    }

    /// 臉框內的五官是遮罩上的洞。顏色接近膚色時，範圍擴張也不能改它們，只往臉框外延伸。
    func testRangeNeverChangesFeaturesInsideTheFaceBox() {
        let ctx = context()
        let face = CGRect(x: 100, y: 0, width: 100, height: 400)
        let lip = CGRect(x: 130, y: 0, width: 20, height: 400)
        let mask = solid(.zero, lip).composited(over: solid(SIMD3(1, 1, 1), face))
            .composited(over: solid(.zero, whole))
        let blue = SIMD3(0.0, 0.1, 0.8)
        let lipColour = working.fromXYZ(OKLab.toXYZ(OKLab.fromLCH(SIMD3(0.65, 0.12, 30))))
        let base = solid(skin(), CGRect(x: 100, y: 0, width: 300, height: 400)).composited(over: solid(blue, whole))
        let image = solid(lipColour, lip).composited(over: base)
        let before = render(image, ctx)

        for range in [0.0, 0.5, 1.0] {
            let out = render(PortraitRetouch.applyFineTune(image, faces: [(mask, face)],
                                                           settings: settings(hue: 10, chroma: 0.3, range: range),
                                                           transform: transform, context: ctx), ctx)
            let changed = pixel(out, 140, 200), original = pixel(before, 140, 200)
            XCTAssertEqual(changed.x, original.x, accuracy: 1e-4, "嘴唇不動（範圍 \(range)）")
            XCTAssertEqual(changed.y, original.y, accuracy: 1e-4, "嘴唇不動（範圍 \(range)）")
            XCTAssertEqual(changed.z, original.z, accuracy: 1e-4, "嘴唇不動（範圍 \(range)）")
        }
        // 臉框外的手臂（x 205–220）在範圍 1 時會被包含。
        let wide = render(PortraitRetouch.applyFineTune(image, faces: [(mask, face)],
                                                        settings: settings(hue: 10, range: 1),
                                                        transform: transform, context: ctx), ctx)
        XCTAssertGreaterThan(lch(pixel(wide, 210, 200)).z - lch(pixel(before, 210, 200)).z, 5, "臉框外的手臂被包含")
    }

    // MARK: - 預設

    func testFivePresetsHoldTheirDocumentedValues() {
        XCTAssertEqual(SkinTonePreset.allCases.count, 5)
        func adjustment(_ preset: SkinTonePreset) -> [Double] {
            let s = SkinToneFineTune().applying(preset)
            return [s.hue, s.chroma, s.lightness, s.warmth]
        }
        XCTAssertEqual(adjustment(.natural), [0, 0, 0, 0], "自然：全部 0")
        XCTAssertEqual(adjustment(.warm), [0, 0.1, 0, 0.3], "暖膚：warmth +0.3、chroma +0.1")
        XCTAssertEqual(adjustment(.fair), [0, -0.15, 0.15, 0], "白皙：lightness +0.15、chroma −0.15")
        XCTAssertEqual(adjustment(.clearJapanese), [3, -0.1, 0.2, 0], "日系通透：lightness +0.2、hue +3、chroma −0.1")
        XCTAssertEqual(adjustment(.studioHealthy), [-2, 0.2, 0, 0], "棚拍健康：chroma +0.2、hue −2")

        var base = settings(range: 0.8, amount: 0.6)
        base.enabled = true
        let applied = base.applying(.warm)
        XCTAssertTrue(applied.enabled, "套用預設不改開關")
        XCTAssertEqual(applied.range, 0.8, accuracy: 1e-12, "套用預設不改範圍")
        XCTAssertEqual(applied.amount, 0.6, accuracy: 1e-12, "套用預設不改總強度")
    }

    // MARK: - 舊檔與夾值

    func testSidecarWithoutFineTuneDecodesDisabledAndRoundTrips() throws {
        let encoded = try JSONEncoder().encode(EditParameters())
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var portrait = try XCTUnwrap(legacy["portraitRetouch"] as? [String: Any])
        portrait.removeValue(forKey: "skinToneFineTune")
        legacy["portraitRetouch"] = portrait
        let decoded = try JSONDecoder().decode(EditParameters.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertFalse(decoded.portraitRetouch.skinToneFineTune.enabled)
        XCTAssertEqual(decoded.portraitRetouch.skinToneFineTune, SkinToneFineTune())

        var edited = EditParameters()
        edited.portraitRetouch.skinToneFineTune = settings(hue: 7, warmth: -0.4)
        let roundTrip = try JSONDecoder().decode(EditParameters.self, from: JSONEncoder().encode(edited))
        XCTAssertEqual(roundTrip.portraitRetouch.skinToneFineTune, edited.portraitRetouch.skinToneFineTune)
    }

    func testEffectiveClampsFineTuneOnlyWhenPortraitIsEnabled() {
        var configured = EditParameters()
        configured.portraitRetouch.enabled = true
        configured.portraitRetouch.skinToneFineTune = settings(hue: 40, chroma: -5, lightness: 2, warmth: 9, range: -1, amount: 3)
        let fine = configured.effective.portraitRetouch.skinToneFineTune
        XCTAssertEqual(fine.hue, 15, accuracy: 1e-12)
        XCTAssertEqual(fine.chroma, -1, accuracy: 1e-12)
        XCTAssertEqual(fine.lightness, 0.5, accuracy: 1e-12)
        XCTAssertEqual(fine.warmth, 1, accuracy: 1e-12)
        XCTAssertEqual(fine.range, 0, accuracy: 1e-12)
        XCTAssertEqual(fine.amount, 1, accuracy: 1e-12)

        configured.portraitRetouch.enabled = false
        XCTAssertEqual(configured.effective.portraitRetouch.skinToneFineTune, SkinToneFineTune(),
                       "整個人像區塊停用時微調回到預設")
    }
}
