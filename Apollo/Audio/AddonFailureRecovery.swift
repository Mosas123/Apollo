import Foundation

// Scope: direct add-on music IDs, not catalogue matching or live radio.
struct AddonRecoveryQuality: Equatable, Sendable {
    let badge: String?
    let lossless: String?

    var requiresLossless: Bool { lossless != nil || badge == "Lossless" }

    func accepts(badge next: String?, lossless nextLossless: String?, mime: String) -> Bool {
        if badge == "Dolby Atmos" {
            return next == "Dolby Atmos" && nextLossless == nil
        }
        if requiresLossless {
            guard next == "Lossless", let nextLossless,
                  mime.lowercased().split(separator: ";").first == "audio/flac" else { return false }
            if lossless?.contains("Hi-Res") == true { return nextLossless.contains("Hi-Res") }
            if lossless?.contains("CD") == true { return nextLossless.contains("CD") || nextLossless.contains("Hi-Res") }
            return true
        }
        if badge == "High" { return next == "High" || next == "Lossless" }
        return badge == "Standard" && (next == "Standard" || next == "High" || next == "Lossless")
    }
}

struct AddonRecoveryTicket: Equatable, Sendable {
    let videoId: String
    let generation: Int
    let token: UUID
    let quality: AddonRecoveryQuality
}

struct AddonFailureRecovery: Sendable {
    enum Phase: Equatable, Sendable { case draining, ready, resolving, loaded }
    let videoId: String
    let generation: Int
    var quality: AddonRecoveryQuality
    private(set) var phase: Phase = .draining
    private(set) var automaticUsed = false
    private(set) var manualRequested = false
    private(set) var token: UUID?

    func matches(_ id: String?, _ gen: Int) -> Bool { id == videoId && gen == generation }

    mutating func failAgain(quality: AddonRecoveryQuality) {
        // A failed attempt may not relax the quality requirement.
        if phase == .loaded { self.quality = quality }
        phase = .draining
        token = nil
        manualRequested = false
    }

    mutating func requestManualWhileDraining() {
        if phase == .draining { manualRequested = true }
    }

    mutating func finishDrain() -> Bool {
        guard phase == .draining else { return false }
        phase = .ready
        let requested = manualRequested
        manualRequested = false
        return requested
    }

    mutating func begin(explicit: Bool, permitted: Bool, token: UUID) -> AddonRecoveryTicket? {
        guard phase == .ready, permitted, explicit || !automaticUsed else { return nil }
        // Any dispatched attempt consumes the one automatic retry for this selection.
        automaticUsed = true
        phase = .resolving
        self.token = token
        return AddonRecoveryTicket(videoId: videoId, generation: generation, token: token, quality: quality)
    }

    func owns(_ ticket: AddonRecoveryTicket) -> Bool {
        phase == .resolving && matches(ticket.videoId, ticket.generation) && token == ticket.token
    }

    mutating func complete(_ ticket: AddonRecoveryTicket, loaded: Bool) {
        guard owns(ticket) else { return }
        phase = loaded ? .loaded : .ready
        token = nil
    }
}
