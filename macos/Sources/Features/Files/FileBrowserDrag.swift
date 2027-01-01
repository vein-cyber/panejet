import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum TerminalFileDropFailure: Equatable {
    case cancelled, timedOut, tooMuchInput, sourceChanged, focusChanged
}

@MainActor
struct TerminalExternalInputRequest {
    let permit: UUID
    let currentPermit: () -> UUID?

    var isCurrent: Bool { currentPermit() == permit }

    func enqueue(_ deliver: @escaping () -> Void) {
        DispatchQueue.main.async {
            guard isCurrent else { return }
            deliver()
        }
    }
}

/// A permission prompt must not retarget or renew the input permission of
/// an automation request issued against an earlier terminal state.
@MainActor
struct TerminalAutomationTarget<T: AnyObject> {
    private weak var target: T?
    private let permit: UUID?

    init(_ target: T?, permit: UUID?) {
        self.target = target
        self.permit = permit
    }

    func resolve(_ current: T?, permit currentPermit: UUID?) -> (target: T, allowsInput: Bool)? {
        guard let target, target === current else { return nil }
        return (target, permit != nil && permit == currentPermit)
    }
}

struct TerminalFileDropInput<Input> {
    enum SubmitKey: UInt16, CaseIterable { case returnKey = 36, keypadEnter = 76 }
    enum Output {
        case path(String)
        case input(Input)
    }

    private var pending: [Input]?
    private(set) var failure: TerminalFileDropFailure?
    private var generation = UUID()
    private var needsNewPress: Set<SubmitKey> = []

    var externalInputPermit: UUID? { pending == nil && failure == nil ? generation : nil }

    mutating func begin() {
        generation = UUID()
        pending = []
    }

    mutating func rejectsRepeatedSubmit(_ key: SubmitKey, isRepeat: Bool) -> Bool {
        if isRepeat { return needsNewPress.contains(key) }
        if failure == nil { needsNewPress.remove(key) }
        return false
    }

    mutating func hold(_ input: Input, escape: Bool = false) -> Bool {
        if failure != nil { return true }
        guard let count = pending?.count else { return false }
        if escape { fail(.cancelled) }
        else if count >= 256 { fail(.tooMuchInput) }
        else { pending?.append(input) }
        return true
    }

    mutating func finish(path: String?) -> [Output] {
        guard let pending else { return [] }
        guard let path else {
            fail(.sourceChanged)
            return []
        }
        self.pending = nil
        return [.path(path)] + pending.map(Output.input)
    }

    mutating func fail(_ failure: TerminalFileDropFailure) {
        generation = UUID()
        pending = nil
        self.failure = failure
        needsNewPress = Set(SubmitKey.allCases)
    }

    mutating func resume() { failure = nil }
}

/// Register a native ancestor of the list as the Finder drop destination.
struct FileBrowserDropArea<Content: View>: NSViewRepresentable {
    let model: FileBrowserModel
    let content: Content

    init(model: FileBrowserModel, @ViewBuilder content: () -> Content) {
        self.model = model
        self.content = content()
    }

    func makeNSView(context: Context) -> Host {
        Host(content: content)
    }

    func updateNSView(_ view: Host, context: Context) {
        view.model = model
        view.contentView.rootView = content
    }

    final class Host: NSView {
        let contentView: NSHostingView<Content>
        weak var model: FileBrowserModel?

        init(content: Content) {
            contentView = NSHostingView(rootView: content)
            super.init(frame: .zero)
            contentView.sizingOptions = []
            contentView.frame = bounds
            contentView.autoresizingMask = [.width, .height]
            addSubview(contentView)
            registerForDraggedTypes([.fileURL])
        }

        required init?(coder: NSCoder) { nil }

        override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
            draggingUpdated(sender)
        }

        override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
            guard !(sender.draggingSource is FileBrowserRowInteraction.Observer),
                  sender.draggingSourceOperationMask.contains(.copy), model?.captureTarget() != nil else { return [] }
            return .copy
        }

        override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            draggingUpdated(sender) == .copy
        }

        override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            guard let model, let target = model.captureTarget() else { return false }
            let items = sender.draggingPasteboard.pasteboardItems ?? []
            guard items.count == 1, let item = items.first else {
                model.error = FileBrowserError.singleFileRequired.localizedDescription
                return false
            }
            guard let value = item.string(forType: .fileURL), let url = URL(string: value), BrowserPath.isLocalURL(url) else {
                model.error = FileBrowserError.transferType.localizedDescription
                return false
            }
            model.importFile(url, into: target)
            return true
        }
    }
}

/// The list keeps SwiftUI's selection and menus. The native row supplies the
/// AppKit drag session because Finder consumes an NSPasteboard file promise.
struct FileBrowserRowInteraction: NSViewRepresentable {
    /// Publish the actual existing file in both current and older AppKit formats.
    final class LocalWriter: NSObject, NSPasteboardWriting {
        static let legacyFileNamesType = NSPasteboard.PasteboardType("NSFilenamesPboardType")
        private let url: URL

        init(url: URL) { self.url = url }

        func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
            [.fileURL, Self.legacyFileNamesType]
        }

