import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension UTType {
    /// Explicit `.data`-conforming types matching Feather so document pickers don't rely on `.item`.
    static let kyosignP12 = UTType(filenameExtension: "p12", conformingTo: .data) ?? .data
    static let kyosignMobileProvision = UTType(filenameExtension: "mobileprovision", conformingTo: .data) ?? .data
    static let kyosignP8 = UTType(filenameExtension: "p8", conformingTo: .data) ?? .data
    static let kyosignIPA = UTType("com.apple.itunes.ipa")
        ?? UTType(filenameExtension: "ipa", conformingTo: .data)
        ?? .data

    static var kyosignIPATypes: [UTType] {
        var result: [UTType] = []
        for candidate in [
            UTType("com.apple.itunes.ipa"),
            UTType(filenameExtension: "ipa", conformingTo: .data),
        ] {
            if let candidate, !result.contains(candidate) {
                result.append(candidate)
            }
        }
        return result.isEmpty ? [.data] : result
    }
}

/// Reliable UIKit document picker wrapper with explicit dismiss callbacks.
struct DocumentPicker: UIViewControllerRepresentable {
    let types: [UTType]
    let allowsMultipleSelection: Bool
    let onPickURLs: ([URL]) -> Void
    var onCancel: () -> Void = {}

    init(
        types: [UTType],
        onPick: @escaping (Result<URL, Error>) -> Void,
        onCancel: @escaping () -> Void = {}
    ) {
        self.types = types
        self.allowsMultipleSelection = false
        self.onPickURLs = { urls in
            if let first = urls.first {
                onPick(.success(first))
            }
        }
        self.onCancel = onCancel
    }

    init(
        types: [UTType],
        allowsMultipleSelection: Bool,
        onPickURLs: @escaping ([URL]) -> Void,
        onCancel: @escaping () -> Void = {}
    ) {
        self.types = types
        self.allowsMultipleSelection = allowsMultipleSelection
        self.onPickURLs = onPickURLs
        self.onCancel = onCancel
    }

    func makeCoordinator() -> Coordinator { Coordinator(onPickURLs: onPickURLs, onCancel: onCancel) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = allowsMultipleSelection
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPickURLs: ([URL]) -> Void
        let onCancel: () -> Void

        init(onPickURLs: @escaping ([URL]) -> Void, onCancel: @escaping () -> Void) {
            self.onPickURLs = onPickURLs
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard !urls.isEmpty else {
                onCancel()
                return
            }
            onPickURLs(urls)
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentAt url: URL) {
            onPickURLs([url])
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}
