#!/bin/bash
# Install the Windows feed renewal on the release Mac (the Mac whose Keychain holds
# zag-loader-windows-release-v1). Copies the tools out of the source tree, so the
# job does not depend on a checkout, and installs the LaunchAgent.
#
#   install-renewal-agent.sh            install files and print the SSH public key for the server
#   install-renewal-agent.sh --load     also start the LaunchAgent (only once the feed is live)
#   install-renewal-agent.sh --unload   stop and remove the LaunchAgent
set -Eeuo pipefail
SRC="$(cd "$(dirname "$0")/../../.." && pwd)"      # tools/zag-loader/windows/feed-renewal -> repo/tools/..
ROOT="$(cd "$SRC/.." && pwd)"
DIR="$HOME/Library/Application Support/Zag Loader Release/windows-feed-renewal"
PLIST="$HOME/Library/LaunchAgents/app.zagstore.loader.windows-feed-renewal.plist"
LABEL="gui/$(id -u)/app.zagstore.loader.windows-feed-renewal"
if [[ "${1:-}" == --unload ]]; then
    launchctl bootout "$LABEL" 2>/dev/null || true; rm -f "$PLIST"; echo "Renewal agent removed."; exit 0
fi
KEY="$HOME/.ssh/zag-loader-feed-renewal"
if ! grep -q '^Host zag-loader-feed$' "$HOME/.ssh/config" 2>/dev/null; then
    [[ -n "${ZAG_FEED_HOSTNAME:-}" ]] || { echo "Set ZAG_FEED_HOSTNAME to the server's origin address" >&2; exit 1; }
    printf '\nHost zag-loader-feed\n    HostName %s\n    User zagfeed\n    IdentityFile %s\n    IdentitiesOnly yes\n' "$ZAG_FEED_HOSTNAME" "$KEY" >> "$HOME/.ssh/config"
fi
[[ -f "$KEY" ]] || ssh-keygen -q -t ed25519 -N '' -C zag-loader-feed-renewal -f "$KEY"
chmod 600 "$KEY"
rm -rf "$DIR.new"; mkdir -p "$DIR.new/tools/zag-loader/windows/feed-renewal"
for f in windows_update.py windows_release.py windows_credentials.py; do cp "$ROOT/tools/zag-loader/$f" "$DIR.new/tools/zag-loader/"; done
for f in renew-windows-update-feed.py zag-windows-update-key.swift; do cp "$ROOT/tools/zag-loader/windows/$f" "$DIR.new/tools/zag-loader/windows/"; done
cp "$ROOT/tools/zag-loader/windows/feed-renewal/renew-publish-windows-feed.py" "$DIR.new/tools/zag-loader/windows/feed-renewal/"
git -C "$ROOT" rev-parse HEAD > "$DIR.new/SOURCE-REVISION" 2>/dev/null || true
rm -rf "$DIR"; mv "$DIR.new" "$DIR"
mkdir -p "$HOME/Library/LaunchAgents"
sed -e "s#__DIR__#$DIR#g; s#__HOME__#$HOME#g" "$ROOT/tools/zag-loader/windows/feed-renewal/app.zagstore.loader.windows-feed-renewal.plist" > "$PLIST"
plutil -lint "$PLIST" >/dev/null
echo "Installed: $DIR"
echo "Server key line (/etc/ssh/authorized_keys/zagfeed):"
echo "restrict $(cut -d' ' -f1,2 "$KEY.pub") zag-loader-feed-renewal"
if [[ "${1:-}" == --load ]]; then
    launchctl bootout "$LABEL" 2>/dev/null || true
    launchctl bootstrap "gui/$(id -u)" "$PLIST"
    echo "Renewal agent loaded; first run now (see ~/Library/Logs/zag-loader-windows-feed.log)."
fi
