//
//  Formatters.swift
//  PodcastAnalyzer
//
//  Shared formatting utilities for playback speed and time display.
//

import Foundation

nonisolated enum Formatters {
  /// Selectable playback speed stops, shared by every speed picker/menu in the app.
  static let playbackSpeeds: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]

  /// Format a playback speed value for display (e.g., 1.0 → "1x", 1.5 → "1.5x", 2.0 → "2x")
  static func formatSpeed(_ speed: Float) -> String {
    speed.formatted(.number.precision(.fractionLength(0...2))) + "x"
  }

  /// Format a time interval for playback display (e.g., 90 → "1:30", 3661 → "1:01:01")
  static func formatPlaybackTime(_ time: TimeInterval) -> String {
    guard time.isFinite && time >= 0 else { return "0:00" }

    let hours = Int(time) / 3600
    let minutes = Int(time) / 60 % 60
    let seconds = Int(time) % 60

    if hours > 0 {
      return String(format: "%d:%02d:%02d", hours, minutes, seconds)
    } else {
      return String(format: "%d:%02d", minutes, seconds)
    }
  }

  /// The locale the app is actually displaying in.
  ///
  /// `Locale.current` and `Date.formatted()` resolve against the *device*
  /// language and ignore both SwiftUI's `\.locale` and the in-app language
  /// picker — so dates kept rendering in the system language after a switch.
  /// Reading this inside a view body also registers observation on
  /// `LanguageManager.appLanguage`, so those views re-render on a change.
  @MainActor
  static var appLocale: Locale { LanguageManager.shared.locale }

  /// How long an episode is, or has left: "1h 5m", "1時5分". Nil when unknown.
  @MainActor
  static func formatDuration(_ seconds: TimeInterval, locale: Locale = appLocale) -> String? {
    guard seconds.isFinite, seconds > 0 else { return nil }
    let whole = Int(seconds.rounded(.up))
    // Hours and minutes alone would call the last half minute "0m".
    let units: Set<Duration.UnitsFormatStyle.Unit> = whole < 60 ? [.seconds] : [.hours, .minutes]
    return Duration.seconds(whole).formatted(.units(allowed: units, width: .narrow).locale(locale))
  }

  /// Absolute date text in the app's chosen language.
  @MainActor
  static func formatDate(
    _ date: Date,
    date dateStyle: Date.FormatStyle.DateStyle = .abbreviated,
    time timeStyle: Date.FormatStyle.TimeStyle = .omitted
  ) -> String {
    date.formatted(Date.FormatStyle(date: dateStyle, time: timeStyle).locale(appLocale))
  }

  /// When an episode came out: how long ago for today's, else the date.
  @MainActor
  static func formatEpisodeDate(_ date: Date) -> String {
    Calendar.current.isDateInToday(date)
      ? formatRelativeDate(date, locale: appLocale) : formatDate(date)
  }

  /// Format a relative date using compact units. Chinese locales use native
  /// suffixes like "1天前" and "2小時前" instead of English abbreviations.
  /// Pass `Formatters.appLocale` to follow the in-app language picker.
  static func formatRelativeDate(
    _ date: Date,
    relativeTo referenceDate: Date = Date(),
    locale: Locale = .current
  ) -> String {
    let languageCode = locale.language.languageCode?.identifier ?? "en"
    let localeIdentifier = locale.identifier.lowercased()

    if languageCode.hasPrefix("zh") {
      let calendar = Calendar.current
      let components = calendar.dateComponents([.year, .month, .weekOfMonth, .day, .hour, .minute], from: date, to: referenceDate)
      let isSimplifiedChinese = localeIdentifier.contains("hans")

      let monthUnit = isSimplifiedChinese ? "个月前" : "個月前"
      let weekUnit = isSimplifiedChinese ? "周前" : "週前"
      let hourUnit = isSimplifiedChinese ? "小时前" : "小時前"
      let minuteUnit = isSimplifiedChinese ? "分钟前" : "分鐘前"
      let justNow = isSimplifiedChinese ? "刚刚" : "剛剛"

      if let year = components.year, abs(year) > 0 {
        return "\(abs(year))年前"
      }
      if let month = components.month, abs(month) > 0 {
        return "\(abs(month))\(monthUnit)"
      }
      if let week = components.weekOfMonth, abs(week) > 0 {
        return "\(abs(week))\(weekUnit)"
      }
      if let day = components.day, abs(day) > 0 {
        return "\(abs(day))天前"
      }
      if let hour = components.hour, abs(hour) > 0 {
        return "\(abs(hour))\(hourUnit)"
      }
      if let minute = components.minute, abs(minute) > 0 {
        return "\(abs(minute))\(minuteUnit)"
      }
      return justNow
    }

    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .abbreviated
    formatter.locale = locale
    return formatter.localizedString(for: date, relativeTo: referenceDate)
  }
}
