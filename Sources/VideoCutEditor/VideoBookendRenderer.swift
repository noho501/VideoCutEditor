#if canImport(UIKit)
import UIKit
import CoreImage
import CoreText

extension VideoBookendColor {
    var uiColor: UIColor {
        func safe(_ v: Double) -> CGFloat { CGFloat(v.isFinite ? min(1, max(0, v)) : 0) }
        return UIColor(red: safe(red), green: safe(green), blue: safe(blue), alpha: safe(alpha))
    }
    init(_ color: UIColor) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        self.init(red: r, green: g, blue: b, alpha: a)
    }
}
extension VideoBookendTemplate {
    var palette: (UIColor, UIColor, UIColor) {
        switch self {
        case .sportsDynamic: return (.systemYellow, .systemCyan, UIColor(red: 0.025, green: 0.055, blue: 0.1, alpha: 1))
        case .minimal: return (.white, .lightGray, UIColor(white: 0.08, alpha: 1))
        case .broadcast: return (.systemRed, .systemBlue, UIColor(red: 0.02, green: 0.06, blue: 0.15, alpha: 1))
        case .championship: return (UIColor(red: 0.87, green: 0.68, blue: 0.3, alpha: 1), .white, UIColor(white: 0.025, alpha: 1))
        case .energy: return (.systemPink, .systemCyan, UIColor(red: 0.1, green: 0.015, blue: 0.2, alpha: 1))
        case .retro: return (UIColor(red: 0.94, green: 0.45, blue: 0.23, alpha: 1), UIColor(red: 0.25, green: 0.62, blue: 0.6, alpha: 1), UIColor(red: 0.22, green: 0.13, blue: 0.12, alpha: 1))
        }
    }
}

/// Immutable static layers are rasterized once. Frame evaluation only composites
/// cached layers, so the same deterministic engine serves preview and offline export.
public final class VideoBookendRenderer: @unchecked Sendable {
    public let configuration: VideoBookendConfiguration
    public let size: CGSize
    private let background: CIImage
    private let decoration: CIImage
    private let elements: [CIImage]
    private let light: CIImage?
    public static let context = CIContext(options: [.cacheIntermediates: true])

