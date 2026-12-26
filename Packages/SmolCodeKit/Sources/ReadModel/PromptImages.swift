import AppCore
import Foundation

/// The images of a prompt line, or of a tool result (cli-facts, "Images in prompts"). The outline knows only how
/// many a prompt has (`EntryMetadata.imageCount`; a result's count is in `ToolResult.imageCount`); the bytes,
/// base64 in the line and often megabytes, are read here when a row shows them, and never kept by the read model.
public enum PromptImages {
    /// The `image` blocks with a base64 source in a `user` line, in order. Anything else is skipped.
    public static func decode(line: Data) -> [PromptImage] {
        guard let raw = try? JSONDecoder().decode(Line.self, from: line) else { return [] }
        guard let message = raw.message else { return codexImages(line) }
        return (message.content ?? []).compactMap(\.image)
    }

    // MARK: Codex (codex-facts, "Images")

    static func isCodexImage(_ type: String?) -> Bool { type == "image" || type == "local_image" }

    /// A Codex prompt's images: `data:` URLs in the line, or files it names (Codex's own terminal sends those), while they exist.
    private static func codexImages(_ line: Data) -> [PromptImage] {
        guard let root = try? JSONDecoder().decode(JSONValue.self, from: line), let item = root["payload"]?["item"],
              item["type"]?.stringValue == "UserMessage" else { return [] }
        return (item["content"]?.arrayValue ?? []).compactMap { part in
            switch part["type"]?.stringValue {
            case "image": part["image_url"]?.stringValue.flatMap(image(dataURL:))
            case "local_image": part["path"]?.stringValue.flatMap(image(path:))
            default: nil
            }
        }
    }

    private static func image(dataURL url: String) -> PromptImage? {
        guard url.hasPrefix("data:"), let comma = url.firstIndex(of: ",") else { return nil }
        let head = url[url.index(url.startIndex, offsetBy: 5)..<comma].split(separator: ";")
        guard head.last == "base64", let type = head.first,
              let data = Data(base64Encoded: String(url[url.index(after: comma)...]), options: .ignoreUnknownCharacters) else { return nil }
        return PromptImage(mediaType: String(type), data: data)
    }

    private static func image(path: String) -> PromptImage? {
        let url = URL(fileURLWithPath: path)
        let type = switch url.pathExtension.lowercased() {
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "gif": "image/gif"
        case "webp": "image/webp"
        default: ""
        }
        guard !type.isEmpty, let data = try? Data(contentsOf: url) else { return nil }
        return PromptImage(mediaType: type, data: data)
    }

    /// The images in the result of tool call `toolUseID` in a `user` line (`image` blocks in `tool_result.content`).
    public static func decode(line: Data, toolUseID: String) -> [PromptImage] {
        guard let raw = try? JSONDecoder().decode(Line.self, from: line) else { return [] }
        let result = (raw.message?.content ?? []).first { $0.type == "tool_result" && $0.toolUseID == toolUseID }
        return (result?.content ?? []).compactMap(\.image)
    }

    /// The images in tool call `toolUseID`'s result, in the line at `offset`.
    public static func read(_ reader: TranscriptFileReader, at offset: ByteOffset, toolUseID: String) -> [PromptImage] {
        guard let line = try? reader.rawLine(at: offset) else { return [] }
        return decode(line: line, toolUseID: toolUseID)
    }

    /// The images of the line at `offset` in a transcript.
    public static func read(_ reader: TranscriptFileReader, at offset: ByteOffset) -> [PromptImage] {
        guard let line = try? reader.rawLine(at: offset) else { return [] }
        return decode(line: line)
    }

    private struct Line: Decodable {
        var message: Message?
        struct Message: Decodable {
            var content: [Block]?
            init(content: [Block]?) { self.content = content }
            init(from decoder: any Decoder) throws {
                let c = try decoder.container(keyedBy: AnyKey.self)
                content = c.lenient(AnyKey("content"))
            }
        }
        struct Queued: Decodable {
            var message: Message
            init(from decoder: any Decoder) throws {
                message = Message(content: try decoder.container(keyedBy: AnyKey.self).lenient(AnyKey("prompt")))
            }
        }
        struct Block: Decodable {
            var type: String?
            var source: Source?
            var toolUseID: String?
            /// A tool result's own blocks.
            var content: [Block]?
            init(from decoder: any Decoder) throws {
                let c = try decoder.container(keyedBy: AnyKey.self)
                type = c.lenient(AnyKey("type"))
                if type == "image" { source = c.lenient(AnyKey("source")) }
                if type == "tool_result" {
                    toolUseID = c.lenient(AnyKey("tool_use_id"))
                    content = c.lenient(AnyKey("content"))
                }
            }
            var image: PromptImage? {
                guard type == "image", let source, source.type == "base64", let mediaType = source.mediaType,
                      let encoded = source.data,
                      let data = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters) else { return nil }
                return PromptImage(mediaType: mediaType, data: data)
            }
        }
        struct Source: Decodable {
            var type: String?
            var mediaType: String?
            var data: String?
            init(from decoder: any Decoder) throws {
                let c = try decoder.container(keyedBy: AnyKey.self)
                type = c.lenient(AnyKey("type"))
                mediaType = c.lenient(AnyKey("media_type"))
                data = c.lenient(AnyKey("data"))
            }
        }
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            message = c.lenient(AnyKey("message"))
            // A message sent during a turn (cli-facts, "Messages sent during a turn").
            if message == nil, let queued: Queued = c.lenient(AnyKey("attachment")) { message = queued.message }
        }
    }
}
