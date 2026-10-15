//
//  FrameClustersTests.swift
//  VideoPickerTests
//

import Testing
@testable import VideoPicker

struct FrameClustersTests {

    private func groups(_ seconds: [Double], gap: Double = 0.1, span: Double = 0.5) -> [[Int]] {
        FrameClusters.groups(seconds: seconds, maxNeighborGap: gap, maxSpan: span)
    }

    @Test func emptyInputHasNoGroups() {
        #expect(groups([]).isEmpty)
    }

    @Test func singleFrameIsItsOwnGroup() {
        #expect(groups([3]) == [[0]])
    }

    @Test func neighborsWithinTheGapShareAGroup() {
        // 60fpsの隣り合うフレームは同じかたまり。0.25秒離れたフレームは別のかたまり
        #expect(groups([1.000, 1.017, 1.033, 1.283, 1.300]) == [[0, 1, 2], [3, 4]])
    }

    @Test func longRunIsSplitByTheSpanLimit() {
        // 0.05秒おきに1秒続く20枚は、長さ0.5秒ごとに分かれる
        let seconds = (0..<20).map { Double($0) * 0.05 }

        let result = groups(seconds)

        #expect(result.map(\.count) == [10, 10])
    }

    // 境界のテストは、2進数で正確に表せる値（0.25の倍数）を使う

    @Test func gapExactlyAtTheLimitStaysInTheGroup() {
        #expect(groups([0, 0.25], gap: 0.25, span: 10) == [[0, 1]])
        #expect(groups([0, 0.5], gap: 0.25, span: 10) == [[0], [1]])
    }

    @Test func spanExactlyAtTheLimitStartsANewGroup() {
        #expect(groups([0, 0.25, 0.5, 0.75, 1.0], gap: 0.25, span: 1.0) == [[0, 1, 2, 3], [4]])
    }

    @Test func negativeTimesAreGroupedLikeAnyOther() {
        #expect(groups([-1.0, -0.75, 2.0], gap: 0.25, span: 1.0) == [[0, 1], [2]])
    }

    @Test func statisticsOfNoFramesReportZero() {
        let lines = FrameClusters.statisticsLines(seconds: [])

        #expect(lines.count == 4)
        #expect(lines[0] == "かたまり（間隔0.05秒以内・長さ0.5秒まで）: 0個 最大0枚 1枚だけ0個")
    }

    @Test func resultDoesNotDependOnInputOrder() {
        let seconds = [5.0, 1.02, 1.0, 5.03, 9.0]

        #expect(groups(seconds) == [[2, 1], [0, 3], [4]])
    }

    @Test func framesAtTheSameTimeAreOrderedByIndex() {
        #expect(groups([2, 2, 2]) == [[0, 1, 2]])
    }

    @Test func nonFiniteTimesAreSeparateGroupsAtTheEnd() {
        #expect(groups([.nan, 1.0, .infinity, 1.01]) == [[1, 3], [0], [2]])
    }

    @Test func statisticsDescribeGroupCountsAndSizes() {
        let lines = FrameClusters.statisticsLines(seconds: [1.000, 1.017, 1.033, 3.0])

        #expect(lines.count == 4)
        #expect(lines[1] == "かたまり（間隔0.10秒以内・長さ0.5秒まで）: 2個 最大3枚 1枚だけ1個")
    }
}
