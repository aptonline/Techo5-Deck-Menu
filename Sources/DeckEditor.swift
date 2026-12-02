import AppKit
import Carbon
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class DeckEditorWindow {
    static let shared = DeckEditorWindow()
    private var window: NSWindow?

    private init() {}

    func present() {
        if window == nil {
            let editor = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 900, height: 560),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered, defer: false
            )
            editor.title = "Deck Editor"
            editor.isReleasedWhenClosed = false
            editor.tabbingMode = .disallowed
            editor.contentViewController = NSHostingController(rootView: DeckEditor())
            editor.contentMinSize = NSSize(width: 680, height: 420)
            editor.setContentSize(NSSize(width: 900, height: 560))
            editor.center()
            window = editor
        }

        NSApplication.shared.activate(ignoringOtherApps: true)
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
    }

    func fitGridHeight(_ requiredHeight: CGFloat, visibleHeight: CGFloat) {
        guard let window, let content = window.contentView, requiredHeight > 0, visibleHeight > 0 else { return }

        let frame = window.frame
        let titleBarHeight = frame.height - content.bounds.height
        let minimum = window.contentMinSize.height + titleBarHeight
        let visibleFrame = window.screen?.visibleFrame
        let proposedHeight = frame.height + ceil(requiredHeight - visibleHeight)
        let height = max(minimum, min(proposedHeight, visibleFrame?.height ?? proposedHeight))
        guard abs(frame.height - height) >= 1 else { return }

        var updated = frame
        updated.size.height = height
        updated.origin.y = frame.maxY - height
        if let visibleFrame {
            updated.origin.y = max(visibleFrame.minY, min(updated.origin.y, visibleFrame.maxY - height))
        }
        window.setFrame(updated, display: true)
    }

    func presentFilePanel(_ panel: NSSavePanel, onSelection: @escaping (URL) -> Void) {
        guard let window else { return }
        panel.beginSheetModal(for: window) { response in
            if response == .OK, let url = panel.url { onSelection(url) }
        }
    }
}

private struct DeckButtonDrag: Codable, Transferable {
    let pageID: UUID
    let slot: Int

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .init(exportedAs: "local.techo5.deck.button-drag"))
    }
}

private struct DeckEditor: View {
    private struct GridShape: Equatable {
        let columns: Int
        let rows: Int
    }

    private struct GridMeasurement: Equatable {
        let shape: GridShape?
        let tileWidth: CGFloat
    }

    @AppStorage("deckEditorAddress") private var lastAddress = ""
    @State private var address = ""
    @State private var key = ""
    @State private var savedConnection: SavedDeckConnection?
    @State private var checkedForSavedConnection = false
    @State private var remote: DeckRemote?
    @State private var deck: RemoteDeck?
    @State private var page = 0
    @State private var slot = 0
    @State private var draft: [DeckButton] = []
    @State private var pageID = UUID()
    @State private var dropTarget: Int?
    @State private var keyboard = DeckGridKeyboard()
    @FocusState private var gridFocused: Bool
    @State private var fittedGrid: GridShape?
    @State private var busy: String?
    @State private var error: String?
    @State private var confirmingDelete = false
    @State private var showingPairComputer = false

    private var isNewPage: Bool { deck.map { !draft.isEmpty && page == $0.pages.count } ?? false }
    private var hasChanges: Bool {
        guard let deck else { return false }
        return isNewPage || (deck.pages.indices.contains(page) && draft != deck.pages[page])
    }

    private var enteredAddress: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var savedKeyForAddress: String? {
        guard let savedConnection, savedConnection.address == enteredAddress else { return nil }
        return savedConnection.key
    }

