//
//  FrameSelectionTests.swift
//  VideoPickerTests
//

import CoreMedia
import Testing
import UIKit
@testable import VideoPicker

/// テスト用のフレーム。画像の中身は選抜に関係しないので空の画像を使う
private func frame(at seconds: Double, score: Int) -> ScoredFrame {
    ScoredFrame(image: UIImage(), time: CMTime(seconds: seconds, preferredTimescale: 600), score: score)
}

private func seconds(_ frames: [ScoredFrame]) -> [Double] {
    frames.map { $0.time.seconds }
}

/// 区間ベストの印が付いたフレームの時刻
private func starredSeconds(_ frames: [ScoredFrame]) -> [Double] {
    seconds(frames.filter { $0.isSegmentBest })
}

struct FrameSelectionTimeBalancedTests {

    @Test func returnsEmptyForEmptyInput() {
        let selected = FrameSelection.timeBalanced([], maxCount: 200, marksSegmentBest: true)

        #expect(selected.isEmpty)
    }

    @Test func returnsEmptyWhenMaxCountIsZero() {
        let selected = FrameSelection.timeBalanced([frame(at: 0, score: 90)], maxCount: 0, marksSegmentBest: true)

        #expect(selected.isEmpty)
    }

    @Test func keepsAllFramesInTimeOrderWhenWithinLimit() {
        let frames = [frame(at: 2, score: 80), frame(at: 0, score: 90), frame(at: 1, score: 70)]

        let selected = FrameSelection.timeBalanced(frames, maxCount: 200, marksSegmentBest: false)

        #expect(seconds(selected) == [0, 1, 2])
        #expect(selected.allSatisfy { !$0.isSegmentBest })
    }

    @Test func marksSegmentBestEvenWhenWithinLimit() {
        // 20枚・上限200枚: 区間は2つ（20 / 10）。前半は3秒、後半は15秒が最高点
        let bestIndexes: Set<Int> = [3, 15]
        let frames: [ScoredFrame] = (0..<20).map { index in
            let score = bestIndexes.contains(index) ? 95 : 80
            return frame(at: Double(index), score: score)
        }

        let selected = FrameSelection.timeBalanced(frames, maxCount: 200, marksSegmentBest: true)

        #expect(selected.count == 20)
        #expect(starredSeconds(selected) == [3, 15])
    }

    @Test func marksSingleBestWhenFewerFramesThanOneSegment() {
        let frames = [frame(at: 0, score: 70), frame(at: 1, score: 90), frame(at: 2, score: 80)]

        let selected = FrameSelection.timeBalanced(frames, maxCount: 200, marksSegmentBest: true)

        #expect(starredSeconds(selected) == [1])
    }

    @Test func limitsEachSegmentToItsShare() {
        // 40枚・上限20枚: 区間は2つで、各区間から点数の高い10枚を残す
        let frames: [ScoredFrame] = (0..<40).map { index in
            let score = index.isMultiple(of: 2) ? 90 : 70
            return frame(at: Double(index), score: score)
        }

        let selected = FrameSelection.timeBalanced(frames, maxCount: 20, marksSegmentBest: false)

        #expect(selected.count == 20)
        #expect(selected.allSatisfy { $0.score == 90 })
        #expect(selected.filter { $0.time.seconds < 20 }.count == 10)
    }

    @Test func givesRemainderToEarlierSegments() {
        // 50枚・上限25枚: 区間は2つ。割り切れない1枚は前の区間に配り、13枚と12枚になる
        let frames: [ScoredFrame] = (0..<50).map { frame(at: Double($0), score: 90) }

        let selected = FrameSelection.timeBalanced(frames, maxCount: 25, marksSegmentBest: false)

        #expect(selected.count == 25)
        #expect(selected.filter { $0.time.seconds < 25 }.count == 13)
    }

    @Test func capsSegmentCountAtTen() {
        let frames: [ScoredFrame] = (0..<400).map { frame(at: Double($0), score: 90) }

        let selected = FrameSelection.timeBalanced(frames, maxCount: 200, marksSegmentBest: true)

        #expect(selected.count == 200)
        #expect(starredSeconds(selected).count == FrameSelection.maxSegmentCount)
    }

