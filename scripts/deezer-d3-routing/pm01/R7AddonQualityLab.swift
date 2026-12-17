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
        check(search.map(\.id) == ["cd"],"CURRENT search discards independently verified Hi-Res and Atmos-only rows")
        check(reasons["quality"] == 4,"CURRENT quality counter also hides wrong performer and version")
        let album = AddonSourceResolver.filterAlbumTracks(rows,criteria:criteria,preferAtmos:false,preferHiRes:false)
        check(album.map(\.id) == ["cd"],"CURRENT album/cache filter also discards before stream")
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
        check(!AddonStreamQualityPolicy.acceptsHighFallback(standard),"CURRENT addon High fallback refuses Standard")
        check(AddonStreamQualityPolicy(mode:.cd,preferHiRes:false,preferAtmos:false).accepts(
            AddonStream(kind:.url(URL(fileURLWithPath:"/fixture.flac")),mimeType:"audio/flac",
                bitrate:0,qualityTier:"Lossless",sampleRateHz:44_100,bitDepth:16)),"CD actual offer permitted")

        let settings = SettingsStore.shared
        check(AddonSearchQualityHint.item()?.value == "lossless","CURRENT selected Lossless still hints lossless during fallback")
        settings.activeStreamingPreferHiRes = true
        check(AddonSearchQualityHint.item()?.value == "hires","CURRENT selected Hi-Res still hints hires during fallback")
        settings.preferAtmos = true
        check(AddonSearchQualityHint.item()?.value == "max","CURRENT both opt-ins still hint max during fallback")
        settings.activeStreamingMode = .high
        check(AddonSearchQualityHint.item()?.value == "high","High setting already hints high")
        // No provider was contacted: offer fixtures demonstrate possible loss, not actual availability.
        print("R7_QUALITY_BASELINE_PASS providerNetwork=false playback=false")
    }
}
