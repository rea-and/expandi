import SwiftUI
import Charts

public struct StatsView: View {
    @ObservedObject var store = SnippetStore.shared
    @Environment(\.dismiss) private var dismiss
    
    public init() {}
    
    private var timeSavedFormatted: String {
        let totalMinutes = store.stats.estimatedTimeSavedMinutes
        if totalMinutes < 60 {
            return String(format: "%.1f min", totalMinutes)
        } else {
            let hours = Int(totalMinutes) / 60
            let mins = Int(totalMinutes) % 60
            return "\(hours)h \(mins)m"
        }
    }
    
    private var topSnippets: [Snippet] {
        store.snippets
            .filter { !$0.isDeleted && $0.usageCount > 0 }
            .sorted { $0.usageCount > $1.usageCount }
            .prefix(5)
            .map { $0 }
    }
    
    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Typing Analytics & Stats")
                        .font(.headline)
                    Text("Track productivity and time saved using Expandi")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(16)
            .background(.bar)
            
            Divider()
            
            ScrollView {
                VStack(spacing: 20) {
                    // KPI Cards Grid
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 14) {
                        KPICard(
                            title: "Total Expansions",
                            value: "\(store.stats.totalExpansions)",
                            icon: "bolt.fill",
                            color: .blue
                        )
                        
                        KPICard(
                            title: "Keystrokes Saved",
                            value: "\(store.stats.totalKeystrokesSaved)",
                            icon: "keyboard.fill",
                            color: .green
                        )
                        
                        KPICard(
                            title: "Estimated Time Saved",
                            value: timeSavedFormatted,
                            icon: "clock.badge.checkmark.fill",
                            color: .orange
                        )
                        
                        KPICard(
                            title: "Active Snippets",
                            value: "\(store.snippets.filter { !$0.isDeleted }.count)",
                            icon: "tray.full.fill",
                            color: .purple
                        )
                    }
                    
                    DailyExpansionsChart(days: store.stats.recentDays(30))
                    
                    // Top Used Snippets
                    if !topSnippets.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Most Used Snippets")
                                .font(.system(size: 13, weight: .bold))
                            
                            VStack(spacing: 6) {
                                ForEach(topSnippets) { snippet in
                                    HStack {
                                        Text(store.trigger(for: snippet))
                                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(Color.accentColor.opacity(0.15))
                                            .foregroundStyle(Color.accentColor)
                                            .clipShape(RoundedRectangle(cornerRadius: 3))
                                        
                                        Text(snippet.title)
                                            .font(.system(size: 12))
                                            .lineLimit(1)
                                        
                                        Spacer()
                                        
                                        Text("\(snippet.usageCount) expansions")
                                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.vertical, 2)
                                }
                            }
                            .padding(12)
                            .background(Color.secondary.opacity(0.05))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    
                    // Group Usage Breakdown
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Group Activity")
                            .font(.system(size: 13, weight: .bold))
                        
                        VStack(spacing: 8) {
                            ForEach(store.sortedGroups) { group in
                                let count = store.stats.groupUsage[group.id.uuidString] ?? 0
                                HStack {
                                    Image(systemName: group.iconName)
                                        .font(.system(size: 12))
                                        .foregroundStyle(Color(hex: group.colorHex))
                                        .frame(width: 18)
                                    
                                    Text(group.name)
                                        .font(.system(size: 12))
                                    
                                    Spacer()
                                    
                                    Text("\(count) uses")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(12)
                        .background(Color.secondary.opacity(0.05))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding(20)
            }
        }
        .frame(width: 480, height: 600)
    }
}

// MARK: - Daily Chart

struct DailyExpansionsChart: View {
    let days: [(day: Date, count: Int)]
    @State private var hoveredDay: Date?
    
    private var hovered: (day: Date, count: Int)? {
        hoveredDay.flatMap { date in days.first { Calendar.current.isDate($0.day, inSameDayAs: date) } }
    }
    
    /// Replaced by the hovered day's value, so nothing covers the bars.
    private var caption: String {
        if let hovered {
            return "\(hovered.day.formatted(.dateTime.weekday().day().month())): \(hovered.count)"
        }
        return "\(days.reduce(0) { $0 + $1.count }) in the last \(days.count) days"
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Expansions per Day")
                    .font(.system(size: 13, weight: .bold))
                Spacer()
                Text(caption)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            
            Chart(days, id: \.day) { item in
                BarMark(x: .value("Day", item.day, unit: .day), y: .value("Expansions", item.count), width: .ratio(0.75))
                    .foregroundStyle(Color.accentColor.opacity(hovered == nil || hovered?.day == item.day ? 1 : 0.4))
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3))
                    .accessibilityLabel(item.day.formatted(date: .long, time: .omitted))
                    .accessibilityValue("\(item.count) expansions")
            }
            .chartXSelection(value: $hoveredDay)
            .chartYScale(domain: 0...max(4, days.map(\.count).max() ?? 0))
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                    AxisValueLabel(format: .dateTime.day().month())
                }
            }
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine().foregroundStyle(Color.secondary.opacity(0.15))
                    AxisValueLabel()
                }
            }
            .frame(height: 110)
            .padding(12)
            .background(Color.secondary.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }
}

// MARK: - KPI Card Component

private struct KPICard: View {
    let title: String
    let value: String
    let icon: String
    let color: Color
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: icon)
                    .foregroundStyle(color)
                    .font(.system(size: 16))
                    .frame(height: 20)
                Spacer()
            }
            
            Text(value)
                .font(.system(size: 24, weight: .bold, design: .rounded))
            
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color.secondary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.1), lineWidth: 1)
        )
    }
}
