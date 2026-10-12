//
//  ScoredFrame.swift
//  VideoPicker
//

import CoreMedia
import UIKit

/// 採点して一覧に出すフレーム
struct ScoredFrame: Identifiable {
    let id = UUID()
    let image: UIImage
    let time: CMTime
    /// 一覧と詳細画面に出す点数。二段目の結果を反映すると、一段目の点数から置き換わる
    private(set) var score: Int
    /// 区間ベストの印（一覧の星）。一段目では区間内の最高点、二段目を反映した後は区間内で顔が最も鮮明なフレームに付く
    var isSegmentBest: Bool = false
    /// 点数の内訳（開発用の詳細表示に使う）。採点を省略したフレームではnil
    var breakdown: FrameScoreBreakdown? = nil
    /// 二段目（オリジナル解像度）で測った結果。測っていないフレームではnil
    var secondStage: SecondStageMeasurement? = nil

    var timeLabel: String {
        formatTimestamp(time)
    }
    
    var category: String {
        guard isSegmentBest else { return "" }
        switch score {
        case 90...100: return "🏆" // 金メダル
        case 75...89:  return "🥈" // 銀メダル  
        case 60...74:  return "🥉" // 銅メダル
        default:       return ""
        }
    }
    
    // 区間ベストフラグを設定するヘルパー
    func withSegmentBest(_ isBest: Bool) -> ScoredFrame {
        var frame = self
        frame.isSegmentBest = isBest
        return frame
    }

    func withSecondStage(_ measurement: SecondStageMeasurement) -> ScoredFrame {
        var frame = self
        frame.secondStage = measurement
        return frame
    }

    /// 二段目で決めた点数と区間ベストの印に置き換える。画像・時刻・内訳・測定結果は保つ
    func withSecondStageGrade(_ grade: SecondStageGrade) -> ScoredFrame {
        var frame = self
        frame.score = grade.score
        frame.isSegmentBest = grade.isSegmentBest
        return frame
    }
}

private func formatTimestamp(_ time: CMTime) -> String {
    let totalSeconds = max(time.seconds, 0)
    let totalMilliseconds = Int((totalSeconds * 1000).rounded(.down))
    let minutes = totalMilliseconds / 60000
    let seconds = (totalMilliseconds % 60000) / 1000
    let milliseconds = totalMilliseconds % 1000
    return InfoPlistStrings.formatted("VP_Format_Timestamp", minutes, seconds, milliseconds)
}
