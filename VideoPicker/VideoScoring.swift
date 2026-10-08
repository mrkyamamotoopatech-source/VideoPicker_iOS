//
//  VideoScoring.swift
//  VideoPicker
//

import Foundation

/// 動画全体の点数と、その計算の内訳。Debugビルドの詳細表示に使う
struct VideoScoreBreakdown: Equatable, Sendable {
    /// C++コアの指標1つ分（全フレームの平均）
    struct Metric: Equatable, Sendable, Identifiable {
        let id: String
        /// 閾値で0〜1に正規化した値
        let score: Float
        /// 正規化前の測定値
        let raw: Float
        /// 動画全体の点数に占める重み
        let weight: Float
    }

    let mode: ScoringMode
    let metrics: [Metric]
    /// 重み付けした動画全体の点数（0〜100）。指標が欠けていて計算できない場合はnil
    let weightedScore: Int?
}

/// 動画全体の点数の計算
enum VideoScoring {
    /// 採点に必要なC++コアの指標
    static let metricIDs = ["sharpness", "motion_blur", "exposure", "noise", "person_blur"]

    /// モードごとの指標の重み（合計1）
    static func weights(for mode: ScoringMode) -> [String: Float] {
        switch mode {
        case .person:
            return [
                "sharpness": 0.15,
                "motion_blur": 0.20,
                "exposure": 0.10,
                "noise": 0.05,
                "person_blur": 0.50
            ]
        case .scenery:
            return [
                "sharpness": 0.40,
                "motion_blur": 0.10,
                "exposure": 0.40,
                "noise": 0.08,
                "person_blur": 0.02
            ]
        }
    }

    /// 指標ごとの正規化済みの値から動画全体の点数を求める。必要な指標が欠けている場合はnilを返す
    static func weightedScore(scores: [String: Float], mode: ScoringMode) -> Int? {
        guard metricIDs.allSatisfy({ scores[$0] != nil }) else { return nil }
        let weights = weights(for: mode)
        let total = metricIDs.reduce(Float(0)) { partial, id in
            let score = max(0, min(scores[id] ?? 0, 1))
            return partial + score * (weights[id] ?? 0)
        }
        return Int((total * 100).rounded())
    }

    /// 指標ごとの測定結果に重みを添えて、動画全体の点数と内訳にまとめる
    static func breakdown(
        metrics: [(id: String, score: Float, raw: Float)],
        mode: ScoringMode
    ) -> VideoScoreBreakdown {
        let weights = weights(for: mode)
        let scores = Dictionary(metrics.map { ($0.id, $0.score) }) { first, _ in first }
        return VideoScoreBreakdown(
            mode: mode,
            metrics: metrics.map { metric in
                VideoScoreBreakdown.Metric(
                    id: metric.id,
                    score: metric.score,
                    raw: metric.raw,
                    weight: weights[metric.id] ?? 0
                )
            },
            weightedScore: weightedScore(scores: scores, mode: mode)
        )
    }
}
