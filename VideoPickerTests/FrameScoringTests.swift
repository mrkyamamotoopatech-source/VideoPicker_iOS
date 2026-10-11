//
//  FrameScoringTests.swift
//  VideoPickerTests
//

import Testing
@testable import VideoPicker

/// テスト用の輝度グリッド（FrameScoring.gridSize四方）
private enum LuminanceGrid {
    static let size = FrameScoring.gridSize

    /// 全面が同じ輝度
    static func uniform(_ value: Double) -> [Double] {
        [Double](repeating: value, count: size * size)
    }

    /// 0と1が1画素ごとに入れ替わる市松模様
    static func checkerboard() -> [Double] {
        (0..<size * size).map { index in
            (index / size + index % size).isMultiple(of: 2) ? 1.0 : 0.0
        }
    }
}

struct FrameMeasurementsTests {

    @Test func uniformGrayHasNoContrastSharpnessOrOverexposure() {
        let measurements = FrameScoring.measurements(luminance: LuminanceGrid.uniform(0.5))

        #expect(measurements.averageLuminance == 0.5)
        #expect(measurements.contrast == 0)
        #expect(measurements.sharpness == 0)
        #expect(measurements.overexposedRatio == 0)
        #expect(measurements.heuristicPersonScore == 0.2)
    }

    @Test func checkerboardSaturatesContrastAndSharpness() {
        let measurements = FrameScoring.measurements(luminance: LuminanceGrid.checkerboard())

        #expect(measurements.averageLuminance == 0.5)
        #expect(measurements.contrast == 1)
        #expect(measurements.sharpness == 1)
        #expect(measurements.overexposedRatio == 0.5)
    }

    @Test func fullyWhiteFrameIsEntirelyOverexposed() {
        let measurements = FrameScoring.measurements(luminance: LuminanceGrid.uniform(1.0))

        #expect(measurements.overexposedRatio == 1)
        // 中央の有効画素（白飛び・黒つぶれ以外）が半分に満たないので人物らしさは最低評価
        #expect(measurements.heuristicPersonScore == 0.1)
    }
}

struct OverexposurePenaltyTests {

    @Test func noPenaltyUpToTenPercent() {
        #expect(FrameScoring.overexposurePenalty(overexposedRatio: 0) == 0)
        #expect(FrameScoring.overexposurePenalty(overexposedRatio: 0.1) == 0)
    }

    // 現行仕様の固定: 20%ちょうどは軽い減点（0.1）で、20%を超えると割合どおり（0.2〜）に跳ね上がる
    @Test func halvedPenaltyBetweenTenAndTwentyPercent() {
        #expect(FrameScoring.overexposurePenalty(overexposedRatio: 0.15) == 0.075)
        #expect(FrameScoring.overexposurePenalty(overexposedRatio: 0.2) == 0.1)
    }

    @Test func fullPenaltyAboveTwentyPercentIsCapped() {
        #expect(FrameScoring.overexposurePenalty(overexposedRatio: 0.25) == 0.25)
        #expect(FrameScoring.overexposurePenalty(overexposedRatio: 0.9) == 0.8)
    }
}

/// 切り出し前の採点（VideoScoringViewModel.fallbackScore / score）と同じ点数になることを固定する
struct FrameScoreBreakdownTests {

    private func breakdown(
        _ luminance: [Double],
        mode: ScoringMode,
        faceAnalysis: FrameFaceAnalysis? = nil
    ) -> FrameScoreBreakdown {
        FrameScoring.breakdown(
            measurements: FrameScoring.measurements(luminance: luminance),
            mode: mode,
            faceAnalysis: faceAnalysis
        )
    }

    /// 1項目だけ値を持つ測定値を作る
    private func measurements(
        luminance: Double = 0,
        contrast: Double = 0,
        sharpness: Double = 0,
        person: Double = 0
    ) -> FrameMeasurements {
        FrameMeasurements(
            averageLuminance: luminance,
            contrast: contrast,
            sharpness: sharpness,
            overexposedRatio: 0,
            heuristicPersonScore: person
        )
    }

