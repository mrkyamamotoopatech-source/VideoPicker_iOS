//
//  FrameProbeRunner.swift
//  VideoPicker
//

import CoreGraphics

/// 候補値の計算結果
enum FrameProbeOutcome: Equatable, Sendable {
    /// 計算できた。顔検出が失敗した場合はその内容を添える（画像全体の値は出す）
    case computed(OriginalFrameProbe, faceDetectionError: String?)
    /// 画像を描画できず、計算できなかった
    case renderFailed
}

/// 候補値の計算を1件ずつ順に行う。4K画像へのVisionが同時に重なって採点を遅らせないようにする
actor FrameProbeRunner {
    static let shared = FrameProbeRunner()

    /// オリジナル画像で顔を検出し、候補値を求める。順番待ちの間に中止されていたらnilを返す
    func run(_ cgImage: CGImage) -> FrameProbeOutcome? {
        guard !Task.isCancelled else { return nil }
        // 4K画像の描画やVisionの一時的なメモリを、1枚ごとに解放する（二段目では続けて200枚ほど測る）
        return autoreleasepool { outcome(for: cgImage) }
    }

    private func outcome(for cgImage: CGImage) -> FrameProbeOutcome {
        let laplacian = SwiftLaplacianVariance()
        let faces: [ProbeFaceInput]
        let faceDetectionError: String?
        do {
            faces = try VisionFaceProbe.detectFaces(in: cgImage)
            faceDetectionError = nil
        } catch {
            // 顔検出に失敗しても画像全体の値は出し、失敗したことを表示する
            faces = []
            faceDetectionError = String(describing: error)
        }
        guard let probe = FrameProbe.probe(cgImage: cgImage, faces: faces, laplacian: laplacian) else {
            return .renderFailed
        }
        return .computed(probe, faceDetectionError: faceDetectionError)
    }
}
