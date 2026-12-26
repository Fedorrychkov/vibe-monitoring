import Foundation

/// A watch belongs to the message that was actually delivered. Navigation and live
/// refreshes are independent, so selecting another project cannot retarget an edit.
enum TelegramWatch: Sendable, Equatable {
    case board(String?)
    case task(UUID)
    case session(String)
}

struct TelegramLiveCard: Sendable {
    let token: UUID
    let watch: TelegramWatch
    let until: Date
    let fromTelegramDraft: Bool
}

struct TelegramLiveFeed {
    struct Entry {
        let id: Int64
        let card: TelegramLiveCard
        var text: String
        let rows: [[TelegramPage.Button]]
    }
    private(set) var entries: [Entry] = []

    mutating func register(_ page: TelegramPage, id: Int64) {
        guard let card = page.live else { return }
        entries.removeAll { $0.card.watch == card.watch }
        // Keep a dashboard and a few individual jobs, bounded even in a busy chat.
        if entries.count >= 5 { entries.removeFirst() }
        entries.append(Entry(id: id, card: card, text: page.text, rows: page.rows))
    }

    mutating func stop(_ token: UUID) {
        entries.removeAll { $0.card.token == token }
    }

    mutating func delivered(_ edit: TelegramEdit) {
        guard let index = entries.firstIndex(where: { $0.id == edit.id && $0.card.token == edit.token }) else { return }
        var entry = entries.remove(at: index)
        if !edit.finished {
            entry.text = edit.page.text
            entries.append(entry)
        }
    }
}

public struct TelegramEdit: Sendable {
    public let id: Int64
    public let page: TelegramPage
    let token: UUID
    let finished: Bool
}
