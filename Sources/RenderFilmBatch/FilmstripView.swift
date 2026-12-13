import SwiftUI
import RFCore

/// 底部底片條：點選或左右鍵切換預覽照片，並標示每張的批次輸出狀態。
/// 批次進行中改為進度片格：完成的格顯示縮圖，未處理的格留空，進行中的格顯影並掃描。
struct FilmstripView: View {
    @ObservedObject var model: BatchModel
    /// 是否播放顯影、掃描光與自動捲動（已合併使用者開關與「減少動態效果」）。
    let animates: Bool
    @FocusState private var focused: Bool

    var body: some View {
        let outcomes = Dictionary(model.rows.map { ($0.file, $0.outcome) }, uniquingKeysWith: { _, last in last })
        // 底片捲動的目標：批次進行中，最前面那張處理中的照片。
        let runningFront: URL? = animates && model.isRunning
            ? model.inputFiles.first(where: { model.inProgress.contains($0) }) : nil
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 0) {
                    ForEach(Array(model.inputFiles.enumerated()), id: \.element) { index, file in
                        FilmFrame(number: index + 1, name: file.lastPathComponent,
                                  thumbnail: model.thumbnails[file],
                                  selected: file == model.previewFile,
                                  marked: model.selection.contains(file),
                                  state: state(for: file, outcome: outcomes[file.lastPathComponent]),
                                  batch: model.isRunning, animates: animates,
                                  canToggle: model.canChangeExclusions,
                                  onToggle: { model.setExcluded([file], !model.excluded.contains(file)) })
                            .contextMenu {
                                Button("單獨輸出") {
                                    model.exportIndividually(file)
                                }
                                .disabled(!model.canExportIndividually(file))
                                Divider()
                                Group {
                                    Button("不處理這張") { model.setExcluded([file], true) }
                                    Button("只處理這張") { model.onlyProcess([file]) }
                                    if model.selectedFiles.count > 1 {
                                        Button("不處理選取的 \(model.selectedFiles.count) 張") {
                                            model.setExcluded(model.selectedFiles, true)
                                        }
                                        Button("只處理選取的 \(model.selectedFiles.count) 張") {
                                            model.onlyProcess(model.selectedFiles)
                                        }
                                    }
                                }
                                .disabled(!model.canChangeExclusions)
                            }
                            .id(file)
                            .onTapGesture {
                                let modifiers = NSEvent.modifierFlags
                                model.select(file, toggle: modifiers.contains(.command),
                                             range: modifiers.contains(.shift))
                                focused = true
                            }
                    }
                }
                .padding(.horizontal, 12)
            }
            .clipShape(RoundedRectangle(cornerRadius: 22))
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onKeyPress(.leftArrow) { model.stepPreview(-1); return .handled }
            .onKeyPress(.rightArrow) { model.stepPreview(1); return .handled }
            .onChange(of: model.previewFile) { _, file in
                guard let file else { return }
                withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(file, anchor: .center) }
            }
            .onChange(of: runningFront) { _, file in
                guard let file else { return }
                withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(file, anchor: .center) }
            }
        }
    }

    private func state(for file: URL, outcome: BatchReport.Outcome?) -> FilmFrame.State {
        if model.inProgress.contains(file) { return .running }
        if model.excluded.contains(file) { return .excluded }
        switch outcome {
        case .exported: return .exported
        case .skipped: return .skipped
        case .failed: return .failed
        case nil: return .pending
        }
    }
}

private struct FilmFrame: View {
    enum State { case pending, running, excluded, exported, skipped, failed }

    let number: Int
    let name: String
    let thumbnail: CGImage?
    let selected: Bool
    /// 多選中（不是預覽的那張）：細框。
    let marked: Bool
    let state: State
    /// 批次進行中：未處理的格留空；不處理的格仍顯示縮圖，但不顯影。
    let batch: Bool
    /// 播放顯影與掃描光。
    let animates: Bool
    /// 勾選框可否點（批次、亮度匹配、單獨輸出進行中不行）。
    let canToggle: Bool
    /// 點勾選框：切換這張要不要處理。
    let onToggle: () -> Void
    @State private var revealed = false

    /// 進行中的格要先等這段時間才顯影；更快完成的單張直接顯示完成，不閃爍。
    private static let revealDelay = Duration.milliseconds(400)
    private static let edge = Color(red: 1, green: 0.62, blue: 0.04)

    /// 批次進行中、會播放動畫、且正在處理的格。
    private var playing: Bool { batch && animates && state == .running }
    /// 剛開始處理，還沒等滿等待時間：維持未顯影的樣子。
    private var waiting: Bool { playing && !revealed }

