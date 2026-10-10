import SwiftUI

/// How the launcher panel's glass looks: the two system looks, or a custom blend.
enum AppearanceMode: String, CaseIterable, Identifiable {
    case frosted, liquid, custom

    static let modeKey = "appearanceMode"
    static let blendKey = "glassBlend"
    static let tintKey = "glassTint"
    private static let legacyKey = "glassVariant"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .frosted: "Frosted Glass"
        case .liquid: "Liquid Glass"
        case .custom: "Custom"
        }
    }

    var summary: String {
        switch self {
        case .frosted: "Frosts what is behind the launcher, easy to read on busy desktops."
        case .liquid: "Transparent and light; the desktop shows through."
        case .custom: "Slide between frosted and liquid, and add a tint."
        }
    }

    /// Earlier versions stored "regular" or "clear". Frosted is the old Regular,
    /// Liquid the old Clear. Runs once; the old key is then removed.
    static func migrateLegacy() {
        let defaults = UserDefaults.standard
        guard let old = defaults.string(forKey: legacyKey) else { return }
        if defaults.string(forKey: modeKey) == nil {
            defaults.set(old == "clear" ? AppearanceMode.liquid.rawValue : AppearanceMode.frosted.rawValue, forKey: modeKey)
        }
        defaults.removeObject(forKey: legacyKey)
    }
}

/// The resolved glass for a mode: a system glass plus, for the frosty end of Custom, a blur layer behind it.
struct PanelGlass: Equatable {
    var glass: Glass
    /// Opacity of the frosting material behind the glass, 0 for none.
    var frost: Double

    /// `blend` runs from 0 (fully frosted) to 1 (fully liquid); `tint` from 0 (none) to 1.
    static func resolve(mode: AppearanceMode, blend: Double, tint: Double) -> PanelGlass {
        switch mode {
        case .frosted: return PanelGlass(glass: .regular, frost: 0)
        case .liquid: return PanelGlass(glass: .clear, frost: 0)
        case .custom:
            let blend = min(max(blend, 0), 1), tint = min(max(tint, 0), 1)
            let base: Glass = tint > 0.01 ? .clear.tint(Color.accentColor.opacity(0.55 * tint)) : .clear
            return PanelGlass(glass: base, frost: (1 - blend) * 0.9)
        }
    }

    @MainActor static var current: PanelGlass {
        let defaults = UserDefaults.standard
        return resolve(
            mode: defaults.string(forKey: AppearanceMode.modeKey).flatMap(AppearanceMode.init(rawValue:)) ?? .frosted,
            blend: defaults.object(forKey: AppearanceMode.blendKey) as? Double ?? 0.5,
            tint: defaults.object(forKey: AppearanceMode.tintKey) as? Double ?? 0
        )
    }
}

extension View {
    /// Draws the launcher's glass surface behind this view.
    func glassSurface<S: Shape>(_ style: PanelGlass, in shape: S) -> some View {
        self
            .background { if style.frost > 0 { shape.fill(.regularMaterial).opacity(style.frost) } }
            .glassEffect(style.glass, in: shape)
    }
}

/// The values the panel and the Settings preview both read, so they always agree.
struct AppearanceStorage: DynamicProperty {
    @AppStorage(AppearanceMode.modeKey) var mode: AppearanceMode = .frosted
    @AppStorage(AppearanceMode.blendKey) var blend = 0.5
    @AppStorage(AppearanceMode.tintKey) var tint = 0.0

    var style: PanelGlass { .resolve(mode: mode, blend: blend, tint: tint) }
}
