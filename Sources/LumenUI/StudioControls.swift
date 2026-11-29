import SwiftUI
import AppKit
import ImageIO
import LumenCore
import LumenProject
import LumenRender

enum StudioInk {
    static let rail = Color(light: 0xFFFFFF, dark: 0x000000)
    static let panel = Color(light: 0xFAFAFA, dark: 0x0A0A0A)
    static let well = panel
    static let hover = Color(light: 0xF0F0F0, dark: 0x161616)
    static let selected = Color(light: 0xE4E4E4, dark: 0x202020)
    static let selectedHover = Color(light: 0xDEDEDE, dark: 0x242424)
    static let pressed = Color(light: 0xD5D5D5, dark: 0x2B2B2B)
    static let text = Color(light: 0x171717, dark: 0xF5F5F5)
    static let secondary = Color(light: 0x525252, dark: 0xA3A3A3)
    static let blue = Color(hex: 0x2563EB)
    static let bright = Color(light: 0x2563EB, dark: 0x60A5FA)
    static let light = Color(light: 0x3B82F6, dark: 0x93C5FD)
    static let bluePressed = Color(hex: 0x1D4ED8)
    // Legacy route aliases are deliberately one interface accent.
    static let orange = blue, violet = bright, cyan = bright, pink = bright, green = bright, rose = bright
    static func ease(_ duration: Double) -> Animation { .smooth(duration: duration, extraBounce: 0) }
    static let hoverIn = ease(0.14)
    static let hoverOut = ease(0.20)
    static let press = ease(0.09)
    static let release = ease(0.23)
    static let selection = ease(0.26)
    static let route = ease(0.24)
    static let panelMotion = ease(0.32)
    static let toggleMotion = ease(0.22)
    static let controlRadius: CGFloat = 10
    static let panelRadius: CGFloat = 13
}

private struct StudioPresentationKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var studioPresentation: Bool {
        get { self[StudioPresentationKey.self] }
        set { self[StudioPresentationKey.self] = newValue }
    }
}

/// A focus indicator is a local data-like mark, not an enclosing stroke.
struct StudioFocusMarker: ViewModifier {
    @Environment(\.isFocused) private var focused
    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if focused {
                Rectangle().fill(StudioInk.secondary).frame(width: 10, height: 1)
                    .padding(.bottom, 2).allowsHitTesting(false).accessibilityHidden(true)
            }
        }.focusEffectDisabled()
    }
}
extension View {
    func studioFocus() -> some View { modifier(StudioFocusMarker()) }
}

struct StudioIconButton: View {
    let icon: String, label: String; let action: () -> Void
    var body: some View {
        Button(action: action) {
            PixelSymbol(IconSymbols.resolve(icon), size: 14)
                .foregroundStyle(StudioInk.text).frame(width: 32, height: 32)
        }.buttonStyle(StudioControlStyle(quiet: true))
            .clickable().studioFocus().help(label).accessibilityLabel(label)
    }
}
private struct StudioHueKey: EnvironmentKey { static let defaultValue = StudioInk.orange }
extension EnvironmentValues { var studioHue: Color { get { self[StudioHueKey.self] } set { self[StudioHueKey.self] = newValue } } }

