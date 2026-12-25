import Foundation

struct AntigravityModel: Codable, Equatable {
    struct Bucket: Codable, Equatable, Identifiable {
        var key: String
        var bucketId: String?
        var groupKey: String
        var groupLabel: String
        var shortGroup: String?
        var window: String
        var label: String
        var used: Double
        var remaining: Double
        var amount: Double
        var limited: Bool
        var resetsAt: Double?
        var resetText: String?
        var id: String { key }
    }

    struct Group: Codable, Equatable, Identifiable {
        var key: String
        var name: String
        var label: String
        var buckets: [Bucket]
        var id: String { key }
    }

    struct Headline: Codable, Equatable {
        var key: String
        var label: String
        var groupLabel: String?
        var used: Double
        var remaining: Double
        var amount: Double
        var resetsAt: Double?
        var resetText: String?
    }

    var available: Bool
    var reason: String?
    var display: String?
    var groups: [Group]
    var headline: Headline?
    var menuBarMeters: [Bucket]?
    var missingWindows: [String]?
    var updated: Double?
    var error: String?
    var authRequired: Bool?
    var verificationRequired: Bool?
    var metrics: [MenuBarMetric]?

    func popupGroups(_ prefs: Preferences) -> [Group] {
        groups.compactMap { group in
            if group.key == "gemini" && !prefs.antigravity_show_gemini { return nil }
            if group.key == "3p" && !prefs.antigravity_show_3p { return nil }
            let visibleBuckets = group.buckets.filter { bucket in
                if bucket.window == "5h" { return prefs.antigravity_show_5h }
                if bucket.window == "weekly" { return prefs.antigravity_show_weekly }
                return true
            }
            guard !visibleBuckets.isEmpty else { return nil }
            var copy = group
            copy.buckets = visibleBuckets
            return copy
        }
    }
}
