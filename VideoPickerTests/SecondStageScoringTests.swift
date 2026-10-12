//
//  SecondStageScoringTests.swift
//  VideoPickerTests
//

import CoreMedia
import Testing
@testable import VideoPicker

private func time(_ seconds: Double) -> CMTime {
    CMTime(seconds: seconds, preferredTimescale: 600)
}

private func face(_ sharpness: Float) -> SecondStageMeasurement {
    SecondStageFixtures.measurement(faceCount: 1, sharpness: sharpness)
}

private let noFace = SecondStageFixtures.measurement(faceCount: 0)

/// 1秒おきの時刻に測定結果を並べて採点する
private func grades(_ measurements: [SecondStageMeasurement]) -> [SecondStageGrade]? {
    let times = measurements.indices.map { time(Double($0)) }
    return SecondStageScoring.grades(times: times, measurements: measurements)
}

struct SecondStageScoringFallbackTests {

    @Test func returnsNilForEmptyInput() {
        #expect(SecondStageScoring.grades(times: [], measurements: []) == nil)
    }

    @Test func returnsNilWhenCountsDoNotMatch() {
        #expect(SecondStageScoring.grades(times: [time(0), time(1)], measurements: [face(10)]) == nil)
    }

    @Test func returnsNilWhenNoFaceWasMeasured() {
        #expect(grades([noFace, noFace]) == nil)
    }

    @Test func returnsNilWhenEveryMeasurementFailed() {
        let measurements: [SecondStageMeasurement] = [
            .imageUnavailable("x"),
            .probed(.renderFailed),
            SecondStageFixtures.unmeasured(detectedFaceCount: 0, faceDetectionError: "error"),
            SecondStageFixtures.unmeasured(detectedFaceCount: 1, faceDetectionError: nil)
        ]

        #expect(grades(measurements) == nil)
    }

    @Test func returnsNilWhenTheOnlySharpnessIsNotFinite() {
        #expect(grades([face(.nan), noFace]) == nil)
    }
}

struct SecondStageScoringTests {

    @Test func ranksFacesWithinOneSegment() throws {
        let result = try #require(grades([face(20), face(30), face(10)]))

        #expect(result.map(\.score) == [85, 100, 70])
        #expect(result.map(\.isSegmentBest) == [false, true, false])
        #expect(result.map(\.faceRank) == [2, 1, 3])
    }

    @Test func singleFaceInSegmentGetsTopScore() throws {
        let result = try #require(grades([noFace, face(3)]))

        #expect(result.map(\.score) == [60, 100])
        #expect(result.map(\.isSegmentBest) == [false, true])
    }

    @Test func twoFacesGetTopAndBottomScores() throws {
        let result = try #require(grades([face(5), face(50)]))

        #expect(result.map(\.score) == [70, 100])
    }

    @Test func framesWithoutMeasuredFaceGetNoFaceScoreAndNoStar() throws {
        let measurements: [SecondStageMeasurement] = [
            face(10),
            noFace,
            .imageUnavailable("x"),
            .probed(.renderFailed),
            SecondStageFixtures.unmeasured(detectedFaceCount: 2, faceDetectionError: nil),
            face(.infinity)
        ]

        let result = try #require(grades(measurements))

        #expect(result.map(\.score) == [100, 60, 60, 60, 60, 60])
        #expect(result.map(\.isSegmentBest) == [true, false, false, false, false, false])
        #expect(result.dropFirst().allSatisfy { $0.faceRank == nil })
    }

    @Test func comparesOnlyWithinTheSameSegment() throws {
        // 20枚で区間は2つ。前半は鮮明さが低い場面（8〜17）、後半は高い場面（50〜59）
        let earlyScene: [SecondStageMeasurement] = (0..<10).map { face(Float(8 + $0)) }
        let lateScene: [SecondStageMeasurement] = (0..<10).map { face(Float(50 + $0)) }

        let result = try #require(grades(earlyScene + lateScene))

        // どちらの場面にも100点と区間ベストがあり、低い場面の最下位は70点
        #expect(result[9].score == 100)
        #expect(result[9].isSegmentBest)
        #expect(result[0].score == 70)
        #expect(result[19].score == 100)
        #expect(result[19].isSegmentBest)
        #expect(result[10].score == 70)
        #expect(result.map(\.segmentIndex) == [Int](repeating: 0, count: 10) + [Int](repeating: 1, count: 10))
    }

