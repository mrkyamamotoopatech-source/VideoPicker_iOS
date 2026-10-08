//
//  DeveloperBuild.swift
//  VideoPicker
//

import Foundation

/// 開発者の手元で動かしているビルドかどうかの判定。採点の詳細など、開発用の表示を出す条件に使う
enum DeveloperBuild {
    /// Debugビルド、またはXcodeから直接インストールしたビルドでtrue。
    /// Xcodeから入れたビルドには開発用のプロビジョニングプロファイルが同梱され、
    /// App StoreとTestFlightの配布版には同梱されないことで見分ける。
    /// Releaseビルドでも実際の速度で採点しながら内訳を確認できるようにするためのもの。
    /// Ad HocやEnterpriseの配布版にもプロファイルが同梱されるのでtrueになる。
    /// シミュレーターのReleaseビルドには同梱されないのでfalseになる
    static let isEnabled: Bool = {
#if DEBUG
        return true
#else
        return Bundle.main.path(forResource: "embedded", ofType: "mobileprovision") != nil
#endif
    }()
}
