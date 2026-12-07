//
//  DocumentPickerPresenter.swift
//  Feather
//
//  Presents UIDocumentPickerViewController modally from the calling view's own
//  view controller, instead of embedding it as the content of a SwiftUI sheet.
//  The picker then belongs to the scene that asked for it, uses the system's
//  own presentation style on every display size, and cancellation is reported
//  however the picker is dismissed.
//
//  Approach adapted from Feather Duo (Haitham Ismael, GPL-3.0), which replaced
//  the sheet-embedded picker for iPhone Duo; this version is scene-local and
//  does not look up a global top view controller.
//

import SwiftUI
import UniformTypeIdentifiers

extension View {
	/// Presents a document picker while `isPresented` is true. Picked files
	/// are copies inside the app's container (no security scope needed);
	/// cancellation, including swiping the picker away, reports `[]`.
	public func documentPicker(
		isPresented: Binding<Bool>,
		allowedContentTypes: [UTType],
		allowsMultipleSelection: Bool = false,
		onDocumentsPicked: @escaping ([URL]) -> Void
	) -> some View {
		background(
			DocumentPickerPresenter(
				isPresented: isPresented,
				allowedContentTypes: allowedContentTypes,
				allowsMultipleSelection: allowsMultipleSelection,
				onDocumentsPicked: onDocumentsPicked
			)
			.frame(width: 0, height: 0)
			.accessibilityHidden(true)
		)
	}
}

struct DocumentPickerPresenter: UIViewControllerRepresentable {
	@Binding var isPresented: Bool
	var allowedContentTypes: [UTType]
	var allowsMultipleSelection: Bool
	var onDocumentsPicked: ([URL]) -> Void

	func makeCoordinator() -> Coordinator {
		Coordinator()
	}

	func makeUIViewController(context: Context) -> UIViewController {
		let anchor = UIViewController()
		anchor.view.isUserInteractionEnabled = false
		return anchor
	}

	func updateUIViewController(_ anchor: UIViewController, context: Context) {
		let coordinator = context.coordinator
		coordinator.parent = self
		if isPresented {
			coordinator.presentIfNeeded(from: anchor)
		} else {
			coordinator.dismissIfPresented()
		}
	}

	static func dismantleUIViewController(_ anchor: UIViewController, coordinator: Coordinator) {
		coordinator.dismissIfPresented()
	}

	@MainActor
	final class Coordinator: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
		var parent: DocumentPickerPresenter?
		private weak var picker: UIDocumentPickerViewController?
		private var isScheduled = false

		func presentIfNeeded(from anchor: UIViewController) {
			guard picker == nil, !isScheduled else { return }
			isScheduled = true
			// Let the update that set isPresented finish (menus and alerts
			// dismiss in the same pass) before presenting.
			DispatchQueue.main.async { [weak self, weak anchor] in
				guard let self, let anchor else { return }
				self.isScheduled = false
				self.present(from: anchor, attempt: 0)
			}
		}

		private func present(from anchor: UIViewController, attempt: Int) {
			guard let parent, parent.isPresented, picker == nil else { return }
			guard anchor.view.window != nil else {
				retry(from: anchor, attempt: attempt)
				return
			}
			var host = anchor
			while let presented = host.presentedViewController {
				host = presented
			}
			if host.isBeingPresented || host.isBeingDismissed {
				retry(from: anchor, attempt: attempt)
				return
			}

			let controller = UIDocumentPickerViewController(
				forOpeningContentTypes: parent.allowedContentTypes,
				asCopy: true
			)
			controller.delegate = self
			controller.allowsMultipleSelection = parent.allowsMultipleSelection
			controller.presentationController?.delegate = self
			picker = controller
			host.present(controller, animated: true)
		}

		private func retry(from anchor: UIViewController, attempt: Int) {
			// A preceding dismissal can take a few frames; give up after
			// about a second rather than leave isPresented stuck on.
			guard attempt < 10 else {
				finish(with: [])
				return
			}
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self, weak anchor] in
				guard let self, let anchor else { return }
				self.present(from: anchor, attempt: attempt + 1)
			}
		}

		func dismissIfPresented(attempt: Int = 0) {
			guard let picker, !picker.isBeingDismissed else { return }
			// A dismissal during the presentation transition is ignored, and the
			// remote picker may not be installed yet: dismiss once it settles.
			guard picker.presentingViewController != nil, !picker.isBeingPresented else {
				guard attempt < 50 else { return }
				DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
					guard let self, self.parent?.isPresented == false else { return }
					self.dismissIfPresented(attempt: attempt + 1)
				}
				return
			}
			picker.dismiss(animated: true)
			self.picker = nil
		}

		private func finish(with urls: [URL]) {
			picker = nil
			guard let parent else { return }
			if parent.isPresented {
				parent.$isPresented.wrappedValue = false
			}
			parent.onDocumentsPicked(urls)
		}

		func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
			finish(with: urls)
		}

		func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
			finish(with: [])
		}

		func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
			guard picker != nil else { return }
			finish(with: [])
		}
	}
}
