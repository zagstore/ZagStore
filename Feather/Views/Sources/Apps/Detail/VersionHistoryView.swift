//
//  VersionHistoryView.swift
//  Feather
//
//  Created by Nagata Asami on 27/7/25.
//

import SwiftUI
import AltSourceKit

// MARK: - VersionHistoryView
struct VersionHistoryView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.dismiss) var dismiss
	
	let app: ASRepository.App
	let versions: [ASRepository.App.Version]
	var source: ASRepository? = nil
    
	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		ScrollView {
			LazyVStack(spacing: 12) {
				ForEach(versions) { version in
					AppVersionInfo(
						version: version.version,
						date: version.date?.date,
						description: version.localizedDescription ?? ZagAppLanguage.localized("No release notes available")
					)
					.padding(.horizontal)
					.background(Color(.systemBackground))
					.contextMenu {
						if let downloadURL = version.downloadURL {
							Button {
								DownloadManager.shared.startHistoricalDownload(
									from: downloadURL,
									source: source,
									app: app,
									version: version.version,
									build: version.build
								)
								dismiss()
							} label: {
								Label(version.version, systemImage: "arrow.down")
							}
                            
							Button {
								UIPasteboard.general.string = downloadURL.absoluteString
							} label: {
								Label(ZagAppLanguage.localized("Copy Download URL"), systemImage: "doc.on.clipboard")
							}
						}
					}
                    
					Divider().padding(.horizontal)
				}
			}
			.padding(.top, 8)
		}
	}
}

