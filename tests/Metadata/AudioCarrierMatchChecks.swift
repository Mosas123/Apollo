import Foundation

/// A YouTube upload may only play a catalogue track when they share a
/// performer (bug: "Ahora y Siempre" by Quevedo played Rolando Laserie's).
@main
struct AudioCarrierMatchChecks {
    static func main() {
        let wanted = ["Quevedo", "Linton"]
        precondition(!TextMatch.sharePerformer(wanted, ["Rolando Laserie"]), "same title, other performer")
        precondition(TextMatch.sharePerformer(wanted, ["Quevedo - Topic"]), "auto-generated channel")
        precondition(TextMatch.sharePerformer(wanted, ["QuevedoVEVO"]), "VEVO channel")
        precondition(TextMatch.sharePerformer(["Quevedo, Linton"], ["Linton"]), "any credited act counts")
        precondition(TextMatch.sharePerformer(["Bad Bunny"], ["Bad Bunny & Jhayco"]), "joined credits")
        precondition(TextMatch.sharePerformer(["The Weeknd"], ["Weeknd"]), "leading 'the'")
        precondition(TextMatch.sharePerformer(["Beyoncé"], ["Beyonce"]), "diacritics fold")
        precondition(!TextMatch.sharePerformer(["Drake"], ["Drake Bell"]), "a one-word name never matches a longer one")
        precondition(!TextMatch.sharePerformer(["Quevedo"], []), "no credits fails closed")
        precondition(!TextMatch.sharePerformer(["Quevedo"], [""]), "empty credits fail closed")
        precondition(!TextMatch.sharePerformer([], ["Quevedo"]), "nothing wanted, nothing shared")
        precondition(TextMatch.performerActs(["KAROL G, Judeline, rusowsky"]) == ["karol g", "judeline", "rusowsky"])
        print("Audio carrier match checks passed")
    }
}
