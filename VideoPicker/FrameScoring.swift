//
//  FrameScoring.swift
//  VideoPicker
//

import CoreGraphics
import Foundation

/// 縮小したフレーム画像から取り出した測定値（すべて0〜1）
struct FrameMeasurements: Equatable, Sendable {
    /// 平均輝度
    let averageLuminance: Double
    /// 輝度のばらつきから求めたコントラスト
    let contrast: Double
    /// ラプラシアンから求めた鮮明さ
    let sharpness: Double
    /// 白飛びしている画素の割合
    let overexposedRatio: Double
    /// 中央部の輝度のばらつきから推定した人物らしさ（顔検出が使えないときの代替）
    let heuristicPersonScore: Double
}

/// 1フレームの点数と、その計算の内訳。Debugビルドの詳細表示に使う
struct FrameScoreBreakdown: Equatable, Sendable {
    let mode: ScoringMode
    let measurements: FrameMeasurements
    /// 顔検出の結果。風景モードや検出器が使えなかった場合はnil
    let faceAnalysis: FrameFaceAnalysis?
    /// 採点に使った人物スコア（顔検出の結果があれば顔の鮮明さを優先した値）
    let personScore: Double
    /// 実際に適用した白飛びの減点率（風景モードでは適用しないので0）
    let overexposurePenalty: Double
    /// 減点適用後の品質（0〜1）
    let quality: Double
    /// このフレーム単体の点数
    let frameScore: Int
    /// 採点時点で届いていた動画全体の点数。まだ届いていなければnil
    let videoScore: Int?
    /// 一覧に表示する最終点
    let finalScore: Int
}

/// フレーム1枚の採点計算
enum FrameScoring {
    /// 採点用に縮小する画像の一辺の画素数
    static let gridSize = 32

    /// 白飛びとみなす輝度の下限
    private static let overexposedLuminance = 0.9
    /// 黒つぶれとみなす輝度の上限
    private static let underexposedLuminance = 0.1
    /// これを超える割合が白飛びしていると軽い減点を始める
    private static let mildOverexposureRatio = 0.1
    /// これを超える割合が白飛びしていると割合どおりに減点する
    private static let severeOverexposureRatio = 0.2
    private static let mildOverexposurePenaltyFactor = 0.5
    private static let maxOverexposurePenalty = 0.8

    /// コントラストが満点になる輝度の分散
    private static let contrastSaturationVariance = 0.05
    /// エッジ量が満点になるラプラシアンの平均
    private static let edgeSaturationLaplacian = 0.3
    /// 鮮明さが満点になるエッジ量
    private static let sharpnessSaturationEdge = 0.25

    /// 人物らしいとみなす中央部の分散の範囲と、満点になる分散
    private static let personVarianceRange = 0.02...0.08
    private static let personSaturationVariance = 0.05
    private static let personScoreWhenMostlyClipped = 0.1
    private static let personScoreDefault = 0.2

    /// 点数の下限と、品質に応じて加算する幅（単体の点数は55〜100になる）
    private static let baseScore = 55
    private static let qualityScoreRange = 45.0
    /// 最終点に占める動画全体の点数とフレーム単体の点数の割合
    private static let videoScoreWeight = 0.7
    private static let frameScoreWeight = 0.3

    /// 画像をgridSize四方に縮小して輝度（0〜1）の配列にする。描画できない場合はnilを返す
    static func luminanceGrid(of cgImage: CGImage) -> [Double]? {
        let bytesPerPixel = 4
        var pixels = [UInt8](repeating: 0, count: gridSize * gridSize * bytesPerPixel)
        guard let context = CGContext(
            data: &pixels,
            width: gridSize,
            height: gridSize,
            bitsPerComponent: 8,
            bytesPerRow: gridSize * bytesPerPixel,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.interpolationQuality = .low
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: gridSize, height: gridSize))