    @Test func segmentWithoutAnyFaceHasNoStar() throws {
        let earlyScene = [SecondStageMeasurement](repeating: noFace, count: 10)
        let lateScene: [SecondStageMeasurement] = (0..<10).map { face(Float(10 + $0)) }

        let result = try #require(grades(earlyScene + lateScene))

        #expect(result.prefix(10).allSatisfy { $0.score == 60 && !$0.isSegmentBest })
        #expect(result.filter(\.isSegmentBest).count == 1)
    }

    @Test func equalSharpnessGetsEqualScoreAndEarlierFrameGetsTheStar() throws {
        let result = try #require(grades([face(10), face(30), face(30)]))

        #expect(result.map(\.score) == [70, 100, 100])
        #expect(result.map(\.isSegmentBest) == [false, true, false])
        #expect(result.map(\.faceRank) == [3, 1, 1])
    }

    @Test func tiedLowestFacesShareTheScoreOfTheirRank() throws {
        // 順位に対して等間隔なので、最下位が並ぶと70点のフレームは出ない
        let result = try #require(grades([face(30), face(10), face(10)]))

        #expect(result.map(\.score) == [100, 85, 85])
        #expect(result.map(\.faceRank) == [1, 2, 2])
    }

    @Test func framesAtTheSameTimeWithEqualSharpnessGetOneStar() throws {
        let result = try #require(
            SecondStageScoring.grades(times: [time(1), time(1)], measurements: [face(30), face(30)])
        )

        #expect(result.map(\.isSegmentBest) == [true, false])
        #expect(result.map(\.score) == [100, 100])
    }

    @Test func resultDoesNotDependOnInputOrder() throws {
        let measurements: [SecondStageMeasurement] = (0..<40).map { index in
            index.isMultiple(of: 7) ? noFace : face(Float((index * 13) % 17))
        }
        let times = measurements.indices.map { time(Double($0)) }

        let forward = try #require(SecondStageScoring.grades(times: times, measurements: measurements))
        let reversed = try #require(
            SecondStageScoring.grades(times: times.reversed(), measurements: measurements.reversed())
        )

        #expect(forward == Array(reversed.reversed()))
    }

    @Test func facesAlwaysScoreHigherThanFramesWithoutFace() throws {
        let measurements: [SecondStageMeasurement] = (0..<200).map { index in
            index.isMultiple(of: 3) ? noFace : face(Float(index % 11))
        }

        let result = try #require(grades(measurements))

        let faceScores = result.filter { $0.faceRank != nil }.map(\.score)
        #expect(faceScores.min() == SecondStageScoring.bottomFaceScore)
        #expect(faceScores.max() == SecondStageScoring.topFaceScore)
        #expect(SecondStageScoring.noFaceScore < SecondStageScoring.bottomFaceScore)
    }

    @Test func marksAtMostOneBestPerSegment() throws {
        let measurements: [SecondStageMeasurement] = (0..<200).map { face(Float($0 % 5)) }

        let result = try #require(grades(measurements))

        let starredSegments = result.filter(\.isSegmentBest).map(\.segmentIndex)
        #expect(starredSegments == Array(0..<FrameSelection.maxSegmentCount))
    }

    @Test func handlesFrameWithInvalidTime() throws {
        let times = [time(0), CMTime.invalid, time(2)]

        let result = try #require(SecondStageScoring.grades(times: times, measurements: [face(10), face(30), face(20)]))

        #expect(result.map(\.score) == [70, 100, 85])
    }

    @Test func scoreSpreadsRanksEvenlyBetweenBottomAndTop() {
        #expect(SecondStageScoring.score(sharperCount: 0, faceCount: 1) == 100)
        #expect(SecondStageScoring.score(sharperCount: 0, faceCount: 4) == 100)
        #expect(SecondStageScoring.score(sharperCount: 1, faceCount: 4) == 90)
        #expect(SecondStageScoring.score(sharperCount: 3, faceCount: 4) == 70)
        // 割り切れないときは四捨五入する（30 × 1 / 4 = 7.5 → 8）
        #expect(SecondStageScoring.score(sharperCount: 1, faceCount: 5) == 92)
    }
}
