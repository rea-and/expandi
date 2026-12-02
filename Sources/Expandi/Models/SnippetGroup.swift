import Foundation

public struct SnippetGroup: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var iconName: String
    public var colorHex: String
    public var prefix: String
    public var isEnabled: Bool
    public var excludedApps: [String]
    public var orderIndex: Int
    public var createdAt: Date
    
    public init(
        id: UUID = UUID(),
        name: String,
        iconName: String = "folder.fill",
        colorHex: String = "#0A84FF",
        prefix: String = "",
        isEnabled: Bool = true,
        excludedApps: [String] = [],
        orderIndex: Int = 0,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.iconName = iconName
        self.colorHex = colorHex
        self.prefix = prefix
        self.isEnabled = isEnabled
        self.excludedApps = excludedApps
        self.orderIndex = orderIndex
        self.createdAt = createdAt
    }
    
    /// Lenient decoding: missing keys fall back to defaults so older or newer files still load.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Untitled"
        self.iconName = try c.decodeIfPresent(String.self, forKey: .iconName) ?? "folder.fill"
        self.colorHex = try c.decodeIfPresent(String.self, forKey: .colorHex) ?? "#0A84FF"
        self.prefix = try c.decodeIfPresent(String.self, forKey: .prefix) ?? ""
        self.isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.excludedApps = try c.decodeIfPresent([String].self, forKey: .excludedApps) ?? []
        self.orderIndex = try c.decodeIfPresent(Int.self, forKey: .orderIndex) ?? 0
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }
    
    public static let defaultGroups: [SnippetGroup] = [
        SnippetGroup(name: "Dates & Times", iconName: "calendar", colorHex: "#FF9F0A", prefix: ";", orderIndex: 0),
        SnippetGroup(name: "Personal & Contact", iconName: "person.crop.circle.fill", colorHex: "#30D158", prefix: ";", orderIndex: 1),
        SnippetGroup(name: "Email & Communication", iconName: "envelope.fill", colorHex: "#0A84FF", prefix: ";", orderIndex: 2),
        SnippetGroup(name: "Code & Development", iconName: "curlybraces", colorHex: "#BF5AF2", prefix: ";", orderIndex: 3),
        SnippetGroup(name: "Customer Support", iconName: "bubble.left.and.bubble.right.fill", colorHex: "#FF375F", prefix: ";", orderIndex: 4),
        SnippetGroup(name: "Symbols & Emojis", iconName: "face.smiling.fill", colorHex: "#FFD60A", prefix: ";", orderIndex: 5)
    ]
    
    public static var emptyDefaultGroup: SnippetGroup {
        SnippetGroup(name: "General", iconName: "folder.fill", colorHex: "#0A84FF", prefix: ";", orderIndex: 0)
    }
}
