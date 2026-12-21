import AppKit

private enum Icon: Int, CaseIterable {
    case bilateral = 1, inkDrop, foldedPage, sprout, steps, bentBranch, orbit, blocks, tree, bough

    static let appIcon: Icon = .bentBranch

    var filename: String {
        let titles = ["双向", "墨滴", "折页", "新芽", "阶梯", "折枝", "环心", "方格", "纵树", "并枝"]
        return String(format: "%02d", rawValue) + "-" + titles[rawValue - 1]
    }

    var tileColors: (UInt32, UInt32) {
        switch self {
        case .bilateral: return (0x2E5546, 0x1E3A31)
        case .inkDrop: return (0xF8F4E9, 0xE8DFCB)
        case .foldedPage: return (0x344D4D, 0x253638)
        case .sprout: return (0xE9F1E3, 0xCADDC9)
        case .steps: return (0x393F42, 0x282F32)
        case .bentBranch: return (0x285746, 0x18372D)
        case .orbit: return (0xEDF0E9, 0xD9E5DF)
        case .blocks: return (0x2F5E4A, 0x214437)
        case .tree: return (0xF7F1E1, 0xE7DCC5)
        case .bough: return (0x374540, 0x25312E)
        }
    }

    func draw(showsShadow: Bool) {
        let tile = NSBezierPath(roundedRect: CGRect(x: 88, y: 92, width: 848, height: 848), xRadius: 192, yRadius: 192)
        if showsShadow {
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowOffset = CGSize(width: 0, height: -16)
            shadow.shadowBlurRadius = 29
            shadow.shadowColor = NSColor(srgbRed: 0.08, green: 0.15, blue: 0.12, alpha: 0.28)
            shadow.set()
            color(tileColors.1).setFill()
            tile.fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        NSGradient(starting: color(tileColors.0), ending: color(tileColors.1))?.draw(in: tile, angle: -54)

        let ivory: UInt32 = 0xF6F1E4
        let mint: UInt32 = 0xBBD8BF
        let ink: UInt32 = 0x254E3D
        switch self {
        case .bilateral:
            stroke(mint, width: 49) { path in
                let sides: [(CGFloat, CGFloat)] = [(277, 397), (747, 627)]
                for (x, bend) in sides {
                    path.move(512, 514)
                    path.curve(x, 672, 512, 591, bend, 672)
                    path.move(512, 514)
                    path.curve(x, 352, 512, 437, bend, 352)
                }
            }
            for x in [CGFloat(277), 747] {
                dot(x, 672, radius: 42, mint)
                dot(x, 352, radius: 42, mint)
            }
            block(434, 445, 156, 138, radius: 44, ivory)

        case .inkDrop:
            shape(ink) { path in
                path.move(512, 794)
                path.curve(719, 461, 620, 656, 719, 564)
                path.curve(512, 253, 719, 345, 626, 253)
                path.curve(305, 461, 398, 253, 305, 345)
                path.curve(512, 794, 305, 564, 404, 656)
            }
            stroke(ivory, width: 48) { path in
                path.move(512, 361)
                path.line(512, 465)
                path.curve(590, 564, 512, 520, 553, 548)
                path.move(512, 456)
                path.curve(429, 528, 510, 492, 469, 521)
            }

        case .foldedPage:
            shape(ivory) { path in
                path.move(368, 256)
                path.curve(317, 307, 339, 256, 317, 278)
                path.line(317, 711)
                path.curve(368, 762, 317, 740, 339, 762)
                path.line(572, 762)
                path.line(707, 627)
                path.line(707, 307)
                path.curve(656, 256, 707, 278, 685, 256)
            }
            shape(0x9EBAA8) { path in
                path.move(572, 762)
                path.line(707, 627)
                path.line(616, 627)
                path.curve(572, 671, 592, 627, 572, 647)
            }
            stroke(ink, width: 44) { path in
                path.move(434, 422)
                path.line(434, 573)
                path.move(434, 508)
                path.curve(590, 555, 484, 508, 510, 555)
                path.move(434, 484)
                path.curve(590, 437, 484, 484, 510, 437)
            }

        case .sprout:
            stroke(ink, width: 58) { path in
                path.move(471, 281)
                path.curve(513, 524, 538, 366, 499, 433)
            }
            shape(ink) { path in
                path.move(514, 457)
                path.curve(724, 724, 486, 605, 577, 694)
                path.curve(514, 457, 750, 589, 669, 485)
            }
            shape(0x598366) { path in
                path.move(510, 471)
                path.curve(287, 633, 402, 447, 299, 533)
                path.curve(510, 471, 390, 664, 480, 595)
            }

        case .steps:
            stroke(0x8FB2A7, width: 51) { path in
                path.move(393, 672)
                path.curve(512, 514, 477, 672, 429, 514)
                path.curve(633, 356, 595, 514, 550, 356)
            }
            block(266, 618, 254, 108, radius: 54, ivory)
            block(385, 460, 254, 108, radius: 54, mint)
            block(506, 302, 254, 108, radius: 54, ivory)

        case .bentBranch:
            stroke(ivory, width: 72) { path in
                path.move(394, 286)
                path.curve(524, 488, 394, 365, 477, 400)
                path.curve(403, 711, 550, 548, 505, 662)
                path.move(516, 475)
                path.curve(681, 624, 556, 547, 637, 529)
            }
            dot(681, 624, radius: 51, 0xBBDCC1)

        case .orbit:
            stroke(ink, width: 53) { path in
                path.appendArc(withCenter: CGPoint(x: 480, y: 514), radius: 210, startAngle: 43, endAngle: 316)
            }
            stroke(0x58866F, width: 54) { path in
                path.move(476, 512)
                path.curve(732, 582, 582, 512, 635, 582)
            }
            dot(476, 512, radius: 72, ink)
            dot(732, 582, radius: 56, 0x58866F)

        case .blocks:
            stroke(0xAED1B7, width: 52) { path in
                path.move(464, 514)
                path.line(522, 514)
                path.move(522, 514)
                path.curve(608, 664, 558, 514, 515, 664)
                path.move(522, 514)
                path.curve(608, 364, 558, 514, 515, 364)
            }
            block(266, 402, 221, 224, radius: 47, ivory)
            block(582, 603, 174, 122, radius: 37, 0xDCEADE)
            block(582, 303, 174, 122, radius: 37, mint)

        case .tree:
            stroke(0x658C74, width: 40) { path in
                path.move(512, 640)
                path.line(512, 365)
                path.move(512, 497)
                path.line(356, 497)
                path.curve(306, 447, 327, 497, 306, 475)
                path.line(306, 366)
                path.move(512, 497)
                path.line(668, 497)
                path.curve(718, 447, 697, 497, 718, 475)
                path.line(718, 366)
            }
            block(384, 607, 256, 128, radius: 42, ink)
            for x in [CGFloat(306), 512, 718] {
                block(x - 58, 299, 116, 116, radius: 36, ink)
            }

        case .bough:
            stroke(ivory, width: 60) { path in
                path.move(502, 287)
                path.curve(502, 724, 493, 426, 514, 592)
                path.move(501, 404)
                path.curve(721, 498, 595, 404, 647, 498)
                path.move(507, 543)
                path.curve(303, 642, 421, 545, 375, 642)
                path.move(506, 646)
                path.curve(669, 742, 577, 662, 606, 723)
            }
            dot(721, 498, radius: 41, mint)
            dot(303, 642, radius: 41, mint)
        }
    }
}

private func color(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: 1)
}

