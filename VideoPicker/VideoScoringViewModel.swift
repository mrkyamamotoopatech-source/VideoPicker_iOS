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

struct ScoredFrame: Identifiable {
    let id = UUID()
    let image: UIImage
    let time: CMTime
    let score: Int
    var isSegmentBest: Bool = false // 区間内最高得点フラグ
    /// 点数の内訳（開発用の詳細表示に使う）。採点を省略したフレームではnil
    var breakdown: FrameScoreBreakdown? = nil

    var timeLabel: String {
        formatTimestamp(time)
    }
    
    var category: String {
        guard isSegmentBest else { return "" }
        switch score {
        case 90...100: return "🏆" // 金メダル
        case 75...89:  return "🥈" // 銀メダル  
        case 60...74:  return "🥉" // 銅メダル
        default:       return ""
        }
    }
    
    // 区間ベストフラグを設定するヘルパー
    func withSegmentBest(_ isBest: Bool) -> ScoredFrame {
        var frame = self
        frame.isSegmentBest = isBest
        return frame
    }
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

    private(set) var scoringMode: ScoringMode = .person
    private(set) var scoringQuality: ScoringQuality = .medium
    private var scoringTask: Task<Void, Never>?
    /// 採点の実行ごとの通し番号。古いタスクの終了処理を見分けるために使う
    private var runTracker = ScoringRunTracker()
    /// 直近の採点にかかった時間（秒）。採点が最後まで終わるまではnil。開発用の詳細表示に使う
    @Published private(set) var scoringDuration: TimeInterval?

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
        scoringDuration = nil

        // Detached Taskで採点処理を実行（ViewControllerのライフサイクルに依存しない）
        scoringTask = Task.detached { [weak self] in
            guard let self else { return }
            await self.performScoring(runID: runID)
        }
        
