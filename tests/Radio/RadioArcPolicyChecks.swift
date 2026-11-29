import Foundation

@main
struct RadioArcPolicyChecks {
    static func main() {
        let tuning = RadioTuning()
        let slots = RadioArcPolicy.slots(offset: 0, limit: 12, tuning: tuning)
        precondition(slots.count == 12)
        precondition(slots[0]?.intents.contains(.familiar) == true)
        precondition(slots[2]?.intents.contains(.popular) == true)
        precondition(slots[6]?.intents.contains(.discover) == true)
        precondition(slots[9]?.intents.contains(.discover) == true)
        precondition(slots[11] != nil)

        let afterArc = RadioArcPolicy.slots(offset: 12, limit: 5, tuning: tuning)
        precondition(afterArc.allSatisfy { $0 == nil })

        var exploratory = RadioTuning()
        exploratory.discovery = 0.9
        let discoverSlots = RadioArcPolicy.slots(offset: 2, limit: 4, tuning: exploratory)
        precondition(discoverSlots[0]?.intents.contains(.discover) == true)
        print("RadioArcPolicyChecks passed")
    }
}
