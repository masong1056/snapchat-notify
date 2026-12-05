public struct NoticeDismissals {
    private var dismissed: [String: String] = [:]

    public init() {}

    public func isDismissed(_ key: String, signature: String) -> Bool {
        dismissed[key] == signature
    }

    public mutating func dismiss(_ key: String, signature: String) {
        dismissed[key] = signature
    }

    public mutating func reconcile(_ active: [String: String]) {
        dismissed = dismissed.filter { active[$0.key] == $0.value }
    }

    public mutating func showAll() {
        dismissed.removeAll()
    }

    public var hasDismissed: Bool { !dismissed.isEmpty }
}
