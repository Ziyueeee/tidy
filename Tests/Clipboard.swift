import AppKit
@main struct ClipboardChecks {
    @MainActor static func main() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let rich = Data([0,1,2,3])
        let item = NSPasteboardItem()
        item.setData(rich,forType:.rtf)
        item.setString("before",forType:.string)
        board.writeObjects([item])
        guard let first = PasteLease(board:board) else { exit(1) }
        precondition(first.perform("edited") { first.stillOwned && board.string(forType:.string) == "edited" })
        first.restore()
        precondition(board.data(forType:.rtf) == rich && board.string(forType:.string) == "before")
        let second = PasteLease(board:board)!
        precondition(second.perform("edited") { true })
        board.clearContents()
        board.setString("new copy",forType:.string)
        second.restore()
        precondition(board.string(forType:.string) == "new copy")
        let third = PasteLease(board:board)!
        precondition(!third.perform("edited") { false })
        precondition(board.string(forType:.string) == "new copy")
        let fourth = PasteLease(board:board)!
        board.clearContents()
        board.setString("newer",forType:.string)
        precondition(!fourth.perform("edited") { fatalError() })
        precondition(board.string(forType:.string) == "newer")
        print("PASS private NSPasteboard: rich restore, user copy during and before, aborted edit")
    }
}
