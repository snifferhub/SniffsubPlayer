import ContentBlockerConverter
import Foundation
import WebKit

struct AdBlockSubscription: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var urlString: String
    var isEnabled: Bool
    var isBuiltIn: Bool

    init(
        id: UUID = UUID(),
        name: String,
        urlString: String,
        isEnabled: Bool = true,
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.urlString = urlString
        self.isEnabled = isEnabled
        self.isBuiltIn = isBuiltIn
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, urlString, isEnabled, isBuiltIn
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        urlString = try container.decode(String.self, forKey: .urlString)
        isEnabled = try container.decode(Bool.self, forKey: .isEnabled)
        isBuiltIn = try container.decodeIfPresent(Bool.self, forKey: .isBuiltIn) ?? false
    }
}

@MainActor
final class AdBlockManager: ObservableObject {
    enum UpdateState: Equatable {
        case idle
        case updating
        case active
        case failed(String)
    }

    private struct CacheMetadata: Codable {
        var etag: String?
        var lastModified: String?
    }

    private struct ConvertedRules {
        let json: String
        let sourceRulesCount: Int
        let safariRulesCount: Int
        let errorsCount: Int
        let discardedRulesCount: Int
    }

    private enum StorageKey {
        static let isEnabled = "SniffSubPlayer.adBlock.isEnabled"
        static let automaticUpdatesEnabled = "SniffSubPlayer.adBlock.automaticUpdatesEnabled"
        static let subscriptions = "SniffSubPlayer.adBlock.subscriptions"
        static let cacheMetadata = "SniffSubPlayer.adBlock.cacheMetadata"
        static let activeRuleListIdentifier = "SniffSubPlayer.adBlock.activeRuleListIdentifier"
        static let lastCheckedAt = "SniffSubPlayer.adBlock.lastCheckedAt"
        static let lastUpdatedAt = "SniffSubPlayer.adBlock.lastUpdatedAt"
        static let sourceRulesCount = "SniffSubPlayer.adBlock.sourceRulesCount"
        static let safariRulesCount = "SniffSubPlayer.adBlock.safariRulesCount"
        static let conversionErrorsCount = "SniffSubPlayer.adBlock.conversionErrorsCount"
        static let discardedRulesCount = "SniffSubPlayer.adBlock.discardedRulesCount"
        static let configurationNeedsUpdate = "SniffSubPlayer.adBlock.configurationNeedsUpdate"
    }

    private static let ruleListIdentifierPrefix = "SniffSubPlayer.AdBlock.v2."
    private static let automaticUpdateInterval: TimeInterval = 24 * 60 * 60
    private static let maximumDownloadSize = 12 * 1024 * 1024
    private static let builtInSubscriptions: [AdBlockSubscription] = [
        AdBlockSubscription(
            id: UUID(uuidString: "4B1B8A86-8E22-4E72-95E4-5E1B9E4C8C41")!,
            name: "EasyList",
            urlString: "https://raw.githubusercontent.com/uBlockOrigin/uAssetsCDN/main/thirdparties/easylist.txt",
            isBuiltIn: true
        ),
        AdBlockSubscription(
            id: UUID(uuidString: "D8A4B7C2-2F63-4D5E-9A2A-7A6E3D1C5B90")!,
            name: "EasyList China",
            urlString: "https://raw.githubusercontent.com/easylist/easylistchina/master/easylistchina.txt",
            isBuiltIn: true
        ),
    ]
    private static let previousBuiltInURLs = [
        "https://filters.adtidy.org/extension/ublock/filters/2.txt",
        "https://filters.adtidy.org/extension/ublock/filters/224.txt",
    ]

    @Published private(set) var subscriptions: [AdBlockSubscription] = []
    @Published private(set) var updateState: UpdateState = .idle
    @Published private(set) var lastCheckedAt: Date?
    @Published private(set) var lastUpdatedAt: Date?
    @Published private(set) var sourceRulesCount = 0
    @Published private(set) var safariRulesCount = 0
    @Published private(set) var conversionErrorsCount = 0
    @Published private(set) var discardedRulesCount = 0
    @Published private(set) var ruleRevision = 0
    @Published private(set) var configurationNeedsUpdate = false
    @Published private(set) var isEnabled: Bool
    @Published private(set) var automaticUpdatesEnabled: Bool

