import AppKit

/// Core Graphics app icon artwork rendered in a top-left origin 128×128 virtual canvas.
enum IconArtwork {
    private static func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
        CGColor(
            red: CGFloat((hex >> 16) & 0xff) / 255,
            green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255,
            alpha: alpha
        )
    }

    private static func rounded(
        _ context: CGContext,
        _ rect: CGRect,
        radius: CGFloat,
        fill: CGColor? = nil,
        stroke: CGColor? = nil,
        width: CGFloat = 1
    ) {
        context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        if let fill {
            context.setFillColor(fill)
        }
        if let stroke {
            context.setStrokeColor(stroke)
            context.setLineWidth(width)
        }
        context.drawPath(using: fill == nil ? .stroke : (stroke == nil ? .fill : .fillStroke))
    }

    private static func gradient(
        _ context: CGContext,
        rect: CGRect,
        radius: CGFloat,
        from: CGPoint,
        to: CGPoint,
        colors: [CGColor]
    ) {
        context.saveGState()
        context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.clip()
        let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: colors as CFArray,
            locations: nil
        )!
        context.drawLinearGradient(
            gradient,
            start: from,
            end: to,
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
        context.restoreGState()
    }

    static func drawAppIcon(in context: CGContext, size: CGFloat) {
        context.saveGState()
        context.scaleBy(x: size / 128, y: size / 128)

        // macOS squircle tile with drop shadow
        let tile = CGRect(x: 14, y: 12, width: 100, height: 100)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -5), blur: 12, color: color(0x0c1b33, alpha: 0.40))
        rounded(context, tile, radius: 23, fill: color(0x1b4ca0))
        context.restoreGState()

        gradient(
            context,
            rect: tile,
            radius: 23,
            from: CGPoint(x: 20, y: 12),
            to: CGPoint(x: 108, y: 112),
            colors: [color(0x3a7be0), color(0x1b4ca0), color(0x0f2752)]
        )
        rounded(
            context,
            CGRect(x: 14.4, y: 12.4, width: 99.2, height: 99.2),
            radius: 22.6,
            stroke: color(0xffffff, alpha: 0.34),
            width: 0.9
        )
        rounded(
            context,
            CGRect(x: 16, y: 14, width: 96, height: 96),
            radius: 21,
            stroke: color(0xffffff, alpha: 0.12),
            width: 0.7
        )

        // Document card representing the local file
        let docRect = CGRect(x: 32, y: 27, width: 52, height: 66)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -3), blur: 7, color: color(0x07152b, alpha: 0.38))
        rounded(context, docRect, radius: 8, fill: color(0xf5f9ff))
        context.restoreGState()

        gradient(
            context,
            rect: docRect,
            radius: 8,
            from: CGPoint(x: 32, y: 27),
            to: CGPoint(x: 84, y: 93),
            colors: [color(0xffffff), color(0xdce8f6)]
        )
        rounded(context, docRect, radius: 8, stroke: color(0xffffff, alpha: 0.85), width: 0.8)

        // Crisp monospace checksum hash bars inside the document card
        rounded(context, CGRect(x: 41, y: 40, width: 16, height: 5.2), radius: 2.6, fill: color(0x2258b3))
        rounded(context, CGRect(x: 60, y: 40, width: 15, height: 5.2), radius: 2.6, fill: color(0x6d93cb))

        rounded(context, CGRect(x: 41, y: 51, width: 24, height: 5.2), radius: 2.6, fill: color(0x3a5473))
        rounded(context, CGRect(x: 68, y: 51, width: 7, height: 5.2), radius: 2.6, fill: color(0x88a4c7))

        rounded(context, CGRect(x: 41, y: 62, width: 12, height: 5.2), radius: 2.6, fill: color(0x3a5473))
        rounded(context, CGRect(x: 56, y: 62, width: 14, height: 5.2), radius: 2.6, fill: color(0x6d93cb))

        rounded(context, CGRect(x: 41, y: 73, width: 19, height: 5.2), radius: 2.6, fill: color(0x88a4c7))

        // Verification checkmark badge in lower-right
        let badgeCenter = CGPoint(x: 84, y: 81)
        let badgeRadius: CGFloat = 20.5
        let badgeRect = CGRect(
            x: badgeCenter.x - badgeRadius,
            y: badgeCenter.y - badgeRadius,
            width: badgeRadius * 2,
            height: badgeRadius * 2
        )

        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -2.5), blur: 6, color: color(0x061912, alpha: 0.42))
        context.setFillColor(color(0x1e9e63))
        context.fillEllipse(in: badgeRect)
        context.restoreGState()

        // Badge gradient fill
        context.saveGState()
        context.addEllipse(in: badgeRect)
        context.clip()
        let badgeGradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [color(0x38d38d), color(0x168d56)] as CFArray,
            locations: nil
        )!
        context.drawLinearGradient(
            badgeGradient,
            start: CGPoint(x: badgeRect.minX, y: badgeRect.minY),
            end: CGPoint(x: badgeRect.maxX, y: badgeRect.maxY),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
        context.restoreGState()

        // Crisp ring around badge
        context.setStrokeColor(color(0xffffff, alpha: 0.92))
        context.setLineWidth(2.4)
        context.strokeEllipse(in: badgeRect.insetBy(dx: 1.2, dy: 1.2))

        // Bold white checkmark inside badge
        context.saveGState()
        context.setStrokeColor(color(0xffffff))
        context.setLineWidth(4.8)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.move(to: CGPoint(x: badgeCenter.x - 8.2, y: badgeCenter.y + 0.6))
        context.addLine(to: CGPoint(x: badgeCenter.x - 2.2, y: badgeCenter.y + 6.8))
        context.addLine(to: CGPoint(x: badgeCenter.x + 9.0, y: badgeCenter.y - 6.0))
        context.strokePath()
        context.restoreGState()

        context.restoreGState()
    }
}

#if GENERATE_APP_ICON
enum GenerateAppIcon {
    static func run() throws {
        guard CommandLine.arguments.count == 2 else {
            fatalError("Expected iconset directory")
        }
        let iconset = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let sizes = [
            (16, 1), (16, 2),
            (32, 1), (32, 2),
            (128, 1), (128, 2),
            (256, 1), (256, 2),
            (512, 1), (512, 2)
        ]

        for (points, scale) in sizes {
            let pixels = points * scale
            guard let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pixels,
                pixelsHigh: pixels,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ),
            let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else {
                fatalError("Cannot create icon bitmap")
            }

            let context = graphics.cgContext
            context.translateBy(x: 0, y: CGFloat(pixels))
            context.scaleBy(x: 1, y: -1)
            IconArtwork.drawAppIcon(in: context, size: CGFloat(pixels))

            guard let data = bitmap.representation(using: .png, properties: [:]) else {
                fatalError("Cannot encode icon PNG")
            }
            let suffix = scale == 2 ? "@2x" : ""
            let destination = iconset.appendingPathComponent("icon_\(points)x\(points)\(suffix).png")
            try data.write(to: destination)
        }
    }
}
#endif
