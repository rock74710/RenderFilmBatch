import Foundation

/// 批次要處理哪些照片。純函式，不碰 UI 與檔案系統。
public enum BatchProcessingSelection {
    /// `all` 是資料夾裡全部照片的順序清單，`excluded` 是使用者取消勾選（不處理）的照片。
    /// 回傳要處理的照片，保持 `all` 的順序；`excluded` 裡不在 `all` 的項目（例如已刪除的檔案）會被忽略。
    public static func filesToProcess(all: [URL], excluded: Set<URL>) -> [URL] {
        all.filter { !excluded.contains($0) }
    }
}
