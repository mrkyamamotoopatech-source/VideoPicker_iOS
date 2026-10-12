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

/// テスト用の測定結果。顔の数と、最大の顔の高さ・鮮明さだけを変える
private func measurement(faceCount: Int, faceHeight: CGFloat = 100, sharpness: Float = 10) -> SecondStageMeasurement {
    let face = OriginalFrameProbe.Face(
        boundingBox: CGRect(x: 0, y: 0, width: 0.1, height: 0.1),
        pixelSize: CGSize(width: 80, height: faceHeight),
        sharpness: sharpness,
        sizeNormalizedSharpness: sharpness,
        overexposedRatio: 0,
        saturatedRatio: 0,
        meanLuminance: 100,
        captureQuality: nil
    )
    let probe = OriginalFrameProbe(
        pixelSize: CGSize(width: 3840, height: 2160),
        saturatedRatio: 0,
        wholeSharpness: 500,
        detectedFaceCount: faceCount,
        faceHeightRatios: faceCount > 0 ? [0.1] + [Double](repeating: 0.02, count: faceCount - 1) : [],
        face: faceCount > 0 ? face : nil
    )
    return .probed(.computed(probe, faceDetectionError: nil))
}

/// 顔を測れなかった結果。検出の失敗（errorあり）と、検出はできたが測れなかった場合（detectedFaceCountが1以上）
private func unmeasured(detectedFaceCount: Int, faceDetectionError: String?) -> SecondStageMeasurement {
    let probe = OriginalFrameProbe(
        pixelSize: CGSize(width: 100, height: 100),
        saturatedRatio: 0,
        wholeSharpness: 0,
        detectedFaceCount: detectedFaceCount,
        faceHeightRatios: [Double](repeating: 0.05, count: detectedFaceCount),
        face: nil
    )
    return .probed(.computed(probe, faceDetectionError: faceDetectionError))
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

    @Test func describesEachKindOfMeasurement() {
        #expect(SecondStageSummary.text(for: measurement(faceCount: 0)) == "顔なし")
        #expect(SecondStageSummary.text(for: measurement(faceCount: 2, faceHeight: 120, sharpness: 15.4))
            == "顔2件（高さの画面比 10.0% / 2.0%）最大の顔 80×120px 鮮明さ 15.4 大きさを揃えた鮮明さ 15.4")
        #expect(SecondStageSummary.text(for: .probed(.renderFailed)) == "画像を描画できない")
        #expect(SecondStageSummary.text(for: .imageUnavailable("x")) == "画像を取り出せない（x）")
    }
}
