import SwiftUI

/// The rest of the web filter bar: tag, template, minimum postability, the
/// sensitive/attribution/duplicates toggles and sort.
struct LibraryFilterSheet: View {
    @Bindable var store: LibraryStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Status") {
                    Picker("Status", selection: $store.filter.status) {
                        Text("Active").tag(MemeStatus?.none)
                        ForEach(MemeStatus.allCases, id: \.self) { status in
                            Text(status.rawValue.capitalized).tag(Optional(status))
                        }
                    }
                }
                Section {
                    Picker("Tag", selection: $store.filter.tag) {
                        Text("All tags").tag(String?.none)
                        if let tag = store.filter.tag, !store.tags.contains(where: { $0.name == tag }) {
                            Text("#\(tag)").tag(Optional(tag))
                        }
                        ForEach(store.tags) { tag in
                            Text("#\(tag.name) (\(tag.count))").tag(Optional(tag.name))
                        }
                    }
                    if let error = store.tagsError {
                        RetryRow(message: error) { await store.loadTags() }
                    }
                    TextField("Template", text: $store.filter.template, prompt: Text("Any template"))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Picker("Minimum postability", selection: $store.filter.minPostability) {
                        Text("Any").tag(Int?.none)
                        ForEach(LibraryFilter.postabilityOptions, id: \.self) { value in
                            Text("\(value) or higher").tag(Optional(value))
                        }
                    }
                } header: {
                    Text("Filter")
                }
                Section("Show only") {
                    Toggle("Sensitive", isOn: $store.filter.sensitive)
                    Toggle("Has attribution", isOn: $store.filter.hasAttribution)
                    Toggle("Duplicates", isOn: $store.filter.duplicates)
                }
                Section("Sort") {
                    Picker("Sort by", selection: $store.filter.sort) {
                        ForEach(LibrarySort.options(searching: !store.filter.trimmedSearch.isEmpty)) { sort in
                            Text(sort.title).tag(sort)
                        }
                    }
                }
                Section {
                    Button("Clear Filters", role: .destructive) { store.clearFilters() }
                        .disabled(!store.filter.isFiltered)
                }
            }
            .navigationTitle("Filters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { if store.tags.isEmpty { await store.loadTags() } }
        }
    }
}

#if DEBUG
#Preview("Filters") {
    LibraryFilterSheet(store: LibraryStore(api: Fixture.workspace().api))
}
#endif
