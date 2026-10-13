//
//  SecondStageTests.swift
//  VideoPickerTests
//

import CoreMedia
import Testing
import UIKit
@testable import VideoPicker

private struct ImageLoadingError: Error {}

/// 進捗として渡された枚数の記録
private actor ProgressRecorder {
    private(set) var counts: [Int] = []

    func record(_ count: Int) {
        counts.append(count)
    }
}

/// 取り出しを要求された時刻の記録（別のタスクから呼ばれるのでactorにする）
private actor LoadRecorder {
    private(set) var seconds: [Double] = []

    func record(_ time: CMTime) {
        seconds.append(time.seconds)
    }
}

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
        let recorder = LoadRecorder()

        let run = await SecondStageRunner.run(
            times: [time(1), time(2), time(3)],
            loadImage: { requested in
                await recorder.record(requested)
                return image
            },
            measure: { _ in .renderFailed }
        )

        #expect(await recorder.seconds == [1, 2, 3])
        #expect(run?.isStoppedEarly == false)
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

    @Test func stopsEarlyAndFillsTheRestAsNotMeasured() async throws {
        let image = try #require(TestImages.flat().cgImage)
        let recorder = LoadRecorder()

        // 2枚測ったら打ち切る
        let run = try #require(
            await SecondStageRunner.run(
                times: (1...6).map { time(Double($0)) },
                loadImage: { requested in
                    await recorder.record(requested)
                    return image
                },
                measure: { _ in .renderFailed },
                shouldStop: { $0.count >= 2 }
            )
        )

        #expect(run.isStoppedEarly)
        #expect(run.measurements.count == 6)
        #expect(run.measurements.prefix(2) == [.probed(.renderFailed), .probed(.renderFailed)])
        #expect(run.measurements.suffix(4).allSatisfy { $0 == .notMeasured })
        // 先読みは1枚だけなので、取り出しを要求するのは3枚目まで
        #expect(await recorder.seconds.count <= 3)
    }

    @Test func reportsProgressAfterEachFrame() async throws {
        let image = try #require(TestImages.flat().cgImage)
        let recorder = ProgressRecorder()

        _ = await SecondStageRunner.run(
            times: [time(1), time(2), time(3)],
            loadImage: { requested in
                if requested.seconds == 2 { throw ImageLoadingError() }
                return image
            },
            measure: { _ in .renderFailed },
            onProgress: { await recorder.record($0) }
        )

        // 画像を取り出せなかったフレームも、終えた枚数に数える
        #expect(await recorder.counts == [1, 2, 3])
    }

    @Test func doesNotStopAfterTheLastFrame() async throws {
        let image = try #require(TestImages.flat().cgImage)

        let run = try #require(
            await SecondStageRunner.run(
                times: [time(1), time(2)],
                loadImage: { _ in image },
                measure: { _ in .renderFailed },
                shouldStop: { $0.count >= 2 }
            )
        )

        // 最後の1枚まで測り終えていれば、打ち切りにはしない
        #expect(!run.isStoppedEarly)
        #expect(run.measurements.count == 2)
    }

    @Test func returnsEmptyRunForNoFrames() async throws {
        let image = try #require(TestImages.flat().cgImage)

        let run = await SecondStageRunner.run(times: [], loadImage: { _ in image }, measure: { _ in .renderFailed })

        #expect(run?.measurements.isEmpty == true)
        #expect(run?.imageLoadingDuration == 0)
        #expect(run?.measuringDuration == 0)
        #expect(run?.isStoppedEarly == false)
    }
}

struct SecondStageMeasurementTests {

    @Test func faceIsAvailableOnlyWhenMeasured() {
        #expect(measurement(faceCount: 1).face != nil)
        #expect(measurement(faceCount: 0).face == nil)
        #expect(SecondStageMeasurement.imageUnavailable("x").face == nil)
    }