private extension NSBezierPath {
    func move(_ x: CGFloat, _ y: CGFloat) { move(to: CGPoint(x: x, y: y)) }
    func line(_ x: CGFloat, _ y: CGFloat) { line(to: CGPoint(x: x, y: y)) }
    func curve(_ x: CGFloat, _ y: CGFloat, _ aX: CGFloat, _ aY: CGFloat, _ bX: CGFloat, _ bY: CGFloat) {
        curve(to: CGPoint(x: x, y: y), controlPoint1: CGPoint(x: aX, y: aY), controlPoint2: CGPoint(x: bX, y: bY))
    }
}

private func stroke(_ tone: UInt32, width: CGFloat, _ geometry: (NSBezierPath) -> Void) {
    let path = NSBezierPath()
    geometry(path)
    path.lineWidth = width
    path.lineCapStyle = .round
    path.lineJoinStyle = .round
    color(tone).setStroke()
    path.stroke()
}

private func shape(_ tone: UInt32, _ geometry: (NSBezierPath) -> Void) {
    let path = NSBezierPath()
    geometry(path)
    path.close()
    color(tone).setFill()
    path.fill()
}

private func dot(_ x: CGFloat, _ y: CGFloat, radius: CGFloat, _ tone: UInt32) {
    color(tone).setFill()
    NSBezierPath(ovalIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)).fill()
}

private func block(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, radius: CGFloat, _ tone: UInt32) {
    color(tone).setFill()
    NSBezierPath(roundedRect: CGRect(x: x, y: y, width: width, height: height), xRadius: radius, yRadius: radius).fill()
}

