//
//  ScoringProgressTests.swift
//  VideoPickerTests
//

import CoreGraphics
import Testing
@testable import VideoPicker

struct ScoringProgressTests {

    @Test func longerVideoGivesTheFirstStageALargerShare() {
        let long = ScoringProgress.firstStageShare(estimatedFrameCount: 12880, secondStageFrameCount: 200)
        let short = ScoringProgress.firstStageShare(estimatedFrameCount: 2101, secondStageFrameCount: 200)

        #expect(abs(long - 0.801) < 0.001)
        #expect(abs(short - 0.396) < 0.001)
    }

    @Test func secondStageFrameCountIsCappedByTheVideoFrameCount() {
        // 100フレームの動画では、二段目で測るのも100枚まで
        let share = ScoringProgress.firstStageShare(estimatedFrameCount: 100, secondStageFrameCount: 200)

        #expect(abs(share - 1.0 / 17.0) < 0.0001)
    }

    @Test func usesFallbackShareWhenFrameCountIsUnknown() {
        #expect(ScoringProgress.firstStageShare(estimatedFrameCount: 0, secondStageFrameCount: 200) == 0.7)
        #expect(ScoringProgress.firstStageShare(estimatedFrameCount: .nan, secondStageFrameCount: 200) == 0.7)
    }

    @Test func firstStageUsesTheWholeBarWithoutSecondStage() {
        #expect(ScoringProgress.firstStage(fraction: 0.5, share: 1) == 0.5)
        #expect(ScoringProgress.firstStage(fraction: 1, share: 1) == 1)
    }

    @Test func firstStageStopsAtItsShare() {
        #expect(ScoringProgress.firstStage(fraction: 1, share: 0.75) == 0.75)
        #expect(ScoringProgress.firstStage(fraction: 0.5, share: 0.5) == 0.25)
        // 動画の長さより先の時刻が来ても、割り当てを超えない
        #expect(ScoringProgress.firstStage(fraction: 1.2, share: 0.75) == 0.75)
        #expect(ScoringProgress.firstStage(fraction: -1, share: 0.75) == 0)
    }

    @Test func secondStageContinuesFromTheFirstStageShare() {
        #expect(ScoringProgress.secondStage(measuredCount: 0, frameCount: 200, firstStageShare: 0.75) == 0.75)
        #expect(ScoringProgress.secondStage(measuredCount: 100, frameCount: 200, firstStageShare: 0.5) == 0.75)
        #expect(ScoringProgress.secondStage(measuredCount: 200, frameCount: 200, firstStageShare: 0.75) == 1)
    }

    @Test func secondStageHandlesEmptyOrExcessCounts() {
        #expect(ScoringProgress.secondStage(measuredCount: 0, frameCount: 0, firstStageShare: 0.5) == 0.5)
        #expect(ScoringProgress.secondStage(measuredCount: 300, frameCount: 200, firstStageShare: 0.5) == 1)
    }

    @Test func secondStageFrameCostMatchesTheMeasuredResolutions() {
        let fourK = ScoringProgress.secondStageFrameCost(naturalSize: CGSize(width: 3840, height: 2160))
        let fullHD = ScoringProgress.secondStageFrameCost(naturalSize: CGSize(width: 1920, height: 1080))

        #expect(abs(fourK - 16.0) < 0.0001)
        #expect(abs(fullHD - 6.7) < 0.0001)
    }

    @Test func secondStageFrameCostGrowsBetweenTheMeasuredResolutions() {
        let fullHD = ScoringProgress.secondStageFrameCost(naturalSize: CGSize(width: 1920, height: 1080))
        let qhd = ScoringProgress.secondStageFrameCost(naturalSize: CGSize(width: 2560, height: 1440))
        let fourK = ScoringProgress.secondStageFrameCost(naturalSize: CGSize(width: 3840, height: 2160))

        #expect(fullHD < qhd)
        #expect(qhd < fourK)
    }

    @Test func secondStageFrameCostIsCappedAboveFourK() {
        // 4Kより大きい動画は実測がないので、直線をそのまま延ばさず4Kの2倍で止める
        let eightK = ScoringProgress.secondStageFrameCost(naturalSize: CGSize(width: 7680, height: 4320))

        #expect(eightK == 32.0)
    }

    @Test func secondStageFrameCostIgnoresOrientation() {
        // naturalSizeにpreferredTransformをかけた大きさは、幅や高さがマイナスになることがある
        let landscape = ScoringProgress.secondStageFrameCost(naturalSize: CGSize(width: 1920, height: 1080))
        let portrait = ScoringProgress.secondStageFrameCost(naturalSize: CGSize(width: 1080, height: 1920))
        let rotated = ScoringProgress.secondStageFrameCost(naturalSize: CGSize(width: -1080, height: 1920))

        #expect(landscape == portrait)
        #expect(landscape == rotated)
    }

    @Test func smallerVideoCostsLessButStaysPositive() {
        let hd = ScoringProgress.secondStageFrameCost(naturalSize: CGSize(width: 1280, height: 720))
        let tiny = ScoringProgress.secondStageFrameCost(naturalSize: CGSize(width: 1, height: 1))

        #expect(hd < 6.7)
        #expect(tiny > 0)
    }

    @Test func secondStageFrameCostFallsBackToFourKForInvalidSize() {
        #expect(ScoringProgress.secondStageFrameCost(naturalSize: .zero) == 16.0)
        #expect(ScoringProgress.secondStageFrameCost(naturalSize: CGSize(width: CGFloat.nan, height: 1080)) == 16.0)
        #expect(ScoringProgress.secondStageFrameCost(naturalSize: CGSize(width: CGFloat.infinity, height: 1080)) == 16.0)
        #expect(ScoringProgress.secondStageFrameCost(naturalSize: CGSize(width: 1920, height: -CGFloat.infinity)) == 16.0)
    }

    @Test func cheaperSecondStageGivesTheFirstStageALargerShare() {
        let fourK = ScoringProgress.firstStageShare(estimatedFrameCount: 3021, secondStageFrameCount: 200, secondStageFrameCost: 16.0)
        let fullHD = ScoringProgress.firstStageShare(estimatedFrameCount: 3021, secondStageFrameCount: 200, secondStageFrameCost: 6.7)

        #expect(fullHD > fourK)
        #expect(abs(fullHD - 3021.0 / (3021.0 + 200 * 6.7)) < 0.0001)
    }

    @Test func phaseLabelsSwitchToFinishingInTheSecondStage() {
        #expect(ScoringProgress.Phase.scoring.labelKey == "VP_Scoring_InProgress")
        #expect(ScoringProgress.Phase.finishing.labelKey == "VP_Scoring_Finishing")
    }
}
