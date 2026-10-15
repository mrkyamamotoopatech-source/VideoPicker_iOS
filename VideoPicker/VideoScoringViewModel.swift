//
//  VideoScoringViewModel.swift
//  VideoPicker
//
//  Created by 山本敬之 on 2026/01/20.
//

import AVFoundation
import Photos
import UIKit

/// 動作確認用のログ。Debugビルドでのみ出力する
private func debugLog(_ message: @autoclosure () -> String) {
#if DEBUG
    print(message())
#endif
}

/// 実測用のログ。開発者の手元のビルドであれば、Releaseビルドでも出力する（実際の速度で測るため）
private func developerLog(_ message: @autoclosure () -> String) {
    guard DeveloperBuild.isEnabled else { return }
    print(message())
}

enum ScoringMode {
    case person
    case scenery
}

enum ScoringQuality: Int, CaseIterable {
    case low = 0    // 128x128 - 高速処理
    case medium = 1 // 256x256 - バランス（デフォルト）
    case high = 2   // 512x512 - 高精度
    
    var imageSize: CGFloat {
        switch self {
        case .low: return 128
        case .medium: return 256
        case .high: return 512
        }
    }
    
    var displayName: String {
        switch self {
        case .low: return InfoPlistStrings.string("VP_ScoringQuality_Low")
        case .medium: return InfoPlistStrings.string("VP_ScoringQuality_Medium")
        case .high: return InfoPlistStrings.string("VP_ScoringQuality_High")
        }
    }
    
    var description: String {
        switch self {
        case .low: return InfoPlistStrings.string("VP_ScoringQuality_Low_Description")
        case .medium: return InfoPlistStrings.string("VP_ScoringQuality_Medium_Description")
        case .high: return InfoPlistStrings.string("VP_ScoringQuality_High_Description")
        }
    }
}

@MainActor
final class VideoScoringViewModel: ObservableObject {
    @Published var isScoring = false
    @Published var scoredFrames: [ScoredFrame] = []
    @Published var currentProgress: Float = 0.0 // 進捗率 (0.0 - 1.0)
    @Published var currentTime: String = "0:00" // 現在の採点時間
    @Published var totalDuration: String = "0:00" // 動画の全長
    /// 進捗の見出しに出す段階。二段目の間は「仕上げ中」
    @Published private(set) var scoringPhase: ScoringProgress.Phase = .scoring

    private(set) var scoringMode: ScoringMode = .person
    private(set) var scoringQuality: ScoringQuality = .medium
    private var scoringTask: Task<Void, Never>?
    /// 採点の実行ごとの通し番号。古いタスクの終了処理を見分けるために使う
    private var runTracker = ScoringRunTracker()
    /// 直近の採点にかかった時間（秒）。採点が最後まで終わるまではnil。開発用の詳細表示に使う
    @Published private(set) var scoringDuration: TimeInterval?
    /// 開発用: 直近の二段目の実行結果（かかった時間の表示に使う）。実行していない、または終わるまではnil。
    /// measurementsは連続フレームを整理する前の全件なので、整理後のscoredFramesとは添字で対応しない
    @Published private(set) var secondStageRun: SecondStageRun?
    /// 開発用: 直近の採点で、二段目の結果を点数と区間ベストに反映したかどうか
    @Published private(set) var isSecondStageApplied = false

    private let asset: PHAsset
    private let assetLoader: VideoAssetLoader
    /// 人物モードの顔検出（MediaPipe）。初期化に失敗した場合はnilで、従来の人物判定のみで採点する
    private let personBlurScorer: PersonBlurScorer?
    private(set) var avAsset: AVAsset?
    private(set) var videoTransform: CGAffineTransform = .identity
    var highestScore: Int {
        scoredFrames.map(\.score).max() ?? 0
    }

    init(
        asset: PHAsset,
        assetLoader: VideoAssetLoader = VideoAssetLoader(),
        personBlurScorer: PersonBlurScorer? = PersonBlurScorer.shared
    ) {
        self.asset = asset
        self.assetLoader = assetLoader
        self.personBlurScorer = personBlurScorer
    }

    func rescore(for mode: ScoringMode) {
        guard mode != scoringMode else { return }
        cancelScoring()
        scoringMode = mode
        scoredFrames = []
        startScoring()
    }
    
