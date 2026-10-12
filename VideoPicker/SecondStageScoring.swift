//
//  SecondStageScoring.swift
//  VideoPicker
//

import CoreMedia

/// 二段目の結果から決めた、フレーム1枚の点数と区間ベストの印
struct SecondStageGrade: Equatable, Sendable {
    let score: Int
    let isSegmentBest: Bool
    /// 何番目の区間か（0始まり）
    let segmentIndex: Int
    /// 区間内の、顔を測れたフレームの中での順位（1始まり、同じ鮮明さは同じ順位）。顔を測れなかったフレームではnil
    let faceRank: Int?
}

/// 二段目の測定結果から点数と区間ベストを決める。
/// 顔の鮮明さは場面によって値の水準が大きく違い、離れた時刻どうしでは比べられないので、
/// 同じ区間の中の順位だけを使う。一段目の点数は、良し悪しを区別できていないので使わない
enum SecondStageScoring {
    /// 区間内で顔が最も鮮明なフレームの点数
    static let topFaceScore = 100
    /// 区間内で顔の鮮明さが最下位のフレームの点数（同じ鮮明さが最下位に並んだ場合は、これより高くなる）
    static let bottomFaceScore = 70
    /// 顔を測れなかったフレーム（顔なし、測定できず）の点数。一覧には残すが、顔を測れたフレームより必ず下にする。
    /// 顔なしには、顔検出の漏れや、人が遠くに写っているだけの良いフレームも混ざるので、除外はしない
    static let noFaceScore = 60

    /// 入力と同じ順で結果を返す。
    /// 顔を測れたフレームが1枚もない、または件数が合わない場合はnilを返す（一段目の結果のままにする）
    static func grades(times: [CMTime], measurements: [SecondStageMeasurement]) -> [SecondStageGrade]? {
        guard times.count == measurements.count else { return nil }
        let sharpnesses = measurements.map(faceSharpness)
        guard sharpnesses.contains(where: { $0 != nil }) else { return nil }

        let seconds = times.map(\.seconds)
        let segments = TimeSegments(times: seconds, targetCount: times.count)
        let segmentIndexes = seconds.map(segments.index(of:))
        // 区間ごとの、顔を測れたフレームの位置
        let facePositionsBySegment = Dictionary(grouping: times.indices.filter { sharpnesses[$0] != nil }) {
            segmentIndexes[$0]
        }

        return times.indices.map { position in
            let segmentIndex = segmentIndexes[position]
            guard let sharpness = sharpnesses[position] else {
                return SecondStageGrade(score: noFaceScore, isSegmentBest: false, segmentIndex: segmentIndex, faceRank: nil)
            }
            let peers = facePositionsBySegment[segmentIndex] ?? []
            let sharperCount = peers.filter { (sharpnesses[$0] ?? 0) > sharpness }.count
            // 同じ鮮明さが並んだら、時刻の早い1枚だけを区間ベストにする
            let hasEarlierTie = peers.contains { peer in
                peer != position && sharpnesses[peer] == sharpness && isEarlier(peer, than: position, times: times)
            }
            return SecondStageGrade(
                score: score(sharperCount: sharperCount, faceCount: peers.count),
                isSegmentBest: sharperCount == 0 && !hasEarlierTie,
                segmentIndex: segmentIndex,
                faceRank: sharperCount + 1
            )
        }
    }

    /// 区間内の順位から点数を決める。自分より鮮明なフレームが0枚ならtopFaceScore、
    /// ほかの全部が自分より鮮明ならbottomFaceScoreで、その間は等間隔。同じ鮮明さは同じ点数になる
    static func score(sharperCount: Int, faceCount: Int) -> Int {
        guard faceCount > 1 else { return topFaceScore }
        let range = Double(topFaceScore - bottomFaceScore)
        return topFaceScore - Int((range * Double(sharperCount) / Double(faceCount - 1)).rounded())
    }

    /// 最も大きく写っている顔の鮮明さ。顔を測れなかった場合と、値が有限でない場合はnil
    private static func faceSharpness(_ measurement: SecondStageMeasurement) -> Float? {
        guard let sharpness = measurement.face?.sharpness, sharpness.isFinite else { return nil }
        return sharpness
    }

    /// 時刻が早いほうを先とする。同じ時刻なら入力の並びで決める
    private static func isEarlier(_ lhs: Int, than rhs: Int, times: [CMTime]) -> Bool {
        let comparison = CMTimeCompare(times[lhs], times[rhs])
        return comparison != 0 ? comparison < 0 : lhs < rhs
    }
}
