//
//  ScoringDebugPanel.swift
//  VideoPicker
//

import SwiftUI

/// 候補値の計算結果
private enum FrameProbeOutcome {
    /// 計算できた。顔検出が失敗した場合はその内容を添える（画像全体の値は出す）
    case computed(OriginalFrameProbe, faceDetectionError: String?)
    /// 画像を描画できず、計算できなかった
    case renderFailed
}

/// 候補値の計算を1件ずつ順に行う。4K画像へのVisionが同時に重なって採点を遅らせないようにする
private actor FrameProbeRunner {
    static let shared = FrameProbeRunner()

    /// オリジナル画像で顔を検出し、候補値を求める。順番待ちの間にページがめくられていたらnilを返す
    func run(_ cgImage: CGImage) -> FrameProbeOutcome? {
        guard !Task.isCancelled else { return nil }
        let laplacian = SwiftLaplacianVariance()
        let faces: [ProbeFaceInput]
        let faceDetectionError: String?
        do {
            faces = try VisionFaceProbe.detectFaces(in: cgImage)
            faceDetectionError = nil
        } catch {
            // 顔検出に失敗しても画像全体の値は出し、失敗したことを表示する
            faces = []
            faceDetectionError = String(describing: error)
        }
        guard let probe = FrameProbe.probe(cgImage: cgImage, faces: faces, laplacian: laplacian) else {
            return .renderFailed
        }
        return .computed(probe, faceDetectionError: faceDetectionError)
    }
}

/// 開発用: フレーム詳細画面に、点数の内訳（フレーム単体と動画全体）を表示する。
/// 表示するかどうかは呼び出し側がDeveloperBuild.isEnabledで決める
struct ScoringDebugPanel: View {
    let frame: ScoredFrame
    /// 詳細画面が読み込んだオリジナル解像度の画像。読み込み中はnil
    let originalImage: UIImage?
    let scoringViewModel: VideoScoringViewModel
    @Binding var isExpanded: Bool
    /// 動画全体の点数は採点の途中で届くので、届いた時点で表示を更新する。
    /// ビューモデル全体を監視すると採点中の進捗更新のたびに全ページが再描画されるため、この値だけを受け取る
    @State private var videoBreakdown: VideoScoreBreakdown?
    /// 直近の採点にかかった時間。採点が終わった時点で届く
    @State private var scoringDuration: TimeInterval?
    /// オリジナル画像で測った候補値の計算結果。計算が終わるまではnil。
    /// 失敗も結果として保持し、「計算中」「顔なし」と区別して表示する（再表示のたびに失敗を繰り返さない）
    @State private var probeOutcome: FrameProbeOutcome?
    /// コピー直後に、ボタンの表示を一時的に切り替える
    @State private var didCopy = false
    /// ボタンの表示を元に戻す処理。続けて押されたときに前の分を取り消す
    @State private var copyResetTask: Task<Void, Never>?