    @Test func notMeasuredFrameHasNoFaceInformation() {
        let measurement = SecondStageMeasurement.notMeasured

        #expect(measurement.face == nil)
        #expect(!measurement.hasNoFace)
        #expect(measurement.detectedFaceCount == nil)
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

    @Test func countsFramesSkippedByEarlyStopSeparately() {
        let measurements: [SecondStageMeasurement] = [
            measurement(faceCount: 0),
            measurement(faceCount: 0),
            .notMeasured,
            .notMeasured,
            .notMeasured
        ]

        #expect(SecondStageSummary.lines(measurements) == ["対象 5件: 顔あり 0 / 顔なし 2 / 測定できず 0 / 打ち切りで未測定 3"])
        #expect(SecondStageSummary.text(for: .notMeasured) == "未測定（結果が変わらないと確定して打ち切り）")
    }

    @Test func describesDurationWithOverlap() {
        let run = SecondStageRun(
            measurements: [],
            imageLoadingDuration: 26.4,
            measuringDuration: 12.8,
            elapsedDuration: 27.04,
            isStoppedEarly: false
        )

        #expect(SecondStageSummary.durationText(run) == "27.0秒（重ねて実行。画像の取り出し待ちの合計 26.4秒、測定の合計 12.8秒）")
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

    private func run(_ measurements: [SecondStageMeasurement], isStoppedEarly: Bool = false) -> SecondStageRun {
        SecondStageRun(
            measurements: measurements,
            imageLoadingDuration: 2,
            measuringDuration: 4,
            elapsedDuration: 5,
            isStoppedEarly: isStoppedEarly
        )
    }

    private func frames(scores: [Int]) -> [ScoredFrame] {
        scores.enumerated().map { index, score in
            ScoredFrame(image: UIImage(), time: time(Double(index + 1)), score: score)
        }
    }

    private let probeTimings = FrameProbeTimings(faceDetection: 1.5, measuring: 2.5)

    @Test func logOfAppliedRunListsTimingsSummaryAndRegradedFrames() {
        let measurements = [measurement(faceCount: 1, sharpness: 30), measurement(faceCount: 0)]
        let frames = frames(scores: [94, 96])
        let grades = [
            SecondStageGrade(score: 100, isSegmentBest: true, segmentIndex: 0, faceRank: 1),
            SecondStageGrade(score: 60, isSegmentBest: false, segmentIndex: 0, faceRank: nil)
        ]

        let lines = SecondStageSummary.logLines(
            run: run(measurements),
            frames: frames,
            grades: grades,
            probeTimings: probeTimings
        )

        // 見出し3行、集計6行、かたまり4行、反映2行、フレーム2行
        #expect(lines.count == 17)
        #expect(lines[0] == "🔬 [二段目]")
        #expect(lines[1] == "  時間: 5.0秒（重ねて実行。画像の取り出し待ちの合計 2.0秒、測定の合計 4.0秒）")
        #expect(lines[2] == "  測定の内訳: 顔の検出 1.5秒、鮮明さなどの計算 2.5秒")
        #expect(lines[3] == "  対象 2件: 顔あり 1 / 顔なし 1 / 測定できず 0")
        #expect(lines[9].hasPrefix("  かたまり（"))
        #expect(lines[13] == "  顔の明るさの境目: 判定なし（顔を測れたフレームが少ない） 超えたフレーム 0枚（区間ベストの候補から外す）")
        #expect(lines[14] == "  反映: あり 区間ベスト 1枚 点数: 2件 合計 160 平均 80.0 最小 60 最大 100")
        let firstFrameLine = "  \(frames[0].timeLabel) 一段目94 → 100 区間1 顔1位 ★ | "
            + SecondStageSummary.text(for: measurements[0])
        #expect(lines[15] == firstFrameLine)
        #expect(lines[16] == "  \(frames[1].timeLabel) 一段目96 → 60 区間1 顔を測れず | 顔なし")
    }

    @Test func logOfDeduplicatedRunMarksRemovedFrames() {
        let measurements = [measurement(faceCount: 1, sharpness: 30), measurement(faceCount: 0)]
        let frames = frames(scores: [94, 96])
        let grades = [
            SecondStageGrade(score: 100, isSegmentBest: true, segmentIndex: 0, faceRank: 1),
            SecondStageGrade(score: 60, isSegmentBest: false, segmentIndex: 0, faceRank: nil)
        ]

        let lines = SecondStageSummary.logLines(
            run: run(measurements),
            frames: frames,
            grades: grades,
            probeTimings: probeTimings,
            keptIndices: [0]
        )

        // 見出し3行、集計6行、かたまり4行、反映2行、整理1行、フレーム2行
        #expect(lines.count == 18)
        #expect(lines[15] == "  整理: 2枚 → 1枚（間隔0.10秒以内・長さ0.5秒までのかたまりごとに1枚。区間ベストは必ず残す）")
        #expect(lines[16].hasPrefix("  \(frames[0].timeLabel) 一段目94 → 100 区間1 顔1位 ★ | "))
        #expect(lines[17] == "  \(frames[1].timeLabel) 一段目96 → 60 区間1 顔を測れず（整理で外す） | 顔なし")
    }

    @Test func logOfUnappliedRunKeepsFirstStageScores() {
        let measurements = [measurement(faceCount: 0), measurement(faceCount: 0)]
        let frames = frames(scores: [94, 96])

        let lines = SecondStageSummary.logLines(
            run: run(measurements),
            frames: frames,
            grades: nil,
            probeTimings: probeTimings
        )

        // 見出し3行、集計1行、かたまり4行、反映1行、フレーム2行
        #expect(lines.count == 11)
        #expect(lines[8] == "  反映: なし（顔を測れたフレームが過半数に届かないため、一段目の結果のまま）")
        #expect(lines[9] == "  \(frames[0].timeLabel) 一段目94 | 顔なし")
        #expect(lines[10] == "  \(frames[1].timeLabel) 一段目96 | 顔なし")
    }

    @Test func logOfRunStoppedEarlyShowsSkippedFrames() {
        let measurements: [SecondStageMeasurement] = [measurement(faceCount: 0), .notMeasured]
        let frames = frames(scores: [94, 96])

        let lines = SecondStageSummary.logLines(
            run: run(measurements, isStoppedEarly: true),
            frames: frames,
            grades: nil,
            probeTimings: probeTimings
        )

        #expect(lines[3] == "  対象 2件: 顔あり 0 / 顔なし 1 / 測定できず 0 / 打ち切りで未測定 1")
        #expect(lines[10] == "  \(frames[1].timeLabel) 一段目96 | 未測定（結果が変わらないと確定して打ち切り）")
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