    public init(configuration: VideoBookendConfiguration, size: CGSize) {
        let c = configuration.validated
        self.configuration = c
        self.size = CGSize(width: max(2, size.width), height: max(2, size.height))
        let bounds = CGRect(origin: .zero, size: self.size)
        background = Self.makeBackground(c, bounds)
        decoration = Self.raster(size: self.size) { ctx in
            Self.drawDecoration(c, bounds, ctx)
        }
        elements = Self.makeElements(c, bounds)
        light = c.template == .championship ? Self.raster(size: self.size) { ctx in
            if let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                     colors: [UIColor.clear.cgColor, UIColor.white.withAlphaComponent(0.13).cgColor, UIColor.clear.cgColor] as CFArray,
                                     locations: [0, 0.5, 1]) {
                ctx.drawLinearGradient(glow, start: CGPoint(x: bounds.midX - bounds.width * 0.1, y: 0),
                                       end: CGPoint(x: bounds.midX + bounds.width * 0.1, y: bounds.height), options: [])
            }
        } : nil
    }

    public func frame(at timestamp: TimeInterval) -> CIImage {
        let c = configuration
        let t = timestamp.isFinite ? min(c.duration, max(0, timestamp)) : 0
        let bounds = CGRect(origin: .zero, size: size)
        var result = background
        let frequency: Double = c.template == .energy ? 8 : (c.template == .sportsDynamic ? 3 : 1.5)
        let amplitude = c.template == .energy || c.template == .sportsDynamic ? 0.035 : 0.012
        let drift: CGFloat = c.template == .minimal ? 0 : CGFloat(sin(t * frequency) * amplitude) * size.width
        let decor = decoration.transformed(by: CGAffineTransform(translationX: drift, y: 0))
        result = animated(decor, at: t, index: 0).composited(over: result)
        for (index, element) in elements.enumerated() {
            result = animated(element, at: t, index: index + 1).composited(over: result)
        }
        if let light {
            let sweep = light.transformed(by: CGAffineTransform(translationX: size.width * CGFloat(t / c.duration * 2 - 1), y: 0))
            result = sweep.composited(over: result)
        }
        return result.cropped(to: bounds)
    }

    public func thumbnail(at time: TimeInterval = 1) -> UIImage? {
        let frame = frame(at: time)
        return Self.context.createCGImage(frame, from: frame.extent).map { UIImage(cgImage: $0) }
    }

    private func animated(_ image: CIImage, at time: Double, index: Int) -> CIImage {
        let c = configuration
        let d = min(c.animationDuration, c.duration * 0.35)
        let delay = Double(index) * min(0.07, c.duration * 0.025)
        let entering = time < c.duration / 2
        let raw = entering ? (time - delay) / d : (c.duration - time - delay * 0.4) / d
        let p = CGFloat(min(1, max(0, raw)))
        let eased = p * p * (3 - 2 * p)
        var effect = entering ? c.entrance : c.exit
        if effect == .templateDefault {
            switch c.template {
            case .sportsDynamic: effect = .slideLeft
            case .minimal, .championship: effect = .fade
            case .broadcast: effect = .wipe
            case .energy: effect = .glitch
            case .retro: effect = .zoom
            }
        }
        if effect == .none { return image }
        var transform = CGAffineTransform.identity
        var output = image
        switch effect {
        case .zoom, .bounce:
            let scale = effect == .bounce ? 1 - (1 - eased) * cos(p * .pi * 3) * 0.35 : 0.8 + eased * 0.2
            transform = CGAffineTransform(translationX: size.width / 2, y: size.height / 2)
                .scaledBy(x: scale, y: scale).translatedBy(x: -size.width / 2, y: -size.height / 2)
        case .slideUp: transform = .init(translationX: 0, y: -(1 - eased) * size.height * 0.2)
        case .slideDown: transform = .init(translationX: 0, y: (1 - eased) * size.height * 0.2)
        case .slideLeft: transform = .init(translationX: (1 - eased) * size.width * 0.3, y: 0)
        case .slideRight: transform = .init(translationX: -(1 - eased) * size.width * 0.3, y: 0)
        case .reveal:
            output = output.cropped(to: CGRect(x: 0, y: size.height * (1 - eased) / 2, width: size.width, height: size.height * eased))
        case .wipe:
            output = output.cropped(to: CGRect(x: 0, y: 0, width: size.width * eased, height: size.height))
        case .glitch:
            transform = .init(translationX: sin(CGFloat(time) * 100) * (1 - eased) * size.width * 0.04, y: 0)
        default: break
        }
        return output.transformed(by: transform).applyingFilter("CIColorMatrix", parameters: [
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: eased)
        ])
    }

    private static func raster(size: CGSize, draw: (CGContext) -> Void) -> CIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { renderer in draw(renderer.cgContext) }
        return CIImage(image: image) ?? CIImage(color: .clear).cropped(to: CGRect(origin: .zero, size: size))
    }

    private static func makeBackground(_ c: VideoBookendConfiguration, _ bounds: CGRect) -> CIImage {
        var result = raster(size: bounds.size) { ctx in
            let base = c.background == .templateDefault ? c.template.palette.2 : c.backgroundColor.uiColor
            ctx.setFillColor(base.cgColor); ctx.fill(bounds)
            if c.background == .gradient || c.background == .templateDefault {
                let end = c.background == .templateDefault ? c.template.palette.0.withAlphaComponent(0.16) : c.gradientColor.uiColor
                if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [base.cgColor, end.cgColor] as CFArray, locations: [0, 1]) {
                    let point = CGPoint(x: c.gradientDirection == .vertical ? 0 : bounds.width, y: c.gradientDirection == .horizontal ? 0 : bounds.height)
                    ctx.drawLinearGradient(gradient, start: .zero, end: point, options: [])
                }
            }
            if c.background == .image, let data = c.backgroundImageData, let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 {
                let sx = bounds.width / image.size.width, sy = bounds.height / image.size.height
                let scale = (c.imageAspectFill ? max(sx, sy) : min(sx, sy)) * c.imageScale
                let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                image.draw(in: CGRect(x: (bounds.width - size.width) / 2 + c.imagePositionX * bounds.width * 0.5,
                                      y: (bounds.height - size.height) / 2 + c.imagePositionY * bounds.height * 0.5,
                                      width: size.width, height: size.height))
            }
        }
        if c.background == .image {
            if c.blur > 0 { result = result.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: ["inputRadius": c.blur * min(bounds.width, bounds.height) / 1080]).cropped(to: bounds) }
            result = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: c.darkOverlay)).cropped(to: bounds).composited(over: result)
        }
        return result
    }

    private static func drawDecoration(_ c: VideoBookendConfiguration, _ r: CGRect, _ ctx: CGContext) {
        let primary = c.primaryColor?.uiColor ?? c.template.palette.0
        let secondary = c.secondaryColor?.uiColor ?? c.template.palette.1
        let w = r.width, h = r.height, u = min(w, h)
        ctx.setFillColor(primary.cgColor)
        switch c.template {
        case .sportsDynamic:
            for i in 0..<3 {
                let x = CGFloat(i) * u * 0.07
                ctx.beginPath(); ctx.move(to: CGPoint(x: x - u * 0.3, y: h))
                ctx.addLine(to: CGPoint(x: x + u * 0.3, y: 0)); ctx.addLine(to: CGPoint(x: x + u * 0.34, y: 0))
                ctx.addLine(to: CGPoint(x: x - u * 0.26, y: h)); ctx.closePath(); ctx.fillPath()
            }
            ctx.setFillColor(secondary.cgColor); ctx.fill(CGRect(x: w * 0.65, y: h * 0.88, width: w * 0.3, height: u * 0.012))
        case .minimal:
            ctx.fill(CGRect(x: w * 0.45, y: h * 0.18, width: w * 0.1, height: u * 0.003))
            ctx.setFillColor(secondary.cgColor); ctx.fill(CGRect(x: w * 0.49, y: h * 0.82, width: w * 0.02, height: u * 0.003))
        case .broadcast:
            ctx.fill(CGRect(x: 0, y: h * 0.79, width: w * 0.72, height: h * 0.06))
            ctx.setFillColor(secondary.cgColor); ctx.fill(CGRect(x: w * 0.72, y: h * 0.79, width: w * 0.28, height: h * 0.06))
            ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.1).cgColor); ctx.setLineWidth(1)
            for i in 0..<12 { let x = w * CGFloat(i) / 12; ctx.move(to: CGPoint(x: x, y: 0)); ctx.addLine(to: CGPoint(x: x, y: h)); ctx.strokePath() }
        case .championship:
            ctx.setStrokeColor(primary.cgColor); ctx.setLineWidth(u * 0.002)
            ctx.stroke(r.insetBy(dx: u * 0.045, dy: u * 0.045))
            ctx.stroke(r.insetBy(dx: u * 0.06, dy: u * 0.06))
            for i in 0..<30 {
                let x = CGFloat((i * 137) % 997) / 997 * w
                let y = CGFloat((i * 239) % 991) / 991 * h
                ctx.setFillColor(primary.withAlphaComponent(CGFloat(i % 4 + 1) * 0.12).cgColor)
                ctx.fillEllipse(in: CGRect(x: x, y: y, width: u * 0.004, height: u * 0.004))
            }
        case .energy:
            ctx.setLineWidth(u * 0.018)
            for i in 0..<7 {
                ctx.setStrokeColor((i % 2 == 0 ? primary : secondary).withAlphaComponent(0.8).cgColor)
                let y = CGFloat(i) * h * 0.18
                ctx.move(to: CGPoint(x: 0, y: y)); ctx.addLine(to: CGPoint(x: w * 0.2, y: y - h * 0.2)); ctx.strokePath()
                ctx.move(to: CGPoint(x: w * 0.8, y: y + h * 0.2)); ctx.addLine(to: CGPoint(x: w, y: y)); ctx.strokePath()
            }
        case .retro:
            for i in 0..<5 {
                ctx.setStrokeColor((i % 2 == 0 ? primary : secondary).withAlphaComponent(0.7).cgColor)
                ctx.setLineWidth(u * 0.018)
                ctx.strokeEllipse(in: CGRect(x: w * 0.5 - u * 0.48 + CGFloat(i) * u * 0.025, y: h * 0.5 - u * 0.48 + CGFloat(i) * u * 0.025, width: u * (0.96 - CGFloat(i) * 0.05), height: u * (0.96 - CGFloat(i) * 0.05)))
            }
            ctx.setFillColor(primary.withAlphaComponent(0.12).cgColor)
            for i in stride(from: 0, to: Int(h), by: max(2, Int(u / 180))) { ctx.fill(CGRect(x: 0, y: CGFloat(i), width: w, height: 1)) }
        }
    }

    private static func makeElements(_ c: VideoBookendConfiguration, _ r: CGRect) -> [CIImage] {
        let u = min(r.width, r.height)
        var layout = c.layout
        if layout == .templateDefault { layout = c.template == .broadcast ? .left : (c.template == .retro ? .below : .above) }
        let logo = c.logoData.flatMap(UIImage.init(data:))
        let hasLogo = logo != nil && layout != .textOnly
        let hasText = layout != .logoOnly
        let logoSide = u * c.logoSize
        let gap = u * 0.04
        let safe = r.insetBy(dx: u * 0.12, dy: u * 0.12)
        var textRect = CGRect(x: safe.minX, y: r.height * 0.35, width: safe.width, height: r.height * 0.3)
        var logoRect = CGRect(x: r.midX - logoSide / 2, y: r.midY - logoSide / 2, width: logoSide, height: logoSide)
        if hasLogo && hasText {
            if layout == .left || layout == .right {
                logoRect.origin.x = layout == .left ? safe.minX : safe.maxX - logoSide
                textRect = CGRect(x: layout == .left ? logoRect.maxX + gap : safe.minX, y: r.height * 0.3, width: max(u * 0.2, safe.width - logoSide - gap), height: r.height * 0.4)
            } else {
                let total = logoSide + gap + textRect.height
                let top = (r.height - total) / 2
                if layout == .below { textRect.origin.y = top; logoRect.origin.y = textRect.maxY + gap }
                else { logoRect.origin.y = top; textRect.origin.y = logoRect.maxY + gap }
            }
        }
        var layers: [CIImage] = []
        if hasLogo, let logo, logo.size.width > 0, logo.size.height > 0 {
            layers.append(raster(size: r.size) { _ in
                let scale = min(logoRect.width / logo.size.width, logoRect.height / logo.size.height)
                let size = CGSize(width: logo.size.width * scale, height: logo.size.height * scale)
                logo.draw(in: CGRect(x: logoRect.midX - size.width / 2, y: logoRect.midY - size.height / 2, width: size.width, height: size.height))
            })
        }
        if hasText {
            let titleVisible = c.title.isVisible && !c.title.text.isEmpty
            let subtitleVisible = c.subtitle.isVisible && !c.subtitle.text.isEmpty
            let titleRect = subtitleVisible ? CGRect(x: textRect.minX, y: textRect.minY, width: textRect.width, height: textRect.height * 0.67) : textRect
            let subtitleRect = titleVisible ? CGRect(x: textRect.minX, y: textRect.minY + textRect.height * 0.7, width: textRect.width, height: textRect.height * 0.3) : textRect
            for (text, rect) in [(c.title, titleRect), (c.subtitle, subtitleRect)] where text.isVisible && !text.text.isEmpty {
                layers.append(raster(size: r.size) { _ in drawText(text, template: c.template, rect: rect, unit: u) })
            }
        }
        return layers
    }

    private static func drawText(_ text: VideoBookendText, template: VideoBookendTemplate, rect: CGRect, unit: CGFloat) {
        var design: UIFontDescriptor.SystemDesign = .default
        switch text.font {
        case .rounded: design = .rounded
        case .serif: design = .serif
        case .monospaced: design = .monospaced
        case .templateDefault: design = template == .retro || template == .championship ? .serif : (template == .broadcast ? .monospaced : .default)
        default: break
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = text.alignment == .left ? .left : (text.alignment == .right ? .right : .center)
        paragraph.lineBreakMode = .byWordWrapping
        var pointSize = text.fontSize * unit / 1080
        var attributes: [NSAttributedString.Key: Any] = [:]
        var measured = CGRect.zero
        repeat {
            let base = UIFont.systemFont(ofSize: pointSize, weight: UIFont.Weight(rawValue: text.weight))
            let font = base.fontDescriptor.withDesign(design).map { UIFont(descriptor: $0, size: pointSize) } ?? base
            attributes = [.font: font, .foregroundColor: text.color.uiColor, .paragraphStyle: paragraph]
            if text.shadow {
                let shadow = NSShadow(); shadow.shadowColor = UIColor.black.withAlphaComponent(0.7)
                shadow.shadowOffset = CGSize(width: 0, height: unit * 0.003); shadow.shadowBlurRadius = unit * 0.007
                attributes[.shadow] = shadow
            }
            measured = (text.text as NSString).boundingRect(with: CGSize(width: rect.width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes, context: nil)
            if measured.height <= rect.height { break }
            pointSize *= 0.9
        } while pointSize > 6
        (text.text as NSString).draw(with: CGRect(x: rect.minX, y: rect.midY - min(rect.height, measured.height) / 2, width: rect.width, height: rect.height), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes, context: nil)
    }
}
#endif
