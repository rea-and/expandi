import Foundation

public struct ExpansionStats: Codable, Sendable {
    public var totalExpansions: Int
    public var totalKeystrokesSaved: Int
    public var estimatedTimeSavedMinutes: Double
    public var dailyExpansions: [String: Int]
    public var snippetUsage: [String: Int]
    public var groupUsage: [String: Int]
    
    public init(
        totalExpansions: Int = 0,
        totalKeystrokesSaved: Int = 0,
        estimatedTimeSavedMinutes: Double = 0.0,
        dailyExpansions: [String: Int] = [:],
        snippetUsage: [String: Int] = [:],
        groupUsage: [String: Int] = [:]
    ) {
        self.totalExpansions = totalExpansions
        self.totalKeystrokesSaved = totalKeystrokesSaved
        self.estimatedTimeSavedMinutes = estimatedTimeSavedMinutes
        self.dailyExpansions = dailyExpansions
        self.snippetUsage = snippetUsage
        self.groupUsage = groupUsage
    }
    
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.totalExpansions = try c.decodeIfPresent(Int.self, forKey: .totalExpansions) ?? 0
        self.totalKeystrokesSaved = try c.decodeIfPresent(Int.self, forKey: .totalKeystrokesSaved) ?? 0
        self.estimatedTimeSavedMinutes = try c.decodeIfPresent(Double.self, forKey: .estimatedTimeSavedMinutes) ?? 0
        self.dailyExpansions = try c.decodeIfPresent([String: Int].self, forKey: .dailyExpansions) ?? [:]
        self.snippetUsage = try c.decodeIfPresent([String: Int].self, forKey: .snippetUsage) ?? [:]
        self.groupUsage = try c.decodeIfPresent([String: Int].self, forKey: .groupUsage) ?? [:]
    }
    
    public mutating func recordExpansion(
        snippetId: UUID,
        groupId: UUID,
        abbreviationLength: Int,
        expandedLength: Int
    ) {
        totalExpansions += 1
        let saved = max(0, expandedLength - abbreviationLength)
        totalKeystrokesSaved += saved
        // Standard average typing speed: ~40 WPM (~200 characters per minute)
        estimatedTimeSavedMinutes += Double(saved) / 200.0
        
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let dateKey = formatter.string(from: Date())
        dailyExpansions[dateKey, default: 0] += 1
        
        snippetUsage[snippetId.uuidString, default: 0] += 1
        groupUsage[groupId.uuidString, default: 0] += 1
    }
}
