//
//  ScoringDebugPanel.swift
//  VideoPicker
//

#if DEBUG
import SwiftUI

/// Debugビルド専用: フレーム詳細画面に、点数の内訳（フレーム単体と動画全体）を表示する
struct ScoringDebugPanel: View {
    let frame: ScoredFrame
    /// 動画全体の点数は採点の途中で届くので、届いた時点で表示を更新する
    @ObservedObject var scoringViewModel: VideoScoringViewModel
    @Binding var isExpanded: Bool

    private static let maxContentHeight: CGFloat = 170

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    section(title: "フレーム", lines: frameLines)
                    section(title: "動画全体（現在の値）", lines: videoLines)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: Self.maxContentHeight)
        } label: {
            Text("採点の詳細（Debug）")
                .font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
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
            return ["内訳なし（採点を省略したフレーム）"]
        }
        let measurements = breakdown.measurements
        let videoScoreText = breakdown.videoScore.map { "動画全体 \($0)" } ?? "動画全体 未着（単体のみで採点）"
        let penaltyText = breakdown.mode == .person
            ? Self.percent(breakdown.overexposurePenalty)
            : "なし（風景モード）"
        return [
            "最終点 \(breakdown.finalScore) = \(videoScoreText) / 単体 \(breakdown.frameScore)",
            "品質 \(Self.unit(breakdown.quality))（減点適用後）",
            "明るさ \(Self.unit(measurements.averageLuminance))  コントラスト \(Self.unit(measurements.contrast))",
            "鮮明さ \(Self.unit(measurements.sharpness))  人物 \(Self.unit(breakdown.personScore))",
            "白飛び \(Self.percent(measurements.overexposedRatio)) → 減点 \(penaltyText)",
            "顔: \(Self.faceText(breakdown.faceAnalysis))  推定人物らしさ \(Self.unit(measurements.heuristicPersonScore))"
        ]
    }

    private var videoLines: [String] {
        guard let breakdown = scoringViewModel.videoScoreBreakdown else {
            return ["未着（C++コアで採点中、または採点不可）"]
        }
        let scoreText = breakdown.weightedScore.map(String.init) ?? "計算不可"
        let header = "点数 \(scoreText)（\(breakdown.mode == .person ? "人物" : "風景")モード）"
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

    private static func faceText(_ analysis: FrameFaceAnalysis?) -> String {
        guard let analysis else { return "検出なし（風景モードまたは検出失敗）" }
        guard analysis.hasFace else { return "なし" }
        return analysis.faceSharpness.map { String(format: "あり（鮮明さ %.1f）", $0) } ?? "あり（鮮明さ評価不能）"
    }
}
#endif
