import Foundation
import Observation

/// Phone preferences only. No credentials, account data or unused sync switches belong here.
@MainActor
@Observable
final class AppPreferences {
  private let defaults: UserDefaults

  var weatherLocation: Bool { didSet { defaults.set(weatherLocation, forKey: "settings.weather-location") } }
  var fetchPublicFeeds: Bool { didSet { defaults.set(fetchPublicFeeds, forKey: "settings.fetch-public-feeds") } }
  var reduceMotion: Bool { didSet { defaults.set(reduceMotion, forKey: "settings.reduce-motion") } }

  /// Search with Brave and the person's own key (SearchKey), DuckDuckGo behind it.
  var searchBrave: Bool { didSet { defaults.set(searchBrave, forKey: "settings.search-brave") } }

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    weatherLocation = defaults.object(forKey: "settings.weather-location") as? Bool ?? true
    fetchPublicFeeds = defaults.object(forKey: "settings.fetch-public-feeds") as? Bool ?? true
    searchBrave = defaults.bool(forKey: "settings.search-brave")
    reduceMotion = defaults.object(forKey: "settings.reduce-motion") as? Bool ?? false
  }
}
