//
//  AppVersionInfo.swift
//  Feather
//
//  Created by Nagata Asami on 27/7/25.
//

import SwiftUI

struct AppVersionInfo: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let version: String
	let date: Date?
	let description: String
    
	init(
		version: String,
		date: Date? = nil,
		description: String
	) {
		self.version = version
		self.date = date
		self.description = description
	}
    
	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		VStack(alignment: .leading, spacing: 2) {
			HStack {
				Text(verbatim: ZagAppLanguage.template("Version {0}", arguments: [String(describing: version)]))
					.font(.subheadline)
					.foregroundStyle(.secondary)
                
				Spacer()
                
				if let date {
					Text(date.formatted(.relative(presentation: .named)))
						.font(.subheadline)
						.foregroundStyle(.secondary)
				}
			}
			.padding(.vertical, 4)
            
			ExpandableText(text: description, lineLimit: 3)
		}
		.frame(maxWidth: .infinity, alignment: .leading)
	}
} 