    private static let maxContentHeight: CGFloat = 200
    private static let copiedFeedbackDuration: Duration = .seconds(1.5)
    private static let frameSectionTitle = "フレーム"
    private static let probeSectionTitle = "オリジナル解像度での候補値（採点には未使用）"
    private static let videoSectionTitle = "採点全体（現在の値）"

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    copyButton
                    section(title: Self.frameSectionTitle, lines: frameLines)
                    section(title: Self.probeSectionTitle, lines: probeLines)
                    section(title: Self.videoSectionTitle, lines: videoLines)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: Self.maxContentHeight)
        } label: {
            // 開発用の表示なので翻訳対象（文字列カタログ）に入れない
            Text(verbatim: "採点の詳細（開発用）")
                .font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .onReceive(scoringViewModel.$videoScoreBreakdown) { videoBreakdown = $0 }
        .onReceive(scoringViewModel.$scoringDuration) { scoringDuration = $0 }
        // オリジナル画像が届いたら1回だけ計算する（ページを再表示しても計算し直さない）
        .task(id: originalImage != nil) {
            guard probeOutcome == nil, let cgImage = originalImage?.cgImage,
                  let outcome = await FrameProbeRunner.shared.run(cgImage),
                  !Task.isCancelled else {
                return
            }
            probeOutcome = outcome
        }
    }

    private var probeLines: [String] {
        guard let originalImage else {
            return ["オリジナル画像の読み込み待ち"]
        }
        guard originalImage.cgImage != nil else {
            return ["失敗: オリジナル画像から画素データを取得できない"]
        }
        guard let probeOutcome else {
            return ["計算中"]
        }
        guard case let .computed(probe, faceDetectionError) = probeOutcome else {
            return ["失敗: オリジナル画像を描画できず計算できなかった"]
        }
        let imageLine = String(
            format: "画像 %.0f×%.0f  色の飽和 %.1f%%  全体の鮮明さ %.1f",
            probe.pixelSize.width,
            probe.pixelSize.height,
            probe.saturatedRatio * 100,
            probe.wholeSharpness
        )
        if let faceDetectionError {
            return [imageLine, "顔: 検出に失敗（\(faceDetectionError)）"]
        }
        guard let face = probe.face else {
            let faceLine = probe.detectedFaceCount > 0
                ? "顔: 失敗（\(probe.detectedFaceCount)件検出したが、範囲を切り出せず測定できなかった）"
                : "顔: 検出なし（Vision）"
            return [imageLine, faceLine]
        }
        let qualityText = face.captureQuality.map { String(format: "%.3f", $0) } ?? "取得不可"
        // 採点に使う画像は動画のフレームを正方形に縮めたものなので、その上での顔の大きさも出す。
        // 採点品質の設定は詳細画面を開いている間は変わらない前提
        let scoringSide = scoringViewModel.scoringQuality.imageSize
        return [
            imageLine,
            String(
                format: "顔 %.0f×%.0fpx（採点画像上では約%.0f×%.0fpx）",
                face.pixelSize.width,
                face.pixelSize.height,
                face.boundingBox.width * scoringSide,
                face.boundingBox.height * scoringSide
            ),
            String(
                format: "顔の鮮明さ（原寸、最大%dpx）%.1f  大きさを揃えた鮮明さ（%dpx）%.1f",
                FrameProbe.maxAnalysisSide,
                face.sharpness,
                FrameProbe.normalizedFaceSide,
                face.sizeNormalizedSharpness
            ),
            String(
                format: "顔の白飛び %.1f%%  顔の色の飽和 %.1f%%  顔の明るさ %.0f",
                face.overexposedRatio * 100,
                face.saturatedRatio * 100,
                face.meanLuminance
            ),
            "顔の撮影品質（Vision） \(qualityText)",
            "※ 表示画像は採点したフレームから最大0.1秒ずれることがある"
        ]
    }

    /// パネルの内容をまとめてクリップボードに入れる（スクリーンショットに収まらないため）
    private var copyButton: some View {
        // 開発用の表示なので、翻訳対象（文字列カタログ）に入らないようStringで渡す
        let title: String = didCopy ? "コピーしました" : "内容をコピー"
        return Button {
            UIPasteboard.general.string = copyText
            didCopy = true
            copyResetTask?.cancel()
            copyResetTask = Task {
                try? await Task.sleep(for: Self.copiedFeedbackDuration)
                guard !Task.isCancelled else { return }
                didCopy = false
            }
        } label: {
            Label(title, systemImage: didCopy ? "checkmark" : "doc.on.doc")
                .font(.caption2.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
    }

    /// コピーする文面。フレームどうしを比べるための欄を先に、動画全体で共通の値を最後に置く
    private var copyText: String {
        let sections = [
            (Self.frameSectionTitle, frameLines),
            (Self.probeSectionTitle, probeLines),
            (Self.videoSectionTitle, videoLines)
        ]
        let body = sections.map { title, lines in
            (["[\(title)]"] + lines).joined(separator: "\n")
        }
        return (["時刻 \(frame.timeLabel)  採点結果 \(frame.score)"] + body).joined(separator: "\n\n")
    }

    private func section(title: String, lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2.weight(.bold))
            // 同じ内容の行があっても区別できるよう、行の位置で識別する
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.caption2.monospaced())
            }
        }
        .foregroundStyle(.secondary)
    }

    private var frameLines: [String] {
        guard let breakdown = frame.breakdown else {
            return ["内訳なし（人物なしで採点を省略、または画像を読めなかったフレーム）"]
        }
        let measurements = breakdown.measurements
        let isPersonMode = breakdown.mode == .person
        let penaltyText = isPersonMode ? Self.percent(breakdown.overexposurePenalty) : "なし（風景モード）"
        // 風景モードでは人物スコアを品質の計算に使わない
        let personNote = isPersonMode ? "" : "（未使用）"
        return [
            Self.finalScoreText(breakdown),
            "品質 \(Self.unit(breakdown.quality))（減点適用後）",
            "明るさ \(Self.unit(measurements.averageLuminance))  コントラスト \(Self.unit(measurements.contrast))  鮮明さ（縮小画像）\(Self.unit(measurements.sharpness))",
            "白飛び \(Self.percent(measurements.overexposedRatio)) → 減点 \(penaltyText)",
            "人物（採用値）\(Self.unit(breakdown.personScore))\(personNote)  人物（推定のみ）\(Self.unit(measurements.heuristicPersonScore))",
            "顔: \(Self.faceText(breakdown.faceAnalysis, mode: breakdown.mode))"
        ]
    }

    /// 最終点の式。動画全体の点数は、このフレームを採点した時点の値（下段の現在の値とは食い違いうる）
    private static func finalScoreText(_ breakdown: FrameScoreBreakdown) -> String {
        guard let videoScore = breakdown.videoScore else {
            let note = VideoScoringViewModel.usesVideoWideScore ? "（採点時点で動画全体は未着）" : ""
            return "最終点 \(breakdown.finalScore) = 単体 \(breakdown.frameScore)\(note)"
        }
        return String(
            format: "最終点 %d = 動画全体 %d（採点時点）×%.1f + 単体 %d×%.1f",
            breakdown.finalScore,
            videoScore,
            FrameScoring.videoScoreWeight,
            breakdown.frameScore,
            FrameScoring.frameScoreWeight
        )
    }

    private var videoLines: [String] {
        let durationLine = scoringDuration.map { String(format: "採点時間 %.1f秒", $0) }
            ?? "採点時間 未確定（採点中、または中断）"
        guard VideoScoringViewModel.usesVideoWideScore else {
            return [durationLine, "動画全体の採点: 無効（フレームの点数には使わない）"]
        }
        return [durationLine] + videoScoreLines
    }

    private var videoScoreLines: [String] {
        guard let breakdown = videoBreakdown else {
            return ["動画全体の採点: 未着（C++コアで採点中、または採点不可）"]
        }
        let scoreText = breakdown.weightedScore.map(String.init) ?? "計算不可"
        let header = "動画全体の点数 \(scoreText)（\(breakdown.mode == .person ? "人物" : "風景")モード）"
        let metricLines = breakdown.metrics.map { metric in
            let name = metric.id.padding(toLength: 11, withPad: " ", startingAt: 0)
            return String(format: "%@ score %.3f × 重み %.2f  raw %.4f", name, metric.score, metric.weight, metric.raw)
        }
        return [header] + metricLines
    }

    private static func unit(_ value: Double) -> String {
        String(format: "%.2f", value)
    }

    private static func percent(_ ratio: Double) -> String {
        String(format: "%.1f%%", ratio * 100)
    }

    private static func faceText(_ analysis: FrameFaceAnalysis?, mode: ScoringMode) -> String {
        guard mode == .person else { return "対象外（風景モード）" }
        guard let analysis else { return "検出できず（推定のみで採点）" }
        guard analysis.hasFace else { return "なし" }
        return analysis.faceSharpness.map { String(format: "あり（鮮明さ %.1f）", $0) } ?? "あり（鮮明さ評価不能）"
    }
}
