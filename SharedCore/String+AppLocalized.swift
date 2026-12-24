//
//  String+AppLocalized.swift
//  SharedCore
//
//  Localized text for errors, which are read off the main actor.
//

import Foundation

extension String {
  /// `appLocalized` for code that runs on no particular actor, such as an
  /// error's `errorDescription`. Reads the stored setting, so a view using it
  /// won't re-render on a language change.
  nonisolated static func appLocalizedNonisolated(_ key: String) -> String {
    let language = UserDefaults.standard.string(forKey: "appLanguage") ?? "system"
    let bundle = Bundle.main.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:))
    return (bundle ?? .main).localizedString(forKey: key, value: nil, table: nil)
  }
}
