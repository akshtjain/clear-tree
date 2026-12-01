import Foundation

public let ClearTreeVersion = "0.1.0"

/// Plain-text formatting for the command-line tool.
public enum CLIFormat {
    /// Binary units with one decimal: 1_503_238_553 becomes "1.4 GB".
    public static func bytes(_ value: Int64) -> String {
        if value < 1024 { return "\(max(value, 0)) B" }
        let units = ["KB", "MB", "GB", "TB"]
        var size = Double(value) / 1024
        var unit = 0
        while (size >= 1024 || (size * 10).rounded() / 10 >= 1024) && unit < units.count - 1 {
            size /= 1024
            unit += 1
        }
        return String(format: "%.1f %@", size, units[unit])
    }

    /// "now" under a minute, then minutes, hours and days.
    public static func ago(_ date: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "now" }
        if seconds < 3_600 { return "\(seconds / 60)m" }
        if seconds < 86_400 { return "\(seconds / 3_600)h" }
        return "\(seconds / 86_400)d"
    }

    /// One table row: verdict, agent, size, last activity, path, first reason.
    public static func row(_ report: WorktreeReport, size: Int64?, now: Date = Date()) -> String {
        let verdict = report.assessment.verdict.rawValue.uppercased()
        let sizeText = size.map(bytes) ?? "-"
        let active = report.facts.lastActivity.map { ago($0, now: now) } ?? "-"
        let reason = report.assessment.reasons.first?.text ?? ""
        return [
            pad(verdict, 7), pad(report.worktree.agent.displayName, 12),
            pad(sizeText, 9), pad(active, 6), report.worktree.path.path, reason,
        ].joined(separator: "  ").trimmingCharacters(in: .whitespaces)
    }

    public static func header() -> String {
        [pad("VERDICT", 7), pad("AGENT", 12), pad("SIZE", 9), pad("ACTIVE", 6), "PATH  REASON"]
            .joined(separator: "  ")
    }

    private static func pad(_ s: String, _ width: Int) -> String {
        s.count >= width ? s : s + String(repeating: " ", count: width - s.count)
    }
}