    var body: some View {
        ZStack {
            Rectangle().fill(selected ? Color(red: 0.16, green: 0.12, blue: 0.08) : Color(red: 0.09, green: 0.07, blue: 0.05))
            sprockets
            ZStack(alignment: .bottomLeading) {
                // 縮圖放在 overlay 裡裁切，直幅照片才不會撐大格子。
                Rectangle().fill(.white.opacity(0.06))
                    .overlay { thumbnailLayer }
                    .clipped()
                Text("\(number)  \(name)")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(Self.edge.opacity(0.85))
                    .shadow(color: .black, radius: 1)
                    .padding(4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 2))
            .overlay(alignment: .topTrailing) { statusDot.padding(4) }
            .overlay(alignment: .topLeading) { toggleBox.padding(4) }
            .padding(2)
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Self.edge, lineWidth: selected ? 2 : marked ? 1 : 0))
            .padding(.horizontal, 6)
            .padding(.vertical, 20)
        }
        .frame(width: 140)
        .opacity(state == .excluded ? 0.4 : 1)
        .overlay(alignment: .trailing) { Rectangle().fill(.black).frame(width: 1) }
        .contentShape(Rectangle())
        .task(id: playing) {
            revealed = false
            guard playing else { return }
            // 不到等待時間就完成的單張，任務會被取消，不會進入顯影。
            try? await Task.sleep(for: Self.revealDelay)
            guard !Task.isCancelled else { return }
            revealed = true
        }
    }

    /// 縮圖：批次進行中未處理的格留空；進行中的格等待後顯影並掃描。
    @ViewBuilder private var thumbnailLayer: some View {
        if let thumbnail, !(batch && state == .pending), !waiting {
            if playing {
                DevelopingImage(image: thumbnail)
                ScanLight()
            } else {
                Image(decorative: thumbnail, scale: 1).resizable().scaledToFill()
            }
        }
    }

    /// 上下兩排齒孔。
    private var sprockets: some View {
        Canvas { context, size in
            var x = 8.0
            while x + 8 <= size.width {
                for y in [6.0, size.height - 16] {
                    context.fill(Path(roundedRect: CGRect(x: x, y: y, width: 8, height: 10), cornerRadius: 2),
                                 with: .color(Color(white: 0.82).opacity(0.75)))
                }
                x += 23
            }
        }
    }

    /// 左上角勾選框：勾選是要處理，取消勾選是不處理。點它只改排除名單。
    private var toggleBox: some View {
        Button(action: onToggle) {
            Image(systemName: state == .excluded ? "square" : "checkmark.square.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(state == .excluded ? Color.white.opacity(0.8) : Self.edge)
                .shadow(color: .black, radius: 1)
        }
        .buttonStyle(.plain)
        .disabled(!canToggle)
        .help(state == .excluded ? "要處理這張" : "不處理這張")
    }

    @ViewBuilder private var statusDot: some View {
        let color: Color? = switch state {
        case .pending, .excluded: nil
        case .running: waiting ? nil : Self.edge
        case .exported: .green
        case .skipped: .gray
        case .failed: .red
        }
        if let color {
            Circle().fill(color).frame(width: 8, height: 8)
                .shadow(color: .black.opacity(0.6), radius: 1)
                .symbolEffect(.pulse, isActive: state == .running && animates)
                .opacity(state == .running ? 0.9 : 1)
        }
    }

    /// 顯影：從深色低對比浮現為正常影像，每次開始處理時播一次。
    private struct DevelopingImage: View {
        let image: CGImage
        @State private var developed = false

        var body: some View {
            Image(decorative: image, scale: 1).resizable().scaledToFill()
                .brightness(developed ? 0 : -0.4)
                .contrast(developed ? 1 : 0.5)
                .saturation(developed ? 1 : 0.15)
                .blur(radius: developed ? 0 : 2)
                .onAppear { withAnimation(.easeOut(duration: 1.5)) { developed = true } }
        }
    }

    /// 掃描光：一道淡色光帶持續掃過處理中的格；格子不再處理時 view 移除，動畫隨之停止。
    private struct ScanLight: View {
        @State private var sweeping = false

        var body: some View {
            GeometryReader { geo in
                LinearGradient(colors: [.clear, FilmFrame.edge.opacity(0.22), .clear],
                               startPoint: .leading, endPoint: .trailing)
                    .offset(x: sweeping ? geo.size.width : -geo.size.width)
            }
            .clipped()
            .onAppear { withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) { sweeping = true } }
        }
    }
}