    func updateScoringQuality(_ quality: ScoringQuality) {
        guard quality != scoringQuality else { return }
        scoringQuality = quality
        // 採点中の場合は再実行
        if isScoring {
            cancelScoring()
            scoredFrames = []
            startScoring()
        }
    }

    func startScoring() {
        guard scoringTask == nil, scoredFrames.isEmpty else { return }

        // 開始と同時に採点中にする。タスクが動き出すまでの間に、確認なしで戻れてしまうのを防ぐ
        runTracker = runTracker.advanced()
        let runID = runTracker.latestRunID
        isScoring = true
        scoringPhase = .scoring
        scoringDuration = nil
        secondStageRun = nil
        isSecondStageApplied = false

        // Detached Taskで採点処理を実行（ViewControllerのライフサイクルに依存しない）
        scoringTask = Task.detached { [weak self] in
            guard let self else { return }
            await self.performScoring(runID: runID)
        }
        
        developerLog("📊 [採点開始] バックグラウンドタスクで採点処理を開始しました")
    }

    func cancelScoring() {
        developerLog("📊 [採点キャンセル] 採点処理をキャンセルします")
        // 中止したタスクが後から実行する終了処理を無効にする
        runTracker = runTracker.advanced()
        scoringTask?.cancel()
        scoringTask = nil
        isScoring = false
        scoringPhase = .scoring
    }

    /// 採点タスクの終了処理。中止やモード切り替えで置き換えられた古いタスクからの呼び出しは無視する
    /// （無視しないと、やり直した新しい採点の「採点中」を古いタスクが取り消してしまう）
    private func finishScoring(runID: Int) {
        guard runTracker.isLatest(runID) else { return }
        isScoring = false
        scoringPhase = .scoring
        scoringTask = nil
        // 採点完了時に進捗を100%に
        currentProgress = 1.0
        currentTime = totalDuration
        developerLog("📊 [採点完了] 採点処理が完了しました")
    }

    private func performScoring(runID: Int) async {
        guard scoredFrames.isEmpty else {
            finishScoring(runID: runID)
            return
        }

        developerLog("📊 [採点処理開始] パフォーマンス採点を開始")

        defer {
            Task { @MainActor in
                finishScoring(runID: runID)
            }
        }

        let avAsset = await assetLoader.loadAVAsset(for: asset)
        guard !Task.isCancelled else { return }
        
        // AVAssetを保存
        await MainActor.run {
            self.avAsset = avAsset
        }
        
        await scoreFrames(from: avAsset)
    }

