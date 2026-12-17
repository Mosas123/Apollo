"""R8: three exact public Deezer metadata reads, no media or search."""
import jackboys_discography_probe as probe
from incident_recordings_probe import track


def main():
    probe.MAX_REQUESTS = 3
    for key in (3640140922, 3640140942, 3640140952):
        root = probe.fetch("/track/" + str(key))
        if root is None or probe.ident(root) != key:
            probe.emit("R8_LUX_INCONCLUSIVE", {"id": key})
            continue
        probe.emit("R8_LUX_DETAIL", track(root))
    print("R8_LUX_PROBE_COMPLETE requests=" + str(probe.used))


if __name__ == "__main__":
    main()
