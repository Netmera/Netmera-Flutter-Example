//
//  PushHistoryStore.swift
//  Runner
//
//  Copyright © 2026 Netmera Research. All rights reserved.
//

import Foundation

/// One push, as seen by every hook that observed it (SDK callbacks, notification center delegate,
/// `didReceiveRemoteNotification`, service extension). Persisted as JSON in the App Group defaults.
struct PushHistoryEntry: Codable, Equatable {

  /// Which hook observed the push.
  enum Source: String, Codable {
    case sdkDidReceive
    case sdkDidOpen
    case willPresent
    case didReceiveResponse
    case remoteNotification
    case serviceExtension

    var label: String {
      switch self {
      case .sdkDidReceive: return "SDK didReceive"
      case .sdkDidOpen: return "SDK didOpen"
      case .willPresent: return "willPresent"
      case .didReceiveResponse: return "didReceive response"
      case .remoteNotification: return "didReceiveRemoteNotification"
      case .serviceExtension: return "Service Extension"
      }
    }

    /// Compact text for list badges.
    var shortLabel: String {
      switch self {
      case .sdkDidReceive: return "SDK"
      case .sdkDidOpen: return "SDK Open"
      case .willPresent: return "willPresent"
      case .didReceiveResponse: return "Tap"
      case .remoteNotification: return "Remote"
      case .serviceExtension: return "NSE"
      }
    }

    /// How close this hook's `userInfo` is to what APNs actually sent:
    /// 3 = untouched APNs payload, 2 = content after the service extension ran, 1 = SDK model re-encoded
    /// with `JSONEncoder` (dates converted, unknown keys dropped, `null`s added).
    var payloadFidelity: Int {
      switch self {
      case .remoteNotification, .serviceExtension: return 3
      case .willPresent, .didReceiveResponse: return 2
      case .sdkDidReceive, .sdkDidOpen: return 1
      }
    }

    var isRawPayload: Bool { payloadFidelity > 1 }

    /// "Open" sources can happen long after delivery, so they're matched without a time window.
    var isOpenEvent: Bool { self == .sdkDidOpen || self == .didReceiveResponse }
  }

  /// App state at the moment of observation. `unknown` = observed outside the app process (service extension).
  enum AppState: String, Codable {
    case active, inactive, background, unknown
  }

  struct Observation: Codable, Equatable {
    let source: Source
    let date: Date
    let appState: AppState
  }

  let id: String
  /// Netmera identity (`piid`, else `pid#sts`) or a fingerprint of the payload.
  let contentKey: String
  /// `UNNotificationRequest.identifier`, when the hook had one.
  var requestIdentifier: String?
  /// The hook that first saved this push. Later hooks only add observations; this never changes.
  let savedFrom: Source
  var payloadJSON: String
  /// The hook whose payload is stored in `payloadJSON` (the highest-fidelity one seen so far).
  var payloadSource: Source
  var title: String?
  var body: String?
  var observations: [Observation]

  enum CodingKeys: String, CodingKey {
    case id, contentKey, requestIdentifier, savedFrom, payloadJSON, payloadSource, title, body, observations
  }

  var receivedAt: Date { observations.map(\.date).min() ?? .distantPast }
  var sources: [Source] { observations.map(\.source) }

  /// `true` if the push reached the app while it was in the foreground.
  var receivedInForeground: Bool {
    observations.contains { obs in
      obs.source == .willPresent
        || ((obs.source == .sdkDidReceive || obs.source == .remoteNotification) && obs.appState == .active)
    }
  }

  var wasOpened: Bool { observations.contains { $0.source.isOpenEvent } }
}

// Custom decoding lives in an extension to keep the memberwise initializer.
extension PushHistoryEntry {

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(String.self, forKey: .id)
    contentKey = try container.decode(String.self, forKey: .contentKey)
    requestIdentifier = try container.decodeIfPresent(String.self, forKey: .requestIdentifier)
    payloadJSON = try container.decode(String.self, forKey: .payloadJSON)
    title = try container.decodeIfPresent(String.self, forKey: .title)
    body = try container.decodeIfPresent(String.self, forKey: .body)
    // Lossy: observations from sources that no longer exist (e.g. the removed Notification Center sweep) are dropped.
    observations = try container.decode([Lossy<Observation>].self, forKey: .observations).compactMap(\.value)
    guard let firstSource = observations.first?.source else {
      throw DecodingError.dataCorruptedError(
        forKey: .observations, in: container, debugDescription: "No observations from a supported source"
      )
    }
    // Missing (older entries) or no-longer-supported values fall back to the first remaining observation.
    savedFrom = (try? container.decodeIfPresent(Source.self, forKey: .savedFrom)) ?? firstSource
    payloadSource = (try? container.decodeIfPresent(Source.self, forKey: .payloadSource)) ?? savedFrom
  }
}

