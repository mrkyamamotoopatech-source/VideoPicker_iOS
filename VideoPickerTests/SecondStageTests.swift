//
//  SecondStageTests.swift
//  VideoPickerTests
//

import CoreMedia
import Testing
import UIKit
@testable import VideoPicker

private struct ImageLoadingError: Error {}

private func time(_ seconds: Double) -> CMTime {
    CMTime(seconds: seconds, preferredTimescale: 600)
}

private func measurement(faceCount: Int, faceHeight: CGFloat = 100, sharpness: Float = 10) -> SecondStageMeasurement {
    SecondStageFixtures.measurement(faceCount: faceCount, faceHeight: faceHeight, sharpness: sharpness)
}

private func unmeasured(detectedFaceCount: Int, faceDetectionError: String?) -> SecondStageMeasurement {
    SecondStageFixtures.unmeasured(detectedFaceCount: detectedFaceCount, faceDetectionError: faceDetectionError)
}

struct SecondStageRunnerTests {

    @Test func measuresEveryFrameInTheGivenOrder() async throws {
        let image = try #require(TestImages.flat().cgImage)
        var loadedSeconds: [Double] = []

        let run = await SecondStageRunner.run(
            times: [time(1), time(2), time(3)],
            loadImage: { requested in
                loadedSeconds.append(requested.seconds)
                return image
            },
            measure: { _ in .renderFailed }
        )

        #expect(loadedSeconds == [1, 2, 3])
        #expect(run?.measurements == [.probed(.renderFailed), .probed(.renderFailed), .probed(.renderFailed)])
    }

    @Test func recordsFrameWhoseImageCannotBeLoadedAndContinues() async throws {
        let image = try #require(TestImages.flat().cgImage)

        let run = await SecondStageRunner.run(
            times: [time(1), time(2)],
            loadImage: { requested in
                if requested.seconds == 1 { throw ImageLoadingError() }
                return image
            },
            measure: { _ in .renderFailed }
        )

        let measurements = try #require(run?.measurements)
        #expect(measurements.count == 2)
        #expect(measurements.first == .imageUnavailable(String(describing: ImageLoadingError())))
        #expect(measurements.last == .probed(.renderFailed))
    }

    @Test func returnsNilWhenMeasurementIsCancelled() async throws {
        let image = try #require(TestImages.flat().cgImage)

        let run = await SecondStageRunner.run(
            times: [time(1)],
            loadImage: { _ in image },
            measure: { _ in nil }
        )

        #expect(run == nil)
    }

    @Test func returnsNilWhenImageLoadingIsCancelled() async throws {
        let run = await SecondStageRunner.run(
            times: [time(1)],
            loadImage: { _ in throw CancellationError() },
            measure: { _ in .renderFailed }
        )

        #expect(run == nil)
    }

    @Test func returnsEmptyRunForNoFrames() async throws {
        let image = try #require(TestImages.flat().cgImage)

        let run = await SecondStageRunner.run(times: [], loadImage: { _ in image }, measure: { _ in .renderFailed })

        #expect(run?.measurements.isEmpty == true)
        #expect(run?.totalDuration == 0)
    }
}

struct SecondStageMeasurementTests {

    @Test func faceIsAvailableOnlyWhenMeasured() {
        #expect(measurement(faceCount: 1).face != nil)
        #expect(measurement(faceCount: 0).face == nil)
        #expect(SecondStageMeasurement.imageUnavailable("x").face == nil)
    }

    @Test func noFaceMeansDetectionSucceededWithZeroFaces() {
        #expect(measurement(faceCount: 0).hasNoFace)
        #expect(!measurement(faceCount: 2).hasNoFace)
        #expect(!SecondStageMeasurement.probed(.renderFailed).hasNoFace)
        #expect(!SecondStageMeasurement.imageUnavailable("x").hasNoFace)
    }

    @Test func detectionFailureIsNotTreatedAsNoFace() {
        let failed = unmeasured(detectedFaceCount: 0, faceDetectionError: "error")

        #expect(!failed.hasNoFace)
        #expect(failed.detectedFaceCount == nil)
    }
}

struct ScoredFrameSecondStageTests {

    @Test func attachingMeasurementKeepsIdentityScoreAndFlag() {
        let frame = ScoredFrame(image: UIImage(), time: time(1), score: 94).withSegmentBest(true)

        let measured = frame.withSecondStage(.probed(.renderFailed))

        #expect(measured.id == frame.id)
        #expect(measured.score == 94)
        #expect(measured.isSegmentBest)
        #expect(measured.secondStage == .probed(.renderFailed))
    }

    @Test func applyingGradeReplacesOnlyScoreAndFlag() {
        let frame = ScoredFrame(image: UIImage(), time: time(1), score: 94)
            .withSegmentBest(true)
            .withSecondStage(.probed(.renderFailed))
        let grade = SecondStageGrade(score: 70, isSegmentBest: false, segmentIndex: 0, faceRank: 3)

        let graded = frame.withSecondStageGrade(grade)

        #expect(graded.id == frame.id)
        #expect(graded.time == frame.time)
        #expect(graded.secondStage == .probed(.renderFailed))
        #expect(graded.score == 70)
        #expect(!graded.isSegmentBest)
    }
}