    private var activeRuleListIdentifier: String?
    private var cacheMetadata: [String: CacheMetadata] = [:]
    private let defaults: UserDefaults
    private let fileManager: FileManager
    private let session: URLSession

    init(
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default,
        session: URLSession = .shared
    ) {
        self.defaults = defaults
        self.fileManager = fileManager
        self.session = session
        self.isEnabled = defaults.bool(forKey: StorageKey.isEnabled)

        if defaults.object(forKey: StorageKey.automaticUpdatesEnabled) == nil {
            self.automaticUpdatesEnabled = true
        } else {
            self.automaticUpdatesEnabled = defaults.bool(forKey: StorageKey.automaticUpdatesEnabled)
        }

        var restoredSubscriptions: [AdBlockSubscription] = []
        if let data = defaults.data(forKey: StorageKey.subscriptions),
           let decoded = try? JSONDecoder().decode([AdBlockSubscription].self, from: data) {
            restoredSubscriptions = decoded
        }
        let mergedSubscriptions = Self.mergingBuiltInSubscriptions(into: restoredSubscriptions)
        let subscriptionsChanged = mergedSubscriptions != restoredSubscriptions
        subscriptions = mergedSubscriptions

        if let data = defaults.data(forKey: StorageKey.cacheMetadata),
           let decoded = try? JSONDecoder().decode([String: CacheMetadata].self, from: data) {
            cacheMetadata = decoded
        }

        activeRuleListIdentifier = defaults.string(forKey: StorageKey.activeRuleListIdentifier)
        lastCheckedAt = defaults.object(forKey: StorageKey.lastCheckedAt) as? Date
        lastUpdatedAt = defaults.object(forKey: StorageKey.lastUpdatedAt) as? Date
        sourceRulesCount = defaults.integer(forKey: StorageKey.sourceRulesCount)
        safariRulesCount = defaults.integer(forKey: StorageKey.safariRulesCount)
        conversionErrorsCount = defaults.integer(forKey: StorageKey.conversionErrorsCount)
        discardedRulesCount = defaults.integer(forKey: StorageKey.discardedRulesCount)
        configurationNeedsUpdate = defaults.bool(forKey: StorageKey.configurationNeedsUpdate) || needsRuleMigration
        if subscriptionsChanged {
            setConfigurationNeedsUpdate(true)
            let urlsByID = Dictionary(
                mergedSubscriptions.map { ($0.id, $0.urlString) },
                uniquingKeysWith: { first, _ in first }
            )
            for subscription in restoredSubscriptions where urlsByID[subscription.id] != subscription.urlString {
                cacheMetadata.removeValue(forKey: subscription.id.uuidString)
                try? fileManager.removeItem(at: cacheFileURL(for: subscription.id))
            }
            saveCacheMetadata()
            saveSubscriptions()
        }

        if activeRuleListIdentifier != nil, !needsRuleMigration {
            updateState = .active
        }
    }

    private var needsRuleMigration: Bool {
        guard let activeRuleListIdentifier else { return false }
        return !activeRuleListIdentifier.hasPrefix(Self.ruleListIdentifierPrefix)
    }

    var enabledSubscriptionsCount: Int {
        subscriptions.filter(\.isEnabled).count
    }

    var builtInSubscriptions: [AdBlockSubscription] {
        subscriptions.filter(\.isBuiltIn)
    }

    var customSubscriptions: [AdBlockSubscription] {
        subscriptions.filter { !$0.isBuiltIn }
    }

    var isUpdating: Bool {
        updateState == .updating
    }

    var statusText: String {
        switch updateState {
        case .idle:
            return activeRuleListIdentifier == nil ? String(localized: "No rules generated yet") : String(localized: "Rules ready")
        case .updating:
            return String(localized: "Downloading and converting rules…")
        case .active:
            return isEnabled
                ? String(localized: "Active WebKit rules (\(safariRulesCount))")
                : String(localized: "Rules ready (disabled)")
        case .failed(let message):
            return message
        }
    }

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        defaults.set(enabled, forKey: StorageKey.isEnabled)
        ruleRevision += 1

