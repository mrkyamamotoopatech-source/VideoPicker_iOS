//
//  OriginalFrameImageSource.swift
//  VideoPicker
//

import AVFoundation

/// 動画から、指定した時刻のフレームをオリジナル解像度で取り出す。
/// 時刻の許容誤差を0にして、採点したフレームと同じフレームを返す
/// （誤差を許すと近くの別のフレームが返り、ブレ方が採点したフレームと変わってしまう）
/// 別のタスクへ渡せるようにSendableとして扱う。生成器への要求は同時に1つだけにすること
/// （二段目は、これを複数作って並列に取り出す。ParallelFrameImageSourceを参照）
struct OriginalFrameImageSource: @unchecked Sendable {
    private let generator: AVAssetImageGenerator

    init(asset: AVAsset) {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        self.generator = generator
    }

    func image(at time: CMTime) async throws -> CGImage {
        try await generator.image(at: time).image
    }
}
