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
    /// 区間内の、区間ベストの候補の中での順位（1始まり、同じ鮮明さは同じ順位）。
    /// 顔を測れなかったフレームと、顔が明るすぎるフレームではnil
    let faceRank: Int?
    /// 顔の明るさが、この動画の中で飛び抜けて高い（照明で顔が白く見える）。区間ベストの候補から外す
    let isFaceTooBright: Bool

    init(score: Int, isSegmentBest: Bool, segmentIndex: Int, faceRank: Int?, isFaceTooBright: Bool = false) {
        self.score = score
        self.isSegmentBest = isSegmentBest
        self.segmentIndex = segmentIndex
        self.faceRank = faceRank
        self.isFaceTooBright = isFaceTooBright
    }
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
    /// 顔が明るすぎるフレームの点数。顔は写っているので顔なしよりは上にするが、区間ベストの候補にはしない。
    /// 区間内の最下位と同じ点数にそろえる
    static let tooBrightFaceScore = bottomFaceScore
    /// 顔の明るさの外れ値を判定するのに必要な、顔を測れたフレームの数。これより少ない動画では判定しない
    static let minimumFacesForBrightnessLimit = 8
    /// 外れ値の境目を、上位4分の1の境目から、中央の半分の幅の何倍だけ上に置くか（外れ値の判定で一般的な値）
    static let brightnessLimitSpreadMultiplier = 1.5

    /// 入力と同じ順で結果を返す。
    /// 顔を測れたフレームが過半数に届かない、または件数が合わない場合はnilを返す（一段目の結果のままにする）。
    /// 人は写っていても顔がほとんど写らない動画では、たまたま顔を測れた数枚の順位で全体を決めることになり、
    /// ほかの大半がnoFaceScoreに下がって、区間ベストもほとんど付かなくなるため
    static func grades(times: [CMTime], measurements: [SecondStageMeasurement]) -> [SecondStageGrade]? {
        guard times.count == measurements.count else { return nil }
        let sharpnesses = measurements.map(faceSharpness)
        let measuredFaceCount = sharpnesses.filter { $0 != nil }.count
        guard hasEnoughFaces(measuredFaceCount: measuredFaceCount, frameCount: times.count) else { return nil }
        let brightnessLimit = faceBrightnessLimit(measurements)
        let isTooBright = measurements.map { measurement in
            guard let brightnessLimit, let brightness = faceBrightness(measurement) else { return false }
            return brightness > brightnessLimit
        }

        let seconds = times.map(\.seconds)
        let segments = TimeSegments(times: seconds, targetCount: times.count)
        let segmentIndexes = seconds.map(segments.index(of:))
        // 区間ごとの、区間ベストの候補（顔を測れて、明るすぎないフレーム）の位置
        let candidatePositions = times.indices.filter { sharpnesses[$0] != nil && !isTooBright[$0] }
        let candidatePositionsBySegment = Dictionary(grouping: candidatePositions) { segmentIndexes[$0] }

        return times.indices.map { position in
            let segmentIndex = segmentIndexes[position]
            guard let sharpness = sharpnesses[position] else {
                return SecondStageGrade(score: noFaceScore, isSegmentBest: false, segmentIndex: segmentIndex, faceRank: nil)
            }
            guard !isTooBright[position] else {
                return SecondStageGrade(
                    score: tooBrightFaceScore,
                    isSegmentBest: false,
                    segmentIndex: segmentIndex,
                    faceRank: nil,
                    isFaceTooBright: true
                )
            }
            let peers = candidatePositionsBySegment[segmentIndex] ?? []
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

    /// 顔を測れたフレームが、全体の過半数かどうか（ちょうど半分は含まない）
    static func hasEnoughFaces(measuredFaceCount: Int, frameCount: Int) -> Bool {
        measuredFaceCount * 2 > frameCount
    }

    /// ここまでの測定結果だけで、顔を測れたフレームが過半数に届かないと確定したかどうか。
    /// 顔を測れなかったフレームが全体の半分以上になれば、残りが全部顔ありでも過半数にならない。
    /// hasEnoughFacesの裏返しなので、ここで打ち切っても結果は最後まで測った場合と変わらない
    static func cannotReachMajority(_ measurements: [SecondStageMeasurement], frameCount: Int) -> Bool {
        let withoutFaceCount = measurements.filter { faceSharpness($0) == nil }.count
        return withoutFaceCount * 2 >= frameCount
    }

    /// 区間内の順位から点数を決める。自分より鮮明なフレームが0枚ならtopFaceScore、
    /// ほかの全部が自分より鮮明ならbottomFaceScoreで、その間は等間隔。同じ鮮明さは同じ点数になる
    static func score(sharperCount: Int, faceCount: Int) -> Int {
        guard faceCount > 1 else { return topFaceScore }
        let range = Double(topFaceScore - bottomFaceScore)
        return topFaceScore - Int((range * Double(sharperCount) / Double(faceCount - 1)).rounded())
    }

    /// 顔の明るさの外れ値の境目。これを超えるフレームは、照明で顔が白く見えるものとして
    /// tooBrightFaceScoreの点数に固定し、区間ベストの候補と区間内の順位付けから外す。
    /// 固定の数値は使わず、この動画で顔を測れたフレームの明るさの分布から決める
    /// （上位4分の1の境目に、中央の半分の幅のbrightnessLimitSpreadMultiplier倍を足す）。
    /// 顔を測れたフレームが少なく、判定しない場合はnil。
    /// 明るさがほとんど変わらない動画では幅が狭くなり、少し明るいだけのフレームも超える
    static func faceBrightnessLimit(_ measurements: [SecondStageMeasurement]) -> Double? {
        guard let quartiles = faceBrightnessQuartiles(measurements) else { return nil }
        return quartiles.upper + brightnessLimitSpreadMultiplier * (quartiles.upper - quartiles.lower)
    }

    /// 顔の明るさの、下位4分の1と上位4分の1の境目。顔を測れたフレームが少なく、判定しない場合はnil
    static func faceBrightnessQuartiles(_ measurements: [SecondStageMeasurement]) -> (lower: Double, upper: Double)? {
        let brightnesses = measurements.compactMap(faceBrightness).sorted()
        guard brightnesses.count >= minimumFacesForBrightnessLimit else { return nil }
        return (quantile(0.25, ofSorted: brightnesses), quantile(0.75, ofSorted: brightnesses))
    }

    /// 昇順に並んだ値の分位点。隣り合う2つの値の間は直線で補う。valuesは空でないこと
    static func quantile(_ fraction: Double, ofSorted values: [Double]) -> Double {
        let position = fraction * Double(values.count - 1)
        let lowerIndex = Int(position.rounded(.down))
        let upperIndex = min(lowerIndex + 1, values.count - 1)
        let weight = position - Double(lowerIndex)
        // ちょうど値の位置に当たる場合は、計算の誤差が入らないようにその値を返す
        guard weight > 0 else { return values[lowerIndex] }
        return values[lowerIndex] * (1 - weight) + values[upperIndex] * weight
    }

    /// 最も大きく写っている顔の明るさ（0〜255）。区間ベストの候補になりうるフレーム（鮮明さを測れたもの）だけ返す
    private static func faceBrightness(_ measurement: SecondStageMeasurement) -> Double? {
        guard faceSharpness(measurement) != nil, let brightness = measurement.face?.meanLuminance,
              brightness.isFinite else {
            return nil
        }
        return Double(brightness)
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
