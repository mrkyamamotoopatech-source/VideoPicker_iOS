//
//  FrameProbeTests.swift
//  VideoPickerTests
//

import Testing
import UIKit
@testable import VideoPicker

struct FrameProbeTests {

    /// RGBAの画素列を作る
    private func rgba(_ pixels: [(UInt8, UInt8, UInt8)]) -> [UInt8] {
        pixels.flatMap { [$0.0, $0.1, $0.2, 255] }
    }

    private let laplacian = SwiftLaplacianVariance()
    /// ポートレート写真の顔を含む範囲（正規化座標）
    private let faceBox = CGRect(x: 0.25, y: 0.1, width: 0.5, height: 0.5)

    @Test func saturatedRatioCountsPixelsWithAnyClippedChannel() {
        // 青だけが飽和した画素は輝度が低いが、色としては飛んでいる
        let pixels = rgba([(0, 0, 255), (128, 128, 128), (255, 255, 255), (10, 200, 249)])

        #expect(FrameProbe.saturatedRatio(rgba: pixels) == 0.5)
    }

    @Test func saturatedRatioIsZeroForEmptyInput() {
        #expect(FrameProbe.saturatedRatio(rgba: []) == 0)
    }

    @Test func fullySaturatedBlueImageIsReportedAsSaturated() throws {
        let cgImage = try #require(TestImages.flat(color: .blue).cgImage)

        let probe = try #require(FrameProbe.probe(cgImage: cgImage, faces: [], laplacian: laplacian))

        #expect(probe.saturatedRatio == 1)
        #expect(probe.face == nil)
    }

    @Test func reportsFaceSizeInOriginalPixels() throws {
        let cgImage = try #require(try TestImages.portrait().cgImage)
        let faces = [ProbeFaceInput(boundingBox: faceBox, captureQuality: 0.7)]

        let probe = try #require(FrameProbe.probe(cgImage: cgImage, faces: faces, laplacian: laplacian))
        let face = try #require(probe.face)

        #expect(abs(face.pixelSize.width - CGFloat(cgImage.width) * 0.5) <= 1)
        #expect(abs(face.pixelSize.height - CGFloat(cgImage.height) * 0.5) <= 1)
        #expect(face.boundingBox == faceBox)
    }

    @Test func faceOnlyScopeMeasuresTheSameFaceAndSkipsWholeImageValues() throws {
        let cgImage = try #require(try TestImages.portrait().cgImage)
        let face = ProbeFaceInput(boundingBox: faceBox, captureQuality: 0.5)

        let full = try #require(FrameProbe.probe(cgImage: cgImage, faces: [face], laplacian: laplacian))
        let faceOnly = try #require(
            FrameProbe.probe(cgImage: cgImage, faces: [face], laplacian: laplacian, scope: .faceOnly)
        )

