// Isolated laboratory: one actor owns cache epochs, requests and dispatch.
import Foundation

actor FinalSourceDispatchOwner {
    struct Handle: Sendable, Equatable {
        fileprivate let owner: UUID
        fileprivate let serial: UInt64
        fileprivate let epoch: UInt64
        fileprivate let intent: Int
    }
    private let identity = UUID()
    private var serial: UInt64 = 0
    private var epoch: UInt64 = 0
    private var intent: Int?
    private var active: Handle?
    private var completed = false
    private var gate = FinalSourceAuthorization()
    private var candidateOwner = SourceCandidateOwner()

    func begin(_ generation: Int) {
        guard generation >= 0, intent.map({ generation > $0 }) ?? true else { return }
        intent = generation
        active = nil
        candidateOwner.invalidate()
        gate.begin(intent: generation)
    }

    func replaceCache() {
        active = nil
        candidateOwner.invalidate()
        if epoch < UInt64.max { epoch += 1 }
    }

    func issue(identity: String, provider: String, quality: String, url: String,
               generation: Int) -> Handle? {
        guard intent == generation, epoch > 0, epoch < UInt64.max,
              serial < UInt64.max, gate.allowsFallback(url: url, intent: generation)
        else { return nil }
        active = nil
        guard candidateOwner.issue(entry: .init(identity: identity, provider: provider,
                  quality: ConfirmedSourceHistory.Quality.declared(quality)), url: url) != nil
        else { return nil }
        serial += 1
        let handle = Handle(owner: self.identity, serial: serial, epoch: epoch, intent: generation)
        active = handle
        completed = false
        return handle
    }

    func complete(_ handle: Handle, reachable: Bool, checkedAt: Double) -> Bool {
        guard active == handle, !completed, let candidate = candidateOwner.current else { return false }
        completed = true
        guard let receipt = candidateOwner.receipt(for: candidate, intent: handle.intent,
                   currentIntent: handle.intent, checkedAt: checkedAt, reachable: reachable,
                   cancelled: Task.isCancelled) else {
            gate.reject(url: candidate.url, intent: handle.intent)
            active = nil
            candidateOwner.invalidate()
            return false
        }
        gate.stage(.init(receipt: receipt, cacheRevision: handle.epoch,
                         requestSerial: handle.serial), intent: handle.intent)
        return gate.pending?.requestSerial == handle.serial
    }

    func cancel(_ handle: Handle) {
        guard active == handle else { return }
        active = nil
        candidateOwner.invalidate()
    }

    func dispatch(_ handle: Handle, url: String, now: Double,
                  preferenceAllows: Bool = true) -> Bool {
        guard active == handle, completed, let candidate = candidateOwner.current else { return false }
        active = nil
        candidateOwner.invalidate()
        return gate.consume(current: candidate, cacheRevision: epoch,
                    requestSerial: handle.serial, intent: handle.intent,
                    currentIntent: intent ?? -1, finalURL: url,
                    preferenceAllows: preferenceAllows, cacheAge: 0, cacheTTL: 240,
                    now: now, cancelled: Task.isCancelled)
    }
}
