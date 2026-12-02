import CoreGraphics
import Foundation
import XCTest

/// Whether words can be read, measured from what is really on screen. A query
/// can't tell: it finds words nobody can see.
extension PhoneTestApp {
    /// How far apart an element's words and what's behind them are, by the
    /// WCAG contrast ratio, as the Mac's tests measure it. The commonest
    /// colour in the picture is what's behind, and the words are the colour
    /// furthest from it. Only the middle of the element is read, `share` of
    /// its width and height, so a rounded corner showing the page behind a
    /// pill is not taken for the words.
    func contrast(ofMiddleOf element: XCUIElement, share: CGFloat = 0.6) throws -> Double {
        let whole = try XCTUnwrap(element.screenshot().image.cgImage, "no picture of the element")
        let size = CGSize(width: CGFloat(whole.width), height: CGFloat(whole.height))
        let middle = CGRect(x: size.width * (1 - share) / 2, y: size.height * (1 - share) / 2,
                            width: size.width * share, height: size.height * share).integral
        let image = try XCTUnwrap(whole.cropping(to: middle), "the element's picture has no middle")
        let width = image.width, height = image.height
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytes = try XCTUnwrap(context.data).bindMemory(to: UInt8.self, capacity: width * height * 4)
        var counts: [UInt32: Int] = [:]
        for index in stride(from: 0, to: width * height * 4, by: 4) {
            counts[UInt32(bytes[index]) << 16 | UInt32(bytes[index + 1]) << 8 | UInt32(bytes[index + 2]), default: 0] += 1
        }
        let behind = Self.luminance(try XCTUnwrap(counts.max { $0.value < $1.value }?.key))
        return counts.keys.map { colour in
            let words = Self.luminance(colour)
            return (max(words, behind) + 0.05) / (min(words, behind) + 0.05)
        }.max() ?? 1
    }

    /// A colour's relative luminance (WCAG), from its red, green and blue
    /// packed as 0xRRGGBB.
    private static func luminance(_ colour: UInt32) -> Double {
        func linear(_ part: UInt32) -> Double {
            let share = Double(part) / 255
            return share <= 0.03928 ? share / 12.92 : pow((share + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(colour >> 16 & 255) + 0.7152 * linear(colour >> 8 & 255) + 0.0722 * linear(colour & 255)
    }
}
