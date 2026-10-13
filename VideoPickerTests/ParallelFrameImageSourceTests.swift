//
//  ParallelFrameImageSourceTests.swift
//  VideoPickerTests
//

import CoreGraphics
import CoreMedia
import Foundation
import Testing
@testable import VideoPicker

struct ParallelFrameImageSourceTests {

    private enum TestError: Error {
        case cannotMakeImage
        case loadFailed
    }

    /// 取り出しの要求を、取り出し役の番号ごとに覚えておく
    private actor RequestLog {
        private(set) var secondsByLoader: [Int: [Double]] = [:]
        private(set) var cancelledCount = 0
        private var runningCounts: [Int: Int] = [:]
        private(set) var maxRunningCount = 0

        func begin(loader: Int, seconds: Double) {
            secondsByLoader[loader, default: []].append(seconds)
            runningCounts[loader, default: 0] += 1
            maxRunningCount = max(maxRunningCount, runningCounts[loader] ?? 0)
        }

        func end(loader: Int) {
            runningCounts[loader, default: 0] -= 1
        }

        func recordCancellation() {
            cancelledCount += 1
        }
    }

    /// 条件を確かめ直す間隔と回数（合わせて約10秒まで待つ）
    private static let pollInterval = Duration.milliseconds(10)
    private static let pollLimit = 1000
    /// 止められるまで終わらない取り出しの長さ（テストの間に終わらなければよい）
    private static let neverFinishing = Duration.seconds(30)

    /// 条件が成り立つまで待つ。成り立たないまま上限に達したら、そのまま戻る（続く検証が失敗する）
    private func waitUntil(_ condition: () async -> Bool) async throws {
        for _ in 0..<Self.pollLimit {
            if await condition() { return }
            try await Task.sleep(for: Self.pollInterval)
        }
    }

    /// 始めたことを記録して、止められるまで待ち続ける取り出し役
    private func waitingLoader(log: RequestLog) -> ParallelFrameImageSource.Loader {
        { time in
            await log.begin(loader: 0, seconds: time.seconds)
            do {
                try await Task.sleep(for: Self.neverFinishing)
            } catch {
                await log.recordCancellation()
                throw error
            }
            return try Self.image(for: time)
        }
    }

    /// 0秒、1秒、2秒…の時刻
    private func times(_ count: Int) -> [CMTime] {
        (0..<count).map { CMTime(seconds: Double($0), preferredTimescale: 600) }
    }

    /// 幅で見分けられる画像（幅 = 秒 + 1）
    private static func image(for time: CMTime) throws -> CGImage {
        let context = CGContext(
            data: nil,
            width: Int(time.seconds) + 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        )
        guard let image = context?.makeImage() else { throw TestError.cannotMakeImage }
        return image
    }

    /// 要求を記録して、時刻に対応する画像を返す取り出し役
    private func loaders(_ count: Int, log: RequestLog) -> [ParallelFrameImageSource.Loader] {
        (0..<count).map { number in
            { time in
                await log.begin(loader: number, seconds: time.seconds)
                // ほかの取り出しが割り込めるように、いったん譲る
                await Task.yield()
                await log.end(loader: number)
                return try Self.image(for: time)
            }
        }
    }

    @Test func returnsTheImageOfEachRequestedTime() async throws {
        let frameTimes = times(7)
        let source = ParallelFrameImageSource(times: frameTimes, loaders: loaders(3, log: RequestLog()))

        var widths: [Int] = []
        for time in frameTimes {
            widths.append(try await source.image(at: time).width)
        }

        #expect(widths == [1, 2, 3, 4, 5, 6, 7])
    }

    @Test func spreadsTheFramesOverTheLoadersInTurn() async throws {
        let frameTimes = times(7)
        let log = RequestLog()
        let source = ParallelFrameImageSource(times: frameTimes, loaders: loaders(3, log: log))

        for time in frameTimes {
            _ = try await source.image(at: time)
        }

        #expect(await log.secondsByLoader == [0: [0, 3, 6], 1: [1, 4], 2: [2, 5]])
    }

