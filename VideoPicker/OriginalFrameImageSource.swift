//
//  OriginalFrameImageSource.swift
//  VideoPicker
//

import AVFoundation

/// 動画から、指定した時刻のフレームをオリジナル解像度で取り出す。
/// 時刻の許容誤差を0にして、採点したフレームと同じフレームを返す
/// （誤差を許すと近くの別のフレームが返り、ブレ方が採点したフレームと変わってしまう）
struct OriginalFrameImageSource {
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
