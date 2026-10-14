//
//  ScoringProgress.swift
//  VideoPicker
//

import CoreGraphics
import Foundation

/// 採点の進捗（0〜1）。二段目を実行する場合は、進捗を一段目と二段目で分け合う
/// （分けないと、一段目が終わった時点で100%になり、二段目の間は止まって見える）
enum ScoringProgress {
    /// 進捗の見出しに出す段階。二段目の間は「仕上げ中」にする
    enum Phase {
        case scoring
        case finishing

        /// 見出しの文言のキー（InfoPlist.strings）
        var labelKey: String {
            switch self {
            case .scoring: return "VP_Scoring_InProgress"
            case .finishing: return "VP_Scoring_Finishing"
            }
        }
    }

    /// 二段目で1枚を測る時間が、一段目の何フレーム分にあたるかの目安を、動画の画素数ごとに実機で測った値。
    /// 4K（3840x2160）は二段目が1枚あたり約0.093秒、一段目が1フレームあたり約5.8ミリ秒。
    /// 1080p（1920x1080）は二段目が約0.028秒、一段目が約4.2ミリ秒。
    /// 画像の取り出し方を変えたら測り直すこと。
    /// 進捗の見え方にしか使わないので、ずれても採点の結果には影響しない
    private static let fourKPixelCount = 3840.0 * 2160.0
    private static let fourKFrameCost = 16.0
    private static let fullHDPixelCount = 1920.0 * 1080.0
    private static let fullHDFrameCost = 6.7
    /// 4Kより大きい動画は実測がないので、直線をそのまま延ばさずにこの値で止める
    private static let maxFrameCost = fourKFrameCost * 2
    /// 動画のフレーム数を見積もれないときの、一段目の割合
    static let fallbackFirstStageShare = 0.7

    /// 二段目で1枚を測る時間が、一段目の何フレーム分にあたるか。
    /// 実測した2つの画素数を通る直線で決める（画素数に比例せず、画素数によらない手間が乗るため）。
    /// 回転しても画素数は変わらないので、向きは見ない。大きさが分からなければ4Kの値にする
    static func secondStageFrameCost(naturalSize: CGSize) -> Double {
        let pixelCount = abs(Double(naturalSize.width) * Double(naturalSize.height))
        guard pixelCount.isFinite, pixelCount > 0 else { return fourKFrameCost }
        let costPerPixel = (fourKFrameCost - fullHDFrameCost) / (fourKPixelCount - fullHDPixelCount)
        return min(fullHDFrameCost + (pixelCount - fullHDPixelCount) * costPerPixel, maxFrameCost)
    }

    /// 進捗のうち一段目に割り当てる割合。動画が長いほど一段目の割合が大きくなる。
    /// secondStageFrameCountは二段目で測る枚数の見込み（一覧の上限）。
    /// 一覧は動画のフレーム数より多くならないので、短い動画ではフレーム数で頭打ちにする
    static func firstStageShare(
        estimatedFrameCount: Double,
        secondStageFrameCount: Int,
        secondStageFrameCost: Double = fourKFrameCost
    ) -> Double {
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
