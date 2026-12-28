import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension UTType {
    /// Explicit `.data`-conforming types matching Feather so document pickers don't rely on `.item`.
    static let kyosignP12 = UTType(filenameExtension: "p12", conformingTo: .data) ?? .data
    static let kyosignMobileProvision = UTType(filenameExtension: "mobileprovision", conformingTo: .data) ?? .data
    static let kyosignP8 = UTType(filenameExtension: "p8", conformingTo: .data) ?? .data
}

/// Reliable UIKit document picker wrapper with explicit dismiss callbacks.
struct DocumentPicker: UIViewControllerRepresentable {
    let types: [UTType]
    let onPick: (Result<URL, Error>) -> Void
    var onCancel: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick, onCancel: onCancel) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (Result<URL, Error>) -> Void
        let onCancel: () -> Void

        init(onPick: @escaping (Result<URL, Error>) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else {
                onCancel()
                return
            }
            onPick(.success(url))
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentAt url: URL) {
            onPick(.success(url))
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}