        NSLog("📊 [採点開始] バックグラウンドタスクで採点処理を開始しました")
    }

    func cancelScoring() {
        NSLog("📊 [採点キャンセル] 採点処理をキャンセルします")
        // 中止したタスクが後から実行する終了処理を無効にする
        runTracker = runTracker.advanced()
        scoringTask?.cancel()
        scoringTask = nil
        isScoring = false
    }

    /// 採点タスクの終了処理。中止やモード切り替えで置き換えられた古いタスクからの呼び出しは無視する
    /// （無視しないと、やり直した新しい採点の「採点中」を古いタスクが取り消してしまう）
    private func finishScoring(runID: Int) {
        guard runTracker.isLatest(runID) else { return }
        isScoring = false
        scoringTask = nil
        // 採点完了時に進捗を100%に
        currentProgress = 1.0
        currentTime = totalDuration
        NSLog("📊 [採点完了] 採点処理が完了しました")
    }

    private func performScoring(runID: Int) async {
        guard scoredFrames.isEmpty else {
            finishScoring(runID: runID)
            return
        }

        NSLog("📊 [採点処理開始] パフォーマンス採点を開始")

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
            let maxKeepFrames = 200 // 最大保持フレーム数（大幅に増加）
            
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
                            self.currentProgress = Float(currentSeconds / totalSeconds)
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
                    
                    let (processedBatch, skipInfo) = await processBatchWithEarlySkip(
                        currentBatch, 
                        topFrames: &topFrames, 
                        maxKeep: maxKeepFrames,
                        lowScoreStreak: lowScoreStreak,
                        fastPersonSkipCount: &fastPersonSkipCount
                    )
                    
                    // スキップ戦略の更新とログ
                    let oldSkip = adaptiveFrameSkip
                    lowScoreStreak = skipInfo.lowScoreStreak
                    adaptiveFrameSkip = skipInfo.adaptiveFrameSkip
                    
                    if oldSkip != adaptiveFrameSkip {
                        debugLog("⚡ [フレームスキップ変更] \(oldSkip) → \(adaptiveFrameSkip) (低スコア連続: \(lowScoreStreak))")
                    }
                    
                    framesProcessedSinceSkip = 0
                    currentBatch.removeAll(keepingCapacity: true)
                }
            }
            
            // 残りのバッチを処理
            if !currentBatch.isEmpty {
                totalFramesProcessed += currentBatch.count
                let (_, _) = await processBatchWithEarlySkip(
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
            
            // 最終結果の確認と補完（リアルタイム更新で既に設定されているものを保持）
            await MainActor.run {
                // リアルタイム更新で蓄積されたscoredFramesに、まだ含まれていないtopFramesの要素を追加
                var allFrames = self.scoredFrames
                let existingTimes = Set(self.scoredFrames.map { $0.time })
                
                for frame in topFrames {
                    if frame.score >= 60 && !existingTimes.contains(frame.time) {
                        allFrames.append(frame)
                    }
                }
                
                // 時間順でソートして最終結果を設定
                let sortedFrames = allFrames.sorted { CMTimeCompare($0.time, $1.time) < 0 }
                
                // 最終的に区間ベストフラグを設定
                debugLog("🔧 [最終処理] 区間ベストフラグを設定中: \(sortedFrames.count)枚")
                let maxKeepFrames = 200 // 明示的に200枚制限
                self.scoredFrames = self.selectTimeBalancedFrames(sortedFrames, maxCount: min(maxKeepFrames, sortedFrames.count))
                
                // デバッグ: 星がついたフレーム数をカウント
                let starredCount = self.scoredFrames.filter { $0.isSegmentBest }.count
                debugLog("⭐ [最終結果] 星付きフレーム数: \(starredCount)枚")
                
                // 最低限1つは表示
                if self.scoredFrames.isEmpty && !topFrames.isEmpty {
                    let bestFrame = topFrames.max { $0.score < $1.score }!.withSegmentBest(true)
                    self.scoredFrames.append(bestFrame)
                }

                developerLog("  \(Self.scoreSummaryText(self.scoredFrames.map(\.score)))")
            }

        } catch {
            NSLog("Frame scoring failed: %@", "\(error)")
        }
    }
    
    /// 採点結果の点数の集計。実測ログで、設定や実装を変える前後の点数を見比べるために使う。
    /// 同じ動画・同じ設定でも一覧に残るフレームが実行ごとに少し変わるので、完全には一致しない
    nonisolated static func scoreSummaryText(_ scores: [Int]) -> String {
        guard let minimum = scores.min(), let maximum = scores.max() else {
            return "点数: 0件"
        }
        let total = scores.reduce(0, +)
        let average = Double(total) / Double(scores.count)
        return String(format: "点数: %d件 合計 %d 平均 %.1f 最小 %d 最大 %d", scores.count, total, average, minimum, maximum)
    }

    // 早期スキップ戦略情報
    private struct SkipStrategyInfo {
        let lowScoreStreak: Int
        let adaptiveFrameSkip: Int
    }
    
    /// 時間軸バランスを考慮したフレーム選択
    private func selectTimeBalancedFrames(_ frames: [ScoredFrame], maxCount: Int) -> [ScoredFrame] {
        guard frames.count > maxCount else { return frames }
        
        // 動画の開始時間と終了時間を取得
        guard let firstTime = frames.first?.time.seconds,
              let lastTime = frames.last?.time.seconds else {
            // フォールバック: 単純に高スコア順で選択
            return Array(frames.sorted { $0.score > $1.score }.prefix(maxCount))
        }
        
        let totalDuration = lastTime - firstTime
        let segmentCount = min(10, maxCount / 10) // 最大10区間、最低各区間10枚
        let segmentDuration = totalDuration / Double(segmentCount)
        let framesPerSegment = maxCount / segmentCount
        let extraFrames = maxCount % segmentCount
        
        var result: [ScoredFrame] = []
        
        debugLog("🎯 [時間軸バランス選択] 総フレーム数: \(frames.count) → \(maxCount)枚に制限")
        debugLog("   区間数: \(segmentCount), 区間あたり: \(framesPerSegment)枚")
        
        for i in 0..<segmentCount {
            let segmentStart = firstTime + Double(i) * segmentDuration
            let segmentEnd = firstTime + Double(i + 1) * segmentDuration
            
            // 各区間のフレームを抽出
            let segmentFrames = frames.filter { frame in
                let frameTime = frame.time.seconds
                return frameTime >= segmentStart && frameTime < segmentEnd
            }
            
            // 区間内で高スコア順にソート
            let sortedSegmentFrames = segmentFrames.sorted { $0.score > $1.score }
            
            // 各区間から指定枚数を選択（最後の区間は余剰分も追加）
            let countForThisSegment = framesPerSegment + (i < extraFrames ? 1 : 0)
            let selectedFromSegment = Array(sortedSegmentFrames.prefix(countForThisSegment))
            
            // 区間内の最高得点フレームにフラグを設定
            if let bestFrame = selectedFromSegment.first {
                let bestFrameWithFlag = bestFrame.withSegmentBest(true)
                result.append(bestFrameWithFlag)
                result.append(contentsOf: selectedFromSegment.dropFirst())
                
                debugLog("   ⭐ 区間\(i+1)のベスト: \(bestFrame.score)点 (\(formatTimestamp(bestFrame.time))) - isSegmentBest=\(bestFrameWithFlag.isSegmentBest)")
            } else {
                result.append(contentsOf: selectedFromSegment)
            }
            
            if !selectedFromSegment.isEmpty {
                let segmentMinutes = Int(segmentStart / 60)
                let segmentSeconds = Int(segmentStart.truncatingRemainder(dividingBy: 60))
                debugLog("   区間\(i+1) (\(segmentMinutes):\(String(format: "%02d", segmentSeconds))~): \(selectedFromSegment.count)枚選択 (最高\(selectedFromSegment.first?.score ?? 0)点)")
            }
        }
        
        // 時間順でソートして返却
        let finalResult = result.sorted { CMTimeCompare($0.time, $1.time) < 0 }
        
        debugLog("📊 [選択完了] 最終的に\(finalResult.count)枚を時間軸バランスで選択")
        return finalResult
    }
    
    /// 時間軸バランスを考慮したフレーム選択（区間ベストフラグなし版）
    private func selectTimeBalancedFramesWithoutFlag(_ frames: [ScoredFrame], maxCount: Int) -> [ScoredFrame] {
        guard frames.count > maxCount else { return frames }
        
        // 動画の開始時間と終了時間を取得
        guard let firstTime = frames.first?.time.seconds,
              let lastTime = frames.last?.time.seconds else {
            // フォールバック: 単純に高スコア順で選択
            return Array(frames.sorted { $0.score > $1.score }.prefix(maxCount))
        }
        
        let totalDuration = lastTime - firstTime
        let segmentCount = min(10, maxCount / 10) // 最大10区間、最低各区間10枚
        let segmentDuration = totalDuration / Double(segmentCount)
        let framesPerSegment = maxCount / segmentCount
        let extraFrames = maxCount % segmentCount
        
        var result: [ScoredFrame] = []
        
        for i in 0..<segmentCount {
            let segmentStart = firstTime + Double(i) * segmentDuration
            let segmentEnd = firstTime + Double(i + 1) * segmentDuration
            
            // 各区間のフレームを抽出
            let segmentFrames = frames.filter { frame in
                let frameTime = frame.time.seconds
                return frameTime >= segmentStart && frameTime < segmentEnd
            }
            
            // 区間内で高スコア順にソート
            let sortedSegmentFrames = segmentFrames.sorted { $0.score > $1.score }
            
            // 各区間から指定枚数を選択（フラグ設定なし）
            let countForThisSegment = framesPerSegment + (i < extraFrames ? 1 : 0)
            let selectedFromSegment = Array(sortedSegmentFrames.prefix(countForThisSegment))
            
            result.append(contentsOf: selectedFromSegment)
        }
        
        // 時間順でソートして返却
        return result.sorted { CMTimeCompare($0.time, $1.time) < 0 }
    }
    
    private func processBatchWithEarlySkip(
        _ batch: [(UIImage, CMTime)], 
        topFrames: inout [ScoredFrame], 
        maxKeep: Int,
        lowScoreStreak: Int,
        fastPersonSkipCount: inout Int
    ) async -> (processedFrames: [ScoredFrame], skipInfo: SkipStrategyInfo) {
        var currentLowScoreStreak = lowScoreStreak
        var newAdaptiveFrameSkip = 1
        var processedFrames: [ScoredFrame] = []
        
        // MainActorプロパティを先にキャプチャ
        let currentScoringMode = scoringMode
        
        var localFastPersonSkipCount = 0
        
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
            
            // 結果を収集してリアルタイムで表示
            for await result in group {
                if let frame = result.frame {
                    processedFrames.append(frame)
                    
                    // 高速スキップカウンターを更新
                    if result.isFastSkip {
                        localFastPersonSkipCount += 1
                    }
                    
                    // 早期スキップ戦略: スコアに基づくフレーム間隔調整
                    if frame.score < 70 {
                        currentLowScoreStreak += 1
                        // 連続3回低スコアの場合は0.5秒スキップ（30fps想定で15フレーム）
                        if currentLowScoreStreak >= 3 && newAdaptiveFrameSkip == 1 {
                            let timestamp = CMTimeGetSeconds(frame.time)
                            debugLog("🐌 [低スコア検出] \(String(format: "%.2f", timestamp))秒 - 連続\(currentLowScoreStreak)回低スコア → フレームスキップ15")
                            newAdaptiveFrameSkip = 15
                        }
                    } else {
                        if currentLowScoreStreak > 0 && newAdaptiveFrameSkip > 1 {
                            let timestamp = CMTimeGetSeconds(frame.time)
                            debugLog("🚀 [高スコア復帰] \(String(format: "%.2f", timestamp))秒 - スコア\(frame.score) → 全フレーム処理再開")
                        }
                        currentLowScoreStreak = 0
                        newAdaptiveFrameSkip = 1 // 高スコア時は全フレーム処理
                    }
                    
                    // 60点以上のフレームのみ保持
                    if frame.score >= 60 {
                        topFrames.append(frame)
                        
                        // リアルタイムでUIを更新（区間ベストフラグはなし）
                        await MainActor.run {
                            // 既存のscoredFramesに新しいフレームを追加
                            var currentFrames = self.scoredFrames
                            // フラグを無効化したフレームを追加
                            var frameWithoutFlag = frame
                            frameWithoutFlag.isSegmentBest = false
                            currentFrames.append(frameWithoutFlag)
                            
                            // 時間の昇順でソート
                            let sortedFrames = currentFrames.sorted { CMTimeCompare($0.time, $1.time) < 0 }
                            
                            // フレーム数を制限（区間ベストフラグは設定しない）
                            if sortedFrames.count > maxKeep {
                                // 時間軸バランスを保った選択（フラグなし版）
                                self.scoredFrames = self.selectTimeBalancedFramesWithoutFlag(sortedFrames, maxCount: maxKeep)
                            } else {
                                self.scoredFrames = sortedFrames
                            }
                        }
                    }
                    
                    // topFramesも同様にメモリ制限を適用（念のため）
                    if topFrames.count > maxKeep * 2 { // scoredFramesより多めに保持
                        // 高スコアのフレームを優先的に保持
                        topFrames.sort { $0.score > $1.score }
                        topFrames = Array(topFrames.prefix(maxKeep * 2))
                    }
                }
            }
        }
        
        // グローバルカウンターに追加
        fastPersonSkipCount += localFastPersonSkipCount
        
        return (
            processedFrames: processedFrames,
            skipInfo: SkipStrategyInfo(
                lowScoreStreak: currentLowScoreStreak,
                adaptiveFrameSkip: newAdaptiveFrameSkip
            )
        )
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
    
    // オリジナル解像度のフレーム画像を生成（簡易版）
    func generateOriginalFrameImage(at time: CMTime) async -> UIImage? {
        guard let avAsset = self.avAsset else { return nil }
        
        do {
            let imageGenerator = AVAssetImageGenerator(asset: avAsset)
            imageGenerator.appliesPreferredTrackTransform = true
            imageGenerator.requestedTimeToleranceAfter = CMTime(seconds: 0.1, preferredTimescale: 600)
            imageGenerator.requestedTimeToleranceBefore = CMTime(seconds: 0.1, preferredTimescale: 600)
            
            let cgImage = try await imageGenerator.image(at: time).image
            return UIImage(cgImage: cgImage)
        } catch {
            NSLog("オリジナル画像生成エラー: %@", "\(error)")
            return nil
        }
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

private func formatTimestamp(_ time: CMTime) -> String {
    let totalSeconds = max(time.seconds, 0)
    let totalMilliseconds = Int((totalSeconds * 1000).rounded(.down))
    let minutes = totalMilliseconds / 60000
    let seconds = (totalMilliseconds % 60000) / 1000
    let milliseconds = totalMilliseconds % 1000
    return InfoPlistStrings.formatted("VP_Format_Timestamp", minutes, seconds, milliseconds)
}
