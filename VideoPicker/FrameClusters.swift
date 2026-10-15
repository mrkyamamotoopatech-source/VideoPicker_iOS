//
//  FrameClusters.swift
//  VideoPicker
//

import Foundation

/// 時刻の近いフレームをまとめた「かたまり」。
/// 一覧には、隣り合うフレーム（60fpsなら約0.017秒おき）のほぼ同じ絵が続けて並ぶことが多いので、それを見つける
enum FrameClusters {
    /// 時刻順に並べ、前のフレームとの差がmaxNeighborGap以下で、かたまりの先頭からの長さがmaxSpan未満の間は同じかたまりにする。
    /// 秒で決めるので、フレームレートに依存しない。長さに上限を付けるのは、良い場面が長く続いても1つに潰れないようにするため。
    /// 戻り値は入力の添字。入力の並び順に依存しない（同じ時刻は添字の小さい順）。有限でない時刻は、それぞれ単独のかたまりにして最後に置く
    static func groups(seconds: [Double], maxNeighborGap: Double, maxSpan: Double) -> [[Int]] {
        let finiteOrder = seconds.indices
            .filter { seconds[$0].isFinite }
            .sorted { seconds[$0] != seconds[$1] ? seconds[$0] < seconds[$1] : $0 < $1 }
        var groups: [[Int]] = []
        var groupStart = 0.0
        var previous = 0.0
        for index in finiteOrder {
            let time = seconds[index]
            let continuesGroup = !groups.isEmpty && time - previous <= maxNeighborGap && time - groupStart < maxSpan
            if continuesGroup {
                groups[groups.count - 1].append(index)
            } else {
                groups.append([index])
                groupStart = time
            }
            previous = time
        }
        let nonFiniteGroups = seconds.indices.filter { !seconds[$0].isFinite }.map { [$0] }
        return groups + nonFiniteGroups
    }

    /// 実測用: しきい値の候補ごとに、かたまりの数と大きさを文面にする（しきい値を決める材料）。
    /// 実際の整理に使う値はFrameDeduplicationにある（候補の2番目と同じ）。変える場合は両方を見ること
    static func statisticsLines(seconds: [Double]) -> [String] {
        let candidates: [(gap: Double, span: Double)] = [(0.05, 0.5), (0.1, 0.5), (0.1, 1.0), (0.2, 0.5)]
        return candidates.map { candidate in
            let sizes = groups(seconds: seconds, maxNeighborGap: candidate.gap, maxSpan: candidate.span).map(\.count)
            return String(
                format: "かたまり（間隔%.2f秒以内・長さ%.1f秒まで）: %d個 最大%d枚 1枚だけ%d個",
                candidate.gap,
                candidate.span,
                sizes.count,
                sizes.max() ?? 0,
                sizes.filter { $0 == 1 }.count
            )
        }
    }
}
