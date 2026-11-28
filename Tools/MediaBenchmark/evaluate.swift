import Foundation

enum BenchmarkInputError: Error { case invalidRow }

struct BenchmarkEvaluation {
    let labels: [String]
    private var ids = Set<UUID>()
    private var matrix: [[Int]]

    init(labels: [String]) {
        self.labels = labels
        matrix = Array(repeating: Array(repeating: 0, count: labels.count), count: labels.count)
    }

    mutating func add(id: UUID, truth: String, prediction: String) throws {
        guard let actual = labels.firstIndex(of: truth), let predicted = labels.firstIndex(of: prediction),
              ids.insert(id).inserted else { throw BenchmarkInputError.invalidRow }
        matrix[actual][predicted] += 1
    }

    mutating func readJSONL(_ text: String) throws {
        for line in text.split(whereSeparator: \.isNewline) where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let row = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: String],
                  Set(row.keys) == Set(["sample_id", "truth", "prediction"]),
                  let id = row["sample_id"].flatMap(UUID.init(uuidString:)),
                  let truth = row["truth"], let prediction = row["prediction"] else {
                throw BenchmarkInputError.invalidRow
            }
            try add(id: id, truth: truth, prediction: prediction)
        }
    }

    func markdown() -> String {
        let support = matrix.map { $0.reduce(0, +) }
        let predicted = labels.indices.map { column in matrix.reduce(0) { $0 + $1[column] } }
        let unknown = labels.firstIndex(of: "unknown")!
        let text = labels.firstIndex(of: "text_message")!
        let unsafe = labels.indices.filter { $0 != text }.reduce(0) { $0 + matrix[$1][text] }
        var lines = ["# Media classification benchmark", "",
            support.contains(0) ? "证据不足：存在无样本类别；不可推断分类安全性。" : "所有类别均有样本；此结果仅描述该样本集，不证明分类安全性。",
            "", "sample_count: \(ids.count)", "unknown_rate: \(rate(predicted[unknown], ids.count))",
            "non_text_as_text_count: \(unsafe)", "",
            "| kind | support | precision | recall |", "| --- | ---: | ---: | ---: |"]
        for index in labels.indices {
            let precision = support[index] == 0 ? "证据不足" : rate(matrix[index][index], predicted[index])
            lines.append("| \(labels[index]) | \(support[index]) | \(precision) | \(rate(matrix[index][index], support[index])) |")
        }
        lines += ["", "| truth / prediction | " + labels.joined(separator: " | ") + " |",
                  "| --- | " + labels.map { _ in "---:" }.joined(separator: " | ") + " |"]
        for index in labels.indices {
            lines.append("| \(labels[index]) | " + matrix[index].map(String.init).joined(separator: " | ") + " |")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func rate(_ numerator: Int, _ denominator: Int) -> String {
        denominator == 0 ? "证据不足" : String(format: "%.2f%%", locale: Locale(identifier: "en_US_POSIX"),
                                              100 * Double(numerator) / Double(denominator))
    }
}
