import AppKit
import Darwin

@main
struct PairingCLI {
    private static func prompt() -> String? {
        var buffer = [CChar](repeating: 0, count: 16_386)
        return buffer.withUnsafeMutableBufferPointer { bytes in
            guard let start = bytes.baseAddress else { return nil }
            defer { _ = memset_s(start, bytes.count, 0, bytes.count) }
            guard readpassphrase("Muse SDK token (hidden) ", start, bytes.count, RPP_REQUIRE_TTY) != nil,
                  let value = String(validatingCString: start) else { return nil }
            return Transfer.validatedToken(value)
        }
    }

    @MainActor static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard args.isEmpty || (args.count == 2 && args[0] == "--token-file" && !args[1].isEmpty)
        else { PairingNotice.invalidToken.write(); exit(2) }

        let transfer = Transfer()
        do { try transfer.prepare() }
        catch CocoaError.fileWriteFileExists { PairingNotice.exists.write(); exit(1) }
        catch { PairingNotice.storage.write(); exit(1) }
        guard let token = args.isEmpty ? prompt() : transfer.readToken(URL(fileURLWithPath: args[1]))
        else { PairingNotice.invalidToken.write(); exit(2) }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let helper = PairingPeripheral(token: token, transfer: transfer)
        withExtendedLifetime(helper) {
            helper.start()
            app.run()
        }
    }
}
