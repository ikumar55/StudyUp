import SwiftData
import SwiftUI

/// The folder a new card goes in: its name, with the folders above it in small type over it.
struct FolderChoiceRow: View {
    let folder: Folder?

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                if let parent = folder?.parent {
                    Text(parent.path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(folder?.name ?? "Choose a folder")
            }
        } icon: {
            Image(systemName: "folder.fill").foregroundStyle(folder?.topicColor.icon ?? .accentColor)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Folder, \(folder?.path ?? "none")")
    }
}

/// Picks a folder in one tap. Each topic is its own group, with its folders indented under it, so no
/// row has to repeat the names above it.
struct FolderPicker: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var selection: Folder?
    @Query(filter: #Predicate<Folder> { $0.parent == nil }) private var topics: [Folder]
    @ScaledMetric(relativeTo: .body) private var indent = 30

    var body: some View {
        List {
            ForEach(topics.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { topic in
                Section {
                    let color = topic.topicColor
                    ForEach(topic.sortedFolders) { row($0, color: color.icon) }
                }
            }
        }
        .listSectionSpacing(16)
        .navigationTitle("Folder")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.selection, trigger: selection)
    }

    private func row(_ folder: Folder, color: Color) -> some View {
        let isSelected = folder == selection
        let isTopic = folder.parent == nil
        return Button {
            selection = folder
            dismiss()
        } label: {
            HStack {
                Label {
                    Text(folder.name)
                        .fontWeight(isTopic ? .semibold : .regular)
                        .foregroundStyle(Color.primary)
                } icon: {
                    Image(systemName: isTopic ? "folder.fill" : "folder")
                        .foregroundStyle(color)
                }
                .padding(.leading, indent * CGFloat(folder.depth))
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .listRowSeparator(.hidden)
        .listRowBackground(
            Color(.secondarySystemGroupedBackground).overlay(Color.accentColor.opacity(isSelected ? 0.12 : 0))
        )
        .accessibilityLabel(folder.path)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
