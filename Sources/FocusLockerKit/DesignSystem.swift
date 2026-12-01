import AppKit
import SwiftUI

// Focus Locker design system. Source of truth: brand/DESIGN.md.
// Calm, white, one blue. Big type. Short words.

// MARK: - Color

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }

    /// Picks the light or dark value for the view's appearance.
    static func themed(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(hex: dark) : NSColor(hex: light)
        }
    }
}

enum Theme {
    static let bgNS = NSColor.themed(light: 0xFFFFFF, dark: 0x0F1115)
    static let surfaceNS = NSColor.themed(light: 0xF5F6F8, dark: 0x181B21)

    /// Screen background.
    static let bg = Color(nsColor: bgNS)
    /// Cards and rows.
    static let surface = Color(nsColor: surfaceNS)
    /// Dividers.
    static let hairline = Color(nsColor: .themed(light: 0xE6E8EC, dark: 0x262A31))
    /// Main text.
    static let ink = Color(nsColor: .themed(light: 0x1C1F24, dark: 0xF2F4F7))
    /// Second text.
    static let muted = Color(nsColor: .themed(light: 0x6B7280, dark: 0x9AA3B2))
    /// The one color: status, primary button, progress.
    static let accent = Color(nsColor: .themed(light: 0x3B71FE, dark: 0x5B8BFF))
    /// Lock glyph shackle.
    static let lockInk = Color(nsColor: .themed(light: 0x2B2F36, dark: 0xE6E8EC))
    /// Main status card: white on white with a soft shadow; surface in dark.
    static let heroFill = Color(nsColor: .themed(light: 0xFFFFFF, dark: 0x181B21))
    /// Quiet tint for chips and selection.
    static let accentSoft = Color(nsColor: .themed(light: 0xEBF1FF, dark: 0x1D2741))
    /// Text on accent.
    static let onAccent = Color.white
}

// MARK: - Type

enum Typo {
    static let hero = Font.system(size: 40, weight: .bold)
    static let title = Font.system(size: 28, weight: .semibold)
    static let body = Font.system(size: 19)
    static let bodyStrong = Font.system(size: 19, weight: .semibold)
    static let label = Font.system(size: 15, weight: .medium)
    static let counter = Font.system(size: 88, weight: .light).monospacedDigit()
    static let mono = Font.system(size: 15, design: .monospaced)
}

// MARK: - Space

enum Metrics {
    static let margin: CGFloat = 32
    static let cardPadding: CGFloat = 20
    static let blockGap: CGFloat = 28
    static let cardRadius: CGFloat = 20
    static let buttonRadius: CGFloat = 16
    static let chipRadius: CGFloat = 12
    static let buttonHeight: CGFloat = 48
    static let bigButtonHeight: CGFloat = 56
    static let contentWidth: CGFloat = 680
}

enum Motion {
    static let spring = Animation.spring(response: 0.35, dampingFraction: 0.85)
    static let jump = Animation.easeOut(duration: 0.12)
}

extension Text {
    /// Body copy: 19 pt, line spacing +4.
    func bodyStyle(_ color: Color = Theme.ink) -> some View {
        font(Typo.body).foregroundStyle(color).lineSpacing(4)
    }

    func labelStyle() -> some View {
        font(Typo.label).foregroundStyle(Theme.muted)
    }
}

// MARK: - Cards

private struct CardModifier: ViewModifier {
    var padding: CGFloat

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                    .fill(Theme.surface)
            )
    }
}

private struct HeroCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                    .fill(Theme.heroFill)
                    .shadow(color: .black.opacity(0.06), radius: 12, x: 0, y: 8)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 1)
            )
    }
}

/// Fade + 8 pt rise on appear.
private struct RiseIn: ViewModifier {
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 8)
            .onAppear { withAnimation(Motion.spring) { shown = true } }
    }
}

extension View {
    func card(padding: CGFloat = Metrics.cardPadding) -> some View {
        modifier(CardModifier(padding: padding))
    }

    func heroCard() -> some View {
        modifier(HeroCardModifier())
    }

    func riseIn() -> some View {
        modifier(RiseIn())
    }
}

/// Thin line between rows. No boxes inside boxes.
struct Hairline: View {
    var body: some View {
        Rectangle().fill(Theme.hairline).frame(height: 1)
    }
}

/// Small rounded tag, e.g. "21 sites · all browsers".
struct Chip: View {
    let text: String
    var accent = false

    var body: some View {
        Text(text)
            .font(Typo.label)
            .foregroundStyle(accent ? Theme.accent : Theme.muted)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: Metrics.chipRadius, style: .continuous)
                    .fill(accent ? Theme.accentSoft : Theme.surface)
            )
    }
}

