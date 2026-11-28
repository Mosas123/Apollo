import Foundation

@main
struct MusicAddonManifestChecks {
    static func main() {
        let publicURL = URL(string: "https://addon.example.com/abc/manifest.json")!
        precondition(MusicAddonPackage.validatedManifestURL(publicURL) != nil)

        let privateURL = URL(string: "https://192.168.1.5:8443/abc/manifest.json")!
        precondition(MusicAddonPackage.validatedManifestURL(privateURL) == nil)
        precondition(MusicAddonPackage.validatedManifestURL(
            privateURL, allowsLocalNetwork: true
        ) != nil)

        let localURL = URL(string: "https://tv.local/manifest.json")!
        precondition(MusicAddonPackage.validatedManifestURL(localURL) == nil)
        precondition(MusicAddonPackage.validatedManifestURL(
            localURL, allowsLocalNetwork: true
        ) != nil)

        let dotted = URL(string: "https://addon.example.com./manifest.json")!
        precondition(MusicAddonPackage.validatedManifestURL(dotted) == nil)

        let http = URL(string: "http://addon.example.com/manifest.json")!
        precondition(MusicAddonPackage.validatedManifestURL(http) == nil)

        print("MusicAddonManifestChecks passed")
    }
}
