import Foundation

@main
struct RendererAdmissionChecks {
    static func main() {
        var checks = 0
        for limit in 1...4 {
            for retained in 0...6 {
                for retiring in [false, true] {
                    for staged in [false, true] {
                        let expected = retained + (retiring ? 1 : 0) + (staged ? 1 : 0) < limit
                        precondition(RendererAdmissionPolicy.allowsAllocation(
                            retained: retained, pendingRetirement: retiring,
                            stagedReservation: staged, limit: limit) == expected)
                        checks += 1
                    }
                }
            }
        }
        precondition(!RendererAdmissionPolicy.allowsAllocation(retained: -1, pendingRetirement: false, stagedReservation: false, limit: 2))
        precondition(!RendererAdmissionPolicy.allowsAllocation(retained: 0, pendingRetirement: false, stagedReservation: false, limit: 0))
        precondition(!RendererAdmissionPolicy.allowsAllocation(retained: Int.max, pendingRetirement: true, stagedReservation: true, limit: Int.max))
        print("RENDERER_ADMISSION_PASS checks=\(checks + 3)")
    }
}