/// Section header above a card: 15 pt, muted, sentence case.
struct SectionLabel: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .labelStyle()
            .padding(.leading, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Buttons

/// Accent fill, white 19 semibold. The one thing on screen that shouts.
struct PrimaryButtonStyle: ButtonStyle {
    var fullWidth = false
    var height: CGFloat = Metrics.buttonHeight

    func makeBody(configuration: Configuration) -> some View {
        StyledButton(configuration: configuration, kind: .primary, fullWidth: fullWidth, height: height)
    }
}

/// Surface fill, ink text.
struct SecondaryButtonStyle: ButtonStyle {
    var fullWidth = false
    var height: CGFloat = Metrics.buttonHeight

    func makeBody(configuration: Configuration) -> some View {
        StyledButton(configuration: configuration, kind: .secondary, fullWidth: fullWidth, height: height)
    }
}

/// Text only, muted. For "Remove", "I'm good", "Check again".
struct QuietButtonStyle: ButtonStyle {
    var font: Font = Typo.label

    func makeBody(configuration: Configuration) -> some View {
        QuietButton(configuration: configuration, font: font)
    }
}

private struct StyledButton: View {
    enum Kind { case primary, secondary }

    let configuration: ButtonStyleConfiguration
    let kind: Kind
    let fullWidth: Bool
    let height: CGFloat

    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        configuration.label
            .font(kind == .primary ? Typo.bodyStrong : Font.system(size: 17, weight: .semibold))
            .foregroundStyle(kind == .primary ? Theme.onAccent : Theme.ink)
            .lineLimit(1)
            .padding(.horizontal, 22)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: Metrics.buttonRadius, style: .continuous)
                    .fill(fill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Metrics.buttonRadius, style: .continuous)
                    .strokeBorder(kind == .secondary ? Theme.hairline : .clear, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: Metrics.buttonRadius, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .opacity(isEnabled ? 1 : 0.4)
            .animation(Motion.spring, value: configuration.isPressed)
            .onHover { hovering = $0 }
    }

    private var fill: Color {
        switch kind {
        case .primary:
            return Theme.accent.opacity(configuration.isPressed ? 0.82 : (hovering ? 0.92 : 1))
        case .secondary:
            return hovering || configuration.isPressed ? Theme.hairline : Theme.surface
        }
    }
}

private struct QuietButton: View {
    let configuration: ButtonStyleConfiguration
    let font: Font

    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        configuration.label
            .font(font)
            .foregroundStyle(hovering || configuration.isPressed ? Theme.ink : Theme.muted)
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { hovering = $0 }
    }
}

// MARK: - Fields

/// Big text field on surface. 19 pt.
struct BigField: View {
    let placeholder: String
    @Binding var text: String
    var systemImage: String?
    var onSubmit: () -> Void = {}

    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Theme.muted)
                    .accessibilityHidden(true)
            }
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(Typo.body)
                .foregroundStyle(Theme.ink)
                .focused($focused)
                .onSubmit(onSubmit)
                .accessibilityLabel(placeholder)
        }
        .padding(.horizontal, 16)
        .frame(height: Metrics.buttonHeight)
        .background(
            RoundedRectangle(cornerRadius: Metrics.buttonRadius, style: .continuous)
                .fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.buttonRadius, style: .continuous)
                .strokeBorder(focused ? Theme.accent : Theme.hairline, lineWidth: focused ? 2 : 1)
        )
        .animation(Motion.spring, value: focused)
    }
}

/// Command shown in mono, selectable.
struct CommandBox: View {
    let command: String

    var body: some View {
        Text(command)
            .font(Typo.mono)
            .foregroundStyle(Theme.ink)
            .textSelection(.enabled)
            .lineLimit(2)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Metrics.chipRadius, style: .continuous)
                    .fill(Theme.bg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Metrics.chipRadius, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 1)
            )
            .accessibilityLabel("Command: \(command)")
    }
}

/// Thin accent progress bar, 4 pt.
struct ThinProgress: View {
    let value: Double

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.hairline)
                Capsule()
                    .fill(Theme.accent)
                    .frame(width: geometry.size.width * min(max(value, 0), 1))
            }
        }
        .frame(height: 4)
        .animation(Motion.spring, value: value)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int(value * 100)) percent")
    }
}

// MARK: - Lock glyph

/// The app-icon lock, drawn in code (brand/make_icons.swift, 1024 grid, y down).
/// Shackle arch: legs x 400 and 624, arc center (512, 392) r 112, stroke 60.
/// Body: x 316…708, y 460…780, radius 96. Keyhole dot: (512, 620) r 36.
enum LockGeometry {
    /// Glyph bounds on the 1024 grid (shackle top edge to body bottom).
    static let bounds = CGRect(x: 316, y: 250, width: 392, height: 530)
    static let shackleWidth: CGFloat = 60

    /// Maps the 1024 grid into `rect`, keeping aspect, centered.
    static func transform(into rect: CGRect) -> CGAffineTransform {
        let scale = min(rect.width / bounds.width, rect.height / bounds.height)
        let dx = rect.midX - bounds.midX * scale
        let dy = rect.midY - bounds.midY * scale
        return CGAffineTransform(translationX: dx, y: dy).scaledBy(x: scale, y: scale)
    }

    static func scale(into rect: CGRect) -> CGFloat {
        min(rect.width / bounds.width, rect.height / bounds.height)
    }

