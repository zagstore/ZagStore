//
//  ZagPerformanceDiagnosticsView.swift
//  Feather
//
//  Simple on-device measurements with no telemetry or remote upload.
//

import SwiftUI
import UIKit

struct ZagPerformanceDiagnosticsView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @Environment(\.zagTranslationRevision)
    private var zagRuntimeTranslationRevision
    @ObservedObject private var monitor = ZagPerformanceMonitor.shared
    @AppStorage(ZagPerformanceSettings.enabledKey) private var enabled = false

    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        let _ = zagRuntimeTranslationRevision
        Form {
            Section {
                Toggle(ZagAppLanguage.localized("Measure Performance"), isOn: $enabled)
                    .tint(.accentColor)
            } header: {
                Text(verbatim: ZagAppLanguage.localized("Collection"))
            } footer: {
                Text(verbatim: ZagAppLanguage.localized("Off by default. Measurements are stored only on this device. To capture cold launch, enable this option, then fully close and reopen Zag Store. No app names, URLs or device identifiers are collected."))
            }

            Section {
                if monitor.samples.isEmpty {
                    Text(verbatim: ZagAppLanguage.localized("No measurements recorded yet."))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(ZagPerformanceCategory.allCases, id: \.self) { category in
                        let values = monitor.samples
                            .filter { sample in
                                sample.category == category &&
                                    (category != .previewFullResolution || sample.result == "loaded")
                            }
                            .map(\.milliseconds)
                            .sorted()
                        if !values.isEmpty {
                            _summaryRow(category: category, values: values)
                        }
                    }
                }
            } header: {
                Text(verbatim: ZagAppLanguage.localized("Loading Times"))
            } footer: {
                Text(verbatim: ZagAppLanguage.localized("Median and p95 from recent measurements. Full-resolution preview latency excludes already-prefetched hits. Scroll rows show scroll duration; frame gaps longer than 50ms are a rough smoothness indicator, not a precise dropped-frame count."))
            }

            if !monitor.samples.isEmpty {
                Section {
                    ForEach(Array(monitor.samples.prefix(40))) { sample in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(verbatim: ZagAppLanguage.localized(sample.category.title))
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                Text(verbatim: ZagAppLanguage.template("{0} ms", arguments: [ZagAppLanguage.argument(Int(sample.milliseconds.rounded()))]))
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }

                            HStack {
                                Text(sample.date.formatted(date: .abbreviated, time: .standard))
                                if !sample.result.isEmpty {
                                    Text("· " + sample.result)
                                }
                                if let gaps = sample.longFrameGaps {
                                    Text("· >50ms gaps: \(gaps)")
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                } header: {
                    Text(verbatim: ZagAppLanguage.localized("Recent Samples"))
                }
            }

            Section {
                Button {
                    UIPasteboard.general.string = monitor.report()
                } label: {
                    Label(ZagAppLanguage.localized("Copy Performance Report"), systemImage: "doc.on.doc")
                }
                .disabled(monitor.samples.isEmpty)

                Button(role: .destructive) {
                    monitor.clear()
                } label: {
                    Label(ZagAppLanguage.localized("Clear Measurements"), systemImage: "trash")
                }
                .disabled(monitor.samples.isEmpty)
            } footer: {
                Text(verbatim: ZagAppLanguage.localized("Copying the report places text on your clipboard; Zag Store does not send it anywhere. Older samples are automatically discarded after 120 measurements."))
            }
        }
        .navigationTitle(ZagAppLanguage.localized("Performance"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func _summaryRow(
        category: ZagPerformanceCategory,
        values: [Double]
    ) -> some View {
        let middle = values.count / 2
        let median = values.count.isMultiple(of: 2)
            ? (values[middle - 1] + values[middle]) / 2
            : values[middle]
        let p95Index = max(0, min(values.count - 1, Int(ceil(Double(values.count) * 0.95)) - 1))
        let p95 = values[p95Index]

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: ZagAppLanguage.localized(category.title))
                    .font(.subheadline)
                Text(verbatim: ZagAppLanguage.template("{0} samples", arguments: [ZagAppLanguage.argument(values.count)]))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 3) {
                Text(verbatim: ZagAppLanguage.template("{0} ms", arguments: [ZagAppLanguage.argument(Int(median.rounded()))]))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                Text(verbatim: ZagAppLanguage.template("p95 {0} ms", arguments: [ZagAppLanguage.argument(Int(p95.rounded()))]))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }
}
