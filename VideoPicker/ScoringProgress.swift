//
//  ScoringProgress.swift
//  VideoPicker
//

import Foundation

/// 採点の進捗（0〜1）。二段目を実行する場合は、進捗を一段目と二段目で分け合う
/// （分けないと、一段目が終わった時点で100%になり、二段目の間は止まって見える）
enum ScoringProgress {
    /// 二段目で1枚を測る時間が、一段目の何フレーム分にあたるかの目安。
    /// 取り出しと測定を重ねて実行した場合の見込み（1枚あたり約0.14秒、一段目は1フレームあたり約6ミリ秒）から決めた。
    /// 重ねる前の実測では30〜35だったので、重ねた後の実測で見直すこと。
    /// 進捗の見え方にしか使わないので、ずれても採点の結果には影響しない
    static let secondStageFrameCost = 21.0
    /// 動画のフレーム数を見積もれないときの、一段目の割合
    static let fallbackFirstStageShare = 0.7

    /// 進捗のうち一段目に割り当てる割合。動画が長いほど一段目の割合が大きくなる。
    /// secondStageFrameCountは二段目で測る枚数の見込み（一覧の上限）。
    /// 一覧は動画のフレーム数より多くならないので、短い動画ではフレーム数で頭打ちにする
    static func firstStageShare(estimatedFrameCount: Double, secondStageFrameCount: Int) -> Double {
        guard estimatedFrameCount.isFinite, estimatedFrameCount > 0 else { return fallbackFirstStageShare }
        let listedFrameCount = min(Double(max(secondStageFrameCount, 0)), estimatedFrameCount)
        let secondStageWork = listedFrameCount * secondStageFrameCost
        return estimatedFrameCount / (estimatedFrameCount + secondStageWork)
    }

    /// 一段目の途中の進捗。fractionは一段目の中での進み具合（0〜1）
    static func firstStage(fraction: Double, share: Double) -> Float {
        Float(clamped(fraction) * clamped(share))
    }

    /// 二段目の途中の進捗。一段目の割合の続きから、測り終えた枚数に応じて進める
    static func secondStage(measuredCount: Int, frameCount: Int, firstStageShare: Double) -> Float {
        let share = clamped(firstStageShare)
        guard frameCount > 0 else { return Float(share) }
        let fraction = clamped(Double(measuredCount) / Double(frameCount))
        return Float(share + (1 - share) * fraction)
    }

    private static func clamped(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 1)
    }
}