    @Test func doesNotFillShortSegmentFromOtherSegments() {
        // 前半の区間に5枚、後半に35枚・上限20枚: 前半の不足分を後半から補わず、5 + 10枚になる
        let earlyFrames: [ScoredFrame] = (0..<5).map { frame(at: Double($0), score: 90) }
        let lateFrames: [ScoredFrame] = (60..<95).map { frame(at: Double($0), score: 90) }

        let selected = FrameSelection.timeBalanced(earlyFrames + lateFrames, maxCount: 20, marksSegmentBest: false)

        #expect(selected.count == 15)
        #expect(selected.filter { $0.time.seconds < 60 }.count == 5)
    }

    @Test func breaksTiesByEarlierTime() {
        // 全部同点の40枚・上限20枚: 各区間の早い10枚が残り、星は各区間の先頭に付く
        let frames = (0..<40).map { frame(at: Double($0), score: 90) }

        let selected = FrameSelection.timeBalanced(frames, maxCount: 20, marksSegmentBest: true)

        let expected: [Double] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29]
        #expect(seconds(selected) == expected)
        #expect(starredSeconds(selected) == [0, 20])
    }

    @Test func resultDoesNotDependOnInputOrder() {
        let frames: [ScoredFrame] = (0..<60).map { index in
            let score = 60 + (index * 7) % 5
            return frame(at: Double(index), score: score)
        }

        let forward = FrameSelection.timeBalanced(frames, maxCount: 20, marksSegmentBest: true)
        let reversed = FrameSelection.timeBalanced(frames.reversed(), maxCount: 20, marksSegmentBest: true)

        #expect(seconds(forward) == seconds(reversed))
        #expect(starredSeconds(forward) == starredSeconds(reversed))
    }

    @Test func includesLastFrameInFinalSegment() {
        // 最後のフレームだけが高得点。最終区間に含まれ、選ばれる
        let frames: [ScoredFrame] = (0..<40).map { index in
            let score = index == 39 ? 99 : 70
            return frame(at: Double(index), score: score)
        }

        let selected = FrameSelection.timeBalanced(frames, maxCount: 20, marksSegmentBest: true)

        #expect(selected.last?.time.seconds == 39)
        #expect(selected.last?.isSegmentBest == true)
    }

    @Test func handlesMaxCountSmallerThanOneSegment() {
        // 上限が10枚未満でも、区間数が0にならない
        let frames = (0..<20).map { frame(at: Double($0), score: 60 + $0) }

        let selected = FrameSelection.timeBalanced(frames, maxCount: 5, marksSegmentBest: true)

        #expect(seconds(selected) == [15, 16, 17, 18, 19])
        #expect(starredSeconds(selected) == [19])
    }

    @Test func handlesFramesAtTheSameTime() {
        // 全部同じ時刻（動画の長さが0）でも落ちない
        let frames = (0..<30).map { frame(at: 5, score: 60 + $0) }

        let selected = FrameSelection.timeBalanced(frames, maxCount: 20, marksSegmentBest: false)

        #expect(selected.count == 10)
        #expect(selected.allSatisfy { $0.score >= 80 })
    }

    @Test func keepsFrameWithInvalidTimeWithoutCrashing() {
        // 時刻が無効なフレームが混ざっても落ちず、最初の区間のフレームとして扱う
        let invalid = ScoredFrame(image: UIImage(), time: .invalid, score: 99)
        let frames: [ScoredFrame] = (0..<40).map { frame(at: Double($0), score: 90) }

        let selected = FrameSelection.timeBalanced(frames + [invalid], maxCount: 20, marksSegmentBest: false)

        #expect(selected.count == 20)
        #expect(selected.contains { $0.score == 99 })
    }

    @Test func clearsExistingFlagsWhenNotMarking() {
        let frames = [frame(at: 0, score: 90).withSegmentBest(true), frame(at: 1, score: 80)]

        let selected = FrameSelection.timeBalanced(frames, maxCount: 200, marksSegmentBest: false)

        #expect(selected.allSatisfy { !$0.isSegmentBest })
    }
}

struct TimeSegmentsTests {

    @Test func countIsOneTenthOfTargetBetweenOneAndTen() {
        #expect(TimeSegments(times: [0, 10], targetCount: 5).count == 1)
        #expect(TimeSegments(times: [0, 10], targetCount: 20).count == 2)
        #expect(TimeSegments(times: [0, 10], targetCount: 188).count == 10)
        #expect(TimeSegments(times: [0, 10], targetCount: 400).count == 10)
    }

    @Test func splitsTheTimeRangeEvenly() {
        let segments = TimeSegments(times: [10, 30], targetCount: 20)

        #expect(segments.index(of: 10) == 0)
        #expect(segments.index(of: 19.9) == 0)
        #expect(segments.index(of: 20) == 1)
    }

