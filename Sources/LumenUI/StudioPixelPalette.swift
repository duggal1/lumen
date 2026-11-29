import Foundation

/// Shared sRGB color contract for the timeline and measured audition peaks.
/// Three radial shades express position within a measured peak envelope,
/// not invented RMS or audio energy. The 650 tone is the media body.
enum StudioPixelPalette {
    struct Ramp: Sendable {
        let dark: UInt32
        let body: UInt32
        let mid: UInt32
        let tip: UInt32
    }

    nonisolated static func ramp(_ hue: Int) -> Ramp {
        switch hue {
        case 0: .init(dark: 0x1D4ED8, body: 0x1D57E6, mid: 0x3B82F6, tip: 0x93C5FD)
        case 1: .init(dark: 0x15803D, body: 0x169A45, mid: 0x22C55E, tip: 0x86EFAC)
        case 2: .init(dark: 0xC2410C, body: 0xD64C0C, mid: 0xF97316, tip: 0xFDBA74)
        case 3: .init(dark: 0x7E22CE, body: 0x8925E2, mid: 0xA855F7, tip: 0xD8B4FE)
        case 4: .init(dark: 0x0369A1, body: 0x0376B4, mid: 0x0EA5E9, tip: 0x7DD3FC)
        case 5: .init(dark: 0xA21CAF, body: 0xB121C1, mid: 0xD946EF, tip: 0xF0ABFC)
        case 6: .init(dark: 0xBE123C, body: 0xD51B50, mid: 0xF43F5E, tip: 0xFDA4AF)
        default: .init(dark: 0x64748B, body: 0x94A3B8, mid: 0xCBD5E1, tip: 0xE2E8F0)
        }
    }

    /// Symmetric rows -steps..<steps, with a dark core and bright peak tips.
    nonisolated static func waveShade(row: Int, steps: Int, hue: Int) -> UInt32 {
        let r = ramp(hue)
        guard steps > 1 else { return r.mid }
        let distance = row < 0 ? -row - 1 : row
        if distance == steps - 1 { return r.tip }
        if distance == 0 { return r.dark }
        return r.mid
    }

    /// Crisp top shoulder, saturated body and a brighter lower edge.
    nonisolated static func mediaShade(row: Int, rows: Int, hue: Int) -> UInt32 {
        let r = ramp(hue)
        if row == 0 { return r.tip }
        if row == 1 || row == rows - 1 { return r.mid }
        return r.body
    }
}
