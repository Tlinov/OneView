import AppKit
import OneView

@MainActor
final class TextReadingHistory {
    struct Place {
        let url: URL
        var position: TextReadingPosition?
        var heading: String?
    }

    enum Direction { case link, back, forward }
    struct Transition {
        let origin: Place
        let destination: Place
        let direction: Direction
    }

    private(set) var back: [Place] = []
    private(set) var forward: [Place] = []
    private var current: URL?
    var pending: Transition?
    var lookup: Task<Void, Never>?

    func arrived(at url: URL) -> Place? {
        defer { current = url }
        guard let trip = pending, trip.destination.url == url else {
            if current != url { back.removeAll(); forward.removeAll(); pending = nil }
            return nil
        }
        pending = nil
        switch trip.direction {
        case .link: back.append(trip.origin); forward.removeAll()
        case .back: _ = back.popLast(); forward.append(trip.origin)
        case .forward: _ = forward.popLast(); back.append(trip.origin)
        }
        return trip.destination
    }
}

extension ViewerModel {
    func bindReadingNavigation(to asset: ImageAsset, presentation: PreparedPresentation) {
        let url = asset.url.standardizedFileURL
        let destination = readingHistory.arrived(at: url)
        guard case let .text(text) = presentation else { return }
        text.onDocumentLink { [weak self] link in self?.follow(link, from: url) }
        if let destination {
            Task { [weak self] in
                guard self?.currentTextDocument?.url.standardizedFileURL == url else { return }
                if let position = destination.position {
                    await text.restoreReadingPosition(position)
                } else if let heading = destination.heading, await !(text.jumpToHeading(heading)) {
                    guard self?.currentTextDocument?.url.standardizedFileURL == url else { return }
                    self?.showMissingReference(heading)
                }
            }
        }
    }

    func follow(_ link: TextDocumentLink, from url: URL) {
        readingHistory.lookup?.cancel()
        readingHistory.lookup = Task { [weak self] in
            let matches = await link.destinations(from: url)
            guard let self, !Task.isCancelled, currentTextDocument?.url.standardizedFileURL == url else { return }
            guard !matches.isEmpty else { showMissingReference(link.value); return }
            let destination: TextDocumentLink.Destination? = if matches.count == 1 {
                matches[0]
            } else {
                await chooseDocument(matches, named: link.value)
            }
            guard let destination, !Task.isCancelled,
                  currentTextDocument?.url.standardizedFileURL == url else { return }
            if link.intent == .reveal {
                NSWorkspace.shared.activateFileViewerSelecting([destination.url])
                return
            }
            await travel(to: .init(url: destination.url, heading: destination.heading), direction: .link)
        }
    }

    func moveInReadingHistory(backwards: Bool) {
        guard let destination = (backwards ? readingHistory.back : readingHistory.forward).last else { return }
        readingHistory.lookup?.cancel()
        readingHistory.lookup = Task { [weak self] in
            await self?.travel(to: destination, direction: backwards ? .back : .forward)
        }
    }

    private func travel(to destination: TextReadingHistory.Place, direction: TextReadingHistory.Direction) async {
        guard let origin = committedAssetURL?.standardizedFileURL else { return }
        let position = await currentTextPresentation?.readingPosition()
        guard !Task.isCancelled, committedAssetURL?.standardizedFileURL == origin else { return }
        let trip = TextReadingHistory.Transition(
            origin: .init(url: origin, position: position), destination: destination, direction: direction
        )
        if destination.url == origin, let text = currentTextPresentation {
            if let position = destination.position {
                await text.restoreReadingPosition(position)
            } else if let heading = destination.heading, await !(text.jumpToHeading(heading)) {
                showMissingReference(heading)
                return
            }
            guard !Task.isCancelled, committedAssetURL?.standardizedFileURL == origin else { return }
            readingHistory.pending = trip
            _ = readingHistory.arrived(at: origin)
        } else {
            transitionAfterSavingCurrentDocument { [weak self] in
                guard let self, committedAssetURL?.standardizedFileURL == origin else { return }
                readingHistory.pending = trip
                documentOpened([destination.url])
                openImmediately(destination.url)
            }
        }
    }

    private func chooseDocument(
        _ matches: [TextDocumentLink.Destination], named name: String
    ) async -> TextDocumentLink.Destination? {
        guard let window = currentTextPresentation?.inputState.window, window.attachedSheet == nil else { return nil }
        let alert = NSAlert()
        alert.messageText = OneViewL10n.string("text.link.choose", name)
        let choices = NSPopUpButton(frame: .init(x: 0, y: 0, width: 400, height: 28))
        choices.addItems(withTitles: matches.map(\.url.path))
        alert.accessoryView = choices
        alert.addButton(withTitle: OneViewL10n.string("viewer.open.prompt"))
        alert.addButton(withTitle: OneViewL10n.string("common.cancel"))
        guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return nil }
        return matches[choices.indexOfSelectedItem]
    }

    private func showMissingReference(_ name: String) {
        guard let window = currentTextPresentation?.inputState.window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = OneViewL10n.string("text.link.missing", name)
        alert.beginSheetModal(for: window)
    }
}