    /// Shackle centerline. `lift` raises it (open lock), in grid units.
    /// The right leg stays in the body, so an open lock still reads as one object.
    static func shackleCenterline(lift: CGFloat = 0) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 400, y: 480 - lift))
        path.addLine(to: CGPoint(x: 400, y: 392 - lift))
        path.addArc(center: CGPoint(x: 512, y: 392 - lift), radius: 112,
                    startAngle: .pi, endAngle: 0, clockwise: false)
        path.addLine(to: CGPoint(x: 624, y: 480))
        return path
    }

    static let bodyRect = CGRect(x: 316, y: 460, width: 392, height: 320)
    static let bodyRadius: CGFloat = 96
    static let keyholeRect = CGRect(x: 512 - 36, y: 620 - 36, width: 72, height: 72)
}

private struct LockShackleShape: Shape {
    var lift: CGFloat

    var animatableData: CGFloat {
        get { lift }
        set { lift = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var t = LockGeometry.transform(into: rect)
        let stroked = LockGeometry.shackleCenterline(lift: lift)
            .copy(strokingWithWidth: LockGeometry.shackleWidth, lineCap: .round, lineJoin: .round, miterLimit: 10)
        return Path(stroked.copy(using: &t) ?? stroked)
    }
}

private struct LockBodyShape: Shape {
    func path(in rect: CGRect) -> Path {
        var t = LockGeometry.transform(into: rect)
        let body = CGPath(roundedRect: LockGeometry.bodyRect, cornerWidth: LockGeometry.bodyRadius,
                          cornerHeight: LockGeometry.bodyRadius, transform: &t)
        return Path(body)
    }
}

private struct LockKeyholeShape: Shape {
    func path(in rect: CGRect) -> Path {
        var t = LockGeometry.transform(into: rect)
        return Path(CGPath(ellipseIn: LockGeometry.keyholeRect, transform: &t))
    }
}

/// The brand lock. Ink shackle, accent body, calm white keyhole dot.
struct LockGlyph: View {
    var size: CGFloat = 64
    var open = false
    var tint: Color = Theme.accent

    var body: some View {
        ZStack {
            LockShackleShape(lift: open ? 64 : 0).fill(Theme.lockInk)
            LockBodyShape().fill(tint)
            LockKeyholeShape().fill(Color.white)
        }
        .frame(width: size * LockGeometry.bounds.width / LockGeometry.bounds.height, height: size)
        .animation(Motion.spring, value: open)
        .accessibilityHidden(true)
    }
}

extension NSImage {
    /// Menu bar template version of the lock glyph: black + alpha, keyhole cut out,
    /// `isTemplate = true` so macOS tints it for light and dark menu bars.
    /// Ships explicit 1x and 2x bitmaps, pixel-snapped, so it stays crisp at 16–18 pt.
    static func lockTemplate(size: CGFloat = 18, open: Bool = false) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size))
        for scale in [1, 2] as [CGFloat] {
            if let rep = lockTemplateRep(points: size, scale: scale, open: open) {
                image.addRepresentation(rep)
            }
        }
        image.isTemplate = true
        return image
    }

    private static func lockTemplateRep(points: CGFloat, scale: CGFloat, open: Bool) -> NSBitmapImageRep? {
        let pixels = Int((points * scale).rounded())
        guard let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Flip to the glyph's y-down grid, in pixels.
        ctx.translateBy(x: 0, y: CGFloat(pixels))
        ctx.scaleBy(x: 1, y: -1)
        // ~1 pt breathing room top and bottom; the lock fills the rest.
        let inset = CGRect(x: 0, y: 0, width: pixels, height: pixels).insetBy(dx: scale, dy: scale)
        // Open lock: include the lifted shackle so it is not cut off at the top.
        let lift: CGFloat = open ? 64 : 0
        let glyph = CGRect(x: LockGeometry.bounds.minX, y: LockGeometry.bounds.minY - lift,
                           width: LockGeometry.bounds.width, height: LockGeometry.bounds.height + lift)
        let fit = min(inset.width / glyph.width, inset.height / glyph.height)
        var t = CGAffineTransform(translationX: inset.midX - glyph.midX * fit, y: inset.midY - glyph.midY * fit)
            .scaledBy(x: fit, y: fit)
        // Thicker shackle than the big glyph so it reads at menu bar size.
        let shackle = LockGeometry.shackleCenterline(lift: lift)
            .copy(strokingWithWidth: LockGeometry.shackleWidth * 1.3, lineCap: .round, lineJoin: .round, miterLimit: 10)
        ctx.setFillColor(NSColor.black.cgColor)
        if let path = shackle.copy(using: &t) {
            ctx.addPath(path)
            ctx.fillPath()
        }
        let body = CGMutablePath()
        body.addPath(CGPath(roundedRect: LockGeometry.bodyRect, cornerWidth: LockGeometry.bodyRadius,
                            cornerHeight: LockGeometry.bodyRadius, transform: &t))
        body.addPath(CGPath(ellipseIn: LockGeometry.keyholeRect.insetBy(dx: -6, dy: -6), transform: &t))
        ctx.addPath(body)
        ctx.fillPath(using: .evenOdd)
        guard let cgImage = ctx.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        rep.size = NSSize(width: points, height: points)
        return rep
    }
}
