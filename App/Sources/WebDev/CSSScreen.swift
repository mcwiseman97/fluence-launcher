import SwiftUI

enum WDCSSTab: String { case playground, easing, color, contrast, palette, layout }

struct WDCSSScreen: View {
    let dismiss: () -> Void
    @State private var model = WDCSSModel.shared
    @State private var tab: WDCSSTab = WDCSSScreen.initialTab

    static var initialTab: WDCSSTab { WDCSSTab(rawValue: WDPrefs.shared.string("css.tab") ?? "") ?? .playground }

    var body: some View {
        WDPage(title: "CSS Tools", subtitle: "Playground, easing, color, contrast, palette and layout") {
            VStack(spacing: 8) {
                WDSegmented(options: [(WDCSSTab.playground, "Playground"), (.easing, "Easing"), (.color, "Color"), (.contrast, "Contrast"), (.palette, "Palette"), (.layout, "Layout")],
                            selection: $tab, identifier: "css-tab")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Group {
                    switch tab {
                    case .playground: WDPlayground(model: model)
                    case .easing: WDEasingEditor(model: model)
                    case .color: WDColorTab(model: model)
                    case .contrast: WDContrastTab(model: model)
                    case .palette: WDPaletteTab(model: model)
                    case .layout: WDLayoutTab(model: model)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .onChange(of: tab) { _, t in WDPrefs.shared.set(t.rawValue, for: "css.tab") }
    }
}
