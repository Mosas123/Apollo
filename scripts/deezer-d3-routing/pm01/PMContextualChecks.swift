import Foundation

enum PMContextualChecks {
    static func run() {
        let id = "USAAA2600001"
        func t(_ title: String, _ artists: [String] = ["Band"], code: String? = "USAAA2600001",
               duration: Int = 200, explicit: Bool? = false, kind: String = "studio") -> PMTrack {
            PMTrack(title:title,artists:artists,album:"Album",duration:duration,isrc:code,explicit:explicit,kind:kind)
        }
        let grant = PMRecordingAttestation(code:id,titles:["Song (DJ Extended Mix)","Song (DJ Remix)"],
            creditForms:[["Band"],["Singer"]],canonicalTitle:"Song (DJ Remix)",
            canonicalArtists:["Band","Singer"],provenance:["synthetic operator attestation"])
        let source = t("Song (DJ Extended Mix)")
        let candidate = t("Song (DJ Remix)",["Singer"])
        var checks = 0
        func verify(_ name: String, _ s: PMTrack, _ c: PMTrack, _ grants: [PMRecordingAttestation], _ expected: Bool) {
            precondition((PMContextualPrototype.evaluate(s,c,attestations:grants).verdict == .accept) == expected,name)
            checks += 1
        }
        verify("scoped proof",source,candidate,[grant],true)
        verify("no proof",source,candidate,[],false)
        verify("ambiguous proof",source,candidate,[grant,grant],false)
        verify("wrong code",source,t("Song (DJ Remix)",["Singer"],code:"USAAA2600002"),[grant],false)
        verify("missing code",source,t("Song (DJ Remix)",["Singer"],code:nil),[grant],false)
        verify("wrong artist",source,t("Song (DJ Remix)",["Other"]),[grant],false)
        verify("extra artist",source,t("Song (DJ Remix)",["Singer","Other"]),[grant],false)
        verify("wrong remix",source,t("Song (Other Remix)",["Singer"]),[grant],false)
        verify("omitted version",source,t("Song",["Singer"]),[grant],false)
        verify("duration conflict",source,t("Song (DJ Remix)",["Singer"],duration:211),[grant],false)
        verify("explicit conflict",source,t("Song (DJ Remix)",["Singer"],explicit:true),[grant],false)
        verify("video",source,t("Song (DJ Remix)",["Singer"],kind:"video"),[grant],false)
        verify("unknown type",source,t("Song (DJ Remix)",["Singer"],kind:"unknown"),[grant],false)
        verify("contextual title",t("Up and Up"),t("Up + Up"),[],true)
        verify("unconfirmed contextual title",t("Up and Up"),t("Up + Up",code:nil),[],false)
        verify("contextual wrong artist",t("Up and Up"),t("Up + Up",["Other"]),[],false)
        verify("HTML credit",t("Song",["Band & Crew"]),t("Song",["Band &amp; Crew"]),[],true)
        verify("collaboration missing guest",t("Song (with Guest)"),t("Song"),[],false)
        verify("instrumental",t("Song"),t("Song (Instrumental)"),[],false)
        precondition(PMContextualPrototype.decode("&amp;amp;") == "&amp;","decode exactly once")
        print("PM03_CONTEXTUAL_GUARDS_PASS checks=\(checks+1)")
    }
}