    @Test func lastTimeBelongsToTheFinalSegment() {
        let segments = TimeSegments(times: [0, 100], targetCount: 100)

        #expect(segments.index(of: 100) == 9)
    }

    @Test func zeroDurationAndInvalidTimesFallIntoTheFirstSegment() {
        #expect(TimeSegments(times: [5, 5, 5], targetCount: 30).index(of: 5) == 0)
        #expect(TimeSegments(times: [0, 100], targetCount: 100).index(of: .nan) == 0)
        #expect(TimeSegments(times: [], targetCount: 100).index(of: 3) == 0)
    }
}

struct FrameSelectionTopScoringTests {

    @Test func keepsFramesAsIsWhenWithinLimit() {
        let frames = [frame(at: 1, score: 70), frame(at: 0, score: 90)]

        let kept = FrameSelection.topScoring(frames, maxCount: 2)

        #expect(seconds(kept) == [1, 0])
    }

    @Test func keepsHighestScoresAndBreaksTiesByEarlierTime() {
        let frames = [
            frame(at: 3, score: 90),
            frame(at: 1, score: 90),
            frame(at: 2, score: 95),
            frame(at: 0, score: 60)
        ]

        let kept = FrameSelection.topScoring(frames, maxCount: 2)

        #expect(seconds(kept) == [2, 1])
    }

    @Test func resultDoesNotDependOnInputOrder() {
        let frames: [ScoredFrame] = (0..<30).map { index in
            let score = 60 + (index * 7) % 5
            return frame(at: Double(index), score: score)
        }

        let forward = FrameSelection.topScoring(frames, maxCount: 10)
        let reversed = FrameSelection.topScoring(frames.reversed(), maxCount: 10)

        #expect(seconds(forward) == seconds(reversed))
    }

    @Test func returnsEmptyWhenMaxCountIsZero() {
        #expect(FrameSelection.topScoring([frame(at: 0, score: 90)], maxCount: 0).isEmpty)
    }
}

struct FrameSkipStrategyTests {

    @Test func emptyBatchKeepsStreakAndReadsEveryFrame() {
        let strategy = FrameSkipStrategy.next(lowScoreStreak: 2, scoresInTimeOrder: [])

        #expect(strategy == FrameSkipStrategy(lowScoreStreak: 2, frameInterval: 1))
    }

    @Test func startsSkippingAfterThreeLowScoresInARow() {
        let strategy = FrameSkipStrategy.next(lowScoreStreak: 0, scoresInTimeOrder: [69, 50, 60])

        #expect(strategy == FrameSkipStrategy(lowScoreStreak: 3, frameInterval: FrameSkipStrategy.skippingInterval))
    }

    @Test func doesNotSkipAfterTwoLowScores() {
        let strategy = FrameSkipStrategy.next(lowScoreStreak: 0, scoresInTimeOrder: [69, 50])

        #expect(strategy == FrameSkipStrategy(lowScoreStreak: 2, frameInterval: 1))
    }

    @Test func carriesStreakAcrossBatches() {
        let strategy = FrameSkipStrategy.next(lowScoreStreak: 2, scoresInTimeOrder: [50])

        #expect(strategy == FrameSkipStrategy(lowScoreStreak: 3, frameInterval: FrameSkipStrategy.skippingInterval))
    }

    @Test func thresholdScoreIsNotLow() {
        let strategy = FrameSkipStrategy.next(
            lowScoreStreak: 5,
            scoresInTimeOrder: [FrameSkipStrategy.lowScoreThreshold]
        )

        #expect(strategy == FrameSkipStrategy(lowScoreStreak: 0, frameInterval: 1))
    }

    @Test func highScoreResumesReadingEveryFrame() {
        let strategy = FrameSkipStrategy.next(lowScoreStreak: 0, scoresInTimeOrder: [50, 50, 50, 90, 50])

        #expect(strategy == FrameSkipStrategy(lowScoreStreak: 1, frameInterval: 1))
    }

    @Test func orderOfScoresChangesTheResult() {
        // 取り込む順で結果が変わるので、呼び出し側は必ず時刻順に渡す
        let lowLast = FrameSkipStrategy.next(lowScoreStreak: 0, scoresInTimeOrder: [90, 50, 50, 50])
        let lowFirst = FrameSkipStrategy.next(lowScoreStreak: 0, scoresInTimeOrder: [50, 50, 50, 90])

        #expect(lowLast.frameInterval == FrameSkipStrategy.skippingInterval)
        #expect(lowFirst.frameInterval == 1)
    }
}