        func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
            switch type {
            case .fileURL: url.absoluteString
            case Self.legacyFileNamesType: [url.path]
            default: nil
            }
        }
    }

    let click: (Int) -> Void
    let beginDrag: () -> FileBrowserDrag?

    struct FileBrowserDrag {
        let writer: any NSPasteboardWriting
        let icon: NSImage
        let snapshot: LocalDragSnapshot?
        let canDropInTerminal: (Ghostty.SurfaceView) -> Bool
        let terminalText: (Ghostty.SurfaceView) async -> String?
    }

    func makeNSView(context: Context) -> Observer { Observer() }

    func updateNSView(_ view: Observer, context: Context) {
        view.click = click
        view.beginDrag = beginDrag
        view.updateTableAppearance()
    }

    final class Observer: NSView, NSDraggingSource {
        var click: ((Int) -> Void)?
        var beginDrag: (() -> FileBrowserDrag?)?
        private var activeDrag: FileBrowserDrag?
        private var pressLocation: NSPoint?
        private var pendingTerminalDrop: ((Bool) -> Void)?
        private var appearanceUpdatePending = false

        func canDrop(in surface: Ghostty.SurfaceView) -> Bool {
            activeDrag?.canDropInTerminal(surface) == true
        }

        func acceptDrop(in surface: Ghostty.SurfaceView) -> Bool {
            guard pendingTerminalDrop == nil, let drag = activeDrag, drag.canDropInTerminal(surface),
                  let window = surface.window, window === self.window, window.isKeyWindow else { return false }
            guard let id = surface.reserveFileDrop(in: window, isCurrent: drag.canDropInTerminal) else { return false }
            pendingTerminalDrop = { [weak surface] accepted in
                guard accepted else {
                    surface?.cancelFileDrop(id)
                    return
                }
                surface?.verifyFileDrop(id, text: drag.terminalText)
            }
            return true
        }

        // Let the underlying list handle context menus, scrolling and accessibility.
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent, event.type == .leftMouseDown,
                  !event.modifierFlags.contains(.control) else { return nil }
            return super.hitTest(point)
        }

        override func mouseDown(with event: NSEvent) {
            pressLocation = event.locationInWindow
        }

        override func mouseUp(with event: NSEvent) {
            guard pressLocation != nil else { return }
            pressLocation = nil
            guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            if let table = enclosingTable { window?.makeFirstResponder(table) }
            click?(event.clickCount)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start = pressLocation else { return }
            let point = event.locationInWindow
            guard hypot(point.x - start.x, point.y - start.y) >= 5 else { return }
            pressLocation = nil
            guard let drag = beginDrag?() else { return }
            activeDrag = drag
            let item = NSDraggingItem(pasteboardWriter: drag.writer)
            let cursor = convert(point, from: nil)
            item.setDraggingFrame(
                NSRect(x: cursor.x - 16, y: cursor.y - 16, width: 32, height: 32), contents: drag.icon)
            let session = beginDraggingSession(with: [item], event: event, source: self)
            session.animatesToStartingPositionsOnCancelOrFail = false
        }

        private var enclosingTable: NSTableView? {
            var ancestor = superview
            while let view = ancestor {
                if let table = view as? NSTableView { return table }
                ancestor = view.superview
            }
            return nil
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            updateTableAppearance()
        }

        func updateTableAppearance() {
            guard !appearanceUpdatePending else { return }
            appearanceUpdatePending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                appearanceUpdatePending = false
                if let table = enclosingTable, table.selectionHighlightStyle != .none {
                    table.selectionHighlightStyle = .none
                }
            }
        }

        func draggingSession(
            _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
        ) -> NSDragOperation {
            .copy
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            let terminalDrop = pendingTerminalDrop
            activeDrag?.snapshot?.finish(retainForReceiver: operation == .copy && terminalDrop == nil)
            pendingTerminalDrop = nil
            activeDrag = nil
            terminalDrop?(operation == .copy)
        }
    }
}

@MainActor
final class FileBrowserPromise: NSObject, NSFilePromiseProviderDelegate {
    private weak var model: FileBrowserModel?
    private let item: FileBrowserModel.Item
    private var requested = false

    init(model: FileBrowserModel, item: FileBrowserModel.Item) {
        self.model = model
        self.item = item
    }

    func provider() -> NSFilePromiseProvider {
        let ext = (item.file.name as NSString).pathExtension
        let type = UTType(filenameExtension: ext, conformingTo: .data) ?? .data
        let provider = NSFilePromiseProvider(fileType: type.identifier, delegate: self)
        provider.userInfo = self // AppKit only weakly references the delegate.
        return provider
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType type: String) -> String {
        item.file.name
    }

    nonisolated func filePromiseProvider(
        _ provider: NSFilePromiseProvider, writePromiseTo destination: URL,
        completionHandler: @escaping @Sendable (Error?) -> Void
    ) {
        Task { @MainActor in
            guard !requested, let model else {
                completionHandler(FileBrowserError.changedLocation)
                return
            }
            requested = true
            model.exportFile(item, to: destination, completion: completionHandler)
        }
    }
}

/// Use a local event monitor so the terminal, path and filter fields retain
/// their own shortcuts. The list's NSTableView must be the first responder.
struct FileBrowserListKeys: NSViewRepresentable {
    let action: (NSEvent) -> Bool

    func makeNSView(context: Context) -> Monitor { Monitor() }
    func updateNSView(_ view: Monitor, context: Context) { view.action = action }

    final class Monitor: NSView {
        var action: ((NSEvent) -> Bool)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                self?.handles(event) == true ? nil : event
            }
        }

        func handles(_ event: NSEvent) -> Bool {
            guard event.type == .keyDown, event.window === window,
                  let table = window?.firstResponder as? NSTableView,
                  let scroll = table.enclosingScrollView else { return false }
            let rect = scroll.convert(scroll.bounds, to: self)
            guard bounds.contains(NSPoint(x: rect.midX, y: rect.midY)) else { return false }
            return action?(event) == true
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }

    static func dismantleNSView(_ view: Monitor, coordinator: Void) { view.stop() }
}
