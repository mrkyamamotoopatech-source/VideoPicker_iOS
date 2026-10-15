//
//  FrameProbe.swift
//  VideoPicker
//

import CoreGraphics
import Foundation
import Vision

/// オリジナル解像度のフレーム画像で測った値。
/// 二段目の採点は、このうち顔の鮮明さ（Face.sharpness）だけを使う。
/// ほかは、どの測り方が見た目の良し悪しと合うかを確かめるために、開発用の詳細表示へ出している
struct OriginalFrameProbe: Equatable, Sendable {
    /// 最も大きく写っている顔の測定値
    struct Face: Equatable, Sendable {
        /// 顔の範囲（正規化座標）
        let boundingBox: CGRect
        /// オリジナル画像上での顔の大きさ（ピクセル）
        let pixelSize: CGSize
        /// 顔領域のラプラシアン分散。値が大きいほど鮮明。顔が小さく写っているほど高く出やすい。
        /// 顔領域の長辺がmaxAnalysisSideを超える場合は縮小してから測るので、大きな顔では原寸の値ではない
        let sharpness: Float
        /// 顔領域を一定の大きさに揃えてから測ったラプラシアン分散。顔の大きさによる差を抑えたもの
        let sizeNormalizedSharpness: Float
        /// 顔領域のうち、輝度が白に近い画素の割合。照明が当たって顔が白く飛んでいるほど大きい
        let overexposedRatio: Double
        /// 顔領域のうち、RGBのいずれかが飽和している画素の割合。色付きの照明でも大きくなる
        let saturatedRatio: Double
        /// 顔領域の平均輝度（0〜255）
        let meanLuminance: Float
        /// Visionによる顔の撮影品質（0〜1）。同じ人物を写した画像どうしの比較用。取得できなければnil
        let captureQuality: Float?
    }

    /// オリジナル画像の大きさ（ピクセル）
    let pixelSize: CGSize
    /// RGBのいずれかが飽和している画素の割合。色付きの照明による白飛びも数える。顔だけを測った場合はnil
    let saturatedRatio: Double?
    /// 画像全体のラプラシアン分散。顔だけを測った場合はnil
    let wholeSharpness: Float?
    /// 検出された顔の数
    let detectedFaceCount: Int
    /// 検出されたすべての顔の高さ（画像の高さに対する割合）。大きい順。
    /// 主役の顔か、奥に小さく写った別の人の顔かを見分ける材料にする
    let faceHeightRatios: [Double]
    /// 顔がない場合と、検出はされたが測定できなかった場合（detectedFaceCountが1以上）はnil
    let face: Face?
}

/// 何を測るか
enum FrameProbeScope: Sendable {
    /// 画像全体の値と顔の値（開発用の詳細表示）
    case full
    /// 顔の値だけ（二段目の採点。画像全体の値は使わないので、その分の描画を省く）。
    /// 画像全体を描画しないので、全体の描画の失敗（renderFailed）は見つけない
    case faceOnly
}

/// 候補値の計算に渡す、検出済みの顔
struct ProbeFaceInput: Equatable, Sendable {
    /// 顔の範囲（左上を原点とする正規化座標）
    let boundingBox: CGRect
    /// Visionによる顔の撮影品質（0〜1）。取得できなければnil
    let captureQuality: Float?
}

/// 開発用: Visionでの顔検出と撮影品質の取得。
/// 採点で使っている顔検出モデルは近距離の大きな顔向けで、オリジナル解像度の画像では遠くの顔を見つけられないため
enum VisionFaceProbe {
    /// Visionの矩形（左下が原点）を、左上を原点とする正規化座標に変換する
    static func topLeftRect(fromVision rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: 1 - rect.maxY, width: rect.width, height: rect.height)
    }

    /// 画像から顔を検出し、範囲と撮影品質を返す。画像は正立している前提
    static func detectFaces(in cgImage: CGImage) throws -> [ProbeFaceInput] {
        let request = VNDetectFaceCaptureQualityRequest()
        try VNImageRequestHandler(cgImage: cgImage, orientation: .up).perform([request])
        return (request.results ?? []).map { observation in
            ProbeFaceInput(
                boundingBox: topLeftRect(fromVision: observation.boundingBox),
                captureQuality: observation.faceCaptureQuality
            )
        }
    }
}

/// 開発用の候補値の計算
enum FrameProbe {
    /// この値以上のチャンネルを飽和とみなす
    static let saturatedChannelValue: UInt8 = 250
    /// この値以上の輝度を白飛びとみなす
    static let overexposedGrayValue: UInt8 = 240
    /// 解析する画像の長辺の上限（ピクセル）。これより大きい画像は縮小し、小さい画像は拡大しない
    static let maxAnalysisSide = 512
    /// 顔の大きさを揃えて鮮明さを測るときの一辺（ピクセル）
    static let normalizedFaceSide = 128

    private static let bytesPerRGBAPixel = 4

    /// RGBA画素列のうち、RGBのいずれかが飽和している画素の割合
    static func saturatedRatio(rgba: [UInt8]) -> Double {
        let pixelCount = rgba.count / bytesPerRGBAPixel
        guard pixelCount > 0 else { return 0 }
        let saturatedCount = (0..<pixelCount).filter { index in
            let offset = index * bytesPerRGBAPixel
            return max(rgba[offset], rgba[offset + 1], rgba[offset + 2]) >= saturatedChannelValue
        }.count
        return Double(saturatedCount) / Double(pixelCount)
    }

