import CineviaProtocol
import Foundation

/// Fills server messages (code and values, protocol/messages.md) into a template. The caller supplies the templates
/// (the app: string catalog ServerMessages.xcstrings in its language). Sub-messages (`name_code`, `name_values`) are
/// translated first; without a template for a code the server's text stays.
public struct MessageText: Sendable {
    public let template: @Sendable (String) -> String?

    public init(template: @escaping @Sendable (String) -> String?) {
        self.template = template
    }

    /// `trust`: checklist and same movies; the server appends the confidence (percent from the values) to the text,
    /// the app with the template `addition.trust`.
    public func text(_ code: String?, _ values: [String: JSONValue]?, otherwise: String, trust: Bool = false) -> String {
        guard let code, let v = template(code) else { return otherwise }
        var t = substitute(v, values ?? [:])
        if trust, let p = values?["trust"], let z = template("extra.trust") {
            t += substitute(z, ["trust": p])
        }
        return t
    }

    public func text(_ m: Message) -> String { text(m.code, m.values, otherwise: m.text) }

    public func substitute(_ template: String, _ values: [String: JSONValue]) -> String {
        var r = "", name = "", inName = false
        for z in template {
            if z == "{" { inName = true; name = ""; continue }
            if z == "}", inName {
                inName = false
                if case .text(let c)? = values[name + "_code"] {
                    var w: [String: JSONValue] = [:]
                    if case .object(let o)? = values[name + "_values"] { w = o }
                    r += text(c, w, otherwise: values[name].map(Self.writeFile) ?? c)
                } else {
                    r += values[name].map(Self.writeFile) ?? "{\(name)}"
                }
                continue
            }
            if inName { name.append(z) } else { r.append(z) }
        }
        if inName { r += "{" + name }
        return r
    }

    /// Values like the server: lists with ", ", numbers without needless decimals (at most three)
    public static func writeFile(_ w: JSONValue) -> String {
        switch w {
        case .null, .object: ""
        case .bool(let b): b ? "true" : "false"
        case .whole(let i): String(i)
        case .number(let d):
            if d == d.rounded(), abs(d) < 1e15 { String(Int(d)) }
            else { String(format: "%.3f", d).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression) }
        case .text(let s): s
        case .list(let l): l.map(writeFile).joined(separator: ", ")
        }
    }
}
