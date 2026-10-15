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

    @Test func returnsNilWhenFacesAreNotTheMajority() {
        // ちょうど半分では反映しない
        let faces: [SecondStageMeasurement] = (0..<10).map { face(Float(10 + $0)) }
        let others = [SecondStageMeasurement](repeating: noFace, count: 10)

        #expect(grades(faces + others) == nil)
        #expect(grades(faces + others.dropLast()) != nil)
    }

    @Test func faceWithInvalidSharpnessIsNotCountedAsMeasured() {
        // 鮮明さを測れなかった顔を数えると2枚中2枚で過半数になるが、数えないので反映しない
        #expect(grades([face(10), face(.nan)]) == nil)
    }

    @Test func countsFacesNotFrames() {
        #expect(!SecondStageScoring.hasEnoughFaces(measuredFaceCount: 0, frameCount: 0))
        #expect(!SecondStageScoring.hasEnoughFaces(measuredFaceCount: 8, frameCount: 166))
        #expect(!SecondStageScoring.hasEnoughFaces(measuredFaceCount: 94, frameCount: 188))
        #expect(SecondStageScoring.hasEnoughFaces(measuredFaceCount: 95, frameCount: 188))
        #expect(SecondStageScoring.hasEnoughFaces(measuredFaceCount: 1, frameCount: 1))
    }

    @Test func cannotReachMajorityOnceHalfOfTheFramesHaveNoFace() {
        let noFaces = [SecondStageMeasurement](repeating: noFace, count: 5)

        // 10枚中5枚が顔なしなら、残りが全部顔ありでも過半数（6枚以上）にならない
        #expect(SecondStageScoring.cannotReachMajority(noFaces, frameCount: 10))
        #expect(!SecondStageScoring.cannotReachMajority(Array(noFaces.dropLast()), frameCount: 10))
        // 顔ありのフレームは数えない
        #expect(!SecondStageScoring.cannotReachMajority(noFaces.dropLast() + [face(10), face(20)], frameCount: 10))
        // 画像を取り出せなかったフレームなども、顔を測れなかったものとして数える
        #expect(SecondStageScoring.cannotReachMajority([.imageUnavailable("x"), face(.nan)], frameCount: 4))
    }

    @Test func stoppingEarlyNeverChangesTheResult() {
        // 打ち切った結果（残りは未測定）でも、最後まで測って残りが全部顔ありだった場合でも、反映しない
        let measured = [SecondStageMeasurement](repeating: noFace, count: 5)
        let stopped = measured + [SecondStageMeasurement](repeating: .notMeasured, count: 5)
        let finished: [SecondStageMeasurement] = measured + (0..<5).map { face(Float(10 + $0)) }

        #expect(SecondStageScoring.cannotReachMajority(measured, frameCount: 10))
        #expect(grades(stopped) == nil)
        #expect(grades(finished) == nil)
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
        // 前半の区間は顔が10枚。後半の区間は、顔が1枚と顔なしが9枚
        let earlyScene: [SecondStageMeasurement] = (0..<10).map { face(Float(10 + $0)) }
        let lateScene = [face(3)] + [SecondStageMeasurement](repeating: noFace, count: 9)

        let result = try #require(grades(earlyScene + lateScene))

        #expect(result[10].score == 100)
        #expect(result[10].isSegmentBest)
        #expect(result.suffix(9).allSatisfy { $0.score == 60 && !$0.isSegmentBest })
    }

    @Test func twoFacesGetTopAndBottomScores() throws {
        let result = try #require(grades([face(5), face(50)]))

        #expect(result.map(\.score) == [70, 100])
    }

    @Test func framesWithoutMeasuredFaceGetNoFaceScoreAndNoStar() throws {
        let unmeasured: [SecondStageMeasurement] = [
            noFace,
            .imageUnavailable("x"),
            .probed(.renderFailed),
            SecondStageFixtures.unmeasured(detectedFaceCount: 2, faceDetectionError: nil),
            face(.infinity)
        ]
        // 顔を測れたフレームが過半数になるように、顔を6枚にする
        let faces: [SecondStageMeasurement] = (0..<6).map { face(Float(10 + $0)) }

        let result = try #require(grades(unmeasured + faces))

        #expect(result.prefix(5).allSatisfy { $0.score == 60 && !$0.isSegmentBest && $0.faceRank == nil })
        #expect(result.suffix(6).map(\.score) == [70, 76, 82, 88, 94, 100])
        #expect(result.suffix(6).allSatisfy { $0.faceRank != nil })
        #expect(result[10].isSegmentBest)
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
        // 30枚で区間は3つ。最初の区間は全部顔なし、残りの2区間は全部顔あり
        let earlyScene = [SecondStageMeasurement](repeating: noFace, count: 10)
        let lateScenes: [SecondStageMeasurement] = (0..<20).map { face(Float(10 + $0)) }

        let result = try #require(grades(earlyScene + lateScenes))

        #expect(result.prefix(10).allSatisfy { $0.score == 60 && !$0.isSegmentBest })
        #expect(result.filter(\.isSegmentBest).map(\.segmentIndex) == [1, 2])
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

struct SecondStageBrightnessTests {

    private func face(sharpness: Float, brightness: Float) -> SecondStageMeasurement {
        SecondStageFixtures.measurement(faceCount: 1, sharpness: sharpness, brightness: brightness)
    }

    @Test func quantileInterpolatesBetweenNeighbors() {
        let values: [Double] = [0, 10, 20, 30, 40, 50, 60, 70, 80]

        #expect(SecondStageScoring.quantile(0.25, ofSorted: values) == 20)
        #expect(SecondStageScoring.quantile(0.75, ofSorted: values) == 60)
        #expect(SecondStageScoring.quantile(0.5, ofSorted: [1, 2]) == 1.5)
        #expect(SecondStageScoring.quantile(0.75, ofSorted: [7]) == 7)
    }

    @Test func limitIsUpperQuartilePlusOneAndAHalfTimesTheMiddleSpread() {
        // 4分の1の境目は110と130なので、境目は 130 + 1.5 × 20 = 160
        let brightnesses: [Float] = [100, 105, 110, 115, 120, 125, 130, 135, 250]
        let measurements = brightnesses.map { face(sharpness: 10, brightness: $0) }

        #expect(SecondStageScoring.faceBrightnessLimit(measurements) == 160)
    }

    @Test func limitIgnoresFramesWithoutMeasuredFace() throws {
        let faces: [SecondStageMeasurement] = (0..<8).map { face(sharpness: 10, brightness: Float(100 + $0)) }
        let others: [SecondStageMeasurement] = [noFace, .imageUnavailable("x"), .probed(.renderFailed)]

        let limit = try #require(SecondStageScoring.faceBrightnessLimit(faces))
        #expect(SecondStageScoring.faceBrightnessLimit(faces + others) == limit)
    }

    @Test func limitIsJudgedFromEightFaces() {
        let eight: [SecondStageMeasurement] = (0..<8).map { face(sharpness: 10, brightness: Float(100 + $0)) }

        #expect(SecondStageScoring.faceBrightnessLimit(eight) != nil)
        #expect(SecondStageScoring.faceBrightnessLimit(Array(eight.dropLast())) == nil)
    }

    @Test func noFrameIsTooBrightWhenAllFacesHaveTheSameBrightness() throws {
        let measurements: [SecondStageMeasurement] = (0..<12).map { face(sharpness: Float(1 + $0), brightness: 123.4) }

        let result = try #require(grades(measurements))

        #expect(SecondStageScoring.faceBrightnessLimit(measurements) == Double(Float(123.4)))
        #expect(result.allSatisfy { !$0.isFaceTooBright })
    }

    @Test func faceWithInvalidBrightnessIsNeitherCountedNorExcluded() throws {
        // 明るさが測れなかった顔は境目の計算に入れず、明るすぎるとも判定しない
        let normal: [SecondStageMeasurement] = (0..<8).map { face(sharpness: Float(1 + $0), brightness: Float(100 + $0)) }
        let measurements = normal + [face(sharpness: 99, brightness: .nan)]

        let result = try #require(grades(measurements))

        #expect(SecondStageScoring.faceBrightnessLimit(measurements) == SecondStageScoring.faceBrightnessLimit(normal))
        #expect(!result[8].isFaceTooBright)
        #expect(result[8].isSegmentBest)
    }

    @Test func tooBrightFaceDoesNotTakeTheStarFromEquallySharpFace() throws {
        let brightnesses: [Float] = [100, 105, 110, 115, 120, 125, 130, 135]
        let normal: [SecondStageMeasurement] = brightnesses.enumerated().map { index, brightness in
            face(sharpness: Float(1 + index), brightness: brightness)
        }
        // 明るすぎるフレームを、同じ鮮明さ（8）の候補より前の時刻に置く
        let measurements = [face(sharpness: 8, brightness: 250)] + normal

        let result = try #require(grades(measurements))

        #expect(result[0].isFaceTooBright)
        #expect(!result[0].isSegmentBest)
        #expect(result[8].isSegmentBest)
        #expect(result[8].score == 100)
    }

    @Test func brightnessJudgementDoesNotDependOnInputOrder() throws {
        let measurements: [SecondStageMeasurement] = (0..<30).map { index in
            let sharpness = Float((index * 13) % 17)
            let brightness: Float = index == 11 ? 250 : Float(100 + (index * 7) % 30)
            return face(sharpness: sharpness, brightness: brightness)
        }
        let times = measurements.indices.map { time(Double($0)) }

        let forward = try #require(SecondStageScoring.grades(times: times, measurements: measurements))
        let reversed = try #require(
            SecondStageScoring.grades(times: times.reversed(), measurements: measurements.reversed())
        )

        #expect(forward == Array(reversed.reversed()))
        #expect(forward.filter(\.isFaceTooBright).count == 1)
    }

    @Test func noLimitWhenTooFewFacesWereMeasured() throws {
        // 顔が7枚では外れ値を判定しない。明るい1枚もふつうに順位が付く
        let normal: [SecondStageMeasurement] = (0..<6).map { face(sharpness: Float(1 + $0), brightness: 100) }
        let measurements = normal + [face(sharpness: 99, brightness: 250)]

        #expect(SecondStageScoring.faceBrightnessLimit(measurements) == nil)
        let result = try #require(grades(measurements))
        #expect(result[6].score == 100)
        #expect(result[6].isSegmentBest)
        #expect(result.allSatisfy { !$0.isFaceTooBright })
    }

    @Test func tooBrightFaceIsExcludedFromRankingAndStar() throws {
        // 9枚目だけ飛び抜けて明るい。鮮明さは最高だが、区間ベストにはしない
        let brightnesses: [Float] = [100, 105, 110, 115, 120, 125, 130, 135]
        let normal: [SecondStageMeasurement] = brightnesses.enumerated().map { index, brightness in
            face(sharpness: Float(1 + index), brightness: brightness)
        }

        let result = try #require(grades(normal + [face(sharpness: 99, brightness: 250)]))

        #expect(result[8].score == SecondStageScoring.tooBrightFaceScore)
        #expect(result[8].isFaceTooBright)
        #expect(!result[8].isSegmentBest)
        #expect(result[8].faceRank == nil)
        // 残りの8枚の中で順位を付ける
        #expect(result[7].score == 100)
        #expect(result[7].isSegmentBest)
        #expect(result[7].faceRank == 1)
        #expect(result[0].score == 70)
        #expect(result[0].faceRank == 8)
        #expect(result.prefix(8).allSatisfy { !$0.isFaceTooBright })
    }

    @Test func tooBrightFaceCountsAsMeasuredFace() throws {
        // 17枚のうち顔は9枚で、うち1枚は明るすぎる。明るすぎる顔も数えるので過半数になる
        let brightnesses: [Float] = [100, 105, 110, 115, 120, 125, 130, 135, 250]
        let faces = brightnesses.map { face(sharpness: 10, brightness: $0) }
        let others = [SecondStageMeasurement](repeating: noFace, count: 8)

        let result = try #require(grades(faces + others))

        #expect(result.filter(\.isFaceTooBright).count == 1)
    }

    @Test func faceExactlyAtTheLimitIsKept() throws {
        // 境目は160。ちょうど160のフレームは候補に残す
        let brightnesses: [Float] = [100, 105, 110, 115, 120, 125, 130, 135, 160]
        let measurements = brightnesses.map { face(sharpness: 10, brightness: $0) }

        #expect(SecondStageScoring.faceBrightnessLimit(measurements) == 160)
        let result = try #require(grades(measurements))
        #expect(result.allSatisfy { !$0.isFaceTooBright })
    }

    @Test func segmentWhoseOnlyFaceIsTooBrightHasNoStar() throws {
        // 前半の区間は顔が10枚。後半の区間は、明るすぎる顔が1枚と顔なしが9枚
        let earlyScene: [SecondStageMeasurement] = (0..<10).map {
            face(sharpness: Float(10 + $0), brightness: Float(100 + $0 * 5))
        }
        let lateScene = [face(sharpness: 30, brightness: 250)] + [SecondStageMeasurement](repeating: noFace, count: 9)

        let result = try #require(grades(earlyScene + lateScene))

        #expect(result[10].isFaceTooBright)
        #expect(result[10].score == SecondStageScoring.tooBrightFaceScore)
        #expect(result.suffix(10).allSatisfy { !$0.isSegmentBest })
        #expect(result.filter(\.isSegmentBest).count == 1)
    }
}
