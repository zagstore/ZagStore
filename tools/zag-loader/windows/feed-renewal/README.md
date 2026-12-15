# Windows update feed renewal

Zag Loader for Windows checks `https://zagloader.zagstore.app/updates/stable/windows-x64/release.json`. The feed is signed with the Ed25519 key `zlw-2571e55c8e90` (Keychain account `zag-loader-windows-release-v1` on the release Mac), and it is valid for at most 7 days so that an old or stolen feed stops working quickly. It therefore has to be re-signed regularly. Renewal keeps the release and package digests and changes only the sequence number and validity window.

## Who holds what

| Where | Holds | Can do |
| --- | --- | --- |
| Release Mac | The signing key (Keychain), and the SSH key `~/.ssh/zag-loader-feed-renewal` | Sign feeds; publish them through the receiver |
| Server, account `zagfeed` | No key. `windows-feed-receiver.py` and the client verifier shipped in 1.2.1 | Accept a signed feed (`publish`), show the live one (`status`), check it (`monitor`) |
| nginx | Serves `/var/lib/zag-loader-feed/current/release.json` read-only | Nothing else |
| WordPress | Reads the public feed URL | Shows an expiry alert to administrators |

The SSH key only works for `zagfeed`, whose forced command is the receiver. It has no shell, TTY or forwarding. Anyone holding the SSH key can only publish feeds that the signing key has already signed.

## What the receiver accepts

A feed is accepted only if all of these hold:

- the client verifier in the shipped package accepts it: pinned key, schema, release channel, windows/x64, update-host URLs, at most 7 days' validity;
- it was signed within the last 6 hours;
- it is valid for at least another 24 hours;
- its sequence is higher than every feed accepted before (recorded in `state.json`, plus the live feed);
- its version is not older than the live one;
- both packages it names are on the server with the signed size and SHA-256.

The receiver keeps every accepted feed in `history/`. It writes the new feed to a temporary file, fsyncs it and renames it over `current/release.json`, so clients see either the old feed or the new one, never a partial file. A lock makes concurrent publications safe: only one of two feeds with the same sequence can win.

## Schedule, monitoring and alerts

- **Renewal.** The LaunchAgent `app.zagstore.loader.windows-feed-renewal` runs at 09:15, at 21:15 and at login. It renews when under 96 hours remain, so renewals happen about every 3 days and the Mac can be off for about 3 days without the feed expiring.
- **Alerts on the Mac.** Any failure shows a macOS notification and exits non-zero: the server can't be reached, the server refuses the feed, the public URL doesn't serve the new bytes, the server's sequence is behind this Mac's record, or under 72 hours remain. Every run appends a JSON line to `~/Library/Logs/zag-loader-windows-feed.log`.
- **Alerts on the server.** The `zag-loader-windows-feed-monitor.timer` unit runs every 6 hours. It fails, and appears in `systemctl --failed`, if the live feed is invalid or expires within 48 hours.
- **Alerts in WordPress.** The Zag Loader dashboard warns administrators when the public feed expires within 72 hours, and shows an error once it has expired or can't be fetched.

If the feed does expire, Windows copies report that they can't check for updates; they never install anything unverified. The next renewal recovers, because the receiver accepts a fresh feed with a higher sequence even after expiry.

## Commands

The Mac reaches the server as `zag-loader-feed`, a `Host` entry in `~/.ssh/config` that `install-renewal-agent.sh` adds from `ZAG_FEED_HOSTNAME` (the server's origin address, which is not published).

```sh
# Install on the release Mac. Load only once the feed is live (publication step 5).
tools/zag-loader/windows/feed-renewal/install-renewal-agent.sh --load

# First publication: renew the staged template (sequence 1) to sequence 2 and publish it.
python3 -I tools/zag-loader/windows/feed-renewal/renew-publish-windows-feed.py --initial STAGE/updates/windows-x64/release.json

# Manual renewal now, or a check that signs and verifies without publishing
python3 -I tools/zag-loader/windows/feed-renewal/renew-publish-windows-feed.py --force
python3 -I tools/zag-loader/windows/feed-renewal/renew-publish-windows-feed.py --force --dry-run

# Server
ssh -i ~/.ssh/zag-loader-feed-renewal zagfeed@zag-loader-feed status
sudo systemctl status zag-loader-windows-feed-monitor.service
```

A new release (for example 1.2.2) is signed with `publish-windows-update.py`, using a sequence higher than the live one, and published with the same receiver. Renewal then continues from it.

## Tests

`test-windows-feed-receiver.py` runs the receiver against the signed production feed and 33 cases signed with a throwaway key, including replay, equal and lower sequences, downgrade, tampering, expiry, freshness, wrong channel or architecture, missing or altered packages, size limits, command injection through SSH, concurrency and monitoring. The renewal script was run against a test receiver on the server, both from a shell and under launchd, signing with the production Keychain key unattended (sequences 2 and 3, deleted afterwards). Its failure paths, a server sequence behind the local record and an unreachable receiver, both raised alerts and exited non-zero.