    private func scoreFrames(from asset: AVAsset) async {
        if Task.isCancelled { return }
        
        guard let track = try? await asset.loadTracks(withMediaType: .video).first else { return }
        
        // 動画の全長を取得
        let duration = (try? await asset.load(.duration)) ?? asset.duration
        let totalSeconds = CMTimeGetSeconds(duration)
        
        // ビデオの向きを取得して保存
        let transform = (try? await track.load(.preferredTransform)) ?? CGAffineTransform.identity
        // 二段目を実行する場合は、進捗を一段目と二段目で分け合う。配分は動画のフレーム数の見積もりから決める
        // 二段目の1枚あたりの重さは、オリジナルの画素数から見積もる
        let nominalFrameRate = (try? await track.load(.nominalFrameRate)) ?? 0
        let naturalSize = (try? await track.load(.naturalSize)) ?? .zero
        let firstStageShare = runsSecondStage
            ? ScoringProgress.firstStageShare(
                estimatedFrameCount: Double(nominalFrameRate) * totalSeconds,
                secondStageFrameCount: Self.maxListedFrames,
                secondStageFrameCost: ScoringProgress.secondStageFrameCost(naturalSize: naturalSize)
            )
            : 1
        await MainActor.run {
            self.videoTransform = transform
            self.totalDuration = Self.formatDuration(totalSeconds)
            self.currentProgress = 0.0
            self.currentTime = "0:00"
        }
        
        do {
            let reader = try AVAssetReader(asset: asset)
            
            // 品質設定に基づいたサイズで処理
            let thumbnailSize = scoringQuality.imageSize
            let outputSettings: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: thumbnailSize,
                kCVPixelBufferHeightKey as String: thumbnailSize
            ]
            
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
            output.alwaysCopiesSampleData = false
            reader.add(output)
            
            guard reader.startReading() else { return }
            
            // 早期スキップ戦略の状態管理
            var adaptiveFrameSkip = 1 // フレームスキップ間隔
            var lowScoreStreak = 0   // 連続低スコア回数
            var framesProcessedSinceSkip = 0 // スキップ後の処理フレーム数
            
            // パフォーマンス統計
            let processingStartTime = Date()
            var totalFramesRead = 0
            var totalFramesProcessed = 0
            var totalFramesSkipped = 0
            var fastPersonSkipCount = 0
            
            debugLog("🚀 [高速化開始] モード: \(scoringMode == .person ? "人物" : "風景") - 早期スキップ戦略有効")
            
            // メモリ効率的なバッチ処理
            let batchSize = 20
            var frameIndex = 0
            var topFrames: [ScoredFrame] = [] // 上位フレームを保持
            let maxKeepFrames = Self.maxListedFrames
            
            var currentBatch: [(UIImage, CMTime)] = []
            currentBatch.reserveCapacity(batchSize)
            
            while reader.status == .reading {
                if Task.isCancelled {
                    reader.cancelReading()
                    return
                }
                
                // autoreleasepoolからasync操作を移動
                let sampleBufferData: (CMSampleBuffer, CMTime, CVPixelBuffer)? = autoreleasepool {
                    guard let sampleBuffer = output.copyNextSampleBuffer(),
                          let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                        return nil
                    }
                    
                    let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                    return (sampleBuffer, timestamp, pixelBuffer)
                }
                
                guard let (sampleBuffer, timestamp, pixelBuffer) = sampleBufferData else {
                    continue
                }
                
                totalFramesRead += 1
                
                // 進捗更新（定期的に）
                if totalFramesRead % 30 == 0 { // 30フレームごとに更新
                    let currentSeconds = CMTimeGetSeconds(timestamp)
                    await MainActor.run {
                        if totalSeconds > 0 {
                            self.currentProgress = ScoringProgress.firstStage(
                                fraction: currentSeconds / totalSeconds,
                                share: firstStageShare
                            )
                            self.currentTime = Self.formatDuration(currentSeconds)
                        }
                    }
                }
                
                // 早期スキップ戦略: フレーム間隔調整
                if frameIndex % adaptiveFrameSkip != 0 {
                    frameIndex += 1
                    totalFramesSkipped += 1
                    continue
                }
                
                // PixelBufferからUIImageに変換（サムネイルサイズ）
                if let image = pixelBufferToUIImage(pixelBuffer, transform: transform) {
                    currentBatch.append((image, timestamp))
                }
                
                frameIndex += 1
                framesProcessedSinceSkip += 1
                
                // バッチが満杯になったら処理
                if currentBatch.count >= batchSize {
                    totalFramesProcessed += currentBatch.count
                    
                    let skipStrategy = await processBatchWithEarlySkip(
                        currentBatch,
                        topFrames: &topFrames,
                        maxKeep: maxKeepFrames,
                        lowScoreStreak: lowScoreStreak,
                        fastPersonSkipCount: &fastPersonSkipCount
                    )
                    
                    // スキップ戦略の更新とログ
                    let oldSkip = adaptiveFrameSkip
                    lowScoreStreak = skipStrategy.lowScoreStreak
                    adaptiveFrameSkip = skipStrategy.frameInterval
                    
                    if oldSkip != adaptiveFrameSkip {
                        debugLog("⚡ [フレームスキップ変更] \(oldSkip) → \(adaptiveFrameSkip) (低スコア連続: \(lowScoreStreak))")
                    }
                    
                    framesProcessedSinceSkip = 0
                    currentBatch.removeAll(keepingCapacity: true)
                }
            }
            
            // 中止された採点の結果で、やり直した新しい採点の一覧を書き換えない
            guard !Task.isCancelled else {
                reader.cancelReading()
                return
            }
            
            // 残りのバッチを処理
            if !currentBatch.isEmpty {
                totalFramesProcessed += currentBatch.count
                _ = await processBatchWithEarlySkip(
                    currentBatch,
                    topFrames: &topFrames,
                    maxKeep: maxKeepFrames,
                    lowScoreStreak: lowScoreStreak,
                    fastPersonSkipCount: &fastPersonSkipCount
                )
            }
            
