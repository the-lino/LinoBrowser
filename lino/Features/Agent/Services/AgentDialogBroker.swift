import Foundation

@MainActor
final class AgentDialogBroker {
    static let shared = AgentDialogBroker()

    nonisolated static let defaultPendingTimeoutSeconds: TimeInterval = 30

    private struct ArmedRule {
        let accept: Bool
        let promptText: String?
    }

    private final class PendingEntry {
        let dialog: AgentPendingDialog
        var resolve: ((Bool, String?) -> Void)?
        var timeoutTask: Task<Void, Never>?

        init(dialog: AgentPendingDialog, resolve: @escaping (Bool, String?) -> Void) {
            self.dialog = dialog
            self.resolve = resolve
        }

        func complete(accept: Bool, promptText: String?) {
            timeoutTask?.cancel()
            timeoutTask = nil
            guard let handler = resolve else { return }
            resolve = nil
            handler(accept, promptText)
        }
    }

    private var pendingByTab: [UUID: PendingEntry] = [:]
    private var armedRuleByTab: [UUID: ArmedRule] = [:]
    private var armedUploadByTab: [UUID: [URL]] = [:]
    private var abortedBatchByTab: [UUID: String] = [:]
    private var recentAlertsByTab: [UUID: [String]] = [:]
    private var dialogWaiters: [UUID: [UUID: CheckedContinuation<AgentPendingDialog?, Never>]] = [:]

    private init() {}

    // MARK: - Notices & Upload Arming

    func recordNotice(tabID: UUID, message: String) {
        appendAlert(tabID: tabID, entry: sanitizeMessage(message))
    }

    func armUpload(tabID: UUID, urls: [URL]) {
        armedUploadByTab[tabID] = urls
    }

    func consumeArmedUpload(for tabID: UUID) -> [URL]? {
        armedUploadByTab.removeValue(forKey: tabID)
    }

    func clearArmedUpload(for tabID: UUID) {
        armedUploadByTab.removeValue(forKey: tabID)
    }

    func recordInterruptedBatch(tabID: UUID, batchID: String) {
        abortedBatchByTab[tabID] = batchID
    }

    func consumeInterruptedBatch(for tabID: UUID) -> String? {
        abortedBatchByTab.removeValue(forKey: tabID)
    }

    // MARK: - Interception from TabBrowserPageDelegate

    func handleAlert(tabID: UUID, message: String) {
        appendAlert(tabID: tabID, entry: "alert: \(sanitizeMessage(message))")
    }

    func handleConfirm(
        tabID: UUID,
        message: String,
        timeoutSeconds: TimeInterval = AgentDialogBroker.defaultPendingTimeoutSeconds,
        completion: @escaping (Bool) -> Void
    ) {
        if let armed = armedRuleByTab.removeValue(forKey: tabID) {
            appendAlert(tabID: tabID, entry: "confirm (\(armed.accept ? "accepted" : "dismissed")): \(sanitizeMessage(message))")
            completion(armed.accept)
            return
        }

        let dialog = AgentPendingDialog(
            id: "d_" + String(UUID().uuidString.prefix(6)).lowercased(),
            kind: "confirm",
            message: sanitizeMessage(message),
            defaultText: nil
        )
        enqueuePending(tabID: tabID, dialog: dialog, timeoutSeconds: timeoutSeconds) { accept, _ in
            completion(accept)
        }
    }

    func handlePrompt(
        tabID: UUID,
        prompt: String,
        defaultText: String?,
        timeoutSeconds: TimeInterval = AgentDialogBroker.defaultPendingTimeoutSeconds,
        completion: @escaping (String?) -> Void
    ) {
        if let armed = armedRuleByTab.removeValue(forKey: tabID) {
            let reply = armed.accept ? (armed.promptText ?? defaultText ?? "") : nil
            appendAlert(tabID: tabID, entry: "prompt (\(armed.accept ? "accepted" : "dismissed")): \(sanitizeMessage(prompt))")
            completion(reply)
            return
        }

        let dialog = AgentPendingDialog(
            id: "d_" + String(UUID().uuidString.prefix(6)).lowercased(),
            kind: "prompt",
            message: sanitizeMessage(prompt),
            defaultText: defaultText
        )
        enqueuePending(tabID: tabID, dialog: dialog, timeoutSeconds: timeoutSeconds) { accept, text in
            completion(accept ? (text ?? defaultText ?? "") : nil)
        }
    }