/// Solid stepped silhouette, never a checkerboard or dither.
struct StudioDitherMark: View {
    let tint: Color
    var body: some View {
        Canvas { c, size in
            let step = floor(min(size.width, size.height) / 5)
            guard step > 0 else { return }
            let x0 = floor((size.width - step * 5) / 2)
            let y0 = floor((size.height - step * 5) / 2)
            for y in 0..<5 { for x in 0..<5 where !((x == 0 || x == 4) && (y == 0 || y == 4)) {
                c.fill(Path(CGRect(x: x0 + CGFloat(x)*step, y: y0 + CGFloat(y)*step, width: step, height: step)), with: .color(tint), style: FillStyle(antialiased: false))
            }}
        }.accessibilityHidden(true)
    }
}
struct StudioRailItem: View {
    let icon: String, title: String, selected: Bool, accent: Color
    let action: () -> Void
    @State private var hover = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        Button(action: action) {
            PixelSymbol(IconSymbols.resolve(icon), size: 16)
                .foregroundStyle(selected ? StudioInk.bright : hover ? StudioInk.text : StudioInk.secondary)
                .frame(width: 38, height: 38)
        }.buttonStyle(StudioControlStyle(selected: selected, quiet: true))
            .onHover { hover = $0 }.clickable().studioFocus()
            .help(title).accessibilityLabel(title).accessibilityAddTraits(selected ? .isSelected : [])
            .animation(reduce ? nil : (hover ? StudioInk.hoverIn : StudioInk.hoverOut), value: hover)
            .animation(reduce ? nil : StudioInk.selection, value: selected)
    }
}
struct StudioSection<Content: View>: View {
    let title: String; @ViewBuilder var content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 15, weight: .medium)).tracking(-0.3).foregroundStyle(StudioInk.text).padding(.bottom, 4)
            content
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
struct StudioRow<C: View>: View {
    let label: String; @ViewBuilder var control: C
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                Text(label).font(AppType.body).foregroundStyle(StudioInk.secondary).fixedSize()
                Spacer(minLength: 8)
                control.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(label).font(AppType.body).foregroundStyle(StudioInk.secondary)
                control.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }.frame(minHeight: 36)
    }
}
struct StudioControlStyle: ButtonStyle {
    var selected = false; var primary = false; var quiet = false
    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, selected: selected, primary: primary, quiet: quiet)
    }
    private struct Face: View {
        let configuration: Configuration; let selected: Bool; let primary: Bool; let quiet: Bool
        @State private var hover = false
        @Environment(\.accessibilityReduceMotion) private var reduce
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            let fill: Color = primary ? (configuration.isPressed ? StudioInk.bluePressed : hover ? StudioInk.blue.opacity(0.86) : StudioInk.blue)
                : configuration.isPressed ? StudioInk.pressed : selected ? (hover ? StudioInk.selectedHover : StudioInk.selected)
                : hover ? StudioInk.hover : quiet ? .clear : StudioInk.well
            configuration.label
                .background(RoundedRectangle(cornerRadius: StudioInk.controlRadius).fill(fill))
                .contentShape(RoundedRectangle(cornerRadius: StudioInk.controlRadius))
                .opacity(enabled ? 1 : 0.45)
                .onHover { hover = enabled && $0 }
                .animation(reduce ? nil : (hover ? StudioInk.hoverIn : StudioInk.hoverOut), value: hover)
                .animation(reduce ? nil : (configuration.isPressed ? StudioInk.press : StudioInk.release), value: configuration.isPressed)
                .animation(reduce ? nil : StudioInk.selection, value: selected)
                .focusEffectDisabled()
        }
    }
}
struct StudioButton: View {
    let title: String; var icon: String?; var kind: LKind = .secondary; var height: CGFloat = 32; let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { PixelSymbol(IconSymbols.resolve(icon), size: 12) }
                Text(title).font(AppType.label).lineLimit(1)
            }.foregroundStyle(kind == .primary ? Color.white : StudioInk.text)
                .padding(.horizontal, 12).frame(minHeight: max(26, height - 4))
        }.buttonStyle(StudioControlStyle(primary: kind == .primary, quiet: kind == .quiet)).clickable().studioFocus().help(title)
    }
}
struct StudioPicker<T: Hashable>: View {
    @Binding var sel: T; let options: [(value: T, title: String, icon: String)]
    @Environment(MenuHost.self) private var host
    @State private var anchor = CGRect.zero
    var body: some View {
        Button {
            host.show(options.map { o in .init(title: o.title, icon: o.icon, checked: o.value == sel, action: { sel = o.value }) }, anchor: anchor, minWidth: anchor.width)
        } label: {
            HStack(spacing: 6) {
                Text(options.first { $0.value == sel }?.title ?? "Custom").lineLimit(1)
                Spacer(minLength: 2)
                PixelSymbol("chevron.down", size: 9).foregroundStyle(StudioInk.secondary)
            }.font(AppType.body).foregroundStyle(StudioInk.text).padding(.horizontal, 12).frame(height: 30)
        }.buttonStyle(StudioControlStyle()).clickable().studioFocus()
        .background(GeometryReader { g in
            Color.clear.onAppear { anchor = g.frame(in: .named("root")) }.onChange(of: g.frame(in: .named("root"))) { _, v in anchor = v }
        })
    }
}
struct StudioSegments<T: Hashable>: View {
    @Binding var sel: T; let items: [(T, String)]
    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        HStack(spacing: 4) {
            ForEach(items, id: \.0) { value, title in
                Button { sel = value } label: {
                    Text(title).font(.system(size: 12, weight: .medium))
                        .foregroundStyle(sel == value ? StudioInk.text : StudioInk.secondary)
                        .lineLimit(1).frame(maxWidth: .infinity).frame(height: 27)
                        .background {
                            if sel == value {
                                RoundedRectangle(cornerRadius: 8).fill(StudioInk.selected)
                                    .matchedGeometryEffect(id: "selection", in: selection)
                            }
                        }
                }.buttonStyle(StudioSegmentInteraction()).clickable().studioFocus()
                    .accessibilityAddTraits(sel == value ? .isSelected : [])
            }
        }.padding(3).background(RoundedRectangle(cornerRadius: 11).fill(StudioInk.well))
            .animation(reduce ? nil : StudioInk.panelMotion, value: sel)
    }
}

