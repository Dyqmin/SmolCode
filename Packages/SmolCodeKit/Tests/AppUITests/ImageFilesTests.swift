import AppCore
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import AppUI

/// Turning pasted and picked images into ones Claude takes (ADR 0170).
struct ImageFilesTests {
    static func encoded(_ type: UTType, width: Int, height: Int, alpha: Bool) -> Data {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: alpha ? 0.5 : 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }

    static func size(_ data: Data) -> (Int, Int) {
        let props = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithData(data as CFData, nil)!, 0, nil) as! [CFString: Any]
        return (props[kCGImagePropertyPixelWidth] as! Int, props[kCGImagePropertyPixelHeight] as! Int)
    }

    @Test func aSupportedSmallImageIsSentAsItIs() throws {
        let png = Self.encoded(.png, width: 40, height: 20, alpha: true)
        let image = try #require(ImageFiles.image(data: png))
        #expect(image.mediaType == "image/png" && image.data == png)
    }

    @Test func otherFormatsAreEncodedAgain() throws {
        let tiff = Self.encoded(.tiff, width: 40, height: 20, alpha: true)
        #expect(try #require(ImageFiles.image(data: tiff)).mediaType == "image/png")
        let opaque = Self.encoded(.tiff, width: 40, height: 20, alpha: false)
        let jpeg = try #require(ImageFiles.image(data: opaque))
        #expect(jpeg.mediaType == "image/jpeg" && Self.size(jpeg.data) == (40, 20))
    }

    @Test func tooLargeImagesAreScaledDown() throws {
        let big = Self.encoded(.png, width: 9000, height: 100, alpha: false)
        let image = try #require(ImageFiles.image(data: big))
        #expect(Self.size(image.data).0 == ImageFiles.scaledEdge)
    }

    @Test func notAnImageIsNil() {
        #expect(ImageFiles.image(data: Data("hello".utf8)) == nil)
        #expect(ImageFiles.thumbnail(Data("hello".utf8)) == nil)
    }

    @Test func thumbnailsAreSmall() throws {
        let thumb = try #require(ImageFiles.thumbnail(Self.encoded(.png, width: 2000, height: 1000, alpha: false)))
        #expect(Self.size(thumb) == (ImageFiles.thumbnailPixels, ImageFiles.thumbnailPixels / 2))
    }
}
