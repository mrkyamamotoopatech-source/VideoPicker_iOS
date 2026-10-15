//
//  SecondStageTestSupport.swift
//  VideoPickerTests
//

import CoreGraphics
@testable import VideoPicker

/// テスト用の二段目の測定結果
enum SecondStageFixtures {
    /// 顔の数と、最大の顔の高さ・鮮明さ・明るさだけを変えた測定結果。顔の数が0なら顔なし
    static func measurement(
        faceCount: Int,
        faceHeight: CGFloat = 100,
        sharpness: Float = 10,
        brightness: Float = 100
    ) -> SecondStageMeasurement {
        let face = OriginalFrameProbe.Face(
            boundingBox: CGRect(x: 0, y: 0, width: 0.1, height: 0.1),
            pixelSize: CGSize(width: 80, height: faceHeight),
            sharpness: sharpness,
            sizeNormalizedSharpness: sharpness,
            overexposedRatio: 0,
            saturatedRatio: 0,
            meanLuminance: brightness,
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
    static func unmeasured(detectedFaceCount: Int, faceDetectionError: String?) -> SecondStageMeasurement {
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
}