            // 最終統計ログ
            let processingTime = Date().timeIntervalSince(processingStartTime)
            scoringDuration = processingTime
            let skipRate = totalFramesRead > 0 ? Double(totalFramesSkipped) / Double(totalFramesRead) * 100 : 0
            let fastSkipRate = totalFramesProcessed > 0 ? Double(fastPersonSkipCount) / Double(totalFramesProcessed) * 100 : 0
            
            developerLog("📊 [高速化統計]")
            developerLog("  処理時間: \(String(format: "%.2f", processingTime))秒")
            if totalFramesRead > 0 {
                // スキップの効き方に左右されないよう、読み込んだフレーム数で割る（動画どうしの比較用）
                let secondsPerThousandFrames = processingTime / Double(totalFramesRead) * 1000
                developerLog("  1000フレームあたり: \(String(format: "%.2f", secondsPerThousandFrames))秒（総読み込み基準）")
            }
            developerLog("  総読み込み: \(totalFramesRead)フレーム")
            developerLog("  実際処理: \(totalFramesProcessed)フレーム")
            developerLog("  間隔スキップ: \(totalFramesSkipped)フレーム (\(String(format: "%.1f", skipRate))%)")
            developerLog("  人物なしスキップ: \(fastPersonSkipCount)フレーム (\(String(format: "%.1f", fastSkipRate))%)")
            developerLog("  処理効率: \(String(format: "%.1f", Double(totalFramesProcessed) / processingTime))fps")
            if scoringMode == .person {
                logPersonDetectionSummary(context: "フレーム採点")
            }
            
            guard !Task.isCancelled else { return }
            
            // 一段目の最終結果: 採点中の一覧に、まだ含まれていない候補を足して選び直し、区間ベストの印を付ける
            let existingTimes = Set(scoredFrames.map { $0.time })
            let missingFrames = topFrames.filter {
                $0.score >= Self.minimumListedScore && !existingTimes.contains($0.time)
            }
            let firstStageFrames = FrameSelection.timeBalanced(
                scoredFrames + missingFrames,
                maxCount: maxKeepFrames,
                marksSegmentBest: true
            )
            developerLog("  \(Self.scoreSummaryText(firstStageFrames.map(\.score)))")

            guard runsSecondStage else {
                scoredFrames = firstStageFrames
                return
            }

