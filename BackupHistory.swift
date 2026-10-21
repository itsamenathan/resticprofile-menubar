import Foundation

struct BackupRunRecord: Codable, Identifiable {
    let date: Date
    let succeeded: Bool
    let stats: [String]
    var errorDetail: String? = nil

    struct Metric: Identifiable {
        let label: String
        let value: String
        var id: String { label }
    }

    var metrics: [Metric] {
        var result: [Metric] = []
        func captures(_ pattern: String, in line: String) -> [String]? {
            guard let match = try? NSRegularExpression(pattern: pattern).firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return nil }
            return (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: line).map { String(line[$0]) } }
        }
        if let processed = stats.last(where: { $0.hasPrefix("processed ") }),
           let parts = captures(#"processed\s+([\d,]+) files,\s+(.+?)\s+in\s+(.+)$"#, in: processed), parts.count == 3 {
            let count = Int(parts[0].replacingOccurrences(of: ",", with: ""))
            result += [Metric(label: "Files", value: count.map { NumberFormatter.localizedString(from: NSNumber(value: $0), number: .decimal) } ?? parts[0]),
                       Metric(label: "Processed", value: parts[1]), Metric(label: "Duration", value: parts[2])]
        }
        if let added = stats.last(where: { $0.hasPrefix("Added to the repository:") }),
           let parts = captures(#"Added to the repository:\s+(.+?)\s+\((.+?) stored\)"#, in: added), parts.count == 2 {
            result += [Metric(label: "Added", value: parts[0]), Metric(label: "Stored", value: parts[1])]
        }
        return result
    }

    var id: String {
        "\(date.timeIntervalSince1970)-\(succeeded)-\(stats.last ?? "")"
    }

    var displayDate: String {
        date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    var displayStats: [String] {
        stats.map { line in
            if line.hasPrefix("processed ") {
                let parts = line.split(separator: " ")
                if parts.count >= 7, let count = Int(parts[1]) {
                    let files = NumberFormatter.localizedString(from: NSNumber(value: count), number: .decimal)
                    let size = "\(parts[3]) \(parts[4])"
                    let duration = String(parts[6])
                    return "\(files) files · \(size) · \(duration)"
                }
            }
            if line.hasPrefix("Added to the repository:") {
                let pattern = #"(\d+(?:\.\d+)?)\s+([KMGT]iB)"#
                let range = NSRange(line.startIndex..., in: line)
                let matches = (try? NSRegularExpression(pattern: pattern).matches(in: line, range: range)) ?? []
                if matches.count >= 2,
                   let firstValue = Range(matches[0].range, in: line),
                   let secondValue = Range(matches[1].range, in: line) {
                    return "\(line[firstValue]) added · \(line[secondValue]) stored"
                }
            }
            if line.hasPrefix("Files:") {
                let pattern = #"Files:\s+([\d,]+) new,\s+([\d,]+) changed,\s+([\d,]+) unmodified"#
                if let match = line.range(of: pattern, options: .regularExpression) {
                    return String(line[match]).replacingOccurrences(of: ", ", with: " · ")
                        .replacingOccurrences(of: " unmodified", with: " unchanged")
                }
            }
            if line.hasPrefix("snapshot ") {
                let id = line.split(separator: " ").dropFirst().first ?? ""
                return "Snapshot \(id)"
            }
            return line
        }
    }
}


enum BackupHistory {
    static func readBackupStats(from url: URL) -> [String] {
        guard let contents = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let lines = contents.components(separatedBy: .newlines)
        guard let snapshotIndex = lines.lastIndex(where: {
            $0.range(of: "^snapshot [0-9a-fA-F]+ saved$", options: .regularExpression) != nil
        }) else { return [] }

        let preceding = lines[..<snapshotIndex]
        var result: [String] = []
        if let processed = preceding.last(where: { $0.hasPrefix("processed ") }) {
            result.append(processed.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let added = preceding.last(where: { $0.hasPrefix("Added to the repository:") }) {
            result.append(added.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let files = preceding.last(where: { $0.hasPrefix("Files:") }) {
            result.append(files.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        result.append(lines[snapshotIndex].trimmingCharacters(in: .whitespacesAndNewlines))
        return result
    }

    static func readError(from url: URL) -> String? {
        guard let contents = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return errorDetail(in: contents.components(separatedBy: .newlines))
    }

    static func errorDetail(in lines: [String]) -> String? {
        // Preserve useful restic errors locally. Notification bodies never include log text.
        let useful = lines.filter {
            let lower = $0.lowercased()
            return (lower.contains("fatal:") || lower.contains("error:") || lower.contains("error ") || lower.contains("unable to") || lower.contains("permission denied") || lower.contains("failed to") || lower.contains("exit status")) && !$0.trimmingCharacters(in: .whitespaces).isEmpty
        }
        guard !useful.isEmpty else { return nil }
        return useful.suffix(3).map { String($0.prefix(600)) }.joined(separator: "\n")
    }

    static func readBackupHistory(from url: URL, profile: String, command: String) -> [BackupRunRecord] {
        guard let contents = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        var history: [BackupRunRecord] = []
        var startDate: Date?
        var stats: [String] = []
        var runLines: [String] = []

        for line in contents.components(separatedBy: .newlines) {
            if line.contains("profile '\(profile)': starting '\(command)'") {
                startDate = parseLogDate(from: line)
                stats = []
                runLines = []
                continue
            }

            guard startDate != nil else { continue }
            runLines.append(line)
            if line.hasPrefix("processed ") || line.hasPrefix("Added to the repository:") || line.hasPrefix("Files:") || line.range(of: #"^snapshot [0-9a-fA-F]+ saved$"#, options: .regularExpression) != nil {
                stats.append(line.trimmingCharacters(in: .whitespacesAndNewlines))
            }

            if line.contains("profile '\(profile)': finished '\(command)'") {
                history.append(BackupRunRecord(
                    date: parseLogDate(from: line) ?? startDate!,
                    succeeded: true,
                    stats: stats.isEmpty ? ["Completed; summary unavailable."] : stats
                ))
                startDate = nil
                stats = []
            } else if line.contains("\(command) on profile '\(profile)': exit status") {
                let status = line.range(of: #"exit status \d+"#, options: .regularExpression).map { String(line[$0]) } ?? "Backup failed"
                history.append(BackupRunRecord(
                    date: parseLogDate(from: line) ?? startDate!,
                    succeeded: false,
                    stats: [status], errorDetail: errorDetail(in: runLines)
                ))
                startDate = nil
                stats = []
            }
        }
        return history
    }

    private static func parseLogDate(from line: String) -> Date? {
        guard let timestampRange = line.range(of: #"^\d{4}/\d{2}/\d{2} \d{2}:\d{2}:\d{2}"#, options: .regularExpression) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy/MM/dd HH:mm:ss"
        return formatter.date(from: String(line[timestampRange]))
    }

}
