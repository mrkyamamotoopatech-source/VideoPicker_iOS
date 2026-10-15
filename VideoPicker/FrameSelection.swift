//
//  FrameSelection.swift
//  VideoPicker
//

import CoreMedia

/// 一覧に残すフレームの選抜。
/// 入力の並び順に結果が左右されないようにしてある（並列採点の完了順は実行ごとに変わるため）
enum FrameSelection {
    /// 動画を分ける区間の数の上限
    static let maxSegmentCount = 10
    /// 区間を1つ増やすのに必要な枚数
    static let framesPerSegmentUnit = 10

    /// 選抜の優先順。点数の高い順、同点なら時刻の早い順
    static func isOrderedBefore(_ lhs: ScoredFrame, _ rhs: ScoredFrame) -> Bool {
        if lhs.score != rhs.score {
            return lhs.score > rhs.score
        }
        return CMTimeCompare(lhs.time, rhs.time) < 0
    }

    /// 点数の高いフレームを上限の枚数まで残す。上限以内なら入力の並びのまま返し、
    /// 上限を超えたら優先順に並べて返す（戻り値の並び順には頼らないこと）
    static func topScoring(_ frames: [ScoredFrame], maxCount: Int) -> [ScoredFrame] {
        guard maxCount > 0 else { return [] }
        guard frames.count > maxCount else { return frames }
        return Array(frames.sorted(by: isOrderedBefore).prefix(maxCount))
    }

    /// 動画を時間で区間に分け、各区間から点数の高いフレームを同じ枚数ずつ残す。結果は時刻順。
    /// 上限以内のときは全部残す。区間のフレーム数が割り当ての枚数に満たなくても、他の区間からは補わない。
    /// 区間の数は残す枚数の10分の1（1〜10）なので、枚数が少ないと区間ベストの数も少なくなる。
    /// marksSegmentBestがtrueなら各区間の1位に区間ベストの印を付け、それ以外の印は外す
    static func timeBalanced(_ frames: [ScoredFrame], maxCount: Int, marksSegmentBest: Bool) -> [ScoredFrame] {
        guard maxCount > 0, !frames.isEmpty else { return [] }

        let keepsAll = frames.count <= maxCount
        let targetCount = min(maxCount, frames.count)
        let segments = TimeSegments(times: frames.map { $0.time.seconds }, targetCount: targetCount)
        let framesPerSegment = targetCount / segments.count
        let extraFrames = targetCount % segments.count
        let framesBySegment = Dictionary(grouping: frames) { segments.index(of: $0.time.seconds) }

        let selected = (0..<segments.count).flatMap { index -> [ScoredFrame] in
            let ranked = (framesBySegment[index] ?? []).sorted(by: isOrderedBefore)
            let quota = keepsAll ? ranked.count : framesPerSegment + (index < extraFrames ? 1 : 0)
            return ranked.prefix(quota).enumerated().map { rank, frame in
                frame.withSegmentBest(marksSegmentBest && rank == 0)
            }
        }
        return selected.sorted { CMTimeCompare($0.time, $1.time) < 0 }
    }
}

/// 動画の時間を等分した区間。一覧の選抜と二段目の採点で、同じ分け方を使う
struct TimeSegments: Equatable {
    /// 区間の数。対象の枚数の10分の1で、1〜FrameSelection.maxSegmentCount
    let count: Int
    private let firstTime: Double
    private let duration: Double

    /// timesは対象のフレームの時刻（秒）。有限でない時刻は範囲の計算から除く
    init(times: [Double], targetCount: Int) {
        let finiteTimes = times.filter(\.isFinite)
        let firstTime = finiteTimes.min() ?? 0
        self.count = max(1, min(FrameSelection.maxSegmentCount, targetCount / FrameSelection.framesPerSegmentUnit))
        self.firstTime = firstTime
        self.duration = (finiteTimes.max() ?? firstTime) - firstTime
    }

    /// 時刻が何番目の区間に入るか。最後の時刻は最終区間に含める。
    /// 有限でない時刻と、長さが0の場合（全部同じ時刻）は最初の区間にする
    func index(of time: Double) -> Int {
        guard duration > 0, time.isFinite else { return 0 }
        let position = (time - firstTime) / duration * Double(count)
        return min(count - 1, max(0, Int(position)))
    }
}

/// 低い点数が続く場面で、採点するフレームを間引く判定
struct FrameSkipStrategy: Equatable {
    /// この点数未満を低い点数として数える
    static let lowScoreThreshold = 70
    /// 低い点数がこの回数続いたら間引きを始める
    static let streakToStartSkipping = 3
    /// 間引き中に採点するフレームの間隔（30fpsの動画で約0.5秒）
    static let skippingInterval = 15

    /// 低い点数が続いている回数
    let lowScoreStreak: Int
    /// 次のバッチで採点するフレームの間隔。1なら全フレームを採点する
    let frameInterval: Int

    /// 1バッチ分の点数を反映した次の状態を返す。点数は時刻順に渡すこと（順番で結果が変わる）。
    /// 間隔はバッチごとに1から数え直す
    static func next(lowScoreStreak: Int, scoresInTimeOrder: [Int]) -> FrameSkipStrategy {
        scoresInTimeOrder.reduce(FrameSkipStrategy(lowScoreStreak: lowScoreStreak, frameInterval: 1)) { state, score in
            guard score < lowScoreThreshold else {
                return FrameSkipStrategy(lowScoreStreak: 0, frameInterval: 1)
            }
            let streak = state.lowScoreStreak + 1
            let interval = streak >= streakToStartSkipping ? skippingInterval : state.frameInterval
            return FrameSkipStrategy(lowScoreStreak: streak, frameInterval: interval)
        }
    }
}