            // 二段目が点数と区間ベストを付け直す。終わるまで区間ベストの印は出さない（後から別のフレームへ移るのを避ける）。
            // 測っている間も採点中の扱い（戻るときに確認が出る）で、進捗は一段目の割り当ての続きから進める
            scoredFrames = firstStageFrames.map { $0.withSegmentBest(false) }
            scoringPhase = .finishing
            currentProgress = Float(firstStageShare)
            currentTime = totalDuration
            await applySecondStage(asset: asset, firstStageFrames: firstStageFrames, firstStageShare: firstStageShare)

        } catch {
            developerLog("Frame scoring failed: \(error)")
        }
    }
    
    /// 採点結果の点数の集計。実測ログで、設定や実装を変える前後の点数を見比べるために使う。
    /// 同じ動画・同じ設定なら、毎回同じ値になる想定（結果を時刻順に取り込んでいるため）
    nonisolated static func scoreSummaryText(_ scores: [Int]) -> String {
        guard let minimum = scores.min(), let maximum = scores.max() else {
            return "点数: 0件"
        }
        let total = scores.reduce(0, +)
        let average = Double(total) / Double(scores.count)
        return String(format: "点数: %d件 合計 %d 平均 %.1f 最小 %d 最大 %d", scores.count, total, average, minimum, maximum)
    }

    /// 一覧に残すフレーム数の上限
    private static let maxListedFrames = 200

    /// 一覧に残す点数の下限
    private static let minimumListedScore = 60

    /// バッチ内のフレームを並列に採点し、候補（topFrames）と一覧（scoredFrames）に反映する。
    /// 次のバッチの間引き方を返す
    private func processBatchWithEarlySkip(
        _ batch: [(UIImage, CMTime)],
        topFrames: inout [ScoredFrame],
        maxKeep: Int,
        lowScoreStreak: Int,
        fastPersonSkipCount: inout Int
    ) async -> FrameSkipStrategy {
        // MainActorプロパティを先にキャプチャ
        let currentScoringMode = scoringMode
        var results: [(frame: ScoredFrame, isFastSkip: Bool)] = []
        results.reserveCapacity(batch.count)
        
        await withTaskGroup(of: (frame: ScoredFrame?, isFastSkip: Bool).self) { group in
            // バッチ内の各フレームを並列処理
            for (image, time) in batch {
                group.addTask { [weak self] in
                    guard let self = self else { return (frame: nil, isFastSkip: false) }
                    return autoreleasepool {
                        // 人物モードではMediaPipeで顔を検出する（検出器が使えない場合はnil）
                        let faceAnalysis = currentScoringMode == .person ? self.personBlurScorer?.analyze(image) : nil
                        let hasFace = faceAnalysis?.hasFace ?? false

                        // 早期スキップ戦略: 人物モードで顔も人物らしさもない場合は50点で即リターン
                        if currentScoringMode == .person && !hasFace && !self.hasPersonLikeContent(image) {
                            let timestamp = CMTimeGetSeconds(time)
                            debugLog("🏃‍♀️ [人物なしスキップ] \(String(format: "%.2f", timestamp))秒 → 50点")
                            return (frame: ScoredFrame(image: image, time: time, score: 50), isFastSkip: true)
                        }
                        
                        let frame = self.scoredFrame(
                            for: image,
                            time: time,
                            mode: currentScoringMode,
                            faceAnalysis: faceAnalysis
                        )
                        return (frame: frame, isFastSkip: false)
                    }
                }
            }
            
            for await result in group {
                if let frame = result.frame {
                    results.append((frame: frame, isFastSkip: result.isFastSkip))
                }
            }
        }
        
        // 中止された採点の結果で、やり直した新しい採点の一覧を書き換えない
        guard !Task.isCancelled else {
            return FrameSkipStrategy(lowScoreStreak: lowScoreStreak, frameInterval: 1)
        }
        
        // 並列処理の完了順は実行ごとに変わる。時刻順に並べ直してから反映し、同じ動画なら毎回同じ結果にする
        let batchFrames = results.map(\.frame).sorted { CMTimeCompare($0.time, $1.time) < 0 }
        fastPersonSkipCount += results.filter(\.isFastSkip).count
        let skipStrategy = FrameSkipStrategy.next(
            lowScoreStreak: lowScoreStreak,
            scoresInTimeOrder: batchFrames.map(\.score)
        )
        
        let listedFrames = batchFrames.filter { $0.score >= Self.minimumListedScore }
        guard !listedFrames.isEmpty else { return skipStrategy }
        
        // 候補は一覧より多めに保持する（最終処理で一覧に足す）
        topFrames = FrameSelection.topScoring(topFrames + listedFrames, maxCount: maxKeep * 2)
        // 採点中の一覧はバッチごとに1回だけ更新する（区間ベストフラグは最終処理で付ける）
        scoredFrames = FrameSelection.timeBalanced(scoredFrames + listedFrames, maxCount: maxKeep, marksSegmentBest: false)
        return skipStrategy
    }
    
    private nonisolated func pixelBufferToUIImage(_ pixelBuffer: CVPixelBuffer, transform: CGAffineTransform) -> UIImage? {
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let context = CIContext(options: nil)
        
        guard let cgImage = context.createCGImage(ciImage, from: ciImage.extent) else {
            return nil
        }
        
        // ビデオのtransformに基づいて適切なUIImage.Orientationを決定
        let orientation = Self.imageOrientation(from: transform)
        return UIImage(cgImage: cgImage, scale: 1.0, orientation: orientation)
    }
    
    private nonisolated static func imageOrientation(from transform: CGAffineTransform) -> UIImage.Orientation {
        // CGAffineTransformからUIImage.Orientationに変換
        let angle = atan2(transform.b, transform.a) * 180.0 / .pi
        
        // 浮動小数の誤差で89.99…になると切り捨てで向きを取り違えるため、四捨五入してから判定する
        switch Int(angle.rounded()) {
        case 90:
            return .right
        case -90, 270:
            return .left
        case 180:
            return .down
        default:
            return .up
        }
    }
    
    /// 詳細画面用: 採点したフレームと同じフレームを、オリジナル解像度で取り出す
    func generateOriginalFrameImage(at time: CMTime) async -> UIImage? {
        guard let avAsset = self.avAsset else { return nil }
        
        do {
            let cgImage = try await OriginalFrameImageSource(asset: avAsset).image(at: time)
            return UIImage(cgImage: cgImage)
        } catch {
            developerLog("オリジナル画像生成エラー: \(error)")
            return nil
        }
    }

    /// 二段目を実行するかどうか。顔の鮮明さで選び直すので、人物モードに限る
    private var runsSecondStage: Bool {
        scoringMode == .person
    }

    /// 一段目の最終一覧を時刻順にオリジナル解像度で測り、点数と区間ベストを付け直す。
    /// 反映した場合は、続けて並ぶほぼ同じ絵のフレームを1枚にまとめる（並び順は変えない）。中止された場合は何もしない。
    /// 顔を測れたフレームが過半数に届かなければ、一段目の点数と区間ベストのままにする
    /// （届かないと確定した時点で、残りを測らずに打ち切る）
    private func applySecondStage(asset: AVAsset, firstStageFrames: [ScoredFrame], firstStageShare: Double) async {
        guard !firstStageFrames.isEmpty else { return }

        let times = firstStageFrames.map(\.time)
        let frameCount = times.count
        // 画像の取り出しが二段目の時間のほとんどを占めるので、先の数枚を並列に取り出しておく
        let imageSource = ParallelFrameImageSource(asset: asset, times: times)
        await FrameProbeRunner.shared.resetTimings()
        // 進捗の通知は1枚ごとにメインスレッドへ戻って待つ。その間も先の取り出しは進むので、そのままにしている
        let run = await SecondStageRunner.run(
            times: times,
            loadImage: { try await imageSource.image(at: $0) },
            // 採点に使うのは顔の値だけなので、画像全体の値は測らない
            measure: { await FrameProbeRunner.shared.run($0, scope: .faceOnly) },
            shouldStop: { SecondStageScoring.cannotReachMajority($0, frameCount: frameCount) },
            onProgress: { [weak self] measuredCount in
                await self?.updateSecondStageProgress(
                    measuredCount: measuredCount,
                    frameCount: frameCount,
                    firstStageShare: firstStageShare
                )
            }
        )
        // 途中で打ち切った、または中止された場合に、先に取り出し始めた分が残るので止める
        await imageSource.cancel()
        let probeTimings = await FrameProbeRunner.shared.timings
        // 中止された採点の結果で、やり直した新しい採点の一覧を書き換えない
        guard let run, !Task.isCancelled else {
            developerLog("🔬 [二段目] 中止されたため結果なし")
            return
        }

        let measuredFrames = zip(firstStageFrames, run.measurements).map { frame, measurement in
            frame.withSecondStage(measurement)
        }
        let grades = SecondStageScoring.grades(times: times, measurements: run.measurements)
        // 連続フレームの整理は、二段目を反映した場合だけ行う（反映しない動画には、1枚を選ぶ材料がない）
        let keptIndices = grades.map {
            FrameDeduplication.keptIndices(times: times, measurements: run.measurements, grades: $0)
        }
        if let grades, let keptIndices {
            let gradedFrames = zip(measuredFrames, grades).map { frame, grade in
                frame.withSecondStageGrade(grade)
            }
            scoredFrames = keptIndices.map { gradedFrames[$0] }
        } else {
            scoredFrames = measuredFrames
        }
        secondStageRun = run
        isSecondStageApplied = grades != nil

        // 開発者ビルド以外ではログを出さないので、行も組み立てない
        guard DeveloperBuild.isEnabled else { return }
        let logLines = SecondStageSummary.logLines(
            run: run,
            frames: firstStageFrames,
            grades: grades,
            probeTimings: probeTimings,
            keptIndices: keptIndices
        )
        for line in logLines {
            developerLog(line)
        }
    }

    /// 二段目で測り終えた枚数に応じて進捗を進める。中止された採点からの更新は無視する
    private func updateSecondStageProgress(measuredCount: Int, frameCount: Int, firstStageShare: Double) {
        guard !Task.isCancelled else { return }
        currentProgress = ScoringProgress.secondStage(
            measuredCount: measuredCount,
            frameCount: frameCount,
            firstStageShare: firstStageShare
        )
    }

    /// 動作確認用: 顔検出の利用状況を出力する。検出器が使えなかった場合もその旨を出す
    private func logPersonDetectionSummary(context: String) {
        guard let scorer = personBlurScorer else {
            debugLog("⚠️ [PersonDetection] 顔検出は無効（初期化失敗）。\(context)は従来の人物判定のみで実行")
            return
        }
        scorer.logSummary(context: context)
    }

    /// 画像を読めなかったフレームの点数
    private static let unreadableFrameScore = 0

    /// フレーム1枚を採点する。画像を読めない場合は0点として扱い、内訳は付けない
    private nonisolated func scoredFrame(
        for image: UIImage,
        time: CMTime,
        mode: ScoringMode,
        faceAnalysis: FrameFaceAnalysis?
    ) -> ScoredFrame {
        guard let cgImage = image.cgImage, let luminance = FrameScoring.luminanceGrid(of: cgImage) else {
            return ScoredFrame(image: image, time: time, score: Self.unreadableFrameScore)
        }
        let breakdown = FrameScoring.breakdown(
            measurements: FrameScoring.measurements(luminance: luminance),
            mode: mode,
            faceAnalysis: faceAnalysis
        )
        return ScoredFrame(image: image, time: time, score: breakdown.frameScore, breakdown: breakdown)
    }

    // 早期スキップ用の軽量人物検出（16x16で高速チェック）
    private nonisolated func hasPersonLikeContent(_ image: UIImage) -> Bool {
        guard let cgImage = image.cgImage else { return false }
        
        // 超高速チェック用の小さなサイズ
        let quickSize = 16
        let bytesPerPixel = 4
        let bytesPerRow = quickSize * bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: quickSize * quickSize * bytesPerPixel)
        
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: &pixels,
            width: quickSize,
            height: quickSize,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return false // 人物なしと判定
        }
        
        context.interpolationQuality = .low
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: quickSize, height: quickSize))
        
        var luminance = [Double](repeating: 0, count: quickSize * quickSize)
        for index in 0..<quickSize * quickSize {
            let offset = index * bytesPerPixel
            let red = Double(pixels[offset]) / 255.0
            let green = Double(pixels[offset + 1]) / 255.0
            let blue = Double(pixels[offset + 2]) / 255.0
            let value = red * 0.2126 + green * 0.7152 + blue * 0.0722
            luminance[index] = value
        }
        
        // 中央部分の分散をチェック（人物らしいかどうかの簡易判定）
        let centerX = quickSize / 2
        let centerY = quickSize / 2
        let radius = quickSize / 4
        
        var centerSum = 0.0
        var validPixels = 0
        
        for y in (centerY - radius)..<(centerY + radius) {
            for x in (centerX - radius)..<(centerX + radius) {
                if y >= 0 && y < quickSize && x >= 0 && x < quickSize {
                    let index = y * quickSize + x
                    let value = luminance[index]
                    
                    // 白飛びや真っ黒でないピクセル
                    if value > 0.1 && value < 0.9 {
                        centerSum += value
                        validPixels += 1
                    }
                }
            }
        }
        
        // 有効なピクセルが半分以上ある場合のみ人物候補とみなす
        let totalCenterPixels = (radius * 2) * (radius * 2)
        let hasPersonContent = validPixels > totalCenterPixels / 2
        
#if DEBUG
        // デバッグ用: 10%の確率でログ出力（大量ログを避けるため）
        if Int.random(in: 1...10) == 1 {
            let validRatio = Double(validPixels) / Double(totalCenterPixels) * 100
            debugLog("👁️ [軽量人物検出] 有効ピクセル: \(validPixels)/\(totalCenterPixels) (\(String(format: "%.1f", validRatio))%) → \(hasPersonContent ? "人物あり" : "人物なし")")
        }
#endif
        
        return hasPersonContent
    }
    
    /// 秒数を分:秒形式にフォーマット
    private static func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let totalSeconds = Int(seconds)
        let minutes = totalSeconds / 60
        let remainingSeconds = totalSeconds % 60
        return String(format: "%d:%02d", minutes, remainingSeconds)
    }
}
