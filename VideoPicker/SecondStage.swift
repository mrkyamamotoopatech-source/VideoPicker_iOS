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
    /// 測らなかった（結果が変わらないと確定して、途中で打ち切った）
    case notMeasured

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
    /// 渡した時刻と同じ順の測定結果。打ち切った場合、残りはnotMeasuredで埋める
    let measurements: [SecondStageMeasurement]
    /// オリジナル画像の取り出しにかかった時間の合計（秒）。1枚ごとの、要求してから返るまでの時間を足したもの。
    /// 先の分を並列に取り出している場合は待った時間になるので、1枚ずつ取り出した場合の値とは比べられない
    let imageLoadingDuration: TimeInterval
    /// 顔検出と測定にかかった時間の合計（秒）
    let measuringDuration: TimeInterval
    /// 始めてから終わるまでの時間（秒）。取り出しと測定を重ねて実行するので、上の2つの合計より短い。
    /// 1枚ごとの進捗の通知（メインスレッドへ戻る待ち）も含む。その間も先の分の取り出しは進む
    let elapsedDuration: TimeInterval
    /// 結果が変わらないと確定して、途中で打ち切った
    let isStoppedEarly: Bool
}

enum SecondStageRunner {
    /// 取り出した画像1枚と、取り出しにかかった時間
    private struct LoadedImage: @unchecked Sendable {
        let result: Result<CGImage, Error>
        let duration: TimeInterval
    }

    /// フレームを時刻の並び順に、オリジナル解像度で測る。
    /// 1枚を測っている間に次の1枚を取り出す（ここで同時に持つ4K画像は2枚まで。
    /// loadImageが先の分まで取り出している場合は、その分が加わる）。loadImageは時刻の順に、前の1枚が返ってから次を呼ぶ。
    /// 結果の並びは渡した時刻と同じ。
    /// shouldStopがtrueを返したら残りを測らずに打ち切り、残りをnotMeasuredで埋める。
    /// onProgressには、1枚終わるごとに、ここまでに終えた枚数を渡す。
    /// 途中で中止された場合はnilを返す。measureは中止されたときにnilを返す
    static func run(
        times: [CMTime],
        loadImage: @escaping @Sendable (CMTime) async throws -> CGImage,
        measure: @escaping @Sendable (CGImage) async -> FrameProbeOutcome?,
        shouldStop: @escaping @Sendable ([SecondStageMeasurement]) -> Bool = { _ in false },
        onProgress: @escaping @Sendable (Int) async -> Void = { _ in }
    ) async -> SecondStageRun? {
        let start = Date()
        return await withTaskGroup(of: LoadedImage.self, returning: SecondStageRun?.self) { group in
            var measurements: [SecondStageMeasurement] = []
            measurements.reserveCapacity(times.count)
            var imageLoadingDuration: TimeInterval = 0
            var measuringDuration: TimeInterval = 0
            var isStoppedEarly = false

            if let firstTime = times.first {
                group.addTask { await load(firstTime, with: loadImage) }
            }
            for index in times.indices {
                guard !Task.isCancelled, let loaded = await group.next() else {
                    group.cancelAll()
                    return nil
                }
                // いまの1枚を測っている間に、次の1枚を取り出しておく
                let hasNext = index + 1 < times.count
                if hasNext {
                    let nextTime = times[index + 1]
                    group.addTask { await load(nextTime, with: loadImage) }
                }
                imageLoadingDuration += loaded.duration

                switch loaded.result {
                case .failure(let error) where error is CancellationError:
                    group.cancelAll()
                    return nil
                case .failure(let error):
                    measurements.append(.imageUnavailable(String(describing: error)))
                case .success(let image):
                    let measuringStart = Date()
                    guard let outcome = await measure(image) else {
                        group.cancelAll()
                        return nil
                    }
                    measuringDuration += Date().timeIntervalSince(measuringStart)
                    measurements.append(.probed(outcome))
                }

                await onProgress(measurements.count)

                if hasNext && shouldStop(measurements) {
                    group.cancelAll()
                    let remainingCount = times.count - measurements.count
                    measurements.append(contentsOf: [SecondStageMeasurement](repeating: .notMeasured, count: remainingCount))
                    isStoppedEarly = true
                    break
                }
            }

            guard !Task.isCancelled else { return nil }
            return SecondStageRun(
                measurements: measurements,
                imageLoadingDuration: imageLoadingDuration,
                measuringDuration: measuringDuration,
                elapsedDuration: Date().timeIntervalSince(start),
                isStoppedEarly: isStoppedEarly
            )
        }
    }

    private static func load(
        _ time: CMTime,
        with loadImage: @Sendable (CMTime) async throws -> CGImage
    ) async -> LoadedImage {
        let start = Date()
        do {
            let image = try await loadImage(time)
            return LoadedImage(result: .success(image), duration: Date().timeIntervalSince(start))
        } catch {
            return LoadedImage(result: .failure(error), duration: Date().timeIntervalSince(start))
        }
    }
}