        return (0..<gridSize * gridSize).map { index in
            let offset = index * bytesPerPixel
            let red = Double(pixels[offset]) / 255.0
            let green = Double(pixels[offset + 1]) / 255.0
            let blue = Double(pixels[offset + 2]) / 255.0
            return red * 0.2126 + green * 0.7152 + blue * 0.0722
        }
    }

    /// 輝度の配列（gridSize四方）から測定値を求める
    static func measurements(luminance: [Double]) -> FrameMeasurements {
        let count = Double(luminance.count)
        let sum = luminance.reduce(0, +)
        let sumSquares = luminance.reduce(0) { $0 + $1 * $1 }
        let average = sum / count
        let variance = max(0, (sumSquares / count) - (average * average))
        let overexposedCount = luminance.filter { $0 > overexposedLuminance }.count

        return FrameMeasurements(
            averageLuminance: average,
            contrast: min(variance / contrastSaturationVariance, 1),
            sharpness: sharpness(luminance: luminance),
            overexposedRatio: Double(overexposedCount) / count,
            heuristicPersonScore: heuristicPersonScore(luminance: luminance)
        )
    }

    /// 白飛びしている画素の割合から減点率（0〜0.8）を求める
    static func overexposurePenalty(overexposedRatio: Double) -> Double {
        if overexposedRatio > severeOverexposureRatio {
            return min(overexposedRatio, maxOverexposurePenalty)
        }
        if overexposedRatio > mildOverexposureRatio {
            return overexposedRatio * mildOverexposurePenaltyFactor
        }
        return 0
    }

    /// 測定値から点数と内訳を求める
    static func breakdown(
        measurements: FrameMeasurements,
        mode: ScoringMode,
        faceAnalysis: FrameFaceAnalysis?,
        videoScore: Int?
    ) -> FrameScoreBreakdown {
        // 人物スコア: 顔検出の結果があれば顔の鮮明さを優先し、なければ従来のヒューリスティックを使う
        let personScore = faceAnalysis.map { analysis in
            PersonScoring.presenceScore(
                faceSharpness: analysis.faceSharpness,
                heuristicScore: measurements.heuristicPersonScore
            )
        } ?? measurements.heuristicPersonScore

        let penalty: Double
        let quality: Double
        switch mode {
        case .person:
            // 人物モード: シャープネスを最重要視し、白飛びを減点する
            penalty = overexposurePenalty(overexposedRatio: measurements.overexposedRatio)
            let baseQuality = (0.10 * measurements.averageLuminance)
                + (0.15 * measurements.contrast)
                + (0.55 * measurements.sharpness)
                + (0.20 * personScore)
            quality = baseQuality * (1.0 - penalty)
        case .scenery:
            // 風景モード: 全体品質を重視
            penalty = 0
            quality = (0.4 * measurements.averageLuminance)
                + (0.4 * measurements.contrast)
                + (0.2 * measurements.sharpness)
        }

        let frameScore = clampedScore(baseScore + Int((quality * qualityScoreRange).rounded()))
        return FrameScoreBreakdown(
            mode: mode,
            measurements: measurements,
            faceAnalysis: faceAnalysis,
            personScore: personScore,
            overexposurePenalty: penalty,
            quality: quality,
            frameScore: frameScore,
            videoScore: videoScore,
            finalScore: finalScore(frameScore: frameScore, videoScore: videoScore)
        )
    }

    /// 動画全体の点数が届いていればフレーム単体の点数と混ぜ、届いていなければ単体の点数をそのまま使う
    static func finalScore(frameScore: Int, videoScore: Int?) -> Int {
        guard let videoScore else { return frameScore }
        let blended = (Double(videoScore) * videoScoreWeight + Double(frameScore) * frameScoreWeight).rounded()
        return clampedScore(Int(blended))
    }

    private static func clampedScore(_ score: Int) -> Int {
        min(100, max(0, score))
    }

    /// 8近傍のラプラシアンの平均から鮮明さ（0〜1）を求める
    private static func sharpness(luminance: [Double]) -> Double {
        var laplacianSum = 0.0
        var laplacianCount = 0.0
        for y in 1..<(gridSize - 1) {
            for x in 1..<(gridSize - 1) {
                let center = y * gridSize + x
                let neighbors = [
                    luminance[center - gridSize - 1], luminance[center - gridSize], luminance[center - gridSize + 1],
                    luminance[center - 1], luminance[center + 1],
                    luminance[center + gridSize - 1], luminance[center + gridSize], luminance[center + gridSize + 1]
                ]
                laplacianSum += abs(8.0 * luminance[center] - neighbors.reduce(0, +))
                laplacianCount += 1
            }
        }
        let laplacianAverage = laplacianCount > 0 ? laplacianSum / laplacianCount : 0
        let edge = min(laplacianAverage / edgeSaturationLaplacian, 1)
        return min(edge / sharpnessSaturationEdge, 1.0)
    }

    /// 中央部に人物がいる可能性を、白飛び・黒つぶれを除いた輝度のばらつきから推定する
    private static func heuristicPersonScore(luminance: [Double]) -> Double {
        let center = gridSize / 2
        let radius = gridSize / 4
        let centerRange = (center - radius)..<(center + radius)
        let centerValues = centerRange.flatMap { y in
            centerRange.map { x in luminance[y * gridSize + x] }
        }
        let validValues = centerValues.filter { $0 > underexposedLuminance && $0 < overexposedLuminance }

        // 有効な画素が少なすぎる場合は低評価
        guard validValues.count >= centerValues.count / 2, !validValues.isEmpty else {
            return personScoreWhenMostlyClipped
        }

        let mean = validValues.reduce(0, +) / Double(validValues.count)
        let variance = validValues.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(validValues.count)
        // 適度な分散が人物らしい
        guard personVarianceRange.contains(variance) else {
            return personScoreDefault
        }
        return min(variance / personSaturationVariance, 1.0)
    }
}
