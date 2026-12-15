# Explicit source configuration for the consolidated Apollo beta

The normal catalogue uses the existing fixed public read-only Deezer route
policy without manual setup. Actual provider refusals and rate limits stop
the session, and there is no fallback to alternate authentication. The optional
metadata configuration is only a narrowing restriction, not an access grant.

Audio is separate: the existing exact host transport configuration is still
required until it can be replaced with provider-bound automatic admission
without weakening identity, URL or transport checks. The build does not infer
authorization from publicly reachable URLs, installed add-ons, or successful requests.

Provide an externally reviewed, **nonsecret** property-list file through the
absolute path environment variable `APOLLO_APPROVED_SCOPE_PLIST`. Only four
keys are accepted. Metadata is an array of exact route names from
`DeezerNativeTransportPolicy.publicDevelopmentEndpoints`. Audio scopes are
dictionaries of source identifiers to exact lowercase DNS hostnames:

- `ApolloApprovedDeezerMetadataRoutes`
- `ApolloApprovedAudioHosts` (finite acquisition scope)
- `ApolloApprovedDirectAudioHosts` (reviewed direct-renderer transport contract,
  subset of finite source scope)
- `ApolloApprovedOfflineAudioHosts` (reviewed permission to retain bytes,
  subset of finite source scope)

Source identifiers are `apolloTube`, `jioSaavn`, or
`addon:` followed by the SHA-256 of the exact enabled installation key.
Never put actual credentials, signed URLs or raw manifest keys in this file.
Use actual documented approvals only. The script validates the shape and
subset relations, not legal or contractual permission. If a metadata restriction is supplied with audio scopes, it must include
trackDetail; otherwise the fixed default route policy already includes it. No wildcard, local host, IP literal or arbitrary domain is
inferred. With no input file the built app has all four keys removed and the normal
metadata client continues to use its fixed read-only routes. An explicitly
empty metadata restriction is preserved as a block on all catalogue routes.

`build_ipa.sh` applies the validated configuration to the unsigned built
product before the binary audit or packaging. The compile-only workflow
continues to use an empty configuration; no IPA is created by that job.

Strict online CD/HiFi, Hi-Res and Atmos still use the previous finite inspected
route until the pinned engine can prepare one reusable remote source before
playback and expose verified source format/transport details. The current
engine's public load begins playback, MediaProbe does not provide bit depth
or a reusable prepared handle, and redirect enforcement is not exposed.
A configuration file cannot remove those technical limitations.