    // MARK: - Agent Control API

    func armNext(tabID: UUID, accept: Bool, promptText: String? = nil) {
        armedRuleByTab[tabID] = ArmedRule(accept: accept, promptText: promptText)
    }

    func pendingDialog(for tabID: UUID) -> AgentPendingDialog? {
        pendingByTab[tabID]?.dialog
    }

    @discardableResult
    func respond(tabID: UUID, accept: Bool, promptText: String? = nil) -> AgentPendingDialog? {
        guard let entry = pendingByTab.removeValue(forKey: tabID) else {
            return nil
        }
        let dialog = entry.dialog
        entry.complete(accept: accept, promptText: promptText)
        return dialog
    }

    func consumeRecentAlerts(for tabID: UUID) -> [String] {
        recentAlertsByTab.removeValue(forKey: tabID) ?? []
    }

    func peekRecentAlerts(for tabID: UUID) -> [String] {
        recentAlertsByTab[tabID] ?? []
    }

    func cancelPending(for tabID: UUID) {
        if let entry = pendingByTab.removeValue(forKey: tabID) {
            entry.complete(accept: false, promptText: nil)
        }
        armedRuleByTab.removeValue(forKey: tabID)
        armedUploadByTab.removeValue(forKey: tabID)
        abortedBatchByTab.removeValue(forKey: tabID)
        recentAlertsByTab.removeValue(forKey: tabID)
        notifyWaiters(tabID: tabID, dialog: nil)
    }

    /// Registers a one-shot waiter that resumes if a confirm/prompt dialog opens for `tabID`.
    /// Call `cancelWaiter(tabID:waiterID:)` when the raced action completes without a dialog.
    func registerDialogWaiter(
        for tabID: UUID,
        waiterID: UUID,
        continuation: CheckedContinuation<AgentPendingDialog?, Never>
    ) {
        if let existing = pendingByTab[tabID]?.dialog {
            continuation.resume(returning: existing)
            return
        }
        dialogWaiters[tabID, default: [:]][waiterID] = continuation
    }

    func cancelDialogWaiter(for tabID: UUID, waiterID: UUID) {
        guard let cont = dialogWaiters[tabID]?.removeValue(forKey: waiterID) else { return }
        if dialogWaiters[tabID]?.isEmpty == true {
            dialogWaiters.removeValue(forKey: tabID)
        }
        cont.resume(returning: nil)
    }

    // MARK: - Private

    private func enqueuePending(
        tabID: UUID,
        dialog: AgentPendingDialog,
        timeoutSeconds: TimeInterval,
        resolve: @escaping (Bool, String?) -> Void
    ) {
        // Auto-dismiss any stale previous pending dialog on the same tab before replacing
        if let previous = pendingByTab.removeValue(forKey: tabID) {
            previous.complete(accept: false, promptText: nil)
        }

        let entry = PendingEntry(dialog: dialog, resolve: resolve)
        entry.timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0.2, timeoutSeconds)))
            guard !Task.isCancelled, let self else { return }
            if self.pendingByTab[tabID] === entry {
                self.pendingByTab.removeValue(forKey: tabID)
                self.appendAlert(tabID: tabID, entry: "\(dialog.kind) auto-dismissed after timeout: \(dialog.message)")
                entry.complete(accept: false, promptText: nil)
            }
        }
        pendingByTab[tabID] = entry
        notifyWaiters(tabID: tabID, dialog: dialog)
    }

    private func notifyWaiters(tabID: UUID, dialog: AgentPendingDialog?) {
        guard let waiters = dialogWaiters.removeValue(forKey: tabID) else { return }
        for cont in waiters.values {
            cont.resume(returning: dialog)
        }
    }

    private func appendAlert(tabID: UUID, entry: String) {
        var list = recentAlertsByTab[tabID] ?? []
        list.append(entry)
        if list.count > 10 {
            list.removeFirst(list.count - 10)
        }
        recentAlertsByTab[tabID] = list
    }

    private func sanitizeMessage(_ raw: String) -> String {
        let collapsed = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if collapsed.count > 240 {
            return String(collapsed.prefix(239)) + "…"
        }
        return collapsed
    }
}
