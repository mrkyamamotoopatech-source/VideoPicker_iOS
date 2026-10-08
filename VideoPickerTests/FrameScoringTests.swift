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
        faceAnalysis: FrameFaceAnalysis? = nil,
        videoScore: Int? = nil
    ) -> FrameScoreBreakdown {
        FrameScoring.breakdown(
            measurements: FrameScoring.measurements(luminance: luminance),
            mode: mode,
            faceAnalysis: faceAnalysis,
            videoScore: videoScore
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
        FrameScoring.breakdown(measurements: measurements, mode: mode, faceAnalysis: nil, videoScore: nil).quality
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

    @Test func finalScoreIsFrameScoreUntilVideoScoreArrives() {
        let result = breakdown(LuminanceGrid.checkerboard(), mode: .person, videoScore: nil)

        #expect(result.videoScore == nil)
        #expect(result.finalScore == 72)
    }

    @Test func finalScoreBlendsVideoAndFrameScores() {
        // 80 × 0.7 + 72 × 0.3 = 77.6 → 78
        let result = breakdown(LuminanceGrid.checkerboard(), mode: .person, videoScore: 80)

        #expect(result.videoScore == 80)
        #expect(result.finalScore == 78)
    }

    @Test func keepsFaceAnalysisForDisplay() {
        let face = FrameFaceAnalysis(hasFace: true, faceSharpness: 123)

        let result = breakdown(LuminanceGrid.uniform(0.5), mode: .person, faceAnalysis: face)

        #expect(result.faceAnalysis == face)
    }
}

struct VideoScoreBreakdownTests {

    private func scores(_ value: Float) -> [String: Float] {
        Dictionary(uniqueKeysWithValues: VideoScoring.metricIDs.map { ($0, value) })
    }

    @Test func allPerfectMetricsGiveFullScore() {
        #expect(VideoScoring.weightedScore(scores: scores(1), mode: .person) == 100)
        #expect(VideoScoring.weightedScore(scores: scores(1), mode: .scenery) == 100)
    }

    @Test func weightsDependOnMode() {
        let onlyPersonBlur = scores(0).merging(["person_blur": 1]) { _, new in new }

        #expect(VideoScoring.weightedScore(scores: onlyPersonBlur, mode: .person) == 50)
        #expect(VideoScoring.weightedScore(scores: onlyPersonBlur, mode: .scenery) == 2)
    }

    // 指標を1つだけ満点にしたときの点数で、モードごとの重みを固定する
    @Test(arguments: [
        ("sharpness", 15, 40),
        ("motion_blur", 20, 10),
        ("exposure", 10, 40),
        ("noise", 5, 8),
        ("person_blur", 50, 2)
    ])
    func eachMetricHasItsOwnWeight(id: String, personScore: Int, sceneryScore: Int) {
        let onlyOne = scores(0).merging([id: 1]) { _, new in new }

        #expect(VideoScoring.weightedScore(scores: onlyOne, mode: .person) == personScore)
        #expect(VideoScoring.weightedScore(scores: onlyOne, mode: .scenery) == sceneryScore)
    }

    @Test(arguments: [ScoringMode.person, ScoringMode.scenery])
    func weightsCoverEveryMetricAndSumToOne(mode: ScoringMode) {
        let weights = VideoScoring.weights(for: mode)

        #expect(Set(weights.keys) == Set(VideoScoring.metricIDs))
        #expect(abs(weights.values.reduce(0, +) - 1) < 1e-5)
    }

    @Test func outOfRangeScoresAreClamped() {
        #expect(VideoScoring.weightedScore(scores: scores(5), mode: .person) == 100)
        #expect(VideoScoring.weightedScore(scores: scores(-1), mode: .person) == 0)
    }

    @Test func returnsNilWhenAMetricIsMissing() {
        let missingNoise = scores(1).filter { $0.key != "noise" }

        #expect(VideoScoring.weightedScore(scores: missingNoise, mode: .person) == nil)
    }

    @Test func breakdownListsEveryMetricWithItsWeight() {
        let measured = VideoScoring.metricIDs.map { (id: $0, score: Float(1), raw: Float(3)) }

        let result = VideoScoring.breakdown(metrics: measured, mode: .person)

        #expect(result.weightedScore == 100)
        #expect(result.metrics.map(\.id) == VideoScoring.metricIDs)
        #expect(result.metrics.first { $0.id == "person_blur" }?.weight == 0.5)
        #expect(result.metrics.allSatisfy { $0.raw == 3 })
    }
}
