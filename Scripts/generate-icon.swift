#!/usr/bin/env swift

// Generates AppBundle/AppIcon.png (1024×1024). Run Scripts/make-icns.sh after.
//
// Design: what the app does when you switch. The active profile is a filled
// circle, its color flows out over the previous one, and the open circle is a
// profile that isn't active. The shape follows Apple's icon grid: 824 points
// on a canvas of 1024.

import AppKit
import SwiftUI

func color(_ hex: UInt32, _ opacity: Double = 1) -> Color {
    Color(
        .sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255,
        blue: Double(hex & 255) / 255, opacity: opacity)
}

func gradient(_ first: Color, _ last: Color) -> LinearGradient {
    LinearGradient(colors: [first, last], startPoint: .topLeading, endPoint: .bottomTrailing)
}

struct AppIcon: View {
    private let shape = RoundedRectangle(cornerRadius: 186, style: .continuous)

    var body: some View {
        ZStack {
            gradient(color(0x8E9BFF), color(0x4F8DF5))
            Circle()
                .fill(gradient(color(0xFFB27D), color(0xEE6F57)))
                .frame(width: 860)
                .offset(x: -120, y: 120)
                .shadow(color: .black.opacity(0.18), radius: 30)
            Circle()
                .fill(LinearGradient(colors: [.white, color(0xFFF3EC)], startPoint: .top, endPoint: .bottom))
                .frame(width: 350)
                .offset(x: -120, y: 120)
                .shadow(color: color(0x8A2F1C, 0.35), radius: 22, y: 12)
            Circle()
                .strokeBorder(.white.opacity(0.95), lineWidth: 34)
                .frame(width: 196)
                .offset(x: 236, y: -236)
        }
        .frame(width: 824, height: 824)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(
                LinearGradient(
                    colors: [.white.opacity(0.45), .white.opacity(0.05), .black.opacity(0.08)],
                    startPoint: .top, endPoint: .bottom),
                lineWidth: 5)
        }
        .shadow(color: .black.opacity(0.28), radius: 14, y: 12)
        .frame(width: 1024, height: 1024)
    }
}

let output = URL(fileURLWithPath: CommandLine.arguments[0])
    .deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("AppBundle/AppIcon.png")

try MainActor.assumeIsolated {
    guard let image = ImageRenderer(content: AppIcon()).cgImage,
        let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    else {
        FileHandle.standardError.write(Data("error: could not draw the icon\n".utf8))
        exit(1)
    }
    try png.write(to: output)
}
print("wrote \(output.path)")
