import SwiftUI
import AppKit
import LumenProject
import LumenRender

/// The rebuilt cursor settings surface (§11.4): skin, size, click response
/// and the adjacent mouse-sound choice, every control bound to the setting
/// that renders it. The Inspector's cursor page is replaced by this panel
/// (orchestrator/A14 wiring — see the Track 4 report).
///
/// `cursorEnabled` is a caller-supplied binding because no persisted
/// on/off field exists yet: it binds to `CursorStyle.enabled` once the
/// orchestrator lands that Models.swift patch (exact patch in the report).
/// Every other control below binds to a field that already drives the
/// render today.
@MainActor
struct CursorSettingsPanel: View {
    let model: EditorModel
    @Binding var cursorEnabled: Bool

    init(model: EditorModel, cursorEnabled: Binding<Bool>) {
        self.model = model
        _cursorEnabled = cursorEnabled
    }

    private var cursor: CursorStyle { model.timeline.cursor }

    private var clickEffectOn: Binding<Bool> {
        Binding(get: { cursor.clickEffect != .none },
                set: { on in model.edit { $0.cursor.clickEffect = on ? .ripple : .none } })
    }

    var body: some View {
        let m = model
        VStack(alignment: .leading, spacing: 24) {
            Text("Pointer").font(AppType.title).foregroundStyle(Tok.text)

            StudioToggleRow(label: "Show cursor", on: $cursorEnabled)

            VStack(alignment: .leading, spacing: 24) {
                StudioSection("Skin") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 10) {
                        ForEach(CursorSkin.allCases, id: \.self) { skin in
                            CursorSkinTile(skin: skin, selected: cursor.pack.rebuiltSkin == skin, ink: cursor.ink) {
                                model.edit { $0.cursor.pack = skin.legacyPack }
                            }
                        }
                    }
                }

                VStack(spacing: 8) {
                    StudioSliderRow(label: "Size", v: m.bind(\.cursor.size), range: 0.5...2.0, fmt: { String(format: "%.1f×", $0) })
                    StudioSliderRow(label: "Smoothing", v: m.bind(\.cursor.smoothingSigma), range: 0...0.12, fmt: { "\(Int($0 * 1000)) ms" })
                    StudioToggleRow(label: "Constant size", on: m.bind(\.cursor.constantSize))
                    StudioToggleRow(label: "Hide when idle", on: Binding(get: { cursor.idleHide != nil },
                        set: { enabled in m.edit { $0.cursor.idleHide = enabled ? 2 : nil } }))
                    StudioToggleRow(label: "Loop cursor", on: Binding(get: { cursor.loop != nil },
                        set: { enabled in m.edit { $0.cursor.loop = enabled ? 1 : nil } }))
                }.frame(maxWidth: .infinity, alignment: .leading)

                StudioSection("Click") {
                    StudioToggleRow(label: "Click effect", on: clickEffectOn)
                    if cursor.clickEffect != .none {
                        StudioRow(label: "Effect") {
                            StudioPicker(sel: m.bind(\.cursor.clickEffect),
                                         options: ClickEffect.allCases.filter { $0 != .none }.map { ($0, $0.rawValue.capitalized, "cursorarrow") })
                                .frame(width: 130)
                        }
                        StudioSliderRow(label: "Click intensity", v: m.bind(\.cursor.clickIntensity), range: 0...1.5)
                    }
                    StudioSliderRow(label: "Click bounce", v: m.bind(\.cursor.pressScale), range: 0.7...1.0,
                                    fmt: { String(format: "%.0f%%", $0 * 100) })
                }

                StudioSection("Pointer color") {
                    StudioColorSwatches(selected: cursor.ink) { color in m.edit { $0.cursor.ink = color } }
                    StudioButton(title: "Original color", icon: "arrow.counterclockwise", kind: .quiet) { m.edit { $0.cursor.ink = nil } }
                }

                if cursor.clickEffect != .none {
                    StudioSection("Click color") {
                        StudioColorSwatches(selected: cursor.clickColor) { color in
                            m.edit { $0.cursor.clickColor = color }
                        }
                        StudioButton(title: "Original ripple", icon: "arrow.counterclockwise", kind: .quiet) { m.edit { $0.cursor.clickColor = RGBA(0xFFFFFF, a: 0) } }
                    }
                }

                StudioSection("Mouse clicks") {
                    StudioToggleRow(label: "Mouse clicks", on: m.bind(\.audio.clickSounds))
                    ClickSoundGrid(selected: m.timeline.audio.clickTone, onChoose: { sound in
                        m.edit { $0.audio.clickTone = sound; $0.audio.clickSounds = true; $0.audio.soundEffectsEnabled = true }
                    }, gainDb: m.bind(\.audio.clickGainDb))
                }
            }
            .disabled(!cursorEnabled)
        }
    }
}

/// One skin choice: the rebuilt arrow preview for that skin (same rasterizer
/// as the exported cursor), tinted by the user's ink override when set.
private struct CursorSkinTile: View {
    let skin: CursorSkin
    let selected: Bool
    let ink: RGBA?
    let action: () -> Void
    @State private var image: NSImage?
    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Group {
                    if let image { Image(nsImage: image).resizable().interpolation(.high).scaledToFit() }
                    else { PixelSymbol("cursorarrow", size: 20) }
                }.frame(width: 34, height: 34)
                Text(skin.studioTitle).font(.system(size: 11))
                HStack(spacing: 4) {
                    if selected { PixelSymbol("checkmark", size: 10).foregroundStyle(StudioInk.bright) }
                    Text(selected ? "In use" : "Use").font(AppType.caption)
                }.foregroundStyle(selected ? StudioInk.bright : StudioInk.secondary)
            }.foregroundStyle(selected ? StudioInk.text : StudioInk.secondary).padding(.vertical, 8).frame(maxWidth: .infinity)
        }.buttonStyle(StudioControlStyle(selected: selected)).clickable().studioFocus()
            .accessibilityAddTraits(selected ? .isSelected : [])
            .task(id: CursorAtlas.cacheKey(skin: skin, ink: ink)) { image = CursorAtlas.previewImage(skin: skin, ink: ink) }
    }
}
