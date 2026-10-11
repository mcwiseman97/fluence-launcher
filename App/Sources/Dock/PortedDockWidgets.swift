import SwiftUI

/// Widgets ported from Vehla Dock extensions. Their models and views are the original code (see
/// `Dock/Widgets/`); these wrappers only connect them to the Dock bar's tile and popover.
@MainActor
enum PortedDockWidgets {
    static let volumeMatrix: DockWidget = {
        let model = VolumeMatrixModel()
        model.theme = .current()
        @MainActor func surface(_ surface: DockWidgetSurface) -> AnyView {
            AnyView(VolumeMatrixView(surface: surface, model: model))
        }
        @MainActor func live(_ surface: DockWidgetSurface) -> AnyView {
            AnyView(VolumeMatrixView(surface: surface, model: model)
                .onAppear { MainActor.assumeIsolated { model.theme = .current(); model.start() } }
                .onDisappear { MainActor.assumeIsolated { model.hide() } })
        }
        return DockWidget(
            id: "volume-matrix", title: "Volume Matrix", symbol: "externaldrive.fill",
            tile: { live(.compact) },
            detail: { surface(.popup) },
            detailSize: CGSize(width: 560, height: 660),
            inline: { live(.inline) },
            close: { model.hide() }
        )
    }()

    static let audioMatrix: DockWidget = {
        let model = AudioMatrixModel()
        model.configure(DockWidgetContext.make(widgetID: "audio-matrix"))
        @MainActor func surface(_ surface: DockWidgetSurface) -> AnyView {
            AnyView(AudioMatrixView(surface: surface, model: model))
        }
        @MainActor func live(_ surface: DockWidgetSurface) -> AnyView {
            AnyView(AudioMatrixView(surface: surface, model: model)
                .onAppear { MainActor.assumeIsolated { model.theme = .current(); model.start() } }
                .onDisappear { MainActor.assumeIsolated { model.hide() } })
        }
        return DockWidget(
            id: "audio-matrix", title: "Audio Matrix", symbol: "slider.horizontal.3",
            tile: { live(.compact) },
            detail: { surface(.popup) },
            detailSize: CGSize(width: 520, height: 620),
            inline: { live(.inline) },
            close: { model.close() }
        )
    }()

    static let peripheralMatrix: DockWidget = {
        let model = PeripheralMatrixModel()
        model.configure(DockWidgetContext.make(widgetID: "peripheral-matrix"))
        @MainActor func surface(_ surface: DockWidgetSurface) -> AnyView {
            AnyView(PeripheralMatrixView(surface: surface, model: model))
        }
        @MainActor func live(_ surface: DockWidgetSurface) -> AnyView {
            AnyView(PeripheralMatrixView(surface: surface, model: model)
                .onAppear { MainActor.assumeIsolated { model.theme = .current(); model.start() } }
                .onDisappear { MainActor.assumeIsolated { model.hide() } })
        }
        return DockWidget(
            id: "peripheral-matrix", title: "Peripheral Matrix", symbol: "keyboard",
            tile: { live(.compact) },
            detail: { surface(.popup) },
            detailSize: CGSize(width: 520, height: 620),
            inline: { live(.inline) },
            close: { model.close() }
        )
    }()

    static let quickNote: DockWidget = {
        // A Vehla QuickNote library is copied across once, so existing notes carry over. The original is left untouched.
        let context = DockWidgetContext.make(widgetID: "quicknote")
        migrateVehlaLibrary(into: context.dataDirectory)
        let model = QuickNoteModel()
        model.configure(context)
        @MainActor func surface(_ surface: DockWidgetSurface) -> AnyView {
            AnyView(QuickNoteRootView(surface: surface, model: model))
        }
        @MainActor func live(_ surface: DockWidgetSurface) -> AnyView {
            AnyView(QuickNoteRootView(surface: surface, model: model)
                .onAppear { MainActor.assumeIsolated { model.theme = .current(); model.start() } }
                .onDisappear { MainActor.assumeIsolated { model.stop() } })
        }
        return DockWidget(
            id: "quicknote", title: "QuickNote", symbol: "note.text",
            tile: { live(.compact) },
            detail: { surface(.popup) },
            detailSize: CGSize(width: 760, height: 680),
            inline: { live(.inline) },
            close: { model.close() }
        )
    }()

    private static func migrateVehlaLibrary(into directory: URL) {
        let fm = FileManager.default
        let target = directory.appendingPathComponent("scratchpad.json")
        guard !fm.fileExists(atPath: target.path) else { return }
        let old = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vehla/Store/Data/com.wiseman.vehla.quicknote", isDirectory: true)
        guard fm.fileExists(atPath: old.appendingPathComponent("scratchpad.json").path) else { return }
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        for name in ["scratchpad.json", "scratchpad.previous.json"] {
            let from = old.appendingPathComponent(name)
            if fm.fileExists(atPath: from.path) { try? fm.copyItem(at: from, to: directory.appendingPathComponent(name)) }
        }
    }
}
