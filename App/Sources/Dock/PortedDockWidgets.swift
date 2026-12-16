import SwiftUI

/// Widgets ported from Vehla Dock extensions (https://github.com/ibuhs/vehla-extensions, by Shubham Kaila, MIT). Their models and views are the original code (see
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
            fittedSize: {
                let volumes = model.volumes
                let height = 150 + CGFloat(model.displayedContainers.count) * 105 + CGFloat(volumes.count) * 152 + 80
                return CGSize(width: 560, height: min(max(height, 320), 660))
            },
            inline: { live(.inline) },
            inlineWidth: 200,
            close: { model.hide() }
        )
    }()

    static let audioMatrix: DockWidget = {
        let model = AudioMatrixModel.shared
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
            fittedSize: {
                let height = 400 + CGFloat(model.applications.count) * 135
                return CGSize(width: 520, height: min(max(height, 400), 620))
            },
            inline: { live(.inline) },
            inlineWidth: 240,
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
            fittedSize: {
                let height = 390 + CGFloat(max(model.devices.count, 1)) * 56 + (model.bridgeEnabled ? 160 + CGFloat(model.layers.count) * 200 : 60)
                return CGSize(width: 520, height: min(max(height, 380), 620))
            },
            inline: { live(.inline) },
            inlineWidth: 165,
            close: { model.close() }
        )
    }()

    /// The QuickNote model once its widget has been built; the dock reads it to see whether the stopwatch is running.
    private(set) static var quickNoteModel: QuickNoteModel?
    static var stopwatchRunning: Bool { quickNoteModel?.stopwatchStart != nil }

    static let quickNote: DockWidget = {
        // A Vehla QuickNote library is copied across once, so existing notes carry over. The original is left untouched.
        let context = DockWidgetContext.make(widgetID: "quicknote")
        migrateVehlaLibrary(into: context.dataDirectory)
        let model = QuickNoteModel()
        quickNoteModel = model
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
            inlineWidth: 230,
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