        if enabled, (activeRuleListIdentifier == nil || configurationNeedsUpdate),
           subscriptions.contains(where: \.isEnabled) {
            Task { await updateRules(force: false) }
        }
    }

    func setAutomaticUpdatesEnabled(_ enabled: Bool) {
        automaticUpdatesEnabled = enabled
        defaults.set(enabled, forKey: StorageKey.automaticUpdatesEnabled)
    }

    func addSubscription(urlString rawValue: String) throws {
        let normalized = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = try validatedURL(from: normalized)

        guard !subscriptions.contains(where: { $0.urlString.caseInsensitiveCompare(url.absoluteString) == .orderedSame }) else {
            throw AdBlockError.duplicateSubscription
        }

        let name = url.host?.replacingOccurrences(of: "raw.", with: "") ?? String(localized: "Rule Subscription")
        subscriptions.append(AdBlockSubscription(name: name, urlString: url.absoluteString))
        setConfigurationNeedsUpdate(true)
        saveSubscriptions()
    }

    func setSubscriptionEnabled(id: UUID, enabled: Bool) {
        guard let index = subscriptions.firstIndex(where: { $0.id == id }) else { return }
        subscriptions[index].isEnabled = enabled
        saveSubscriptions()
        if subscriptions.contains(where: \.isEnabled) {
            setConfigurationNeedsUpdate(true)
        } else {
            setConfigurationNeedsUpdate(false)
            clearActiveRules()
        }
    }

    func removeCustomSubscriptions(at offsets: IndexSet) {
        let removedIDs = Set(offsets.map { customSubscriptions[$0].id })
        guard !removedIDs.isEmpty else { return }

        let removed = subscriptions.filter { removedIDs.contains($0.id) }
        subscriptions.removeAll { removedIDs.contains($0.id) }
        saveSubscriptions()

        for subscription in removed {
            cacheMetadata.removeValue(forKey: subscription.id.uuidString)
            try? fileManager.removeItem(at: cacheFileURL(for: subscription.id))
        }
        saveCacheMetadata()

        if subscriptions.contains(where: \.isEnabled) {
            setConfigurationNeedsUpdate(true)
        } else {
            setConfigurationNeedsUpdate(false)
            clearActiveRules()
        }
    }

    func refreshIfNeeded() async {
        guard isEnabled, subscriptions.contains(where: \.isEnabled) else { return }
        if needsRuleMigration {
            await updateRules(force: false)
            return
        }
        guard automaticUpdatesEnabled else { return }
        if let lastCheckedAt,
           Date().timeIntervalSince(lastCheckedAt) < Self.automaticUpdateInterval,
           activeRuleListIdentifier != nil,
           !configurationNeedsUpdate {
            return
        }
        await updateRules(force: false)
    }

    func updateRules(force: Bool = true) async {
        guard updateState != .updating else { return }

        let enabledSubscriptions = subscriptions.filter(\.isEnabled)
        guard !enabledSubscriptions.isEmpty else {
            clearActiveRules()
            return
        }

        updateState = .updating

        do {
            var downloadedRules: [String] = []
            let rebuildFromCache = needsRuleMigration && !force
            var contentChanged = activeRuleListIdentifier == nil || configurationNeedsUpdate || needsRuleMigration

            for subscription in enabledSubscriptions {
                if rebuildFromCache,
                   let data = try? Data(contentsOf: cacheFileURL(for: subscription.id)),
                   let text = try? decodeRules(data, response: nil) {
                    downloadedRules.append(text)
                    continue
                }
                let result = try await download(subscription: subscription, force: force)
                downloadedRules.append(result.text)
                contentChanged = contentChanged || result.changed
                if result.changed {
                    setConfigurationNeedsUpdate(true)
                }
            }

            if !rebuildFromCache {
                lastCheckedAt = Date()
                defaults.set(lastCheckedAt, forKey: StorageKey.lastCheckedAt)
            }

            if !contentChanged, activeRuleListIdentifier != nil {
                updateState = .active
                return
            }

            setConfigurationNeedsUpdate(true)
            let combinedRules = downloadedRules.joined(separator: "\n")
            let converted = try await convert(rulesText: combinedRules)
            let newIdentifier = Self.ruleListIdentifierPrefix + UUID().uuidString

            _ = try await compile(json: converted.json, identifier: newIdentifier)

            let previousIdentifier = activeRuleListIdentifier
            activeRuleListIdentifier = newIdentifier
            sourceRulesCount = converted.sourceRulesCount
            safariRulesCount = converted.safariRulesCount
            conversionErrorsCount = converted.errorsCount
            discardedRulesCount = converted.discardedRulesCount
            lastUpdatedAt = Date()
            setConfigurationNeedsUpdate(false)
            updateState = .active
            persistCompilationState()
            ruleRevision += 1

            if let previousIdentifier, previousIdentifier != newIdentifier {
                try? await WKContentRuleListStore.default().removeContentRuleList(forIdentifier: previousIdentifier)
            }
        } catch {
            updateState = .failed(error.localizedDescription)
        }
    }

    func applyRules(
        to contentController: WKUserContentController,
        completion: @escaping () -> Void
    ) {
        contentController.removeAllContentRuleLists()

        guard isEnabled, !needsRuleMigration, let identifier = activeRuleListIdentifier else {
            completion()
            return
        }

        WKContentRuleListStore.default().lookUpContentRuleList(forIdentifier: identifier) { [weak self] ruleList, _ in
            Task { @MainActor in
                guard let self,
                      self.isEnabled,
                      self.activeRuleListIdentifier == identifier,
                      let ruleList else {
                    completion()
                    return
                }

                contentController.add(ruleList)
                completion()
            }
        }
    }

    private func download(
        subscription: AdBlockSubscription,
        force: Bool
    ) async throws -> (text: String, changed: Bool) {
        let url = try validatedURL(from: subscription.urlString)
        let cachedData = try? Data(contentsOf: cacheFileURL(for: subscription.id))
        let metadata = cacheMetadata[subscription.id.uuidString]
        var request = URLRequest(url: url)
        request.timeoutInterval = 45
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("SniffSubPlayer/0.1", forHTTPHeaderField: "User-Agent")

        if !force, cachedData != nil {
            if let etag = metadata?.etag {
                request.setValue(etag, forHTTPHeaderField: "If-None-Match")
            }
            if let lastModified = metadata?.lastModified {
                request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
            }
        }

        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else {
            throw AdBlockError.invalidResponse
        }

        if response.statusCode == 304, let cachedData {
            return (try decodeRules(cachedData, response: nil), false)
        }

        guard (200...299).contains(response.statusCode) else {
            throw AdBlockError.httpStatus(response.statusCode)
        }

        guard data.count <= Self.maximumDownloadSize else {
            throw AdBlockError.downloadTooLarge
        }

        let text = try decodeRules(data, response: response)
        let changed = cachedData != data
        try saveRawRules(data, for: subscription.id)
        cacheMetadata[subscription.id.uuidString] = CacheMetadata(
            etag: response.value(forHTTPHeaderField: "ETag"),
            lastModified: response.value(forHTTPHeaderField: "Last-Modified")
        )
        saveCacheMetadata()
        return (text, changed)
    }

    private func decodeRules(_ data: Data, response: HTTPURLResponse?) throws -> String {
        if let contentType = response?.value(forHTTPHeaderField: "Content-Type")?.lowercased(),
           contentType.contains("text/html") {
            throw AdBlockError.receivedWebPage
        }

        guard var text = String(data: data, encoding: .utf8) else {
            throw AdBlockError.invalidEncoding
        }

        text = text.replacingOccurrences(of: "\u{feff}", with: "")
        let prefix = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().prefix(100)
        guard !prefix.hasPrefix("<!doctype html"), !prefix.hasPrefix("<html") else {
            throw AdBlockError.receivedWebPage
        }

        guard text.contains("\n") || text.contains("||") || text.contains("##") else {
            throw AdBlockError.notRuleList
        }
        return text
    }

    private func convert(rulesText: String) async throws -> ConvertedRules {
        let text = rulesText
        let result = try await Task.detached(priority: .utility) {
            var contiguousText = text
            contiguousText.makeContiguousUTF8()
            let lines = contiguousText.split(whereSeparator: \.isNewline).map(String.init)
            let safariVersion = SafariVersion.autodetect()
            let conversion = ContentBlockerConverter().convertArray(
                rules: lines,
                safariVersion: safariVersion,
                advancedBlocking: false,
                maxJsonSizeBytes: nil,
                progress: nil
            )

            guard conversion.safariRulesCount > 0 else { throw AdBlockError.noConvertibleRules }
            let rules = try JSONDecoder().decode([BlockerEntry].self, from: Data(conversion.safariRulesJSON.utf8))
            let adjusted = Self.rulesProtectingMainFrame(rules, safariVersion: safariVersion)
            guard !adjusted.rules.isEmpty else { throw AdBlockError.noConvertibleRules }

            return ConvertedRules(
                json: String(decoding: try JSONEncoder().encode(adjusted.rules), as: UTF8.self),
                sourceRulesCount: conversion.sourceRulesCount,
                safariRulesCount: adjusted.rules.count,
                errorsCount: conversion.errorsCount,
                discardedRulesCount: conversion.discardedSafariRules + adjusted.discarded
            )
        }.value

        return result
    }

    private nonisolated static func rulesProtectingMainFrame(
        _ rules: [BlockerEntry],
        safariVersion: SafariVersion
    ) -> (rules: [BlockerEntry], discarded: Int) {
        let subresourceTypes = [
            "image", "style-sheet", "script", "font", "raw", "svg-document", "media",
            "popup", "ping", "fetch", "websocket", "csp-report", "other"
        ]
        let documentTypes = ["document", "top-document"]
        var adjusted: [BlockerEntry] = []
        adjusted.reserveCapacity(rules.count)
        var extraRuleSlots = max(0, safariVersion.rulesLimit - rules.count)
        var discarded = 0

        for rule in rules {
            if rule.action.type != "block" || rule.trigger.loadContext == ["child-frame"] {
                adjusted.append(rule)
                continue
            }

            let types = rule.trigger.resourceType ?? subresourceTypes + ["document"]
            var remainingTypes = types.filter { !documentTypes.contains($0) }
            let canBlockChildDocument = types.contains("document") &&
                (rule.trigger.loadContext?.contains("child-frame") ?? true)
            let needsChildFrameRule = canBlockChildDocument && !safariVersion.isSafari26orGreater()
            if canBlockChildDocument && !needsChildFrameRule && !remainingTypes.contains("child-document") {
                remainingTypes.append("child-document")
            }

            if !remainingTypes.isEmpty {
                var resourceRule = rule
                resourceRule.trigger.resourceType = remainingTypes
                adjusted.append(resourceRule)
            }

            if needsChildFrameRule {
                // Older WebKit needs a separate rule to restrict document loads to iframes.
                guard remainingTypes.isEmpty || extraRuleSlots > 0 else {
                    discarded += 1
                    continue
                }
                var childFrameRule = rule
                childFrameRule.trigger.resourceType = ["document"]
                childFrameRule.trigger.loadContext = ["child-frame"]
                adjusted.append(childFrameRule)
                if !remainingTypes.isEmpty { extraRuleSlots -= 1 }
            } else if remainingTypes.isEmpty {
                extraRuleSlots += 1
                discarded += 1
            }
        }
        return (adjusted, discarded)
    }

    private func compile(json: String, identifier: String) async throws -> WKContentRuleList {
        try await withCheckedThrowingContinuation { continuation in
            WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: identifier,
                encodedContentRuleList: json
            ) { ruleList, error in
                if let ruleList {
                    continuation.resume(returning: ruleList)
                } else {
                    continuation.resume(throwing: error ?? AdBlockError.compilationFailed)
                }
            }
        }
    }

    private func validatedURL(from value: String) throws -> URL {
        guard let url = URL(string: value),
              url.scheme?.lowercased() == "https",
              url.host?.isEmpty == false else {
            throw AdBlockError.invalidURL
        }
        return url
    }

    private func saveSubscriptions() {
        if let data = try? JSONEncoder().encode(subscriptions) {
            defaults.set(data, forKey: StorageKey.subscriptions)
        }
    }

    private static func mergingBuiltInSubscriptions(
        into restored: [AdBlockSubscription]
    ) -> [AdBlockSubscription] {
        let builtInURLs = Set(builtInSubscriptions.map { $0.urlString.lowercased() })
        let existingByURL = Dictionary(
            restored.map { ($0.urlString.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let builtIns = zip(builtInSubscriptions, previousBuiltInURLs).map { builtIn, previousURL -> AdBlockSubscription in
            let previous = existingByURL[previousURL].flatMap { $0.isBuiltIn ? $0 : nil }
            guard let existing = existingByURL[builtIn.urlString.lowercased()] ?? previous else {
                return builtIn
            }
            return AdBlockSubscription(
                id: existing.id,
                name: builtIn.name,
                urlString: builtIn.urlString,
                isEnabled: existing.isEnabled,
                isBuiltIn: true
            )
        }
        let custom = restored.filter {
            !$0.isBuiltIn && !builtInURLs.contains($0.urlString.lowercased())
        }
        return builtIns + custom
    }

    private func saveCacheMetadata() {
        if let data = try? JSONEncoder().encode(cacheMetadata) {
            defaults.set(data, forKey: StorageKey.cacheMetadata)
        }
    }

    private func persistCompilationState() {
        defaults.set(activeRuleListIdentifier, forKey: StorageKey.activeRuleListIdentifier)
        defaults.set(lastUpdatedAt, forKey: StorageKey.lastUpdatedAt)
        defaults.set(sourceRulesCount, forKey: StorageKey.sourceRulesCount)
        defaults.set(safariRulesCount, forKey: StorageKey.safariRulesCount)
        defaults.set(conversionErrorsCount, forKey: StorageKey.conversionErrorsCount)
        defaults.set(discardedRulesCount, forKey: StorageKey.discardedRulesCount)
    }

    private func setConfigurationNeedsUpdate(_ needsUpdate: Bool) {
        configurationNeedsUpdate = needsUpdate
        defaults.set(needsUpdate, forKey: StorageKey.configurationNeedsUpdate)
    }

    private func clearActiveRules() {
        let previousIdentifier = activeRuleListIdentifier
        activeRuleListIdentifier = nil
        sourceRulesCount = 0
        safariRulesCount = 0
        conversionErrorsCount = 0
        discardedRulesCount = 0
        lastUpdatedAt = nil
        updateState = .idle
        defaults.removeObject(forKey: StorageKey.activeRuleListIdentifier)
        defaults.removeObject(forKey: StorageKey.lastUpdatedAt)
        defaults.set(0, forKey: StorageKey.sourceRulesCount)
        defaults.set(0, forKey: StorageKey.safariRulesCount)
        defaults.set(0, forKey: StorageKey.conversionErrorsCount)
        defaults.set(0, forKey: StorageKey.discardedRulesCount)
        ruleRevision += 1

        if let previousIdentifier {
            Task {
                try? await WKContentRuleListStore.default().removeContentRuleList(forIdentifier: previousIdentifier)
            }
        }
    }

    private func saveRawRules(_ data: Data, for id: UUID) throws {
        let directory = try cacheDirectoryURL()
        try data.write(to: directory.appendingPathComponent("\(id.uuidString).txt"), options: .atomic)
    }

    private func cacheFileURL(for id: UUID) -> URL {
        let base = (try? cacheDirectoryURL()) ?? fileManager.temporaryDirectory
        return base.appendingPathComponent("\(id.uuidString).txt")
    }

    private func cacheDirectoryURL() throws -> URL {
        let base = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let directory = base.appendingPathComponent("AdBlockRules", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}

private enum AdBlockError: LocalizedError {
    case invalidURL
    case duplicateSubscription
    case invalidResponse
    case httpStatus(Int)
    case downloadTooLarge
    case receivedWebPage
    case invalidEncoding
    case notRuleList
    case noConvertibleRules
    case compilationFailed

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return String(localized: "Enter a valid HTTPS link to a raw rule file.")
        case .duplicateSubscription:
            return String(localized: "This subscription already exists.")
        case .invalidResponse:
            return String(localized: "The rules server returned an invalid response.")
        case .httpStatus(let status):
            return String(localized: "Couldn’t download rules (HTTP \(String(status))).")
        case .downloadTooLarge:
            return String(localized: "Each rule file must be 12 MB or smaller.")
        case .receivedWebPage:
            return String(localized: "This link opens a web page. Use a direct link to the raw rule file.")
        case .invalidEncoding:
            return String(localized: "The rule file must use UTF-8 encoding.")
        case .notRuleList:
            return String(localized: "The downloaded file doesn’t look like an AdGuard or EasyList rule list.")
        case .noConvertibleRules:
            return String(localized: "No rules could be converted to WebKit format.")
        case .compilationFailed:
            return String(localized: "Couldn’t compile WebKit rules.")
        }
    }
}
