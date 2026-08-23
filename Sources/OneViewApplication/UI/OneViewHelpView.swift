import OneView
import SwiftUI

struct OneViewHelpView: View {
    static let contentSize = CGSize(width: 620, height: 500)

    static let topics = [
        Topic(
            titleKey: "help.section.open.title",
            bodyKey: "help.section.open.body",
            symbol: "folder"
        ),
        Topic(
            titleKey: "help.section.zoom.title",
            bodyKey: "help.section.zoom.body",
            symbol: "plus.magnifyingglass"
        ),
        Topic(
            titleKey: "help.section.documents.title",
            bodyKey: "help.section.documents.body",
            symbol: "doc.richtext"
        ),
        Topic(
            titleKey: "help.section.edit.title",
            bodyKey: "help.section.edit.body",
            symbol: "square.and.pencil"
        ),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 5) {
                Text("OneView")
                    .font(.largeTitle.weight(.semibold))
                Text(OneViewL10n.string("help.tagline"))
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }

            Divider()

            LazyVGrid(
                columns: [GridItem(.flexible()), GridItem(.flexible())],
                alignment: .leading,
                spacing: 16
            ) {
                ForEach(Self.topics) { topic in
                    topicView(topic)
                }
            }
        }
        .padding(28)
        .frame(
            width: Self.contentSize.width,
            height: Self.contentSize.height,
            alignment: .topLeading
        )
    }

    private func topicView(_ topic: Topic) -> some View {
        let title = OneViewL10n.string(topic.titleKey)
        return GroupBox {
            Text(OneViewL10n.string(topic.bodyKey))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Label(title, systemImage: topic.symbol)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
        }
        .frame(maxWidth: .infinity, minHeight: 154, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

extension OneViewHelpView {
    struct Topic: Identifiable {
        let titleKey: String
        let bodyKey: String
        let symbol: String

        var id: String {
            titleKey
        }
    }
}