        // 顔の値は、画像全体を測るかどうかで変わらない
        #expect(faceOnly.face == full.face)
        #expect(faceOnly.face != nil)
        #expect(faceOnly.detectedFaceCount == full.detectedFaceCount)
        #expect(faceOnly.faceHeightRatios == full.faceHeightRatios)
        #expect(faceOnly.pixelSize == full.pixelSize)
        #expect(faceOnly.saturatedRatio == nil)
        #expect(faceOnly.wholeSharpness == nil)
        #expect(full.saturatedRatio != nil)
        #expect(full.wholeSharpness != nil)
    }

    @Test func blurredFaceScoresLowerThanSharpFace() throws {
        let sharpImage = try TestImages.portrait()
        let sharp = try #require(sharpImage.cgImage)
        let blurred = try #require(try TestImages.blurred(sharpImage, radius: 4).cgImage)
        let faces = [ProbeFaceInput(boundingBox: faceBox, captureQuality: 0.7)]

        let sharpFace = try #require(FrameProbe.probe(cgImage: sharp, faces: faces, laplacian: laplacian)?.face)
        let blurredFace = try #require(FrameProbe.probe(cgImage: blurred, faces: faces, laplacian: laplacian)?.face)

        #expect(blurredFace.sharpness < sharpFace.sharpness)
        #expect(blurredFace.sizeNormalizedSharpness < sharpFace.sizeNormalizedSharpness)
    }

    @Test func blurredFrameHasLowerWholeSharpness() throws {
        let sharpImage = try TestImages.portrait()
        let sharp = try #require(sharpImage.cgImage)
        let blurred = try #require(try TestImages.blurred(sharpImage, radius: 4).cgImage)

        let sharpProbe = try #require(FrameProbe.probe(cgImage: sharp, faces: [], laplacian: laplacian))
        let blurredProbe = try #require(FrameProbe.probe(cgImage: blurred, faces: [], laplacian: laplacian))

        let sharpValue = try #require(sharpProbe.wholeSharpness)
        let blurredValue = try #require(blurredProbe.wholeSharpness)
        #expect(blurredValue < sharpValue)
    }

    @Test func usesLargestFaceWhenMultipleFacesExist() throws {
        let cgImage = try #require(try TestImages.portrait().cgImage)
        let small = ProbeFaceInput(boundingBox: CGRect(x: 0, y: 0, width: 0.1, height: 0.1), captureQuality: 0.9)
        let large = ProbeFaceInput(boundingBox: faceBox, captureQuality: 0.3)

        let probe = try #require(FrameProbe.probe(cgImage: cgImage, faces: [small, large], laplacian: laplacian))

        #expect(probe.face?.boundingBox == faceBox)
        #expect(probe.face?.captureQuality == 0.3)
    }

    @Test func keepsMissingCaptureQualityAsNil() throws {
        let cgImage = try #require(try TestImages.portrait().cgImage)
        let faces = [ProbeFaceInput(boundingBox: faceBox, captureQuality: nil)]

        let probe = try #require(FrameProbe.probe(cgImage: cgImage, faces: faces, laplacian: laplacian))

        #expect(probe.face != nil)
        #expect(probe.face?.captureQuality == nil)
    }

    @Test func convertsVisionRectToTopLeftOrigin() {
        // Visionの矩形は左下が原点。画面下寄り（y=0.1）の矩形は、左上原点では下寄り（y=0.6）になる
        let visionRect = CGRect(x: 0.2, y: 0.1, width: 0.4, height: 0.3)

        let converted = VisionFaceProbe.topLeftRect(fromVision: visionRect)

        #expect(abs(converted.minX - 0.2) < 1e-9)
        #expect(abs(converted.minY - 0.6) < 1e-9)
        #expect(abs(converted.width - 0.4) < 1e-9)
        #expect(abs(converted.height - 0.3) < 1e-9)
    }

    @Test func overexposedRatioCountsNearWhitePixels() {
        #expect(FrameProbe.overexposedRatio(gray: [240, 239, 255, 0]) == 0.5)
        #expect(FrameProbe.overexposedRatio(gray: []) == 0)
    }

    @Test func meanIsAverageOfPixelValues() {
        #expect(FrameProbe.mean(gray: [0, 255]) == 127.5)
        #expect(FrameProbe.mean(gray: []) == 0)
    }

    @Test func faceWashedOutByLightIsReportedAsOverexposed() throws {
        // 照明が当たって顔が真っ白になった状態
        let white = try #require(TestImages.flat(color: .white).cgImage)
        let gray = try #require(TestImages.flat(color: .gray).cgImage)
        let faces = [ProbeFaceInput(boundingBox: faceBox, captureQuality: nil)]

        let whiteFace = try #require(FrameProbe.probe(cgImage: white, faces: faces, laplacian: laplacian)?.face)
        let grayFace = try #require(FrameProbe.probe(cgImage: gray, faces: faces, laplacian: laplacian)?.face)

        #expect(whiteFace.overexposedRatio == 1)
        #expect(whiteFace.saturatedRatio == 1)
        #expect(whiteFace.meanLuminance > 250)
        #expect(grayFace.overexposedRatio == 0)
        #expect(grayFace.saturatedRatio == 0)
    }

    @Test func faceUnderColoredLightIsSaturatedButNotOverexposed() throws {
        // 青い照明: 色は飽和しているが、白く飛んではいない
        let blue = try #require(TestImages.flat(color: .blue).cgImage)
        let faces = [ProbeFaceInput(boundingBox: faceBox, captureQuality: nil)]

        let face = try #require(FrameProbe.probe(cgImage: blue, faces: faces, laplacian: laplacian)?.face)

        #expect(face.saturatedRatio == 1)
        #expect(face.overexposedRatio == 0)
    }

    @Test func sizeNormalizedSharpnessDependsLessOnFaceSizeThanNativeSharpness() throws {
        // 同じ写真を半分の大きさにしても、大きさを揃えた鮮明さはあまり変わらない
        let full = try TestImages.portrait()
        let fullImage = try #require(full.cgImage)
        let halfSize = CGSize(width: fullImage.width / 2, height: fullImage.height / 2)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let halfImage = try #require(UIGraphicsImageRenderer(size: halfSize, format: format).image { _ in
            full.draw(in: CGRect(origin: .zero, size: halfSize))
        }.cgImage)
        let faces = [ProbeFaceInput(boundingBox: faceBox, captureQuality: nil)]

        let fullFace = try #require(FrameProbe.probe(cgImage: fullImage, faces: faces, laplacian: laplacian)?.face)
        let halfFace = try #require(FrameProbe.probe(cgImage: halfImage, faces: faces, laplacian: laplacian)?.face)

        let nativeGap = abs(log(fullFace.sharpness / halfFace.sharpness))
        let normalizedGap = abs(log(fullFace.sizeNormalizedSharpness / halfFace.sizeNormalizedSharpness))
        #expect(normalizedGap < nativeGap)
    }

    /// 上半分だけ細かい縞模様、下半分は単色の縦長の画像。切り出す位置の取り違えを検出するために使う
    private func stripedTopImage() throws -> CGImage {
        let size = CGSize(width: 200, height: 400)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.gray.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.white.setFill()
            for y in stride(from: 0, to: 200, by: 4) {
                context.fill(CGRect(x: 0, y: y, width: 200, height: 2))
            }
        }
        return try #require(image.cgImage)
    }

    @Test func measuresTheRegionWhereTheFaceBoxPoints() throws {
        let cgImage = try stripedTopImage()
        let topBox = CGRect(x: 0.1, y: 0.05, width: 0.8, height: 0.4)
        let bottomBox = CGRect(x: 0.1, y: 0.55, width: 0.8, height: 0.4)

        let top = try #require(FrameProbe.probe(
            cgImage: cgImage,
            faces: [ProbeFaceInput(boundingBox: topBox, captureQuality: nil)],
            laplacian: laplacian
        )?.face)
        let bottom = try #require(FrameProbe.probe(
            cgImage: cgImage,
            faces: [ProbeFaceInput(boundingBox: bottomBox, captureQuality: nil)],
            laplacian: laplacian
        )?.face)

        // 縞模様のある上側だけが鮮明と判定される（上下や縦横を取り違えると成り立たない）
        #expect(top.sharpness > 100)
        #expect(bottom.sharpness == 0)
    }

    @Test func clipsFaceBoxThatExtendsBeyondTheImage() throws {
        let cgImage = try stripedTopImage()
        let overflowing = CGRect(x: 0.5, y: 0.1, width: 1.0, height: 0.3)

        let probe = try #require(FrameProbe.probe(
            cgImage: cgImage,
            faces: [ProbeFaceInput(boundingBox: overflowing, captureQuality: nil)],
            laplacian: laplacian
        ))

        #expect(probe.face?.pixelSize == CGSize(width: 100, height: 120))
    }

    @Test func reportsDetectedFaceThatCouldNotBeMeasured() throws {
        // 顔は検出されたが範囲が画像の外で測れない場合を、「顔なし」と区別できる
        let cgImage = try stripedTopImage()
        let outside = CGRect(x: 1.5, y: 0.1, width: 0.2, height: 0.2)

        let probe = try #require(FrameProbe.probe(
            cgImage: cgImage,
            faces: [ProbeFaceInput(boundingBox: outside, captureQuality: nil)],
            laplacian: laplacian
        ))

        #expect(probe.face == nil)
        #expect(probe.detectedFaceCount == 1)
    }

    @Test func reportsZeroDetectedFacesWhenNoneAreGiven() throws {
        let cgImage = try stripedTopImage()

        let probe = try #require(FrameProbe.probe(cgImage: cgImage, faces: [], laplacian: laplacian))

        #expect(probe.detectedFaceCount == 0)
    }
}