private struct StudioSegmentInteraction: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StudioSegmentFace(configuration: configuration)
    }
    private struct StudioSegmentFace: View {
        let configuration: Configuration
        @State private var hovered = false
        @Environment(\.accessibilityReduceMotion) private var reduced
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .background(RoundedRectangle(cornerRadius: 8).fill(configuration.isPressed ? StudioInk.pressed.opacity(0.7) : hovered ? StudioInk.hover.opacity(0.65) : .clear))
                .opacity(enabled ? 1 : 0.45)
                .onHover { hovered = enabled && $0 }
                .animation(reduced ? nil : StudioInk.hoverIn, value: hovered)
                .animation(reduced ? nil : StudioInk.release, value: configuration.isPressed)
        }
    }
}
struct StudioToggle: View {
    @Binding var on: Bool; let label: String
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button { on.toggle() } label: {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 10).fill(on ? (hovered ? StudioInk.bluePressed : StudioInk.blue) : (hovered ? StudioInk.selectedHover : StudioInk.selected))
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(on ? Color.white : StudioInk.secondary)
                    .frame(width: 16, height: 16).offset(x: on ? 22 : 4)
            }.frame(width: 42, height: 24)
                .frame(height: 32).contentShape(Rectangle())
        }.buttonStyle(.plain).clickable(enabled).studioFocus()
            .onHover { hovered = enabled && $0 }
            .animation(reduce ? nil : StudioInk.hoverIn, value: hovered)
            .opacity(enabled ? 1 : 0.45)
            .animation(reduce ? nil : StudioInk.toggleMotion, value: on)
            .accessibilityLabel(label).accessibilityValue(on ? "On" : "Off")
            .accessibilityRepresentation { Toggle(label, isOn: $on) }
    }
}
struct StudioToggleRow: View {
    let label: String; @Binding var on: Bool
    var body: some View { StudioRow(label: label) { StudioToggle(on: $on, label: label) } }
}
/// Shared ruler for inspector, transport and timeline navigation. The fill
/// and thumb use the same usable width. Nothing interpolates the pointer.
struct StudioPixelTrack: View {
    let unit: Double
    var emphasized = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        GeometryReader { geometry in
            let fraction = min(max(unit.isFinite ? unit : 0, 0), 1)
            let usable = max(0, geometry.size.width - 10)
            let center = 5 + CGFloat(fraction) * usable
            Canvas { c, size in
                let y = floor(size.height / 2)
                let count = max(0, Int(usable / 4) + 1)
                for i in 0..<count {
                    let x = 4 + CGFloat(i) * 4
                    let active = fraction > 0 && x <= center
                    let height: CGFloat = active ? 8 : 4
                    c.fill(Path(CGRect(x: x, y: y - height / 2, width: 3, height: height)),
                        with: .color(active ? StudioInk.blue : StudioInk.pressed), style: FillStyle(antialiased: false))
                }
            }
            .overlay {
                // Only the local thumb dimensions animate. Offset and progress
                // are intentionally outside the animated subview.
                StudioTrackThumb(emphasized: emphasized)
                    .animation(reduced ? nil : StudioInk.ease(0.16), value: emphasized)
                    .position(x: center, y: geometry.size.height / 2)
                    .allowsHitTesting(false)
            }
        }.accessibilityHidden(true)
    }

    nonisolated static func fraction(_ x: CGFloat, width: CGFloat) -> Double {
        Double(min(max((x - 5) / max(width - 10, 1), 0), 1))
    }
}

private struct StudioTrackThumb: View {
    let emphasized: Bool
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 1.5).fill(StudioInk.light)
                .frame(width: 4, height: emphasized ? 17 : 12)
            RoundedRectangle(cornerRadius: 1.5).fill(StudioInk.light)
                .frame(width: emphasized ? 9 : 7, height: 6)
        }
    }
}

