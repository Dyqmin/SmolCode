import Foundation

/// An image sent with a prompt: an `image` content block with a base64 source (cli-facts, "Images in prompts").
/// The bytes are the encoded file (PNG, JPEG, GIF or WebP), not decoded pixels.
public struct PromptImage: Sendable, Equatable, Identifiable {
    public var id = UUID()
    /// `image/png`, `image/jpeg`, `image/gif` or `image/webp`: the types the API accepts.
    public var mediaType: String
    public var data: Data

    public init(mediaType: String, data: Data) {
        self.mediaType = mediaType
        self.data = data
    }

    /// The media types an `image` block may carry.
    public static let mediaTypes: Set<String> = ["image/png", "image/jpeg", "image/gif", "image/webp"]
}
