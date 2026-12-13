import XCTest
@testable import RFCore

final class BatchProcessingSelectionTests: XCTestCase {
    private func photo(_ name: String) -> URL {
        URL(fileURLWithPath: "/photos/\(name)")
    }

    func testNothingExcludedProcessesEveryPhotoInOrder() {
        let all = ["A.ARW", "B.ARW", "C.ARW"].map(photo)
        XCTAssertEqual(BatchProcessingSelection.filesToProcess(all: all, excluded: []), all)
    }

    func testExcludingTwoPhotosKeepsTheRestInOrder() {
        let all = ["A.ARW", "B.ARW", "C.ARW", "D.ARW"].map(photo)
        let result = BatchProcessingSelection.filesToProcess(all: all, excluded: [photo("B.ARW"), photo("D.ARW")])
        XCTAssertEqual(result, [photo("A.ARW"), photo("C.ARW")])
    }

    func testOnlyOnePhotoLeftWhenEveryOtherPhotoIsExcluded() {
        let all = ["A.ARW", "B.ARW", "C.ARW"].map(photo)
        let result = BatchProcessingSelection.filesToProcess(all: all, excluded: [photo("A.ARW"), photo("C.ARW")])
        XCTAssertEqual(result, [photo("B.ARW")])
    }

    func testExcludedFileThatIsNoLongerInTheListIsIgnored() {
        let all = ["A.ARW", "B.ARW"].map(photo)
        let result = BatchProcessingSelection.filesToProcess(all: all, excluded: [photo("Removed.ARW"), photo("B.ARW")])
        XCTAssertEqual(result, [photo("A.ARW")])
    }

    func testEmptyListGivesEmptyResultWithOrWithoutExclusions() {
        XCTAssertEqual(BatchProcessingSelection.filesToProcess(all: [], excluded: []), [])
        XCTAssertEqual(BatchProcessingSelection.filesToProcess(all: [], excluded: [photo("A.ARW")]), [])
    }

    /// `start()` 必須用整個輸入資料夾做平滑：只對要處理的照片算，中間照片被排除後 EV 會變。
    func testSmoothingOverWholeFolderDiffersFromSmoothingOnlyKeptPhotos() {
        // A、B、C 同組：B 與 A 相差 30 秒、與 C 相差 50 秒（60 秒內才同組）；A 與 C 相差 80 秒。
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        func shot(_ seconds: TimeInterval) -> BatchExposureSmoothing.Shot {
            BatchExposureSmoothing.Shot(date: start.addingTimeInterval(seconds), iso: 100,
                                        exposureTime: 1.0 / 100, aperture: 8)
        }
        let shots = [shot(0), shot(30), shot(80)]
        let evs: [Double?] = [1.0, 5.0, 2.0]

        // 對全部三張算：同組，中位數 2.0，A 與 C 都取 2.0。
        let allSmoothed = BatchExposureSmoothing.smoothed(evs: evs, groups: BatchExposureSmoothing.groups(shots))
        XCTAssertEqual(allSmoothed, [2.0, 2.0, 2.0])

        // 只對 A、C 算（錯誤做法）：A、C 相差 80 秒而分成兩組，A 變成 1.0。
        let keptSmoothed = BatchExposureSmoothing.smoothed(
            evs: [evs[0], evs[2]], groups: BatchExposureSmoothing.groups([shots[0], shots[2]]))
        XCTAssertEqual(keptSmoothed, [1.0, 2.0])
        XCTAssertNotEqual(keptSmoothed, [allSmoothed[0], allSmoothed[2]])
    }
}