    private func quality(_ measurements: FrameMeasurements, mode: ScoringMode) -> Double {
        FrameScoring.breakdown(measurements: measurements, mode: mode, faceAnalysis: nil).quality
    }

    private func isClose(_ actual: Double, _ expected: Double) -> Bool {
        abs(actual - expected) < 1e-9
    }

    // 品質の式の重みを項目ごとに固定する（重みの取り違えを検出するため）
    @Test func personModeWeighsEachMeasurementSeparately() {
        #expect(isClose(quality(measurements(luminance: 1), mode: .person), 0.10))
        #expect(isClose(quality(measurements(contrast: 1), mode: .person), 0.15))
        #expect(isClose(quality(measurements(sharpness: 1), mode: .person), 0.55))
        #expect(isClose(quality(measurements(person: 1), mode: .person), 0.20))
    }

    @Test func sceneryModeWeighsEachMeasurementSeparately() {
        #expect(isClose(quality(measurements(luminance: 1), mode: .scenery), 0.4))
        #expect(isClose(quality(measurements(contrast: 1), mode: .scenery), 0.4))
        #expect(isClose(quality(measurements(sharpness: 1), mode: .scenery), 0.2))
        #expect(isClose(quality(measurements(person: 1), mode: .scenery), 0))
    }

    @Test func uniformGrayScoresAsBefore() {
        #expect(breakdown(LuminanceGrid.uniform(0.5), mode: .person).frameScore == 59)
        #expect(breakdown(LuminanceGrid.uniform(0.5), mode: .scenery).frameScore == 64)
    }

    @Test func checkerboardScoresAsBefore() {
        #expect(breakdown(LuminanceGrid.checkerboard(), mode: .person).frameScore == 72)
        #expect(breakdown(LuminanceGrid.checkerboard(), mode: .scenery).frameScore == 91)
    }

    @Test func fullyWhiteFrameScoresAsBefore() {
        #expect(breakdown(LuminanceGrid.uniform(1.0), mode: .person).frameScore == 56)
        #expect(breakdown(LuminanceGrid.uniform(1.0), mode: .scenery).frameScore == 73)
    }

    @Test func overexposurePenaltyAppliesOnlyInPersonMode() {
        let person = breakdown(LuminanceGrid.checkerboard(), mode: .person)
        let scenery = breakdown(LuminanceGrid.checkerboard(), mode: .scenery)

        #expect(person.overexposurePenalty == 0.5)
        #expect(scenery.overexposurePenalty == 0)
    }

    @Test func sharpFaceRaisesPersonScore() {
        let face = FrameFaceAnalysis(hasFace: true, faceSharpness: PersonScoring.sharpnessGoodThreshold)

        let result = breakdown(LuminanceGrid.uniform(0.5), mode: .person, faceAnalysis: face)

        #expect(result.personScore == 1.0)
        #expect(result.frameScore == 66)
    }

    @Test func keepsFaceAnalysisForDisplay() {
        let face = FrameFaceAnalysis(hasFace: true, faceSharpness: 123)

        let result = breakdown(LuminanceGrid.uniform(0.5), mode: .person, faceAnalysis: face)

        #expect(result.faceAnalysis == face)
    }
}

struct ScoreSummaryTextTests {

    @Test func reportsZeroCountWhenThereAreNoScores() {
        #expect(VideoScoringViewModel.scoreSummaryText([]) == "点数: 0件")
    }

    @Test func reportsCountTotalAverageAndRange() {
        // 合計 280、平均 93.33… → 93.3
        let summary = VideoScoringViewModel.scoreSummaryText([91, 96, 93])

        #expect(summary == "点数: 3件 合計 280 平均 93.3 最小 91 最大 96")
    }

    @Test func reportsSingleScoreAsBothMinimumAndMaximum() {
        #expect(VideoScoringViewModel.scoreSummaryText([72]) == "点数: 1件 合計 72 平均 72.0 最小 72 最大 72")
    }
}
