package enum TextDocumentFormattingCommand: String, CaseIterable {
    case paragraph
    case heading1 = "heading-1"
    case heading2 = "heading-2"
    case heading3 = "heading-3"
    case bold
    case italic
    case strikethrough
    case inlineCode = "inline-code"
    case codeBlock = "code-block"
    case blockquote
    case unorderedList = "unordered-list"
    case orderedList = "ordered-list"
    case taskList = "task-list"
}
