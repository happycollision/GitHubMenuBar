import Foundation
import os

/// The login the app uses for one GitHub host: where to send requests and the token to send.
struct GitHubCredentials: Equatable, Sendable {
    let host: String
    let token: String

    /// The GraphQL endpoint for `host`, chosen the way `gh` chooses it: github.com and
    /// GHE.com tenants use an `api.` subdomain, GitHub Enterprise Server uses an `/api` path.
    var graphQLEndpoint: URL? {
        let host = host.lowercased()
        if host == "github.com" || host.hasSuffix(".ghe.com") {
            return URL(string: "https://api.\(host)/graphql")
        }
        return URL(string: "https://\(host)/api/graphql")
    }
}

/// Reads the user's GitHub login from the GitHub CLI (`gh`).
///
/// The app never asks for or stores a token. It runs `gh auth token` once, keeps the result
/// in memory, and runs it again only when the caller asks (GitHub rejected the token) or
/// when `gh` rewrote its login file (`gh auth login`, `logout`, `switch`, or `refresh`).
actor GitHubCLI {
    static let shared = GitHubCLI()

    private static let logger = Logger(subsystem: "com.githubmenubar.app", category: "GitHubCLI")

    /// The user's shell environment, loaded on first use and kept for the life of the app.
    private var environment: [String: String]?

    /// The last credentials read from `gh`, with the login file's modification date at that time.
    private var cached: (credentials: GitHubCredentials, loginFileDate: Date?)?

    /// Returns the credentials `gh` would use.
    ///
    /// - Parameter forceRefresh: Pass true to ask `gh` again even when cached credentials exist.
    /// - Throws: `AppError.ghNotInstalled`, `AppError.ghNotAuthenticated`, or `AppError.commandFailed`
    func credentials(forceRefresh: Bool) async throws -> GitHubCredentials {
        let environment = await shellEnvironment()
        let loginFile = Self.loginFilePath(environment: environment)
        let loginFileDate = (try? FileManager.default.attributesOfItem(atPath: loginFile))?[.modificationDate] as? Date

        if !forceRefresh, let cached, cached.loginFileDate == loginFileDate {
            return cached.credentials
        }

        let host = Self.defaultHost(
            environment: environment,
            loginFile: try? String(contentsOfFile: loginFile, encoding: .utf8)
        )
        let credentials = try await Self.readCredentials(host: host, environment: environment)
        Self.logger.info("Read the login for \(credentials.host, privacy: .public) from gh")
        cached = (credentials, loginFileDate)
        return credentials
    }

    // MARK: - Reading the token

    private static func readCredentials(host: String, environment: [String: String]) async throws -> GitHubCredentials {
        let result: CommandResult
        do {
            result = try await run(
                "/usr/bin/env",
                ["gh", "auth", "token", "--hostname", host],
                environment: environment,
                discardErrorOutput: false,
                timeout: 15
            )
        } catch {
            throw AppError.commandFailed(error.localizedDescription)
        }

        let token = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.status == 0, !token.isEmpty {
            return GitHubCredentials(host: host, token: token)
        }

        // /usr/bin/env exits with 127 when it cannot find the command.
        if result.status == 127 {
            throw AppError.ghNotInstalled
        }

        let message = result.errorOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        if message.isEmpty || message.localizedCaseInsensitiveContains("no oauth token") {
            throw AppError.ghNotAuthenticated
        }
        throw AppError.commandFailed(message)
    }

    /// The host gh would use, chosen by gh's own rule: `GH_HOST` when set, otherwise the only
    /// host gh is logged in to when there is exactly one, otherwise github.com.
    ///
    /// - Parameter loginFile: The contents of gh's `hosts.yml`, or nil when it does not exist
    static func defaultHost(environment: [String: String], loginFile: String?) -> String {
        if let host = environment["GH_HOST"], !host.isEmpty {
            return host
        }

        // The hosts are the top-level keys of the YAML file: unindented lines that end with a colon.
        let hosts = (loginFile ?? "").split(whereSeparator: \.isNewline).compactMap { line -> String? in
            guard let first = line.first, !first.isWhitespace, first != "#" else { return nil }
            let key = line.trimmingCharacters(in: .whitespaces)
            guard key.hasSuffix(":") else { return nil }
            return key.dropLast().trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        }
        return hosts.count == 1 ? hosts[0] : "github.com"
    }

    /// The path of gh's `hosts.yml`, which gh rewrites whenever the stored login changes.
    /// The file does not exist when gh has no stored login, such as when the token comes
    /// from `GH_TOKEN`.
    private static func loginFilePath(environment: [String: String]) -> String {
        let directory: String
        if let custom = environment["GH_CONFIG_DIR"], !custom.isEmpty {
            directory = custom
        } else if let xdg = environment["XDG_CONFIG_HOME"], !xdg.isEmpty {
            directory = xdg + "/gh"
        } else {
            directory = NSHomeDirectory() + "/.config/gh"
        }
        return directory + "/hosts.yml"
    }

    // MARK: - Shell environment

    private func shellEnvironment() async -> [String: String] {
        if let environment {
            return environment
        }
        let loaded = await Self.loadShellEnvironment()
        environment = loaded
        return loaded
    }

    /// Loads the user's shell environment to get the PATH and gh settings their terminal has.
    /// macOS GUI apps do not inherit the shell's environment, so `gh` installed with Homebrew
    /// would otherwise not be found.
    private static func loadShellEnvironment() async -> [String: String] {
        let processEnvironment = ProcessInfo.processInfo.environment
        let userShell = processEnvironment["SHELL"] ?? "/bin/zsh"

        // -i: interactive (sources rc files like .zshrc)
        // -l: login (sources profile files like .zprofile)
        // -c: command to execute
        guard let result = try? await run(
            userShell,
            ["-i", "-l", "-c", "env"],
            environment: nil,
            discardErrorOutput: true,
            timeout: 10
        ), result.status == 0 else {
            logger.error("Could not load the environment from \(userShell, privacy: .public); using the app's own")
            return processEnvironment
        }

        var environment = processEnvironment
        for line in result.output.components(separatedBy: .newlines) {
            guard let separatorIndex = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<separatorIndex])
            let value = String(line[line.index(after: separatorIndex)...])
            environment[key] = value
        }
        return environment
    }

    // MARK: - Running a command

    private struct CommandResult: Sendable {
        let status: Int32
        let output: String
        let errorOutput: String
    }

    /// Runs a command to completion off the calling thread and returns its exit status and output.
    ///
    /// The process's own termination handler reports the exit. `Process.waitUntilExit()` is not
    /// used because it depends on the waiting thread's run loop and can miss the exit when the
    /// process was started from another thread.
    private static func run(
        _ executable: String,
        _ arguments: [String],
        environment: [String: String]?,
        discardErrorOutput: Bool,
        timeout: TimeInterval
    ) async throws -> CommandResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                if let environment {
                    process.environment = environment
                }

                let outputPipe = Pipe()
                let errorPipe = Pipe()
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = outputPipe
                process.standardError = discardErrorOutput ? FileHandle.nullDevice : errorPipe

                let exited = DispatchSemaphore(value: 0)
                process.terminationHandler = { _ in exited.signal() }

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }

                let watchdog = DispatchWorkItem {
                    if process.isRunning {
                        process.terminate()
                    }
                }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: watchdog)

                // Read before waiting so a command that fills the pipe cannot block forever.
                let output = outputPipe.fileHandleForReading.readDataToEndOfFile()
                let errorOutput = discardErrorOutput ? Data() : errorPipe.fileHandleForReading.readDataToEndOfFile()
                exited.wait()
                watchdog.cancel()

                continuation.resume(returning: CommandResult(
                    status: process.terminationStatus,
                    output: String(decoding: output, as: UTF8.self),
                    errorOutput: String(decoding: errorOutput, as: UTF8.self)
                ))
            }
        }
    }
}
