// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation
import Observation

@Observable
@MainActor
final class EditServerViewModel {
    var serverURL: String
    var username: String
    var password: String = ""
    var customHeaders: [CustomHeaderEntry] = []
    var localURL: String
    var usesLegacyPasswordAuth = false

    var isSaving: Bool = false
    var isLoadingCredentials: Bool = true
    var connectionError: ConnectionTestError?
    var saveError: String?

    var hasUnsavedChanges: Bool {
        serverURL != initialURL ||
        username != initialUsername ||
        password != initialPassword ||
        options != initialOptions ||
        !headersMatch(customHeaders, initialHeaders)
    }

    var canSave: Bool {
        !serverURL.trimmingCharacters(in: .whitespaces).isEmpty &&
        !username.isEmpty &&
        !password.isEmpty
    }

    var isHTTP: Bool {
        serverURL.lowercased().hasPrefix("http://")
    }

    private let serverId: UUID
    private var initialURL: String
    private var initialUsername: String
    private var initialPassword: String = ""
    private var initialHeaders: [CustomHeaderEntry] = []
    private var initialOptions: ServerConnectionOptions

    private let serverService: any ServerServiceProtocol

    init(server: ServerSnapshot, serverService: any ServerServiceProtocol) {
        self.serverId = server.id
        self.serverURL = server.baseURL
        self.username = server.username
        self.initialURL = server.baseURL
        self.initialUsername = server.username
        self.localURL = server.localBaseURL ?? ""
        self.initialOptions = ServerConnectionOptions(localBaseURL: server.localBaseURL)
        self.serverService = serverService
    }

    func loadCredentials() async {
        isLoadingCredentials = true
        defer { isLoadingCredentials = false }
        do {
            let creds = try await serverService.activeCredentials()
            password = creds.password
            initialPassword = creds.password
            usesLegacyPasswordAuth = creds.usesLegacyPasswordAuth ?? false
            initialOptions.usesLegacyPasswordAuth = usesLegacyPasswordAuth
            let pairs = creds.customHeaders
                .sorted { $0.key < $1.key }
                .map { CustomHeaderEntry(key: $0.key, value: $0.value) }
            customHeaders = pairs
            initialHeaders = pairs
        } catch {
            saveError = error.localizedDescription
        }
    }

    func save() async {
        guard !isSaving else { return }
        connectionError = nil
        saveError = nil
        isSaving = true
        defer { isSaving = false }

        let trimmedURL = serverURL.trimmingCharacters(in: .whitespaces)
        let headers = headersDict()

        do {
            try await serverService.testConnection(
                url: trimmedURL,
                username: username,
                password: password,
                customHeaders: headers,
                options: options
            )
        } catch let error as ConnectionTestError {
            connectionError = error
            return
        } catch {
            let e = error as NSError
            connectionError = .unknown(domain: e.domain, code: e.code)
            return
        }

        let derivedName = URL(string: trimmedURL)?.host ?? trimmedURL
        do {
            try await serverService.updateServer(
                id: serverId,
                displayName: derivedName,
                baseURL: trimmedURL,
                username: username,
                password: password,
                customHeaders: headers,
                options: options
            )
            initialURL = trimmedURL
            initialUsername = username
            initialPassword = password
            initialHeaders = customHeaders
            initialOptions = options
        } catch {
            saveError = error.localizedDescription
        }
    }

    func addCustomHeader() {
        customHeaders.append(CustomHeaderEntry())
    }

    func removeCustomHeader(id: UUID) {
        customHeaders.removeAll { $0.id == id }
    }

    // MARK: - Private

    private var options: ServerConnectionOptions {
        ServerConnectionOptions(usesLegacyPasswordAuth: usesLegacyPasswordAuth, localBaseURL: localURL)
    }

    var redactedDescription: String {
        "EditServerViewModel(username: \(username), password: [REDACTED], customHeaders: [REDACTED])"
    }

    private func headersDict() -> [String: String] {
        var dict: [String: String] = [:]
        for pair in customHeaders where !pair.key.isEmpty {
            dict[pair.key] = pair.value
        }
        return dict
    }

    private func headersMatch(_ lhs: [CustomHeaderEntry], _ rhs: [CustomHeaderEntry]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        return zip(lhs, rhs).allSatisfy { $0.key == $1.key && $0.value == $1.value }
    }
}