    @Test func neverAsksOneLoaderForTwoImagesAtOnce() async throws {
        let frameTimes = times(20)
        let log = RequestLog()
        let source = ParallelFrameImageSource(times: frameTimes, loaders: loaders(3, log: log))

        for time in frameTimes {
            _ = try await source.image(at: time)
        }

        #expect(await log.maxRunningCount == 1)
    }

    @Test func startsLoadingTheFollowingFramesBeforeTheyAreRequested() async throws {
        let frameTimes = times(7)
        let log = RequestLog()
        let source = ParallelFrameImageSource(times: frameTimes, loaders: loaders(3, log: log))

        _ = try await source.image(at: frameTimes[0])
        // 先に始めた取り出しが動き出すのを待つ
        try await waitUntil { await log.secondsByLoader.count == 3 }

        #expect(await log.secondsByLoader == [0: [0], 1: [1], 2: [2]])
        await source.cancel()
    }

    @Test func rejectsARequestThatIsNotTheNextTime() async throws {
        let frameTimes = times(4)
        let source = ParallelFrameImageSource(times: frameTimes, loaders: loaders(2, log: RequestLog()))

        await #expect(throws: ParallelFrameImageSourceError.unexpectedRequest) {
            _ = try await source.image(at: frameTimes[2])
        }
    }

    @Test func rejectsARequestAfterTheLastTime() async throws {
        let frameTimes = times(1)
        let source = ParallelFrameImageSource(times: frameTimes, loaders: loaders(2, log: RequestLog()))
        _ = try await source.image(at: frameTimes[0])

        await #expect(throws: ParallelFrameImageSourceError.unexpectedRequest) {
            _ = try await source.image(at: frameTimes[0])
        }
    }

    @Test func aFailedLoadFailsOnlyThatFrame() async throws {
        let frameTimes = times(4)
        let failing: ParallelFrameImageSource.Loader = { time in
            guard time.seconds != 1 else { throw TestError.loadFailed }
            return try Self.image(for: time)
        }
        let source = ParallelFrameImageSource(times: frameTimes, loaders: [failing, failing])

        #expect(try await source.image(at: frameTimes[0]).width == 1)
        await #expect(throws: TestError.loadFailed) {
            _ = try await source.image(at: frameTimes[1])
        }
        #expect(try await source.image(at: frameTimes[2]).width == 3)
        #expect(try await source.image(at: frameTimes[3]).width == 4)
    }

    @Test func failsWithoutAnyLoader() async throws {
        let frameTimes = times(2)
        let source = ParallelFrameImageSource(times: frameTimes, loaders: [])

        await #expect(throws: ParallelFrameImageSourceError.noLoader) {
            _ = try await source.image(at: frameTimes[0])
        }
    }

    @Test func cancelStopsTheLoadsStartedAhead() async throws {
        let frameTimes = times(6)
        let log = RequestLog()
        // 最初の1枚はすぐ返し、それ以外は止められるまで待ち続ける
        let slow: ParallelFrameImageSource.Loader = { time in
            guard time.seconds != 0 else { return try Self.image(for: time) }
            do {
                try await Task.sleep(for: Self.neverFinishing)
            } catch {
                await log.recordCancellation()
                throw error
            }
            return try Self.image(for: time)
        }
        let source = ParallelFrameImageSource(times: frameTimes, loaders: [slow, slow, slow])
        _ = try await source.image(at: frameTimes[0])

        await source.cancel()
        try await waitUntil { await log.cancelledCount == 2 }

        #expect(await log.cancelledCount == 2)
    }

    @Test func keepsTheOrderWhenALaterFrameFinishesFirst() async throws {
        let frameTimes = times(7)
        // 0番の取り出し役だけ遅いので、後ろのフレームが先に取り出し終わる
        let slowFirst: ParallelFrameImageSource.Loader = { time in
            try await Task.sleep(for: .milliseconds(30))
            return try Self.image(for: time)
        }
        let fast: ParallelFrameImageSource.Loader = { try Self.image(for: $0) }
        let source = ParallelFrameImageSource(times: frameTimes, loaders: [slowFirst, fast, fast])

        var widths: [Int] = []
        for time in frameTimes {
            widths.append(try await source.image(at: time).width)
        }

        #expect(widths == [1, 2, 3, 4, 5, 6, 7])
    }

    @Test func worksWithFewerFramesThanLoaders() async throws {
        let frameTimes = times(2)
        let log = RequestLog()
        let source = ParallelFrameImageSource(times: frameTimes, loaders: loaders(3, log: log))

        #expect(try await source.image(at: frameTimes[0]).width == 1)
        #expect(try await source.image(at: frameTimes[1]).width == 2)
        #expect(await log.secondsByLoader == [0: [0], 1: [1]])
    }

    @Test func aSingleLoaderLoadsTheFramesOneByOne() async throws {
        let frameTimes = times(4)
        let log = RequestLog()
        let source = ParallelFrameImageSource(times: frameTimes, loaders: loaders(1, log: log))

        for time in frameTimes {
            _ = try await source.image(at: time)
        }

        #expect(await log.secondsByLoader == [0: [0, 1, 2, 3]])
        #expect(await log.maxRunningCount == 1)
    }

    @Test func refusesRequestsAfterCancel() async throws {
        let frameTimes = times(4)
        let log = RequestLog()
        let source = ParallelFrameImageSource(times: frameTimes, loaders: loaders(2, log: log))
        _ = try await source.image(at: frameTimes[0])

        await source.cancel()

        await #expect(throws: CancellationError.self) {
            _ = try await source.image(at: frameTimes[1])
        }
    }

    @Test func cancellingTheCallerStopsTheLoadItIsWaitingFor() async throws {
        let frameTimes = times(1)
        let log = RequestLog()
        let source = ParallelFrameImageSource(times: frameTimes, loaders: [waitingLoader(log: log)])
        let caller = Task { try await source.image(at: frameTimes[0]) }
        try await waitUntil { await log.secondsByLoader[0] == [0] }

        caller.cancel()

        await #expect(throws: CancellationError.self) {
            _ = try await caller.value
        }
        #expect(await log.cancelledCount == 1)
    }

    @Test func doesNotStartLoadingForACallerThatIsAlreadyCancelled() async throws {
        let frameTimes = times(3)
        let log = RequestLog()
        let source = ParallelFrameImageSource(times: frameTimes, loaders: loaders(3, log: log))

        let caller = Task {
            // 中止されてから要求する
            try? await Task.sleep(for: Self.neverFinishing)
            return try await source.image(at: frameTimes[0])
        }
        caller.cancel()

        await #expect(throws: CancellationError.self) {
            _ = try await caller.value
        }
        #expect(await log.secondsByLoader.isEmpty)
    }

    @Test func givesTheSecondStageTheSameMeasurementsWithOneLoaderAndWithThree() async throws {
        let frameTimes = times(9)
        // 3秒と7秒のフレームは取り出せない。幅が偶数の画像は描画に失敗したことにする
        let loader: ParallelFrameImageSource.Loader = { time in
            guard time.seconds != 3, time.seconds != 7 else { throw TestError.loadFailed }
            return try Self.image(for: time)
        }
        let measure: @Sendable (CGImage) async -> FrameProbeOutcome? = { image in
            image.width % 2 == 0 ? .renderFailed : .computed(Self.probe(width: image.width), faceDetectionError: nil)
        }
        let oneByOne = ParallelFrameImageSource(times: frameTimes, loaders: [loader])
        let parallel = ParallelFrameImageSource(times: frameTimes, loaders: [loader, loader, loader])

        let expected = await SecondStageRunner.run(
            times: frameTimes, loadImage: { try await oneByOne.image(at: $0) }, measure: measure
        )
        let actual = await SecondStageRunner.run(
            times: frameTimes, loadImage: { try await parallel.image(at: $0) }, measure: measure
        )

        let measurements = try #require(actual?.measurements)
        #expect(measurements == expected?.measurements)
        #expect(measurements.count == 9)
        #expect(measurements[3] == .imageUnavailable(String(describing: TestError.loadFailed)))
    }

    /// 画像の幅で見分けられる測定結果
    private static func probe(width: Int) -> OriginalFrameProbe {
        OriginalFrameProbe(
            pixelSize: CGSize(width: width, height: 1),
            saturatedRatio: 0,
            wholeSharpness: 0,
            detectedFaceCount: 0,
            faceHeightRatios: [],
            face: nil
        )
    }
}
