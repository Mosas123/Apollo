import Foundation

// Minimal settings fixture, used only by the extracted actual search hint.
protocol SettingsOption {}
final class SettingsStore: @unchecked Sendable {
    static let shared = SettingsStore()
    var activeStreamingMode: MusicQualityMode = .lossless
    var activeStreamingPreferHiRes = false
    var preferAtmos = false
}

@main struct R7AddonQualityLab {
    static func check(_ condition: Bool, _ label: String) {
        precondition(condition, label)
        print("R7_QUALITY_PASS \(label)")
    }

    static func main() {
        let criteria = AddonSourceResolver.Criteria(title:"Track",artist:"Band",album:"Release",
            duration:200,isExplicit:false,isrc:"USAAA2600001",queries:[],canonicalArtists:["Band"],
            canonicalID:"deezer:track:3640140922")
        func row(_ id: String, title: String = "Track", artist: String = "Band",
                 hiRes: Bool = false, atmosOnly: Bool = false) -> AddonTrack {
            AddonTrack(installationKey:"fixture",type:"track",id:id,title:title,poster:nil,detail:nil,
                       artist:artist,album:"Release",durationSeconds:200,isAtmos:atmosOnly,
                       isHiRes:hiRes,isAtmosOnly:atmosOnly,isrc:"USAAA2600001")
        }
        let exact = row("hires",hiRes:true)
        let cd = row("cd")
        let atmosphere = row("atmos",atmosOnly:true)
        let wrong = row("wrong",artist:"Other",hiRes:true)
        let wrongVersion = row("live",title:"Track (Live)",hiRes:true)
        let rows = [exact,cd,atmosphere,wrong,wrongVersion]
        check(AddonSourceResolver.verified(exact,for:criteria),"Hi-Res flag is not an identity mismatch")
        check(!AddonSourceResolver.verified(wrong,for:criteria),"wrong performer still rejected")
        check(!AddonSourceResolver.verified(wrongVersion,for:criteria),"wrong version still rejected")

        let (search, reasons) = AddonSourceResolver.searchFilter(rows,criteria:criteria,preferAtmos:false,preferHiRes:false)
        check(Set(search.map(\.id)) == Set(["hires","cd","atmos"]),"search retains independently verified rows")
        check(reasons["quality"] == nil && reasons["performer"] == 1 && reasons["version"] == 1,"search reports actual identity rejection")
        let album = AddonSourceResolver.filterAlbumTracks(rows,criteria:criteria,preferAtmos:false,preferHiRes:false)
        check(Set(album.map(\.id)) == Set(["hires","cd","atmos"]),"album/cache keeps verified alternatives")
        check(!AddonSourceResolver.matchesEditionHint(exact,preferAtmos:false,preferHiRes:false),"advanced-only cached row cannot suppress text search")
        check(AddonSourceResolver.matchesEditionHint(cd,preferAtmos:false,preferHiRes:false),"plain cached row can avoid duplicate search")
        let plainScore = AddonSourceResolver.score(cd,criteria:criteria,preferAtmos:false,preferHiRes:false)
        check(plainScore > AddonSourceResolver.score(exact,criteria:criteria,preferAtmos:false,preferHiRes:false),"plain row first when identity ties")
        check(plainScore > AddonSourceResolver.score(atmosphere,criteria:criteria,preferAtmos:false,preferHiRes:false),"Atmos-only row remains reserve")
        check(AddonSourceResolver.score(exact,criteria:criteria,preferAtmos:false,preferHiRes:true) >
              AddonSourceResolver.score(cd,criteria:criteria,preferAtmos:false,preferHiRes:true),"Hi-Res opt-in keeps ranking preference")
        let legacy = AddonSourceResolver.Criteria(title:"Track",artist:"Band",album:"Release",duration:200,
            isExplicit:false,isrc:"USAAA2600001",queries:[],canonicalArtists:nil,canonicalID:nil)
        check(AddonSourceResolver.candidateRejection(exact,criteria:legacy,preferAtmos:false,preferHiRes:false) == "quality","legacy filter unchanged")
        let both = AddonSourceResolver.filterAlbumTracks(rows,criteria:criteria,preferAtmos:true,preferHiRes:true)
        check(Set(both.map(\.id)) == Set(["hires","cd","atmos"]),"opt-ins do not override identity")

        let high = AddonStream(kind:.url(URL(fileURLWithPath:"/fixture.m4a")),mimeType:"audio/mp4",
            bitrate:320_000,qualityTier:"High",sampleRateHz:44_100,bitDepth:16)
        let flac = AddonStream(kind:.url(URL(fileURLWithPath:"/fixture.flac")),mimeType:"audio/flac",
            bitrate:0,qualityTier:"Lossless",sampleRateHz:96_000,bitDepth:24,isHiRes:true)
        let standard = AddonStream(kind:.url(URL(fileURLWithPath:"/fixture.mp3")),mimeType:"audio/mpeg",
            bitrate:128_000,qualityTier:"Standard")
        let encrypted = AddonStream(kind:.url(URL(fileURLWithPath:"/fixture.m4a")),mimeType:"audio/mp4",
            bitrate:320_000,qualityTier:"High",isEncrypted:true)
        check(AddonStreamQualityPolicy.acceptsHighFallback(high),"hypothetical returned AAC 320 is permitted")
        check(!AddonStreamQualityPolicy.acceptsHighFallback(flac),"High still refuses actual Hi-Res FLAC")
        check(!AddonStreamQualityPolicy.acceptsHighFallback(encrypted),"encrypted stream refused")
        check(!AddonStreamQualityPolicy.acceptsHighFallback(standard),"High tier still refuses Standard; subsequent provider fallback remains separate")
        check(AddonStreamQualityPolicy(mode:.cd,preferHiRes:false,preferAtmos:false).accepts(
            AddonStream(kind:.url(URL(fileURLWithPath:"/fixture.flac")),mimeType:"audio/flac",
                bitrate:0,qualityTier:"Lossless",sampleRateHz:44_100,bitDepth:16)),"CD actual offer permitted")

        let settings = SettingsStore.shared
        check(AddonSearchQualityHint.item()?.value == "lossless","ordinary Lossless browse unchanged")
        check(AddonSearchQualityHint.item(requestedQuality:.high)?.value == "high","lossless miss explicitly searches High")
        settings.activeStreamingPreferHiRes = true
        check(AddonSearchQualityHint.item()?.value == "hires","ordinary Hi-Res browse unchanged")
        check(AddonSearchQualityHint.item(requestedQuality:.high)?.value == "high","Hi-Res miss explicitly searches High")
        settings.preferAtmos = true
        check(AddonSearchQualityHint.item()?.value == "max","ordinary both opt-ins browse unchanged")
        check(AddonSearchQualityHint.item(requestedQuality:.high)?.value == "high","MAX miss explicitly searches High")
        check(AddonSearchQualityHint.item(requestedQuality:.lossless)?.value == "lossless","explicit CD request overrides active MAX")
        settings.activeStreamingMode = .high
        check(AddonSearchQualityHint.item()?.value == "high","High setting already hints high")
        // No provider was contacted: offer fixtures demonstrate possible loss, not actual availability.
        print("R7_QUALITY_FIX_PASS providerNetwork=false playback=false")
    }
}
