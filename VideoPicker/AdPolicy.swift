//
//  AdPolicy.swift
//  VideoPicker
//

import Foundation

/// 広告を出すかどうかの判定
enum AdPolicy {
    /// 開発者の手元のビルドでは広告を出さない。
    /// App Store版には広告を消す手段を置かない（App内課金以外での機能の解除は審査ガイドライン3.1.1に反する）
    static let showsAds = decide(isDeveloperBuild: DeveloperBuild.isEnabled)

    static func decide(isDeveloperBuild: Bool) -> Bool {
        !isDeveloperBuild
    }
}
