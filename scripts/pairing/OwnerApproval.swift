import AppKit
import Darwin

/// A modeless panel keeps CoreBluetooth and the approval deadline live.
/// A fresh instance owns the inputs for exactly one authenticated handshake.
@MainActor
final class OwnerApproval: NSObject {
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 416, height: 204),
                                styleMask: [.titled], backing: .buffered, defer: false)
    private var keyboard: DispatchSourceRead?
    private var response: ((Bool) -> Void)?

    func show(response: @escaping (Bool) -> Void) {
        self.response = response
        panel.title = "Pair MG-mac"
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        let body = NSTextField(wrappingLabelWithString:
            "Did you start pairing MG-mac in Muse on your own iPhone? Community pairing cannot identify the phone. " +
            "Allow only if you just started setup in a trusted place. This request expires in 90 seconds.")
        body.frame = NSRect(x: 24, y: 70, width: 368, height: 112)
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(decline))
        cancel.keyEquivalent = "\u{1b}"
        cancel.frame = NSRect(x: 128, y: 18, width: 96, height: 34)
        let approve = NSButton(title: "Allow connection", target: self, action: #selector(allow))
        approve.keyEquivalent = "\r"
        approve.frame = NSRect(x: 226, y: 18, width: 168, height: 34)
        for view in [body, cancel, approve] as [NSView] { panel.contentView?.addSubview(view) }
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        if #available(macOS 14, *) { NSApp.activate() }
        else { NSApp.activate(ignoringOtherApps: true) }

        // Piped input, a background terminal or Return typed for a previous
        // request must never approve a new phone.
        guard isatty(STDIN_FILENO) == 1, tcgetpgrp(STDIN_FILENO) == getpgrp(),
              tcflush(STDIN_FILENO, TCIFLUSH) == 0 else { return }
        let source = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: .main)
        source.setEventHandler { [weak self] in self?.readReturn() }
        keyboard = source
        source.resume()
    }

    func dismiss() {
        response = nil
        keyboard?.cancel()
        keyboard = nil
        panel.orderOut(nil)
    }

    private func readReturn() {
        guard response != nil, tcgetpgrp(STDIN_FILENO) == getpgrp() else { return }
        var buffer = [UInt8](repeating: 0, count: 1024)
        let size = read(STDIN_FILENO, &buffer, buffer.count)
        if size <= 0 { keyboard?.cancel(); keyboard = nil }
        if size == 1, buffer[0] == 10 || buffer[0] == 13 { allow() }
    }

    @objc private func decline() { response?(false) }
    @objc private func allow() { response?(true) }
}