struct SecondStageSummaryTests {

    @Test func medianOfOddAndEvenCounts() {
        #expect(SecondStageSummary.median([3, 1, 2]) == 2)
        #expect(SecondStageSummary.median([4, 1, 2, 3]) == 2.5)
        #expect(SecondStageSummary.median([]) == nil)
    }

    @Test func summarizesCountsAndRanges() {
        let measurements: [SecondStageMeasurement] = [
            measurement(faceCount: 1, faceHeight: 100, sharpness: 10),
            measurement(faceCount: 2, faceHeight: 200, sharpness: 30),
            measurement(faceCount: 1, faceHeight: 150, sharpness: 20),
            measurement(faceCount: 0),
            .imageUnavailable("x")
        ]

        let lines = SecondStageSummary.lines(measurements)

        #expect(lines == [
            "対象 5件: 顔あり 3 / 顔なし 1 / 測定できず 1",
            "顔の鮮明さ: 最小 10.0 中央値 20.0 最大 30.0",
            "顔の高さ(px): 最小 100 中央値 150 最大 200",
            "顔の高さ(画面比%): 最小 10.0 中央値 10.0 最大 10.0",
            "顔の明るさ: 最小 100.0 中央値 100.0 最大 100.0",
            "顔の数: 1件 2枚 / 2件以上 1枚"
        ])
    }

    @Test func summarizesOnlyCountsWhenNoFaceWasMeasured() {
        let lines = SecondStageSummary.lines([measurement(faceCount: 0)])

        #expect(lines == ["対象 1件: 顔あり 0 / 顔なし 1 / 測定できず 0"])
    }

    @Test func countsUnmeasuredFramesAsFailed() {
        let measurements: [SecondStageMeasurement] = [
            unmeasured(detectedFaceCount: 0, faceDetectionError: "error"),
            unmeasured(detectedFaceCount: 1, faceDetectionError: nil),
            .probed(.renderFailed)
        ]

        #expect(SecondStageSummary.lines(measurements) == ["対象 3件: 顔あり 0 / 顔なし 0 / 測定できず 3"])
    }

    @Test func describesUnmeasuredFaces() {
        #expect(SecondStageSummary.text(for: unmeasured(detectedFaceCount: 0, faceDetectionError: "error"))
            == "顔の検出に失敗（error）")
        #expect(SecondStageSummary.text(for: unmeasured(detectedFaceCount: 2, faceDetectionError: nil))
            == "顔2件（測定できず）")
    }

    @Test func listsAtMostThreeFaceHeights() {
        let text = SecondStageSummary.text(for: measurement(faceCount: 5))

        #expect(text.contains("顔5件（高さの画面比 10.0% / 2.0% / 2.0% / …）"))
    }

    @Test func describesRegrading() {
        let best = SecondStageGrade(score: 100, isSegmentBest: true, segmentIndex: 2, faceRank: 1)
        let second = SecondStageGrade(score: 97, isSegmentBest: false, segmentIndex: 2, faceRank: 2)
        let noFace = SecondStageGrade(score: 60, isSegmentBest: false, segmentIndex: 9, faceRank: nil)

        #expect(SecondStageSummary.gradeText(firstStageScore: 94, grade: best) == "一段目94 → 100 区間3 顔1位 ★")
        #expect(SecondStageSummary.gradeText(firstStageScore: 94, grade: second) == "一段目94 → 97 区間3 顔2位")
        #expect(SecondStageSummary.gradeText(firstStageScore: 96, grade: noFace) == "一段目96 → 60 区間10 顔を測れず")

        let tooBright = SecondStageGrade(
            score: 70,
            isSegmentBest: false,
            segmentIndex: 9,
            faceRank: nil,
            isFaceTooBright: true
        )
        #expect(SecondStageSummary.gradeText(firstStageScore: 94, grade: tooBright) == "一段目94 → 70 区間10 顔が明るすぎ")
    }

    @Test func describesEachKindOfMeasurement() {
        #expect(SecondStageSummary.text(for: measurement(faceCount: 0)) == "顔なし")
        #expect(SecondStageSummary.text(for: measurement(faceCount: 2, faceHeight: 120, sharpness: 15.4))
            == "顔2件（高さの画面比 10.0% / 2.0%）最大の顔 80×120px 鮮明さ 15.4 大きさを揃えた鮮明さ 15.4"
                + " 明るさ 100.0 白飛び 0.0% 色の飽和 0.0%")
        #expect(SecondStageSummary.text(for: .probed(.renderFailed)) == "画像を描画できない")
        #expect(SecondStageSummary.text(for: .imageUnavailable("x")) == "画像を取り出せない（x）")
    }
}