    private var connectionKey: String? {
        let entered = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return entered.isEmpty ? savedKeyForAddress : entered
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let deck, let remote {
                header(deck, remote: remote)
                Divider()
                HSplitView {
                    grid(deck)
                        .frame(minWidth: 410, idealWidth: 570, maxWidth: .infinity, maxHeight: .infinity)
                    ScrollView {
                        inspector(deck, remote: remote)
                    }
                    .frame(minWidth: 250, idealWidth: 290, maxWidth: 360)
                }
                Divider()
                pageControls(deck, remote: remote)
            } else {
                connectionForm
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let error {
                Divider()
                Label(error, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .padding(14)
            }
        }
        .frame(minWidth: 680, minHeight: 420)
        .disabled(busy != nil)
        .onAppear(perform: restoreConnection)
        .alert("Delete Page \(page + 1)?", isPresented: $confirmingDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Delete Page", role: .destructive) {
                guard let deck, let remote else { return }
                let index = page
                perform("Deleting page…") {
                    let updated = try await remote.delete(at: index, from: deck)
                    show(updated, at: index)
                }
            }
        } message: {
            Text("This removes the page from the Echo Show and shifts the pages that follow it.")
        }
    }

    private var connectionForm: some View {
        VStack(alignment: .leading, spacing: 18) {
            Image(systemName: "square.grid.3x3")
                .font(.system(size: 32))
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            Text("Connect to your Echo Show").font(.title2.weight(.semibold))
            Text("On the Echo Show setup page, go to Privacy → Remote API to make a key. Turn on Remote API on the Show or in Home Assistant.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 10) {
                TextField("Echo Show address", text: $address, prompt: Text("192.168.1.20 or echo-show.local"))
                SecureField("Remote API key", text: $key,
                            prompt: Text(savedKeyForAddress == nil ? "Remote API key" : "Saved on this Mac"))
            }
            HStack {
                if savedConnection != nil {
                    Button("Forget Saved Connection", action: forgetConnection)
                } else if !lastAddress.isEmpty {
                    Button("Import from Keychain…", action: importConnection)
                }
                Spacer()
                activity
                Button("Connect", action: connect)
                    .keyboardShortcut(.defaultAction)
                    .disabled(enteredAddress.isEmpty || connectionKey == nil)
            }
        }
        .frame(maxWidth: 445)
        .padding(32)
    }