private func drawDocument(pixels: Int) {
    let small = pixels <= 40
    let page = NSBezierPath()
    page.move(151, 879)
    page.curve(242, 970, 151, 934, 187, 970)
    page.line(619, 970)
    page.curve(672, 948, 643, 970, 657, 963)
    page.line(851, 769)
    page.curve(873, 716, 866, 754, 873, 740)
    page.line(873, 145)
    page.curve(782, 54, 873, 90, 837, 54)
    page.line(242, 54)
    page.curve(151, 145, 187, 54, 151, 90)
    page.close()

    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
    shadow.shadowBlurRadius = 24
    shadow.shadowOffset = CGSize(width: 0, height: -12)
    shadow.set()
    NSColor.white.setFill()
    page.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: .white, ending: color(0xF1F5F2))?.draw(in: page, angle: -85)

    let fold = NSBezierPath()
    fold.move(632, 969)
    fold.line(632, 799)
    fold.curve(698, 733, 632, 758, 657, 733)
    fold.line(871, 733)
    fold.close()
    NSGraphicsContext.saveGraphicsState()
    page.addClip()
    shadow.shadowBlurRadius = 16
    shadow.shadowOffset = CGSize(width: -5, height: -8)
    shadow.set()
    color(0xD6E4DC).setFill()
    fold.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: color(0xE2ECE6), ending: .white)?.draw(in: fold, angle: 36)
    color(small ? 0x889E92 : 0xB2C1B8).setStroke()
    page.lineWidth = max(4, 780 / CGFloat(pixels))
    page.stroke()

    NSGraphicsContext.saveGraphicsState()
    let size: CGFloat = small ? 552 : 414
    let transform = NSAffineTransform()
    transform.translateX(by: 512, yBy: small ? 401 : 488)
    transform.scale(by: size / 848)
    transform.translateX(by: -512, yBy: -516)
    transform.concat()
    Icon.appIcon.draw(showsShadow: false)
    NSGraphicsContext.restoreGraphicsState()

    if !small {
        let label = NSAttributedString(string: "XMIND", attributes: [
            .font: NSFont.systemFont(ofSize: 133, weight: .semibold),
            .foregroundColor: color(0x284F40),
            .kern: 3
        ])
        let bounds = label.size()
        label.draw(at: CGPoint(x: 512 - bounds.width / 2, y: 193 - bounds.height / 2))
    }
}

private func raster(pixels: Int, draw: () -> Void) throws -> Data {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { throw CocoaError(.fileWriteUnknown) }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics
    let scale = CGFloat(pixels) / 1024
    graphics.cgContext.scaleBy(x: scale, y: scale)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    return png
}

private func render(_ icon: Icon, pixels: Int, to url: URL) throws {
    try raster(pixels: pixels) { icon.draw(showsShadow: pixels >= 64) }.write(to: url)
}

// Use the same artwork for Finder and Explorer, with a simplified mark for list views.
private func documentIcons(folder: URL, windows: URL) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for size in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let pixels = size * scale
            let filename = "icon_\(size)x\(size)" + (scale == 2 ? "@2x.png" : ".png")
            try raster(pixels: pixels) { drawDocument(pixels: pixels) }
                .write(to: folder.appendingPathComponent(filename))
        }
    }
    let sizes = [16, 20, 24, 32, 40, 48, 64, 96, 128, 256]
    var directory = Data([0, 0, 1, 0, UInt8(sizes.count), 0])
    var images = Data()
    let dataOffset = 6 + sizes.count * 16
    for size in sizes {
        let png = try raster(pixels: size) { drawDocument(pixels: size) }
        let dimension = UInt8(truncatingIfNeeded: size) // ICO encodes 256 as zero.
        directory.append(contentsOf: [dimension, dimension, 0, 0, 1, 0, 32, 0])
        for field in [png.count, dataOffset + images.count] {
            withUnsafeBytes(of: UInt32(field).littleEndian) { directory.append(contentsOf: $0) }
        }
        images.append(png)
    }
    try (directory + images).write(to: windows)
}

private func run(_ arguments: [String]) throws {
    if arguments.count == 3, arguments[0] == "--document" {
        try documentIcons(folder: URL(fileURLWithPath: arguments[1], isDirectory: true),
                          windows: URL(fileURLWithPath: arguments[2]))
    } else if arguments.count == 2, arguments[0] == "--variants" {
        let folder = URL(fileURLWithPath: arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for icon in Icon.allCases {
            try render(icon, pixels: 1024, to: folder.appendingPathComponent(icon.filename + ".png"))
        }
    } else if arguments.count == 2, arguments[0] == "--iconset" {
        let folder = URL(fileURLWithPath: arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for size in [16, 32, 128, 256, 512] {
            try render(.appIcon, pixels: size, to: folder.appendingPathComponent("icon_\(size)x\(size).png"))
            try render(.appIcon, pixels: size * 2, to: folder.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
        }
    } else if arguments.count == 1 {
        try render(.appIcon, pixels: 1024, to: URL(fileURLWithPath: arguments[0]))
    } else {
        FileHandle.standardError.write(Data("Usage: swift DrawIcon.swift OUTPUT.png | --variants DIRECTORY | --iconset DIRECTORY.iconset | --document DIRECTORY.iconset OUTPUT.ico\n".utf8))
        exit(64)
    }
}

try run(Array(CommandLine.arguments.dropFirst()))
