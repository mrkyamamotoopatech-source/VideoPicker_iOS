//
//  FrameDeduplication.swift
//  VideoPicker
//

import CoreMedia

/// 一覧に続けて並ぶ、ほぼ同じ絵のフレームを1枚にまとめる。
/// 二段目で測った後に行うので、かたまりの中で顔が最も鮮明な1枚を選べる
enum FrameDeduplication {
    /// 同じかたまりとみなす、前のフレームとの時刻の差（秒）。
    /// 実測（3本の動画）では0.05〜0.20秒のどれでも、かたまりの数は大きく変わらなかった
    static let maxNeighborGap = 0.1
    /// かたまり1つの長さの上限（秒）。良い場面が長く続いても1枚に潰れないようにする
    static let maxSpan = 0.5

    /// 残すフレームの添字（昇順）。かたまりごとに、区間ベストがあればそれを全部、なければ最も良い1枚を残す。
    /// 件数が合わない場合は、何も外さない
    static func keptIndices(
        times: [CMTime],
        measurements: [SecondStageMeasurement],
        grades: [SecondStageGrade]
    ) -> [Int] {
        guard times.count == measurements.count, times.count == grades.count else { return Array(times.indices) }
        let seconds = times.map(\.seconds)
        let groups = FrameClusters.groups(seconds: seconds, maxNeighborGap: maxNeighborGap, maxSpan: maxSpan)
        return groups.flatMap { group -> [Int] in
            // かたまりが区間の境目をまたぐと、区間ベストが2枚入ることがある。区間ベストは必ず残す
            let segmentBests = group.filter { grades[$0].isSegmentBest }
            guard segmentBests.isEmpty else { return segmentBests }
            // groupは時刻順なので、同じ良さなら早いほうが残る
            let best = group.dropFirst().reduce(group[0]) { best, index in
                isBetter(index, than: best, measurements: measurements, grades: grades) ? index : best
            }
            return [best]
        }.sorted()
    }

    /// 順位の付いた顔 > 明るすぎる顔 > 顔を測れず、の順に良いとし、同じ種類どうしは顔の鮮明さで比べる。
    /// 点数は区間の中の順位なので、区間の境目をまたぐかたまりでは比べられない。
    /// 鮮明さは、時刻の近いフレームどうしならそのまま比べられる
    private static func isBetter(
        _ lhs: Int,
        than rhs: Int,
        measurements: [SecondStageMeasurement],
        grades: [SecondStageGrade]
    ) -> Bool {
        let lhsKind = kindOrder(grades[lhs])
        let rhsKind = kindOrder(grades[rhs])
        guard lhsKind == rhsKind else { return lhsKind > rhsKind }
        return sharpness(measurements[lhs]) > sharpness(measurements[rhs])
    }

    private static func kindOrder(_ grade: SecondStageGrade) -> Int {
        if grade.faceRank != nil { return 2 }
        return grade.isFaceTooBright ? 1 : 0
    }

    /// 最も大きく写っている顔の鮮明さ。測れなかった場合は、どの顔よりも低い値にする
    private static func sharpness(_ measurement: SecondStageMeasurement) -> Float {
        guard let sharpness = measurement.face?.sharpness, sharpness.isFinite else { return -.infinity }
        return sharpness
    }
}