/// Decodes `T` if possible, `nil` otherwise — lets one bad element not fail a whole array.
private struct Lossy<T: Decodable>: Decodable {
  let value: T?
  init(from decoder: Decoder) throws {
    value = try? T(from: decoder)
  }
}

/// Persists every received push in the App Group `UserDefaults`, so history survives relaunches and
/// includes pushes that arrived while the app was in the background or not running.
///
/// Member of: Runner, NetmeraFlutterNotificationServiceExtension.
/// Keep this file Foundation-only.
///
/// Storage keys are namespaced by `keyPrefix`, so apps sharing an App Group don't mix their histories.
///
/// Concurrency: the app owns `entriesKey`. The extension never touches it; it writes each push under its
/// own `pendingKeyPrefix + UUID` key, which the app merges (and removes) on read. That avoids two processes
/// doing read-modify-write on the same key.
final class PushHistoryStore {

  static let appGroupName = "group.com.netmera.demo.flutter"

  static let shared = PushHistoryStore()
  static let didChangeNotification = Notification.Name("PushHistoryStore.didChange")

  /// Receive-type observations of the same content within this window are treated as the same delivery.
  private static let mergeWindow: TimeInterval = 120

  private let defaults: UserDefaults
  private let entriesKey: String
  private let pendingKeyPrefix: String
  private let maxEntries: Int
  private let queue = DispatchQueue(label: "com.netmera.demo.pushHistory")

  private let encoder = JSONEncoder()
  private let decoder = JSONDecoder()

  init(
    defaults: UserDefaults = UserDefaults(suiteName: PushHistoryStore.appGroupName) ?? .standard,
    keyPrefix: String = "demo.pushHistory",
    maxEntries: Int = 300
  ) {
    self.defaults = defaults
    self.entriesKey = keyPrefix + ".entries"
    self.pendingKeyPrefix = keyPrefix + ".pending."
    self.maxEntries = maxEntries
  }

  // MARK: - Recording (app process)

  /// Records a raw APNs payload (`userInfo`). Returns the (possibly merged) entry.
  @discardableResult
  func record(
    userInfo: [AnyHashable: Any],
    source: PushHistoryEntry.Source,
    appState: PushHistoryEntry.AppState,
    requestIdentifier: String? = nil,
    date: Date = Date()
  ) -> PushHistoryEntry? {
    mergePendingExtensionEntries()
    guard let entry = Self.makeEntry(
      payload: Self.stringKeyed(userInfo),
      source: source,
      appState: appState,
      requestIdentifier: requestIdentifier,
      date: date
    ) else { return nil }
    return merge([entry]).first
  }

  /// Records an already-encoded payload (e.g. `NetmeraBasePush.jsonString`). Returns the (possibly merged) entry.
  @discardableResult
  func record(
    payloadJSON: String,
    source: PushHistoryEntry.Source,
    appState: PushHistoryEntry.AppState,
    date: Date = Date()
  ) -> PushHistoryEntry? {
    mergePendingExtensionEntries()
    let payload = (payloadJSON.data(using: .utf8))
      .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? ["raw": payloadJSON]
    guard let entry = Self.makeEntry(
      payload: payload, source: source, appState: appState, requestIdentifier: nil, date: date
    ) else { return nil }
    return merge([entry]).first
  }

  // MARK: - Recording (service extension)

  /// Called from the Notification Service Extension. Writes to a unique key; the app merges it later.
  func recordFromExtension(userInfo: [AnyHashable: Any], requestIdentifier: String, date: Date = Date()) {
    guard
      let entry = Self.makeEntry(
        payload: Self.stringKeyed(userInfo),
        source: .serviceExtension,
        appState: .unknown,
        requestIdentifier: requestIdentifier,
        date: date
      ),
      let data = try? encoder.encode(entry)
    else { return }
    defaults.set(data, forKey: pendingKeyPrefix + UUID().uuidString)
  }