    /// グレースケール画素列のうち、白に近い画素の割合
    static func overexposedRatio(gray: [UInt8]) -> Double {
        guard !gray.isEmpty else { return 0 }
        return Double(gray.filter { $0 >= overexposedGrayValue }.count) / Double(gray.count)
    }

    /// グレースケール画素列の平均
    static func mean(gray: [UInt8]) -> Float {
        guard !gray.isEmpty else { return 0 }
        return Float(gray.reduce(0.0) { $0 + Double($1) } / Double(gray.count))
    }

    /// 画像と検出済みの顔から候補値を求める。画像全体を測る場合に、画像を描画できなければnilを返す。
    /// 顔の値は画像全体の描画に頼らないので、何を測るかによって変わらない
    static func probe(
        cgImage: CGImage,
        faces: [ProbeFaceInput],
        laplacian: LaplacianVarianceComputing,
        scope: FrameProbeScope = .full
    ) -> OriginalFrameProbe? {
        let whole: (saturatedRatio: Double, sharpness: Float)?
        switch scope {
        case .full:
            guard let values = wholeImageValues(of: cgImage, laplacian: laplacian) else { return nil }
            whole = values
        case .faceOnly:
            whole = nil
        }
        let largestFace = faces.max { lhs, rhs in
            lhs.boundingBox.width * lhs.boundingBox.height < rhs.boundingBox.width * rhs.boundingBox.height
        }
        return OriginalFrameProbe(
            pixelSize: CGSize(width: cgImage.width, height: cgImage.height),
            saturatedRatio: whole?.saturatedRatio,
            wholeSharpness: whole?.sharpness,
            detectedFaceCount: faces.count,
            faceHeightRatios: faces.map { Double($0.boundingBox.height) }.sorted(by: >),
            face: largestFace.flatMap { faceProbe(of: $0, in: cgImage, laplacian: laplacian) }
        )
    }

    /// 画像全体の色の飽和と鮮明さ。画像を描画できない場合はnil
    private static func wholeImageValues(
        of cgImage: CGImage,
        laplacian: LaplacianVarianceComputing
    ) -> (saturatedRatio: Double, sharpness: Float)? {
        guard let color = bitmap(of: cgImage, isGray: false),
              let gray = bitmap(of: cgImage, isGray: true) else {
            return nil
        }
        return (
            saturatedRatio(rgba: color.pixels),
            laplacian.variance(gray: gray.pixels, width: gray.width, height: gray.height)
        )
    }

    private static func faceProbe(
        of face: ProbeFaceInput,
        in cgImage: CGImage,
        laplacian: LaplacianVarianceComputing
    ) -> OriginalFrameProbe.Face? {
        let imageWidth = CGFloat(cgImage.width)
        let imageHeight = CGFloat(cgImage.height)
        let pixelRect = CGRect(
            x: (face.boundingBox.minX * imageWidth).rounded(),
            y: (face.boundingBox.minY * imageHeight).rounded(),
            width: (face.boundingBox.width * imageWidth).rounded(),
            height: (face.boundingBox.height * imageHeight).rounded()
        ).intersection(CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight))

        guard !pixelRect.isNull, pixelRect.width >= 1, pixelRect.height >= 1,
              let cropped = cgImage.cropping(to: pixelRect),
              let gray = bitmap(of: cropped, isGray: true),
              let color = bitmap(of: cropped, isGray: false),
              let normalized = bitmap(of: cropped, isGray: true, fixedSide: normalizedFaceSide) else {
            return nil
        }
        return OriginalFrameProbe.Face(
            boundingBox: face.boundingBox,
            pixelSize: pixelRect.size,
            sharpness: laplacian.variance(gray: gray.pixels, width: gray.width, height: gray.height),
            sizeNormalizedSharpness: laplacian.variance(
                gray: normalized.pixels,
                width: normalized.width,
                height: normalized.height
            ),
            overexposedRatio: overexposedRatio(gray: gray.pixels),
            saturatedRatio: saturatedRatio(rgba: color.pixels),
            meanLuminance: mean(gray: gray.pixels),
            captureQuality: face.captureQuality
        )
    }

    /// 画像を描画した画素列にする。fixedSideを指定するとその大きさの正方形に揃え、
    /// 指定しなければ長辺がmaxAnalysisSide以下になるように（拡大はせずに）描画する。
    /// fixedSideでは縦横比を保たず、小さい画像は拡大する。
    /// 画像全体は縮小され、顔領域は長辺がmaxAnalysisSide以下なら原寸のまま測るため、
    /// 全体の鮮明さと顔の鮮明さは尺度が違い、値どうしを直接は比べられない
    private static func bitmap(
        of image: CGImage,
        isGray: Bool,
        fixedSide: Int? = nil
    ) -> (pixels: [UInt8], width: Int, height: Int)? {
        let longSide = max(image.width, image.height)
        guard longSide > 0 else { return nil }
        let scale = min(1, Double(maxAnalysisSide) / Double(longSide))
        let width = fixedSide ?? max(1, Int((Double(image.width) * scale).rounded()))
        let height = fixedSide ?? max(1, Int((Double(image.height) * scale).rounded()))
        let bytesPerPixel = isGray ? 1 : bytesPerRGBAPixel

        var pixels = [UInt8](repeating: 0, count: width * height * bytesPerPixel)
        let didDraw = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * bytesPerPixel,
                space: isGray ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: (isGray ? CGImageAlphaInfo.none : CGImageAlphaInfo.premultipliedLast).rawValue
            ) else {
                return false
            }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return didDraw ? (pixels, width, height) : nil
    }
}
