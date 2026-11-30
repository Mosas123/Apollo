import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension View {
    /// Presents a `UIDocumentPickerViewController` with `asCopy: true` so files
    /// from iCloud Drive and third-party providers are copied locally into the
    /// sandbox and never blocked by in-place access or restrictive UTIs.
    func documentImporter(
        isPresented: Binding<Bool>,
        allowedContentTypes: [UTType] = [.item],
        allowsMultipleSelection: Bool = false,
        onCompletion: @escaping ([URL]) -> Void
    ) -> some View {
        background(
            DocumentPickerPresenter(
                isPresented: isPresented,
                allowedContentTypes: allowedContentTypes,
                allowsMultipleSelection: allowsMultipleSelection,
                onCompletion: onCompletion
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        )
    }
}

private struct DocumentPickerPresenter: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let allowedContentTypes: [UTType]
    let allowsMultipleSelection: Bool
    let onCompletion: ([URL]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(isPresented: $isPresented, onCompletion: onCompletion)
    }

    func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        controller.view.backgroundColor = .clear
        controller.view.isUserInteractionEnabled = false
        return controller
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        context.coordinator.isPresented = $isPresented
        context.coordinator.onCompletion = onCompletion

        guard isPresented, !context.coordinator.isPresenting else { return }
        context.coordinator.isPresenting = true

        let contentTypes = allowedContentTypes.isEmpty ? [UTType.item] : allowedContentTypes
        let multiple = allowsMultipleSelection

        DispatchQueue.main.async {
            guard let presenter = Self.topPresenter(from: uiViewController) else {
                context.coordinator.isPresenting = false
                isPresented = false
                return
            }
            let picker = UIDocumentPickerViewController(
                forOpeningContentTypes: contentTypes,
                asCopy: true
            )
            picker.allowsMultipleSelection = multiple
            picker.delegate = context.coordinator
            picker.presentationController?.delegate = context.coordinator
            presenter.present(picker, animated: true)
        }
    }

    private static func topPresenter(from anchor: UIViewController) -> UIViewController? {
        let window = anchor.view.window
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first(where: \.isKeyWindow)
        guard var presenter = window?.rootViewController else { return nil }
        while let next = presenter.presentedViewController, !next.isBeingDismissed {
            presenter = next
        }
        return presenter
    }

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
        var isPresented: Binding<Bool>
        var onCompletion: ([URL]) -> Void
        var isPresenting = false

        init(isPresented: Binding<Bool>, onCompletion: @escaping ([URL]) -> Void) {
            self.isPresented = isPresented
            self.onCompletion = onCompletion
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            isPresenting = false
            isPresented.wrappedValue = false
            onCompletion(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            isPresenting = false
            isPresented.wrappedValue = false
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            isPresenting = false
            isPresented.wrappedValue = false
        }
    }
}
