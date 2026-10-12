//
//  SecondStage.swift
//  VideoPicker
//

import CoreGraphics
import CoreMedia
import Foundation

/// 二段目（一段目で残ったフレームを、オリジナル解像度で測り直す）の、フレーム1枚の結果。
/// 点数と区間ベストはSecondStageScoringがこの結果から決める
enum SecondStageMeasurement: Equatable, Sendable {
    /// オリジナル画像を取り出して測った
    case probed(FrameProbeOutcome)
    /// オリジナル画像を取り出せなかった
    case imageUnavailable(String)

    /// 最も大きく写っている顔の測定値。顔がない、または測れなかった場合はnil
    var face: OriginalFrameProbe.Face? {
        guard case let .probed(.computed(probe, _)) = self else { return nil }
        return probe.face
    }

    /// 顔が写っていないと判定できた（検出が成功して0件だった）
    var hasNoFace: Bool {
        guard case let .probed(.computed(probe, faceDetectionError)) = self else { return false }
        return faceDetectionError == nil && probe.detectedFaceCount == 0
    }

    /// 検出された顔の数。測れなかった場合はnil
    var detectedFaceCount: Int? {
        guard case let .probed(.computed(probe, faceDetectionError)) = self, faceDetectionError == nil else {
            return nil
        }
        return probe.detectedFaceCount
    }
}

/// 二段目を1回実行した結果
struct SecondStageRun: Equatable, Sendable {
    /// 渡した時刻と同じ順の測定結果
    let measurements: [SecondStageMeasurement]
    /// オリジナル画像の取り出しにかかった時間の合計（秒）
    let imageLoadingDuration: TimeInterval
    /// 顔検出と測定にかかった時間の合計（秒）
    let measuringDuration: TimeInterval

    var totalDuration: TimeInterval {
        imageLoadingDuration + measuringDuration
    }
}

enum SecondStageRunner {
    /// フレームを1枚ずつ順に、オリジナル解像度で測る（4K画像を同時に何枚も持たないようにする）。
    /// 途中で中止された場合はnilを返す。measureは中止されたときにnilを返す
    static func run(
        times: [CMTime],
        loadImage: (CMTime) async throws -> CGImage,
        measure: (CGImage) async -> FrameProbeOutcome?
    ) async -> SecondStageRun? {
        var measurements: [SecondStageMeasurement] = []
        measurements.reserveCapacity(times.count)
        var imageLoadingDuration: TimeInterval = 0
        var measuringDuration: TimeInterval = 0

        for time in times {
            guard !Task.isCancelled else { return nil }

            let loadingStart = Date()
            let image: CGImage
            do {
                image = try await loadImage(time)
                imageLoadingDuration += Date().timeIntervalSince(loadingStart)
            } catch is CancellationError {
                return nil
            } catch {
                imageLoadingDuration += Date().timeIntervalSince(loadingStart)
                measurements.append(.imageUnavailable(String(describing: error)))
                continue
            }

            let measuringStart = Date()
            guard let outcome = await measure(image) else { return nil }
            measuringDuration += Date().timeIntervalSince(measuringStart)
            measurements.append(.probed(outcome))
        }

        guard !Task.isCancelled else { return nil }
        return SecondStageRun(
            measurements: measurements,
            imageLoadingDuration: imageLoadingDuration,
            measuringDuration: measuringDuration
        )
    }
}

/// 二段目の結果を、実測ログと開発用パネルに出す文面にする
enum SecondStageSummary {
    /// 全体の集計
    static func lines(_ measurements: [SecondStageMeasurement]) -> [String] {
        let faces = measurements.compactMap(\.face)
        let noFaceCount = measurements.filter(\.hasNoFace).count
        let failedCount = measurements.count - faces.count - noFaceCount
        let countLine = "対象 \(measurements.count)件: 顔あり \(faces.count) / 顔なし \(noFaceCount) / 測定できず \(failedCount)"
        guard !faces.isEmpty else { return [countLine] }

        let faceCounts = measurements.compactMap(\.detectedFaceCount)
        let singleFaceCount = faceCounts.filter { $0 == 1 }.count
        let multipleFaceCount = faceCounts.filter { $0 >= 2 }.count
        return [
            countLine,
            "顔の鮮明さ: " + rangeText(faces.map { Double($0.sharpness) }, format: "%.1f"),
            "顔の高さ(px): " + rangeText(faces.map { Double($0.pixelSize.height) }, format: "%.0f"),
            "顔の高さ(画面比%): " + rangeText(faces.map { Double($0.boundingBox.height) * 100 }, format: "%.1f"),
            "顔の明るさ: " + rangeText(faces.map { Double($0.meanLuminance) }, format: "%.1f"),
            "顔の数: 1件 \(singleFaceCount)枚 / 2件以上 \(multipleFaceCount)枚"
        ]
    }

    /// フレーム1枚の結果
    static func text(for measurement: SecondStageMeasurement) -> String {
        switch measurement {
        case let .imageUnavailable(message):
            return "画像を取り出せない（\(message)）"
        case .probed(.renderFailed):
            return "画像を描画できない"
        case let .probed(.computed(probe, faceDetectionError)):
            if let faceDetectionError {
                return "顔の検出に失敗（\(faceDetectionError)）"
            }
            guard let face = probe.face else {
                return probe.detectedFaceCount > 0 ? "顔\(probe.detectedFaceCount)件（測定できず）" : "顔なし"
            }
            return String(
                format: "顔%d件（高さの画面比 %@）最大の顔 %.0f×%.0fpx 鮮明さ %.1f 大きさを揃えた鮮明さ %.1f"
                    + " 明るさ %.1f 白飛び %.1f%% 色の飽和 %.1f%%",
                probe.detectedFaceCount,
                heightRatiosText(probe.faceHeightRatios),
                face.pixelSize.width,
                face.pixelSize.height,
                face.sharpness,
                face.sizeNormalizedSharpness,
                face.meanLuminance,
                face.overexposedRatio * 100,
                face.saturatedRatio * 100
            )
        }
    }

    /// 文面に出す顔の高さの数の上限（それ以上は省く）
    private static let maxListedFaceHeights = 3

    /// 顔の高さ（画像の高さに対する割合）を大きい順に並べた文面
    private static func heightRatiosText(_ ratios: [Double]) -> String {
        let listed = ratios.prefix(maxListedFaceHeights).map { String(format: "%.1f%%", $0 * 100) }
        return (listed + (ratios.count > maxListedFaceHeights ? ["…"] : [])).joined(separator: " / ")
    }

    /// 点数と区間ベストの付け直しの文面。一段目の点数と見比べられるように並べる
    static func gradeText(firstStageScore: Int, grade: SecondStageGrade) -> String {
        let rankText = grade.faceRank.map { "顔\($0)位" } ?? (grade.isFaceTooBright ? "顔が明るすぎ" : "顔を測れず")
        let starText = grade.isSegmentBest ? " ★" : ""
        return "一段目\(firstStageScore) → \(grade.score) 区間\(grade.segmentIndex + 1) \(rankText)\(starText)"
    }

    /// 中央値。偶数個のときは中央の2つの平均。空ならnil
    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    private static func rangeText(_ values: [Double], format: String) -> String {
        guard let minimum = values.min(), let maximum = values.max(), let median = median(values) else {
            return "なし"
        }
        return String(format: "最小 \(format) 中央値 \(format) 最大 \(format)", minimum, median, maximum)
    }
}
