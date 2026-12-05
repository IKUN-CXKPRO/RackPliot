// SPDX-License-Identifier: Apache-2.0
//
//  ResponseCache.swift
//  RackPilot
//
//  Short-lived cache for read-only Redfish GETs.
//
//  Why this exists: a single GET to this iDRAC takes 0.44-0.57 s, and pages such as
//  Storage issue one request per controller, drive and volume (21+ on the R720xd).
//  Switching between pages reloaded everything from scratch, which is what made the
//  UI feel slow. Reads are cached for a few seconds so navigation reuses data, while
//  writes always invalidate the affected paths so nothing stale is shown.
//

import Foundation

/// A cache keyed by normalised request path plus query.
actor ResponseCache {
    private struct Entry {
        var value: JSONValue
        var storedAt: Date
    }

    private var entries: [String: Entry] = [:]
    private let ttl: TimeInterval

    /// Number of hits and misses, for the diagnostics page.
    private(set) var hits = 0
    private(set) var misses = 0

    init(ttl: TimeInterval = 8) {
        self.ttl = ttl
    }

    func value(for key: String) -> JSONValue? {
        guard let entry = entries[key] else {
            misses += 1
            return nil
        }
        if Date().timeIntervalSince(entry.storedAt) > ttl {
            entries.removeValue(forKey: key)
            misses += 1
            return nil
        }
        hits += 1
        return entry.value
    }

    func store(_ value: JSONValue, for key: String) {
        entries[key] = Entry(value: value, storedAt: Date())
    }

    /// Removes one path.
    func invalidate(_ key: String) {
        entries.removeValue(forKey: key)
    }

    /// Removes every entry below a path prefix.
    ///
    /// Called after a write so a changed collection and its members are re-read.
    func invalidate(prefix: String) {
        for key in entries.keys where key.hasPrefix(prefix) {
            entries.removeValue(forKey: key)
        }
    }

    /// Drops everything. Used when the connection changes or a session is renewed.
    func removeAll() {
        entries.removeAll()
        hits = 0
        misses = 0
    }

    var statistics: (hits: Int, misses: Int, count: Int) {
        (hits, misses, entries.count)
    }
}
