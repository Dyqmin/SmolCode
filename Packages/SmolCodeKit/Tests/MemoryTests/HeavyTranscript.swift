import AppKit
import Foundation

/// A synthetic Session of 100 turns, each a prompt (every other one with an image), four tool calls with 20 KB results and a long Markdown reply.
enum HeavyTranscript {
    static func write(to folder: URL, session: Int) throws -> URL {
        var out = Data(), parent: String?, count = 0
        func line(_ type: String, _ message: [String: Any]) throws {
            count += 1
            let uuid = "h\(session)-\(count)"
            let object: [String: Any] = ["type": type, "uuid": uuid, "parentUuid": parent as Any? ?? NSNull(), "isSidechain": false, "sessionId": "heavy-\(session)",
                                         "timestamp": "2026-12-29T10:00:00.000Z", "message": message]
            out.append(try JSONSerialization.data(withJSONObject: object))
            out.append(0x0A)
            parent = uuid
        }
        let image = try noise().base64EncodedString()
        for turn in 0..<100 {
            var content: [[String: Any]] = [["type": "text", "text": "Prompt \(turn) of Session \(session)"]]
            if turn % 2 == 0 { content.append(["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": image]]) }
            try line("user", ["role": "user", "content": content])
            for call in 0..<4 {
                let id = "t\(session)-\(turn)-\(call)"
                try line("assistant", ["id": "m\(id)", "role": "assistant", "content": [["type": "tool_use", "id": id, "name": "Bash", "input": ["command": "make \(call)"]]]])
                let text = (0..<400).map { "\(session).\(turn).\(call) line \($0) of the output of a long build log" }.joined(separator: "\n")
                try line("user", ["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "content": text]]])
            }
            let reply = (0..<12).map { "## Part \($0)\n\nSome **bold** text with `code` and a [link](https://example.com/\($0)) that goes on for a while in Session \(session), turn \(turn).\n\n- one\n- two\n\n```swift\nlet x = \($0)\nprint(x)\n```\n\n| a | b |\n|---|---|\n| \($0) | \(turn) |" }
            try line("assistant", ["id": "r\(session)-\(turn)", "role": "assistant", "content": [["type": "text", "text": reply.joined(separator: "\n\n")]]])
        }
        let url = folder.appending(path: "heavy-\(session).jsonl")
        try out.write(to: url)
        return url
    }

    /// Noise, so its thumbnail doesn't compress to nothing.
    private static func noise() throws -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 300, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 1600, bitsPerPixel: 32)!
        for i in 0..<(1600 * 300) { rep.bitmapData![i] = i % 4 == 3 ? 255 : UInt8(truncatingIfNeeded: i &* 2_654_435_761 >> 13) }
        return rep.representation(using: .png, properties: [:])!
    }
}
