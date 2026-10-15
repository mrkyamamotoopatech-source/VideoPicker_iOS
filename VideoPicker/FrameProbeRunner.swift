//
//  FrameProbeRunner.swift
//  VideoPicker
//

import CoreGraphics
import Foundation

/// 候補値の計算結果
enum FrameProbeOutcome: Equatable, Sendable {
    /// 計算できた。顔検出が失敗した場合はその内容を添える（画像全体の値は出す）
    case computed(OriginalFrameProbe, faceDetectionError: String?)
    /// 画像を描画できず、計算できなかった
    case renderFailed
}

/// 実測用: 測定にかかった時間の内訳（秒）
struct FrameProbeTimings: Equatable, Sendable {
    /// 顔の検出（Vision）
    var faceDetection: TimeInterval = 0
    /// 鮮明さなどの計算
    var measuring: TimeInterval = 0
}

/// 候補値の計算を1件ずつ順に行う。4K画像へのVisionが同時に重なって採点を遅らせないようにする
actor FrameProbeRunner {
    static let shared = FrameProbeRunner()

    /// 実測用: resetTimingsを呼んでからの、測定にかかった時間の内訳。
    /// 共有の値なので、二段目の実行中に開発用パネルを開くと、その測定の時間も混ざる
    private(set) var timings = FrameProbeTimings()

    func resetTimings() {
        timings = FrameProbeTimings()
    }

    /// オリジナル画像で顔を検出し、候補値を求める。順番待ちの間に中止されていたらnilを返す
    func run(_ cgImage: CGImage, scope: FrameProbeScope = .full) -> FrameProbeOutcome? {
        guard !Task.isCancelled else { return nil }
        // 4K画像の描画やVisionの一時的なメモリを、1枚ごとに解放する（二段目では続けて200枚ほど測る）
        return autoreleasepool { outcome(for: cgImage, scope: scope) }
    }

    private func outcome(for cgImage: CGImage, scope: FrameProbeScope) -> FrameProbeOutcome {
        let laplacian = SwiftLaplacianVariance()
        let faces: [ProbeFaceInput]
        let faceDetectionError: String?
        let detectionStart = Date()
        do {
            faces = try VisionFaceProbe.detectFaces(in: cgImage)
            faceDetectionError = nil
        } catch {
            // 顔検出に失敗しても画像全体の値は出し、失敗したことを表示する
            faces = []
            faceDetectionError = String(describing: error)
        }
        let measuringStart = Date()
        timings.faceDetection += measuringStart.timeIntervalSince(detectionStart)
        let probe = FrameProbe.probe(cgImage: cgImage, faces: faces, laplacian: laplacian, scope: scope)
        timings.measuring += Date().timeIntervalSince(measuringStart)
        guard let probe else {
            return .renderFailed
        }
        return .computed(probe, faceDetectionError: faceDetectionError)
    }
}
