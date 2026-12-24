import Foundation

/// Stores user-supplied ("bring your own key") provider API keys.
protocol SecretStore {
    func read(account: String) throws -> String?
    func save(_ value: String, account: String) throws
    func delete(account: String) throws
}

enum SecretStoreError: LocalizedError, Equatable {
    case keychainUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .keychainUnavailable(let detail):
            return "Couldn't access the macOS Keychain. \(detail)"
        }
    }
}

/// Keeps keys in the login Keychain by shelling out to `/usr/bin/security`.
///
/// Using the system tool (with its own path trusted on the item) keeps saved
/// keys readable after local ad-hoc rebuilds, whose code signature changes.
/// Secrets are passed as process arguments, never printed or logged.
final class KeychainSecretStore: SecretStore {
    let service: String
    let securityPath: String

    init(
        service: String = "com.jobpilot.macos.provider-keys",
        securityPath: String = "/usr/bin/security"
    ) {
        self.service = service
        self.securityPath = securityPath
    }

    func read(account: String) throws -> String? {
        let result = try run(["find-generic-password", "-s", service, "-a", account, "-w"])
        if result.status == 0 {
            var value = String(decoding: result.stdout, as: UTF8.self)
            if value.hasSuffix("\n") { value.removeLast() }
            if value.hasSuffix("\r") { value.removeLast() }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if result.status == 44 { // errSecItemNotFound
            return nil
        }
        throw SecretStoreError.keychainUnavailable(
            "The login Keychain may be locked (security exited with \(result.status))."
        )
    }

    func save(_ value: String, account: String) throws {
        // Replace rather than update so the item always trusts /usr/bin/security.
        _ = try? delete(account: account)
        let result = try run([
            "add-generic-password",
            "-a", account,
            "-s", service,
            "-T", securityPath,
            "-w", value
        ])
        guard result.status == 0 else {
            throw SecretStoreError.keychainUnavailable(
                "Couldn't save the key (security exited with \(result.status))."
            )
        }
    }

    func delete(account: String) throws {
        let result = try run(["delete-generic-password", "-s", service, "-a", account])
        if result.status == 0 || result.status == 44 {
            return
        }
        throw SecretStoreError.keychainUnavailable(
            "Couldn't remove the saved key (security exited with \(result.status))."
        )
    }

    private func run(_ arguments: [String]) throws -> (status: Int32, stdout: Data, stderr: Data) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: securityPath)
        process.arguments = arguments

        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            throw SecretStoreError.keychainUnavailable("Could not start \(securityPath): \(error.localizedDescription)")
        }

        let output = outputPipe.fileHandleForReading.readDataToEndOfFile()
        let errors = errorPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, output, errors)
    }
}

/// Test double and the store used for `--ui-testing` launches.
final class InMemorySecretStore: SecretStore {
    private var values: [String: String] = [:]

    init(initial: [String: String] = [:]) {
        self.values = initial
    }

    func read(account: String) throws -> String? {
        values[account]
    }

    func save(_ value: String, account: String) throws {
        values[account] = value
    }

    func delete(account: String) throws {
        values.removeValue(forKey: account)
    }
}
