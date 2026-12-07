import AppKit

extension NSAlert {
    @MainActor
    static func makeSuppressible(
        message: String,
        informativeText: String,
        buttons: [String],
        style: NSAlert.Style = .informational
    ) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = message
        alert.informativeText = informativeText
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Do not ask again".localized
        for (index, title) in buttons.enumerated() {
            let button = alert.addButton(withTitle: title)
            if index == buttons.count - 1 {
                button.keyEquivalent = "\u{1b}"
            }
        }
        return alert
    }
}
