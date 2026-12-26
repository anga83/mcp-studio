import Foundation

enum URITemplate {
    private static var expressions: Regex<(Substring, Substring)> { /\{([^{}]+)\}/ }
    private static let operators = "+#./;?&"
    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    private static let reserved = CharacterSet(charactersIn: ":/?#[]@!$&'()*+,;=")

    private static func parts(_ expression: Substring) -> (Character?, [Substring]) {
        let operation = expression.first.flatMap { operators.contains($0) ? $0 : nil }
        let variables = operation == nil ? expression : expression.dropFirst()
        return (operation, variables.split(separator: ","))
    }

    private static func name(_ variable: Substring) -> String {
        String(variable.prefix { $0 != ":" && $0 != "*" })
    }

    static func variables(in template: String) -> [String] {
        var seen = Set<String>()
        return template.matches(of: expressions).flatMap { parts($0.output.1).1.map(name) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    static func expand(_ template: String, values: [String: String]) -> String? {
        var expanded = template
        for match in template.matches(of: expressions).reversed() {
            let (operation, variables) = parts(match.output.1)
            let prefix: String
            let separator: String
            switch operation {
            case "#": (prefix, separator) = ("#", ",")
            case ".": (prefix, separator) = (".", ".")
            case "/": (prefix, separator) = ("/", "/")
            case ";": (prefix, separator) = (";", ";")
            case "?": (prefix, separator) = ("?", "&")
            case "&": (prefix, separator) = ("&", "&")
            default: (prefix, separator) = ("", ",")
            }
            let named = operation == ";" || operation == "?" || operation == "&"
            let allowReserved = operation == "+" || operation == "#"
            var output: [String] = []
            for variable in variables {
                let key = name(variable)
                guard let value = values[key], !value.isEmpty else {
                    if named { continue }
                    return nil
                }
                let limit = variable.firstIndex(of: ":").flatMap { Int(variable[variable.index(after: $0)...]) }
                let slice = limit.map { String(value.prefix(max(0, $0))) } ?? value
                let encoded = slice.addingPercentEncoding(withAllowedCharacters: allowReserved ? unreserved.union(reserved) : unreserved) ?? ""
                output.append(named ? key + "=" + encoded : encoded)
            }
            let lower = template.distance(from: template.startIndex, to: match.range.lowerBound)
            let upper = template.distance(from: template.startIndex, to: match.range.upperBound)
            let start = expanded.index(expanded.startIndex, offsetBy: lower)
            let end = expanded.index(expanded.startIndex, offsetBy: upper)
            expanded.replaceSubrange(start..<end, with: output.isEmpty ? "" : prefix + output.joined(separator: separator))
        }
        return expanded.contains("{") || expanded.contains("}") ? nil : expanded
    }
}
