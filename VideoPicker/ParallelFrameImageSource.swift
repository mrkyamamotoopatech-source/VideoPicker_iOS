//
//  ParallelFrameImageSource.swift
//  VideoPicker
//

import AVFoundation

/// 並列の取り出しで起きるエラー
enum ParallelFrameImageSourceError: Error {
    /// 渡した時刻の順と違う要求が来た
    case unexpectedRequest
    /// 取り出し役が1つもない
    case noLoader
}

/// 決まった時刻のフレームを順に取り出す。先の数枚を、取り出し役の数だけ並列に取り出しておく。
/// 生成器は1枚ごとに直前のキーフレームからデコードし直すので、1枚ずつ待つと遅い
/// （4K・60fpsの動画で1枚約0.15秒）。返す画像は、1枚ずつ取り出した場合と同じ。
/// image(at:)は、渡した時刻の順に、前の1枚が返ってから次を呼ぶこと。
/// 取り出し役1つへの要求は同時に1つだけになる（番号を取り出し役の数で割った余りで振り分けるので、
/// 同じ取り出し役を使う前の1枚は、必ず先に受け取り済みになる）
actor ParallelFrameImageSource {
    typealias Loader = @Sendable (CMTime) async throws -> CGImage

    /// 動画から取り出すときの、生成器の数。
    /// 実機（4K・60fps・HDR、188枚）で、1つなら約27秒、2つで約18秒、3つで約17秒だった。
    /// 取り出し中と取り出し済みを合わせて、画像を最大でこの数+1枚持つ（HDRの4Kで1枚約66MB）。
    /// 呼び出し側が測っている1枚、次に渡す1枚、その先の2枚
    static let generatorCount = 3

    private let times: [CMTime]
    private let loaders: [Loader]
    private var nextIndex = 0
    private var tasks: [Int: Task<CGImage, Error>] = [:]
    private var isCancelled = false

    init(times: [CMTime], loaders: [Loader]) {
        self.times = times
        self.loaders = loaders
    }

    /// 動画のフレームを、オリジナル解像度で取り出す
    init(asset: AVAsset, times: [CMTime]) {
        self.times = times
        // 生成器への要求は同時に1つだけにする必要がある。取り出し役ごとに生成器を1つ持たせ、
        // 取り出し役1つへの要求が重ならないことで、それを守る
        self.loaders = (0..<Self.generatorCount).map { _ in
            let source = OriginalFrameImageSource(asset: asset)
            return { try await source.image(at: $0) }
        }
    }

    deinit {
        tasks.values.forEach { $0.cancel() }
    }

    func image(at time: CMTime) async throws -> CGImage {
        // 止めた後や、呼び出し側が中止された後に、新しい取り出しを始めない
        guard !isCancelled else { throw CancellationError() }
        try Task.checkCancellation()
        guard !loaders.isEmpty else { throw ParallelFrameImageSourceError.noLoader }
        guard nextIndex < times.count, times[nextIndex] == time else {
            throw ParallelFrameImageSourceError.unexpectedRequest
        }
        let index = nextIndex
        nextIndex += 1
        for upcoming in index..<min(index + loaders.count, times.count) where tasks[upcoming] == nil {
            let loader = loaders[upcoming % loaders.count]
            let upcomingTime = times[upcoming]
            tasks[upcoming] = Task { try await loader(upcomingTime) }
        }
        // 上のループがこの番号の分を必ず作るので、ここで見つからないことはない
        guard let task = tasks.removeValue(forKey: index) else {
            throw ParallelFrameImageSourceError.unexpectedRequest
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// 先に取り出し始めた分を止める。使い終わったら呼ぶ（途中で打ち切った、中止された場合を含む）。
    /// これ以降の要求は受け付けない
    func cancel() {
        isCancelled = true
        tasks.values.forEach { $0.cancel() }
        tasks = [:]
    }
}
