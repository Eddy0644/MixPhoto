import Foundation
import ImageIO
import UniformTypeIdentifiers

// Synthetic color fixtures only: exercise the real picker's metadata delivery, without private photos.
for (name, date, latitude, longitude) in [
    ("First", "2024:06:07 08:09:10", 31.2, 121.5),
    ("Second", "2025:02:03 04:05:06", 42.1, 13.4)
] {
    let input = URL(fileURLWithPath: "build/fixtures/\(name).png")
    let output = URL(fileURLWithPath: "build/fixtures/\(name).jpg")
    guard let source = CGImageSourceCreateWithURL(input as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
          let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
        fatalError("Could not create photo fixture \(name)")
    }
    let properties: [CFString: Any] = [
        kCGImageDestinationLossyCompressionQuality: 1.0,
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: date],
        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: latitude, kCGImagePropertyGPSLatitudeRef: "N",
                                       kCGImagePropertyGPSLongitude: longitude, kCGImagePropertyGPSLongitudeRef: "E"]
    ]
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    precondition(CGImageDestinationFinalize(destination), "Could not write fixture")
}