  // MARK: - Reading

  /// All entries, newest first. Pulls in anything the extension wrote since the last read.
  func entries() -> [PushHistoryEntry] {
    mergePendingExtensionEntries()
    return queue.sync { loadEntries() }
  }

  /// Merges extension-written entries into the main list. Safe to call often.
  func mergePendingExtensionEntries() {
    let pendingKeys = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(pendingKeyPrefix) }
    guard !pendingKeys.isEmpty else { return }

    let pending = pendingKeys.compactMap { key -> PushHistoryEntry? in
      defer { defaults.removeObject(forKey: key) }
      return defaults.data(forKey: key).flatMap { try? decoder.decode(PushHistoryEntry.self, from: $0) }
    }
    merge(pending.sorted { $0.receivedAt < $1.receivedAt })
  }

  // MARK: - Mutating

  func remove(id: String) {
    queue.sync {
      var entries = loadEntries()
      entries.removeAll { $0.id == id }
      save(entries)
    }
    postDidChange()
  }

  func removeAll() {
    queue.sync {
      defaults.removeObject(forKey: entriesKey)
      defaults.dictionaryRepresentation().keys
        .filter { $0.hasPrefix(pendingKeyPrefix) }
        .forEach { defaults.removeObject(forKey: $0) }
    }
    postDidChange()
  }

  // MARK: - Private

  /// Merges `incoming` into the stored list and returns the resulting entry for each incoming one.
  @discardableResult
  private func merge(_ incoming: [PushHistoryEntry]) -> [PushHistoryEntry] {
    guard !incoming.isEmpty else { return [] }
    var changed = false
    let results: [PushHistoryEntry] = queue.sync {
      var entries = loadEntries()
      var results: [PushHistoryEntry] = []
      for new in incoming {
        if let index = Self.matchIndex(for: new, in: entries) {
          let combined = Self.combine(entries[index], with: new)
          if combined != entries[index] {
            entries[index] = combined
            changed = true
          }
          results.append(combined)
        } else if new.savedFrom.isOpenEvent {
          // Opened-only: the push was never seen on arrival, so it's not part of the history.
          continue
        } else {
          entries.append(new)
          results.append(new)
          changed = true
        }
      }
      guard changed else { return results }
      entries.sort { $0.receivedAt > $1.receivedAt }
      if entries.count > maxEntries { entries.removeLast(entries.count - maxEntries) }
      save(entries)
      return results
    }
    if changed { postDidChange() }
    return results
  }

  private static func matchIndex(for new: PushHistoryEntry, in entries: [PushHistoryEntry]) -> Int? {
    // 1) Same notification request → same delivery.
    if let rid = new.requestIdentifier,
       let index = entries.firstIndex(where: { $0.requestIdentifier == rid }) {
      return index
    }
    // 2) Same content, newest first.
    guard let observation = new.observations.first else { return nil }
    return entries.firstIndex { existing in
      guard existing.contentKey == new.contentKey else { return false }
      // Two different request identifiers are two different deliveries of the same payload.
      if let a = existing.requestIdentifier, let b = new.requestIdentifier, a != b { return false }
      // Already observed by this hook → this is a re-send, not the same delivery.
      if existing.sources.contains(observation.source) { return false }
      if observation.source.isOpenEvent { return true }
      return abs(existing.receivedAt.timeIntervalSince(observation.date)) <= mergeWindow
    }
  }

  private static func combine(_ existing: PushHistoryEntry, with new: PushHistoryEntry) -> PushHistoryEntry {
    var result = existing
    result.requestIdentifier = existing.requestIdentifier ?? new.requestIdentifier
    result.title = existing.title ?? new.title
    result.body = existing.body ?? new.body
    // Keep the most original payload: raw APNs > post-extension content > SDK re-encoding.
    if new.payloadSource.payloadFidelity > existing.payloadSource.payloadFidelity {
      result.payloadJSON = new.payloadJSON
      result.payloadSource = new.payloadSource
      result.title = new.title ?? existing.title
      result.body = new.body ?? existing.body
    }
    // A hook reports a given delivery once; re-observations are no-ops.
    let newObservations = new.observations.filter { !existing.sources.contains($0.source) }
    result.observations = (existing.observations + newObservations).sorted { $0.date < $1.date }
    return result
  }

  private func loadEntries() -> [PushHistoryEntry] {
    guard let data = defaults.data(forKey: entriesKey) else { return [] }
    return ((try? decoder.decode([Lossy<PushHistoryEntry>].self, from: data)) ?? [])
      .compactMap(\.value)
      .filter { entry in !entry.observations.allSatisfy { $0.source.isOpenEvent } } // drop opened-only entries saved earlier
  }

  private func save(_ entries: [PushHistoryEntry]) {
    guard let data = try? encoder.encode(entries) else { return }
    defaults.set(data, forKey: entriesKey)
  }

  private func postDidChange() {
    DispatchQueue.main.async {
      NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
  }

  // MARK: - Payload helpers

  private static func makeEntry(
    payload: [String: Any],
    source: PushHistoryEntry.Source,
    appState: PushHistoryEntry.AppState,
    requestIdentifier: String?,
    date: Date
  ) -> PushHistoryEntry? {
    guard JSONSerialization.isValidJSONObject(payload),
          let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
          let json = String(data: data, encoding: .utf8)
    else { return nil }

    let alert = (payload["aps"] as? [String: Any])?["alert"]
    let alertDict = alert as? [String: Any]

    return PushHistoryEntry(
      id: UUID().uuidString,
      contentKey: contentKey(for: payload, fallbackJSON: json),
      requestIdentifier: requestIdentifier,
      savedFrom: source,
      payloadJSON: json,
      payloadSource: source,
      title: alertDict?["title"] as? String,
      body: alertDict?["body"] as? String ?? alert as? String,
      observations: [.init(source: source, date: date, appState: appState)]
    )
  }

  /// Netmera identity if present (`_nm.piid`, else `_nm.pid` + `_nm.sts`), otherwise a payload fingerprint.
  /// Also looks at the top level and one level down so an SDK re-encoding of the push still matches.
  private static func contentKey(for payload: [String: Any], fallbackJSON: String) -> String {
    var candidates: [[String: Any]] = [payload]
    if let nm = payload["_nm"] as? [String: Any] { candidates.insert(nm, at: 0) }
    candidates += payload.values.compactMap { $0 as? [String: Any] }

    for dict in candidates {
      if let piid = scalarString(dict["piid"] ?? dict["pushInstanceId"]) { return "piid:\(piid)" }
    }
    for dict in candidates {
      if let pid = scalarString(dict["pid"] ?? dict["pushId"]) {
        let sts = normalizedSendTimestamp(dict["sts"] ?? dict["sendDate"]) ?? ""
        return "pid:\(pid)#\(sts)"
      }
    }
    return "fp:\(fnv1a(fallbackJSON))"
  }

  /// `sts` arrives as Unix epoch milliseconds in the raw payload, but `JSONEncoder` writes the SDK's `Date`
  /// as seconds since 2001-01-01. Normalize both to epoch milliseconds so the two forms produce the same key.
  private static func normalizedSendTimestamp(_ value: Any?) -> String? {
    let number: Double?
    switch value {
    case let n as NSNumber: number = n.doubleValue
    case let s as String: number = Double(s)
    default: number = nil
    }
    guard let number else { return scalarString(value) }
    let epochMillis = number > 1e11
      ? number                                                        // already epoch ms
      : (number + Date.timeIntervalBetween1970AndReferenceDate) * 1000 // reference-date seconds
    return String(Int64(epochMillis.rounded()))
  }

  private static func scalarString(_ value: Any?) -> String? {
    switch value {
    case let s as String where !s.isEmpty: return s
    case let n as NSNumber: return n.stringValue
    default: return nil
    }
  }

  private static func stringKeyed(_ userInfo: [AnyHashable: Any]) -> [String: Any] {
    var result: [String: Any] = [:]
    for (key, value) in userInfo { result[String(describing: key)] = value }
    return result
  }

  /// Stable across launches (unlike `hashValue`).
  private static func fnv1a(_ string: String) -> String {
    var hash: UInt64 = 0xcbf29ce484222325
    for byte in string.utf8 {
      hash ^= UInt64(byte)
      hash = hash &* 0x100000001b3
    }
    return String(hash, radix: 16)
  }
}