struct StudioSliderRow: View {
    let label: String; @Binding var v: Double; let range: ClosedRange<Double>
    var fmt: (Double) -> String = { String(format: "%.2f", $0) }
    var live = false
    @GestureState private var drag: Double?
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        let shown = drag ?? v
        let unit = range.upperBound > range.lowerBound ? min(max((shown - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1) : 0
        VStack(spacing: 4) {
            HStack(spacing: 12) {
                Text(label).font(AppType.body).foregroundStyle(StudioInk.secondary)
                Spacer(minLength: 8)
                Text(fmt(shown)).font(AppType.mono).monospacedDigit().foregroundStyle(StudioInk.text)
            }
            GeometryReader { g in
                StudioPixelTrack(unit: unit, emphasized: hovering || drag != nil)
                    .contentShape(Rectangle())
                    .onHover { hovering = enabled && $0 }
                    .studioGrab(active: drag != nil, enabled: enabled)
                    .gesture(DragGesture(minimumDistance: 0).updating($drag) { event, state, _ in
                        guard enabled else { return }
                        state = value(at: event.location.x, width: g.size.width)
                    }.onChanged { event in
                        if enabled && live { v = value(at: event.location.x, width: g.size.width) }
                    }.onEnded { event in
                        if enabled { v = value(at: event.location.x, width: g.size.width) }
                    })
            }.frame(height: 28)
                .accessibilityRepresentation { Slider(value: $v, in: range).accessibilityLabel(label) }
        }.frame(minHeight: 50).opacity(enabled ? 1 : 0.45)
    }
    private func value(at x: CGFloat, width: CGFloat) -> Double {
        range.lowerBound + StudioPixelTrack.fraction(x, width: width) * (range.upperBound - range.lowerBound)
    }
}
struct StudioColorSwatches: View {
    let selected: RGBA?; let choose: (RGBA) -> Void
    private let colors: [UInt32] = [0xFFFFFF,0x171717,0x599CFF,0x55D3F1,0x6FDB73,0xFF8E3B,0xF267B0,0xA373FF]
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 26, maximum: 32), spacing: 6)], spacing: 8) {
            ForEach(colors, id: \.self) { hex in
                Button { choose(RGBA(hex)) } label: {
                    StudioDitherMark(tint: Color(hex: hex)).frame(width: 18, height: 18)
                        .padding(3).background(RoundedRectangle(cornerRadius: 5).fill(selected == RGBA(hex) ? StudioInk.selected : StudioInk.well))
                }.buttonStyle(StudioControlStyle(selected: selected == RGBA(hex))).clickable().studioFocus().help(String(format: "#%06X", hex)).accessibilityLabel(String(format: "Color #%06X", hex))
            }
        }
    }
}
struct StudioCursorTile: View {
    let pack: CursorPack; let selected: Bool; let ink: RGBA?; let action: () -> Void
    @State private var image: NSImage?
    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Group {
                    if let image { Image(nsImage: image).resizable().interpolation(pack == .pixel ? .none : .high).scaledToFit() }
                    else { PixelSymbol("cursorarrow", size: 20) }
                }.frame(width: 34, height: 34)
                Text(pack.studioTitle).font(.system(size: 11))
                HStack(spacing: 4) {
                    if selected { PixelSymbol("checkmark", size: 10).foregroundStyle(StudioInk.bright) }
                    Text(selected ? "In use" : "Use").font(AppType.caption)
                }.foregroundStyle(selected ? StudioInk.bright : StudioInk.secondary)
            }.foregroundStyle(selected ? StudioInk.text : StudioInk.secondary).padding(.vertical, 8).frame(maxWidth: .infinity)
        }.buttonStyle(StudioControlStyle(selected: selected)).clickable().studioFocus()
            .accessibilityAddTraits(selected ? .isSelected : [])
            .task(id: ink) { image = CursorAtlas.previewImage(pack: pack, ink: ink) }
    }
}
/// Interpolates only between reported fractions, never ahead of the exporter.
struct StudioExportProgress: View {
    let value: Double
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        let fraction = min(max(value.isFinite ? value : 0, 0), 1)
        StudioProgressCells(fraction: fraction)
            .frame(height: 24)
            .animation(reduce ? nil : StudioInk.ease(0.20), value: fraction)
    }
}
private struct StudioProgressCells: View, Animatable {
    nonisolated var fraction: Double
    nonisolated var animatableData: Double { get { fraction } set { fraction = newValue } }
    var body: some View {
        Canvas { c, size in
            let columns = max(1, Int(size.width / 4))
            let rows = max(1, Int(size.height / 4))
            let completed = min(columns, max(0, Int(fraction * Double(columns))))
            for x in 0..<columns { for y in 0..<rows {
                let tint = x < completed ? (x == completed - 1 ? StudioInk.light : StudioInk.blue) : StudioInk.pressed
                c.fill(Path(CGRect(x: x * 4, y: y * 4, width: 3, height: 3)), with: .color(tint), style: FillStyle(antialiased: false))
            }}
        }
    }
}
actor StudioThumbnailCache {
    static let shared = StudioThumbnailCache()
    private var images: [URL: CGImage] = [:]
    private var order: [URL] = []
    func thumbnail(_ url: URL) -> CGImage? {
        if let image = images[url] { return image }
        guard !Task.isCancelled, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 256,
                kCGImageSourceCreateThumbnailWithTransform: true
              ] as CFDictionary) else { return nil }
        images[url] = image; order.append(url)
        if order.count > 48 { images.removeValue(forKey: order.removeFirst()) }
        return image
    }
}
