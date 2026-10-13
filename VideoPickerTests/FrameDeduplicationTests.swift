//
//  FrameDeduplicationTests.swift
//  VideoPickerTests
//

import CoreMedia
import Testing
@testable import VideoPicker

private func face(_ sharpness: Float) -> SecondStageMeasurement {
    SecondStageFixtures.measurement(faceCount: 1, sharpness: sharpness)
}

private let noFace = SecondStageFixtures.measurement(faceCount: 0)

private func ranked(_ score: Int, isSegmentBest: Bool = false, segmentIndex: Int = 0) -> SecondStageGrade {
    SecondStageGrade(score: score, isSegmentBest: isSegmentBest, segmentIndex: segmentIndex, faceRank: 1)
}

private let noFaceGrade = SecondStageGrade(
    score: SecondStageScoring.noFaceScore,
    isSegmentBest: false,
    segmentIndex: 0,
    faceRank: nil
)

private let tooBrightGrade = SecondStageGrade(
    score: SecondStageScoring.tooBrightFaceScore,
    isSegmentBest: false,
    segmentIndex: 0,
    faceRank: nil,
    isFaceTooBright: true
)

private func keptIndices(
    _ seconds: [Double],
    _ measurements: [SecondStageMeasurement],
    _ grades: [SecondStageGrade]
) -> [Int] {
    FrameDeduplication.keptIndices(
        times: seconds.map { CMTime(seconds: $0, preferredTimescale: 600) },
        measurements: measurements,
        grades: grades
    )
}

struct FrameDeduplicationTests {

    @Test func emptyInputKeepsNothing() {
        #expect(keptIndices([], [], []).isEmpty)
    }

    @Test func framesFarApartAreAllKept() {
        let kept = keptIndices([1, 2, 3], [face(10), face(20), noFace], [ranked(70), ranked(100), noFaceGrade])

        #expect(kept == [0, 1, 2])
    }

    @Test func keepsTheSharpestFaceOfACluster() {
        // 60fpsの隣り合う3枚。星は別のかたまりにあるので、この中では鮮明さだけで決まる
        let kept = keptIndices(
            [1.000, 1.017, 1.033, 5],
            [face(10), face(30), face(20), face(50)],
            [ranked(70), ranked(90), ranked(80), ranked(100, isSegmentBest: true)]
        )

        #expect(kept == [1, 3])
    }

    @Test func starredFrameIsKeptEvenWhenANeighborIsSharper() {
        // かたまりが区間の境目をまたぐと、隣の区間のフレームのほうが鮮明でも、星の付いたフレームを残す
        let kept = keptIndices(
            [1.000, 1.017],
            [face(10), face(30)],
            [ranked(100, isSegmentBest: true, segmentIndex: 0), ranked(90, segmentIndex: 1)]
        )

        #expect(kept == [0])
    }

    @Test func everyStarredFrameOfAClusterIsKept() {
        // 区間の境目をまたぐかたまりに星が2枚あれば、両方残す
        let kept = keptIndices(
            [1.000, 1.017, 1.033],
            [face(10), face(30), face(20)],
            [
                ranked(100, isSegmentBest: true, segmentIndex: 0),
                ranked(100, isSegmentBest: true, segmentIndex: 1),
                ranked(70, segmentIndex: 1)
            ]
        )

        #expect(kept == [0, 1])
    }

    @Test func rankedFaceIsPreferredOverTooBrightFaceAndNoFace() {
        // 明るすぎる顔は鮮明さが高くても、順位の付いた顔より後にする
        let kept = keptIndices(
            [1.000, 1.017, 1.033],
            [noFace, face(90), face(10)],
            [noFaceGrade, tooBrightGrade, ranked(70)]
        )

        #expect(kept == [2])
    }

    @Test func tooBrightFaceIsPreferredOverNoFace() {
        let kept = keptIndices([1.000, 1.017], [noFace, face(90)], [noFaceGrade, tooBrightGrade])

        #expect(kept == [1])
    }

    @Test func clusterWithoutAnyFaceKeepsTheEarliestFrame() {
        let kept = keptIndices([1.033, 1.000, 1.017], [noFace, noFace, noFace], [noFaceGrade, noFaceGrade, noFaceGrade])

        #expect(kept == [1])
    }

    @Test func equalSharpnessKeepsTheEarliestFrame() {
        let kept = keptIndices([1.017, 1.000], [face(20), face(20)], [ranked(80), ranked(80)])

        #expect(kept == [1])
    }

    @Test func longRunIsSplitSoThatItIsNotReducedToOneFrame() {
        // 0.05秒おきに1秒続く20枚は、長さ0.5秒ごとのかたまりから1枚ずつ残る
        let seconds = (0..<20).map { Double($0) * 0.05 }
        let measurements = (0..<20).map { _ in noFace }
        let grades = (0..<20).map { _ in noFaceGrade }

        let kept = keptIndices(seconds, measurements, grades)

        #expect(kept == [0, 10])
    }

    @Test func sharperOfTwoTooBrightFacesIsKept() {
        let kept = keptIndices([1.000, 1.017], [face(20), face(40)], [tooBrightGrade, tooBrightGrade])

        #expect(kept == [1])
    }

    @Test func resultIsInInputOrderEvenWhenTimesAreNotSorted() {
        // 時刻順でない入力でも、かたまりは時刻で決まり、戻り値は入力の添字の昇順になる
        let kept = keptIndices(
            [5.017, 1.017, 5.000, 1.000],
            [face(10), face(30), face(50), face(20)],
            [ranked(70), ranked(90), ranked(100, isSegmentBest: true), ranked(80)]
        )

        #expect(kept == [1, 2])
    }

    @Test func framesWithoutFiniteTimeAreAlwaysKept() {
        // 有限でない時刻はそれぞれ単独のかたまりになるので、外れない
        let kept = keptIndices(
            [.nan, 1.000, .infinity, 1.017],
            [noFace, face(10), noFace, face(30)],
            [noFaceGrade, ranked(70), noFaceGrade, ranked(100)]
        )

        #expect(kept == [0, 2, 3])
    }

    @Test func mismatchedCountsKeepEveryFrame() {
        let kept = keptIndices([1.000, 1.017], [face(10)], [ranked(100), ranked(70)])

        #expect(kept == [0, 1])
    }
}