/// 二段目の結果を、実測ログと開発用パネルに出す文面にする
enum SecondStageSummary {
    /// 全体の集計
    static func lines(_ measurements: [SecondStageMeasurement]) -> [String] {
        let faces = measurements.compactMap(\.face)
        let noFaceCount = measurements.filter(\.hasNoFace).count
        let notMeasuredCount = measurements.filter { $0 == .notMeasured }.count
        let failedCount = measurements.count - faces.count - noFaceCount - notMeasuredCount
        let stoppedText = notMeasuredCount > 0 ? " / 打ち切りで未測定 \(notMeasuredCount)" : ""
        let countLine = "対象 \(measurements.count)件: 顔あり \(faces.count) / 顔なし \(noFaceCount) / 測定できず \(failedCount)"
            + stoppedText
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
        case .notMeasured:
            return "未測定（結果が変わらないと確定して打ち切り）"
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

    /// 二段目にかかった時間の文面（実測ログと開発用パネルで共通）
    static func durationText(_ run: SecondStageRun) -> String {
        String(
            format: "%.1f秒（重ねて実行。画像の取り出し待ちの合計 %.1f秒、測定の合計 %.1f秒）",
            run.elapsedDuration,
            run.imageLoadingDuration,
            run.measuringDuration
        )
    }

    /// 顔の明るさの境目と、その計算の元になった値の文面（境目が効きすぎていないかを実測で見るため）
    static func faceBrightnessLimitText(_ measurements: [SecondStageMeasurement]) -> String {
        guard let quartiles = SecondStageScoring.faceBrightnessQuartiles(measurements),
              let limit = SecondStageScoring.faceBrightnessLimit(measurements) else {
            return "判定なし（顔を測れたフレームが少ない）"
        }
        return String(format: "%.1f（下位4分の1 %.1f、上位4分の1 %.1f）", limit, quartiles.lower, quartiles.upper)
    }

    /// 実測用のログ全体: 二段目の時間・集計・フレームごとの値。framesは測った一覧（一段目の点数のまま）。
    /// keptIndicesは、連続フレームの整理で一覧に残した添字（整理していない場合はnil。gradesがnilなら使わない）
    static func logLines(
        run: SecondStageRun,
        frames: [ScoredFrame],
        grades: [SecondStageGrade]?,
        probeTimings: FrameProbeTimings,
        keptIndices: [Int]? = nil
    ) -> [String] {
        let header = [
            "🔬 [二段目]",
            "  時間: \(durationText(run))",
            String(
                format: "  測定の内訳: 顔の検出 %.1f秒、鮮明さなどの計算 %.1f秒",
                probeTimings.faceDetection,
                probeTimings.measuring
            )
        ]
        let summary = lines(run.measurements).map { "  \($0)" }
        let clusters = FrameClusters.statisticsLines(seconds: frames.map { $0.time.seconds }).map { "  \($0)" }
        guard let grades else {
            let reason = "  反映: なし（顔を測れたフレームが過半数に届かないため、一段目の結果のまま）"
            let frameLines = zip(frames, run.measurements).map { frame, measurement in
                "  \(frame.timeLabel) 一段目\(frame.score) | \(text(for: measurement))"
            }
            return header + summary + clusters + [reason] + frameLines
        }
        let tooBrightCount = grades.filter(\.isFaceTooBright).count
        let starredCount = grades.filter(\.isSegmentBest).count
        let applied = [
            "  顔の明るさの境目: \(faceBrightnessLimitText(run.measurements)) 超えたフレーム \(tooBrightCount)枚（区間ベストの候補から外す）",
            "  反映: あり 区間ベスト \(starredCount)枚 \(VideoScoringViewModel.scoreSummaryText(grades.map(\.score)))"
        ]
        let keptIndexSet = keptIndices.map(Set.init)
        let deduplicated = keptIndices.map { [deduplicationText(frameCount: frames.count, keptCount: $0.count)] } ?? []
        let frameLines = frames.indices.map { index in
            let gradeText = gradeText(firstStageScore: frames[index].score, grade: grades[index])
            let removedText = keptIndexSet.map { $0.contains(index) ? "" : "（整理で外す）" } ?? ""
            return "  \(frames[index].timeLabel) \(gradeText)\(removedText) | \(text(for: run.measurements[index]))"
        }
        return header + summary + clusters + applied + deduplicated + frameLines
    }

    /// 連続フレームの整理で、一覧が何枚から何枚になったかの文面
    private static func deduplicationText(frameCount: Int, keptCount: Int) -> String {
        String(
            format: "  整理: %d枚 → %d枚（間隔%.2f秒以内・長さ%.1f秒までのかたまりごとに1枚。区間ベストは必ず残す）",
            frameCount,
            keptCount,
            FrameDeduplication.maxNeighborGap,
            FrameDeduplication.maxSpan
        )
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