    private func header(_ deck: RemoteDeck, remote: DeckRemote) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "square.grid.3x3.fill")
                .font(.title2)
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(remote.origin.host ?? "Echo Show").font(.headline)
                Text("\(deck.cols) × \(deck.rows) grid · \(deck.pages.count) of \(deck.maxPages) pages")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Pair a Computer…") { showingPairComputer = true }
                .sheet(isPresented: $showingPairComputer) {
                    PairComputerDialog(address: remote.origin.absoluteString)
                }
            Button {
                let index = page
                let selectedSlot = slot
                perform("Reloading Deck…") { show(try await remote.load(), at: index, slot: selectedSlot) }
            } label: { Label("Reload", systemImage: "arrow.clockwise") }
                .disabled(hasChanges)
            Button("Disconnect") {
                deckReset()
            }
            .disabled(hasChanges)
        }
        .padding(16)
    }

    private func grid(_ deck: RemoteDeck) -> some View {
        VStack(spacing: 0) {
            GeometryReader { viewport in
                let spacing: CGFloat = 8
                let inset: CGFloat = 16
                let width = max(0, floor((viewport.size.width - 2 * inset -
                                         CGFloat(deck.cols - 1) * spacing) / CGFloat(deck.cols)))
                let shape = draft.isEmpty ? nil : GridShape(columns: deck.cols, rows: deck.rows)
                let measurement = GridMeasurement(shape: shape, tileWidth: width)
                ScrollViewReader { proxy in
                    ScrollView {
                        if draft.isEmpty {
                            Text("Add a page to start editing this Deck.")
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, minHeight: 150)
                                .padding(inset)
                        } else {
                            LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: spacing),
                                                     count: deck.cols), spacing: spacing) {
                                ForEach(draft.indices, id: \.self) { index in
                                    gridSlot(index, in: deck, width: width)
                                        .id(index)
                                }
                            }
                            .padding(inset)
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .onChange(of: slot) { index in
                        if gridFocused { proxy.scrollTo(index) }
                    }
                }
                .task(id: measurement) {
                    guard let shape else {
                        fittedGrid = nil
                        return
                    }
                    guard fittedGrid != shape, width > 0, viewport.size.height > 0 else { return }
                    // Let the split view settle before measuring the tile width on first layout.
                    do { try await Task.sleep(for: .milliseconds(120)) }
                    catch { return }
                    fittedGrid = shape
                    let height = 2 * inset + CGFloat(shape.rows) * tileHeight(for: width) +
                        CGFloat(shape.rows - 1) * spacing
                    DeckEditorWindow.shared.fitGridHeight(height, visibleHeight: viewport.size.height)
                }
            }
            if let source = keyboard.source {
                let canDrop = draft.indices.contains(slot) && deck.canEdit(draft[slot])
                Text(canDrop ? "Holding button \(source + 1). Space to drop, Esc to cancel." :
                        "Slot locked. Use the arrow keys to choose another slot.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
            }
        }
        .background(.quaternary.opacity(0.2))
        .focusable(!draft.isEmpty)
        .focused($gridFocused)
        .modifier(DeckGridFocusEffect())
        .accessibilityHint("Use the arrow keys to navigate, Space to pick up or drop, and Escape to cancel.")
        .background(DeckGridKeyMonitor { command, repeating in
            guard gridFocused, busy == nil, !confirmingDelete else { return false }
            if case .toggle = command, repeating { return true }
            return keyboard.handle(command, slot: &slot, buttons: &draft, deck: deck)
        })
        .onAppear { gridFocused = !draft.isEmpty }
        .onChange(of: gridFocused) { focused in
            if !focused { keyboard.cancel() }
        }
    }

    private func tileHeight(for width: CGFloat) -> CGFloat { max(0, width - 10) }

    @ViewBuilder
    private func gridSlot(_ index: Int, in deck: RemoteDeck, width: CGFloat) -> some View {
        let button = draft[index]
        let locked = !deck.canEdit(button)
        let title = title(for: button, in: deck)
        let held = keyboard.source == index
        let highlighted = (index == slot && gridFocused) || index == dropTarget
        let tile = Button {
            keyboard.cancel()
            slot = index
            gridFocused = true
        } label: {
            VStack(spacing: 6) {
                MaterialDesignIcon(name: button["icon"],
                                   fallback: button.action.isEmpty ? "plus" :
                                       button["icon"].isEmpty ? "rectangle.roundedtop" : "questionmark.square")
                    .overlay(alignment: .topTrailing) {
                        if locked {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 9))
                                .offset(x: 7, y: -3)
                                .accessibilityHidden(true)
                        }
                    }
                Text(title)
                    .font(.caption)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 4)
            .frame(width: width, height: tileHeight(for: width))
            .background(
                index == dropTarget ? Color.accentColor.opacity(0.24) : swatch(button["color"]).opacity(0.13),
                in: RoundedRectangle(cornerRadius: 8)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .inset(by: 1)
                    .strokeBorder(held || highlighted || index == slot ? Color.accentColor : .secondary.opacity(0.26),
                                  style: StrokeStyle(lineWidth: held || highlighted ? 2 : 1,
                                                     dash: held ? [4, 3] : []))
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Button \(index + 1), \(title)\(locked ? ", locked" : "")")
        .accessibilityAddTraits(index == slot ? .isSelected : [])
        .accessibilityValue(held ? "Picked up" : "")

        if locked {
            tile
        } else {
            draggableTile(tile, from: index, isEmpty: button.action.isEmpty)
                .dropDestination(for: DeckButtonDrag.self) { items, _ in
                    guard busy == nil, items.count == 1, let drag = items.first, drag.pageID == pageID,
                          deck.reorder(&draft, from: drag.slot, to: index) else { return false }
                    keyboard.cancel()
                    slot = index
                    dropTarget = nil
                    error = nil
                    return true
                } isTargeted: { targeted in
                    if targeted {
                        dropTarget = index
                    } else if dropTarget == index {
                        dropTarget = nil
                    }
                }
        }
    }

    @ViewBuilder
    private func draggableTile(_ tile: some View, from index: Int, isEmpty: Bool) -> some View {
        if isEmpty {
            tile
        } else {
            tile.draggable(DeckButtonDrag(pageID: pageID, slot: index)).help("Drag to move or swap this button")
        }
    }

    @ViewBuilder
    private func inspector(_ deck: RemoteDeck, remote: DeckRemote) -> some View {
        if draft.indices.contains(slot) {
            let button = draft[slot]
            VStack(alignment: .leading, spacing: 14) {
                Text("Button \(slot + 1)").font(.headline)
                if deck.canEdit(button) {
                    Picker("Action", selection: actionSelection(at: slot)) {
                        Text("Empty").tag("")
                        ForEach(deck.actions.filter { !$0.id.isEmpty && $0.isEditable }) { action in
                            Text(action.id == "pc_open" ? "Open App" : action.label).tag(action.id)
                        }
                    }
                    if !button.action.isEmpty {
                        actionFields(button, deck: deck)
                        Divider()
                        TextField("Label", text: field("label"))
                        MaterialDesignIconPicker(selection: field("icon"))
                        colorPicker(deck, selected: button["color"])
                    }
                } else {
                    Label(title(for: button, in: deck), systemImage: "lock.fill")
                    Text("Edit this button on the Echo Show setup page.")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .onSubmit { savePage(deck, remote: remote) }
            .id(slot)
        }
    }

    private func colorPicker(_ deck: RemoteDeck, selected: String) -> some View {
        HStack {
            Text("Color")
            Spacer()
            DeckColorMenu(
                selection: field("color"),
                options: ([""] + options(deck.colors, current: selected)).map { name in
                    DeckColorMenu.Option(name: name, swatch: name.isEmpty ? nil : NSColor(swatch(name)))
                }
            )
            .fixedSize()
        }
    }

    @ViewBuilder
    private func actionFields(_ button: DeckButton, deck: RemoteDeck) -> some View {
        if button.action == "pc_open" {
            let computer = computerSelection(at: slot)
            let names = options(deck.computers.map(\.name), current: "")
            LabeledContent("Run on") {
                Menu {
                    ForEach(names, id: \.self) { name in
                        Button {
                            computer.wrappedValue = name
                        } label: {
                            let connected = deck.computers.first { $0.name == name }?.connected == true
                            let title = connected ? name : "\(name) (offline)"
                            if name == button["computer"] {
                                Label(title, systemImage: "checkmark")
                            } else {
                                Text(title)
                            }
                        }
                    }
                } label: {
                    Text(names.isEmpty ? "No paired computers" :
                         button["computer"].isEmpty ? "Select…" : button["computer"])
                        .lineLimit(1)
                }
                .disabled(names.isEmpty)
                .accessibilityLabel("Run on")
                .accessibilityValue(button["computer"].isEmpty ? "No computer selected" : button["computer"])
            }
            let apps = deck.apps(on: button["computer"])
            let scheme = URLComponents(string: button["value"])?.scheme?.lowercased()
            let isWebsite = scheme == "https" || scheme == "http"
            Picker("App", selection: field("value")) {
                Text("Choose an app").tag("")
                ForEach(options(apps, current: button["value"]), id: \.self) { app in
                    let title = isWebsite && app == button["value"] ? "Website (setup page)" :
                        apps.contains(app) ? app : "\(app) (unavailable)"
                    Text(title).tag(app).disabled(!apps.contains(app))
                }
            }
            .disabled(apps.isEmpty)
            Text("Configure website buttons on the Echo Show setup page.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !button["computer"].isEmpty && apps.isEmpty {
                Text("No apps reported. Check the paired computer and reload the Deck.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else {
            ForEach(RemoteDeck.Action.requiredFields(for: button.action), id: \.self) { name in
                TextField(name.capitalized, text: field(name))
            }
        }
    }

    private func pageControls(_ deck: RemoteDeck, remote: DeckRemote) -> some View {
        HStack {
            if !deck.pages.isEmpty || isNewPage {
                Picker("Page", selection: Binding(get: { page }, set: { show(deck, at: $0) })) {
                    ForEach(deck.pages.indices, id: \.self) { index in
                        Text("Page \(index + 1)").tag(index)
                    }
                    if isNewPage { Text("New Page \(page + 1)").tag(page) }
                }
                .fixedSize()
                .disabled(hasChanges)
            }
            Button {
                page = deck.pages.count
                slot = 0
                pageID = UUID()
                dropTarget = nil
                keyboard.cancel()
                draft = deck.emptyPage
                error = nil
                gridFocused = true
            } label: { Label("Add Page", systemImage: "plus") }
                .disabled(hasChanges || deck.pages.count >= deck.maxPages)
            if deck.pages.indices.contains(page) {
                Button(role: .destructive) { confirmingDelete = true } label: {
                    Label("Delete Page", systemImage: "trash").labelStyle(.iconOnly)
                }
                .help("Delete Page")
                .disabled(hasChanges || deck.hasLockedButtons(on: page))
            }
            Button("Import…") { importPage(deck) }
                .help("Import JSON into the current page draft.")
            Button("Export…") { exportPage(deck, device: remote.origin.host ?? "echo-show") }
                .help("Export the current page draft as JSON.")
                .disabled(draft.isEmpty)
            Spacer(minLength: 10)
            activity
            if hasChanges {
                Button("Revert") { show(deck, at: page, slot: slot) }
            }
            Button("Save Page") { savePage(deck, remote: remote) }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!hasChanges)
        }
        .padding(16)
    }

    private func importPage(_ deck: RemoteDeck) {
        let panel = NSOpenPanel()
        panel.title = "Import Deck Page"
        panel.prompt = "Import"
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.message = "Import replaces editable buttons in the draft. Locked buttons stay in place."
        DeckEditorWindow.shared.presentFilePanel(panel) { url in
            do {
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let sizeLimit = 1_048_576
                let data = try file.read(upToCount: sizeLimit + 1) ?? Data()
                guard data.count <= sizeLimit else { throw DeckPageArchive.ArchiveError.tooLarge }
                draft = try DeckPageArchive.importButtons(from: data, into: draft.isEmpty ? deck.emptyPage : draft,
                                                         deck: deck)
                pageID = UUID()
                keyboard.cancel()
                dropTarget = nil
                error = nil
            } catch {
                self.error = "Could not import the page. \(error.localizedDescription)"
            }
        }
    }

    private func exportPage(_ deck: RemoteDeck, device: String) {
        let buttons = draft
        let panel = NSSavePanel()
        panel.title = "Export Deck Page"
        panel.prompt = "Export"
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = DeckPageArchive.filename(device: device, pageNumber: page + 1)
        DeckEditorWindow.shared.presentFilePanel(panel) { url in
            do {
                try DeckPageArchive.exportButtons(buttons, deck: deck).write(to: url, options: .atomic)
                error = nil
            } catch {
                self.error = "Could not export the page. \(error.localizedDescription)"
            }
        }
    }

    private func savePage(_ deck: RemoteDeck, remote: DeckRemote) {
        guard hasChanges, busy == nil else { return }
        let index = page
        let buttons = draft
        let selectedSlot = slot
        perform("Saving page…") {
            try deck.validate(buttons, replacing: index)
            show(try await remote.save(buttons, at: index, from: deck), at: index, slot: selectedSlot)
        }
    }

    @ViewBuilder
    private var activity: some View {
        if let busy {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(busy).foregroundStyle(.secondary)
            }
        }
    }

    private func actionSelection(at index: Int) -> Binding<String> {
        Binding(get: { draft.indices.contains(index) ? draft[index].action : "" }, set: { action in
            guard draft.indices.contains(index), draft[index].action != action else { return }
            draft[index].changeAction(to: action)
        })
    }

    private func computerSelection(at index: Int) -> Binding<String> {
        let currentPage = pageID
        return Binding(get: {
            guard pageID == currentPage, draft.indices.contains(index), draft[index].action == "pc_open" else { return "" }
            return draft[index]["computer"]
        }, set: { name in
            guard pageID == currentPage, draft.indices.contains(index), draft[index].action == "pc_open",
                  draft[index]["computer"] != name else { return }
            draft[index]["computer"] = name
            draft[index]["value"] = ""
        })
    }

    private func field(_ name: String) -> Binding<String> {
        let index = slot
        return Binding(get: { draft.indices.contains(index) ? draft[index][name] : "" }, set: { value in
            guard draft.indices.contains(index), draft[index][name] != value else { return }
            draft[index][name] = value
        })
    }

    private func options(_ values: [String], current: String) -> [String] {
        var seen: Set<String> = [""]
        return (values + [current]).filter { seen.insert($0).inserted }
    }

    private func title(for button: DeckButton, in deck: RemoteDeck) -> String {
        if !button["label"].isEmpty { return button["label"] }
        if button.action == "pc_open" {
            return button["value"].isEmpty ? "Open App" : button["value"]
        }
        return deck.actions.first { $0.id == button.action }?.label ??
            (button.action.isEmpty ? "Empty" : button.action)
    }

    private func swatch(_ color: String) -> Color {
        switch color {
        case "blue": return .blue
        case "green": return .green
        case "red": return .red
        case "orange": return .orange
        case "purple": return .purple
        case "gray": return .gray
        default: return .secondary
        }
    }

    private func restoreConnection() {
        guard !checkedForSavedConnection else { return }
        checkedForSavedConnection = true
        address = lastAddress
        do {
            if let saved = try SavedDeckConnection.load() {
                savedConnection = saved
                address = saved.address
                connect()
            }
        } catch {
            self.error = "Could not read the saved connection. \(error.localizedDescription)"
        }
    }

    private func importConnection() {
        do {
            guard let saved = try SavedDeckConnection.loadFromLegacyKeychain() else {
                error = "There is no Deck Editor connection in Keychain."
                return
            }
            try saved.save()
            savedConnection = saved
            address = saved.address
            lastAddress = saved.address
            key = ""
            connect()
        } catch {
            self.error = "Could not import the saved connection. \(error.localizedDescription)"
        }
    }

    private func connect() {
        guard let apiKey = connectionKey, !enteredAddress.isEmpty else { return }
        let deviceAddress = enteredAddress
        perform("Connecting…") {
            let client = try DeckRemote(address: deviceAddress, key: apiKey)
            let loaded = try await client.load()
            let connection = SavedDeckConnection(address: client.origin.absoluteString, key: apiKey)
            remote = client
            address = connection.address
            lastAddress = connection.address
            key = ""
            show(loaded, at: 0)
            if savedConnection != connection {
                do {
                    try connection.save()
                    savedConnection = connection
                } catch {
                    self.error = "Connected. The connection could not be saved on this Mac. \(error.localizedDescription)"
                }
            }
        }
    }

    private func forgetConnection() {
        do {
            try SavedDeckConnection.forget()
            savedConnection = nil
            lastAddress = ""
            address = ""
            key = ""
            error = nil
        } catch {
            self.error = "Could not remove the saved connection. \(error.localizedDescription)"
        }
    }

    private func deckReset() {
        fittedGrid = nil
        remote = nil
        deck = nil
        pageID = UUID()
        keyboard.cancel()
        dropTarget = nil
        draft = []
        error = nil
    }

    private func show(_ loaded: RemoteDeck, at index: Int, slot selectedSlot: Int = 0) {
        pageID = UUID()
        keyboard.cancel()
        dropTarget = nil
        page = max(0, min(index, loaded.pages.count - 1))
        draft = loaded.pages.isEmpty ? [] : loaded.pages[page]
        slot = min(selectedSlot, max(0, draft.count - 1))
        deck = loaded
        error = nil
    }

    private func perform(_ activity: String, operation: @escaping @MainActor () async throws -> Void) {
        guard busy == nil else { return }
        busy = activity
        error = nil
        Task { @MainActor in
            defer { busy = nil }
            do { try await operation() }
            catch { self.error = error.localizedDescription }
        }
    }
}


private struct PairComputerDialog: View {
    @Environment(\.dismiss) private var dismiss
    @State private var address: String
    @State private var error: String?

    init(address: String) {
        _address = State(initialValue: address)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Pair a Computer").font(.title2.weight(.semibold))
            Text("On the Echo Show itself, open **Settings → Privacy → Setup page** and turn it on. Enter that Echo Show’s IP address below.")
                .fixedSize(horizontal: false, vertical: true)
            TextField("Echo Show IP address", text: $address, prompt: Text("192.168.1.20"))
            Text("In the browser, ask to be let in and approve on the Echo Show if prompted. Then go to **Screen → Deck → Computers** to pair. Click **Reload** in Deck Editor when you’re done.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let error {
                Text(error).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Open Setup Page", action: openSetup)
                    .keyboardShortcut(.defaultAction)
                    .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 465)
    }

    private func openSetup() {
        do {
            let url = try DeckRemote.setupURL(for: address)
            guard NSWorkspace.shared.open(url) else {
                error = "Could not open the Echo Show setup page."
                return
            }
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// The local monitor supplies Space handling on macOS 13 as well as newer releases.
private struct DeckGridKeyMonitor: NSViewRepresentable {
    let handle: (DeckGridKeyboard.Command, Bool) -> Bool

    func makeNSView(context: Context) -> MonitorView { MonitorView() }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.handle = handle
    }

    final class MonitorView: NSView {
        var handle: ((DeckGridKeyboard.Command, Bool) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      !(window.firstResponder is NSTextView),
                      event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
                else { return event }
                let command: DeckGridKeyboard.Command
                switch Int(event.keyCode) {
                case kVK_LeftArrow: command = .move(column: -1, row: 0)
                case kVK_RightArrow: command = .move(column: 1, row: 0)
                case kVK_UpArrow: command = .move(column: 0, row: -1)
                case kVK_DownArrow: command = .move(column: 0, row: 1)
                case kVK_Space: command = .toggle
                case kVK_Escape: command = .cancel
                default: return event
                }
                return self.handle?(command, event.isARepeat) == true ? nil : event
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}

private struct DeckGridFocusEffect: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 14, *) {
            content.focusEffectDisabled()
        } else {
            content
        }
    }
}

/// Use original-color menu item images so macOS preserves each swatch's fill.
private struct DeckColorMenu: NSViewRepresentable {
    struct Option: Equatable {
        let name: String
        let swatch: NSColor?
    }

    @Binding var selection: String
    let options: [Option]

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let menu = NSPopUpButton(frame: .zero, pullsDown: false)
        menu.target = context.coordinator
        menu.action = #selector(Coordinator.selectColor(_:))
        menu.setAccessibilityLabel("Color")
        return menu
    }

    func updateNSView(_ menu: NSPopUpButton, context: Context) {
        let coordinator = context.coordinator
        coordinator.selection = $selection
        if coordinator.options != options {
            coordinator.options = options
            menu.removeAllItems()
            for option in options {
                menu.addItem(withTitle: option.name.isEmpty ? "Default" : option.name.capitalized)
                menu.lastItem?.representedObject = option.name
                menu.lastItem?.image = swatchImage(option.swatch)
            }
            menu.invalidateIntrinsicContentSize()
        }
        if let index = options.firstIndex(where: { $0.name == selection }),
           menu.indexOfSelectedItem != index {
            menu.selectItem(at: index)
        }
    }

    private func swatchImage(_ color: NSColor?) -> NSImage {
        let image = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
            let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 1.5, dy: 1.5))
            if let color {
                color.setFill()
                circle.fill()
            }
            NSColor.separatorColor.setStroke()
            circle.lineWidth = 1
            circle.stroke()
            return true
        }
        image.isTemplate = false
        return image
    }

    final class Coordinator: NSObject {
        var selection: Binding<String>
        var options: [Option] = []

        init(selection: Binding<String>) { self.selection = selection }

        @objc func selectColor(_ sender: NSPopUpButton) {
            guard let color = sender.selectedItem?.representedObject as? String else { return }
            selection.wrappedValue = color
        }
    }
}
