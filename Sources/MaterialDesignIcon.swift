import CoreText
import SwiftUI

struct MaterialDesignIcons {
    static let shared = MaterialDesignIcons()

    let fontName: String?
    let names: [String]
    private let codepoints: [String: UInt32]

    init(bundle: Bundle = .main) {
        let directory = "MaterialDesignIcons"
        let map = bundle.url(forResource: "codepoints", withExtension: "json", subdirectory: directory)
        let data = map.flatMap { try? Data(contentsOf: $0) }
        codepoints = data.flatMap { try? JSONDecoder().decode([String: UInt32].self, from: $0) } ?? [:]
        names = codepoints.keys.sorted()
        if let url = bundle.url(forResource: "materialdesignicons-webfont", withExtension: "ttf",
                                subdirectory: directory),
           let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
           let descriptor = descriptors.first {
            // Registration lasts only for this process. Core Text can also use an already registered font.
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            fontName = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String
        } else {
            fontName = nil
        }
    }

    func glyph(for name: String) -> String? {
        let normalized = Self.normalizedName(name)
        return codepoints[normalized].flatMap(Unicode.Scalar.init).map(String.init)
    }

    func matches(_ query: String) -> [String] {
        let words = Self.normalizedName(query).split { $0.isWhitespace || $0 == "-" }
        guard !words.isEmpty else { return names }
        return names.filter { name in words.allSatisfy { name.contains($0) } }
    }

    private static func normalizedName(_ name: String) -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return name.hasPrefix("mdi-") || name.hasPrefix("mdi:") ? String(name.dropFirst(4)) : name
    }
}

struct MaterialDesignIcon: View {
    let name: String
    let fallback: String
    var size: CGFloat = 22

    var body: some View {
        let catalog = MaterialDesignIcons.shared
        Group {
            if let fontName = catalog.fontName, let glyph = catalog.glyph(for: name) {
                Text(glyph).font(.custom(fontName, fixedSize: size))
            } else {
                Image(systemName: fallback).font(.system(size: size))
            }
        }
        .accessibilityHidden(true)
    }
}

struct MaterialDesignIconPicker: View {
    @Binding var selection: String
    @State private var showingPicker = false
    @State private var query = ""

    private let catalog = MaterialDesignIcons.shared

    var body: some View {
        HStack {
            Text("Icon")
            Spacer()
            Button {
                query = ""
                showingPicker = true
            } label: {
                HStack(spacing: 6) {
                    MaterialDesignIcon(name: selection,
                                       fallback: selection.isEmpty ? "rectangle.roundedtop" : "questionmark.square",
                                       size: 16)
                    Text(selection.isEmpty ? "Choose Icon…" : "Change Icon…")
                }
            }
            .accessibilityLabel("Choose Material Design icon")
            .accessibilityValue(selection.isEmpty ? "Default" : selection)
            .help(selection.isEmpty ? "Choose a Material Design icon" : selection)
            .sheet(isPresented: $showingPicker) {
                picker
            }
        }
    }

    private var picker: some View {
        let matches = catalog.matches(query)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Search icons", text: $query)
                Button("Cancel") { showingPicker = false }
                    .keyboardShortcut(.cancelAction)
                Button("Use Default") { choose("") }
                    .disabled(selection.isEmpty)
            }
            if catalog.fontName == nil || catalog.names.isEmpty {
                Text("The icon library could not be loaded.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if matches.isEmpty {
                Text("No matching icons.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 8), spacing: 5) {
                        ForEach(matches, id: \.self) { name in
                            Button {
                                choose(name)
                            } label: {
                                MaterialDesignIcon(name: name, fallback: "questionmark.square")
                                    .frame(maxWidth: .infinity, minHeight: 36)
                                    .background(
                                        name == selection ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.08),
                                        in: RoundedRectangle(cornerRadius: 5)
                                    )
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(name)
                            .accessibilityLabel(name.replacingOccurrences(of: "-", with: " "))
                            .accessibilityAddTraits(name == selection ? .isSelected : [])
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 420, height: 340)
    }

    private func choose(_ name: String) {
        selection = name
        showingPicker = false
    }
}
