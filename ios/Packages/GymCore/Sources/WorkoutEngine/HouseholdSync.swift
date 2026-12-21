import Foundation

/// What this phone last read or wrote of the household's plan, and what it still has to send (#1176). Kept on disk, so
/// changes made offline survive a refresh and a relaunch.
public struct HouseholdSync: Codable, Equatable, Sendable {
    public enum Step: Equatable, Sendable { case none, apply, push }

    public private(set) var household: String?
    /// Revision of the plan on this phone (last read or written).
    public var rev = 0
    /// The plan changed here and the server doesn't have it yet.
    public var planDirty = false
    /// Ticks not sent yet: grocery item → bought or not.
    public private(set) var ticks: [String: Bool] = [:]

    public init(household: String? = nil) { self.household = household }

    /// Takes a read of the household and says what to do with its plan. `byMe`: I wrote that revision (an answer that
    /// got lost). `mine`: I started the household, so my plan is the first one, never the partner's who just joined.
    public mutating func read(household id: String, rev server: Int, hasPlan: Bool, byMe: Bool, mine: Bool) -> Step {
        if household != id { self = HouseholdSync(household: id) }
        guard server >= rev else { return .none }
        guard hasPlan else {
            rev = server
            if server == 0 { planDirty = mine }
            return planDirty ? .push : .none
        }
        if server > rev {
            rev = server
            if planDirty && byMe { return .push }
            planDirty = false
            return .apply
        }
        return planDirty ? .push : .none
    }

    public mutating func tick(_ on: Set<String>, off: Set<String>) {
        for i in on { ticks[i] = true }
        for i in off { ticks[i] = false }
    }

    /// The server's ticks with mine still on their way on top.
    public func bought(_ server: Set<String>) -> Set<String> {
        server.union(ticks.filter(\.value).keys).subtracting(ticks.filter { !$0.value }.keys)
    }

    /// `batch` arrived; one changed again meanwhile stays to be sent.
    public mutating func sent(_ batch: [String: Bool]) {
        for (i, on) in batch where ticks[i] == on { ticks[i] = nil }
    }
}
