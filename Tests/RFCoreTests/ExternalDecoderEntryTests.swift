import CoreGraphics
import CoreImage
import Foundation
import RFCore
import XCTest

/// 守住「外部解碼器可以餵資料進 RFCore」這個入口。
///
/// `RenderPipeline.makeSceneMaster(decoded:parameters:)` 一直是公開的，但 `DecodedRaw`
/// 以前沒有公開的初始化器，所以 RFCore 以外的程式碼其實組不出解碼結果，等於只有
/// Apple 的 `CIRAWFilter` 能當來源。解碼後端驗證需要這個入口，這個測試檔不用
/// `@testable`，所以只要初始化器退回 internal，這裡就會編譯失敗。
final class ExternalDecoderEntryTests: XCTestCase {
    /// 做一張假的 scene-referred 線性影像，代表外部解碼器的輸出。
    private func makeDecoded(size: CGSize) throws -> DecodedRaw {
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
        let image = CIImage(color: CIColor(red: 0.18, green: 0.22, blue: 0.3))
            .cropped(to: CGRect(origin: .zero, size: size))
        var metadata = RawMetadata()
        metadata.cameraModel = "External Decoder"
        metadata.pixelWidth = Int(size.width)
        metadata.pixelHeight = Int(size.height)
        metadata.decoderVersion = "external-test"
        return DecodedRaw(
            url: URL(fileURLWithPath: "/dev/null/external.raw"),
            image: image,
            metadata: metadata,
            fullSize: size,
            colorSpace: colorSpace
        )
    }

    func testExternallyBuiltDecodedRawRendersThroughThePipeline() throws {
        let size = CGSize(width: 256, height: 160)
        let decoded = try makeDecoded(size: size)
        let pipeline = try RenderPipeline(gpu: try GPUContext())

        var parameters = EditParameters()
        parameters.target = RenderingTarget(dynamicRange: .sdr, gamut: .sRGB,
                                            transferFunction: .sRGB, intent: .webSDR)

        let master = try pipeline.makeSceneMaster(decoded: decoded, parameters: parameters)
        XCTAssertEqual(master.metadata.decoderVersion, "external-test")
        XCTAssertEqual(master.scale, 1)

        let rendered = try pipeline.render(sceneMaster: master, parameters: parameters,
                                           target: parameters.target)
        XCTAssertEqual(rendered.extent.integral.size, size)
    }
}
