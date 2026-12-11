//  SlimJSON.swift - JSON helpers shared by the shell and the bridge.
//
//  Copyright (c) 2026 SlimNaotu contributors.

import Foundation

enum SlimJSON {

    static func encodeAny(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }

    /// Quoted JSON string literal, safe to interpolate into a script.
    static func encodeString(_ value: String) -> String {
        let encoder = JSONEncoder()
        if let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) {
            return text
        }
        return "\"\""
    }

    static func decodeDict(from json: String) -> [String: Any]? {
        guard let data = json.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
