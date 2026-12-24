# Security

## Reporting a vulnerability

Please use a [private security advisory](https://github.com/wu-yifan-design/midas-agent/security/advisories/new)
on this repository. Do not file a public issue for an unfixed vulnerability, and do not include API
keys, Keychain dumps, or an activity log.

If you cannot open an advisory, open an issue that describes the impact without a working recipe,
and we will follow up in private.

## What to expect

Midas drives other apps with the Accessibility permission you grant it, and it sends the visible
text of the window you point at (and a screenshot, when that window has no readable controls) to
the model provider you chose. That is the product, not a leak. A vulnerability is a way that
happens without the action you asked for, a way a password field or an excluded app is read or
typed into, a way a declined or money-related action runs anyway, or a way a key or the activity
log leaves the Mac.

The activity log at `~/Library/Logs/Midas/activity.jsonl` stays on this Mac and contains commands
and what was typed. Treat a copy of it as private.

Local agents can reach Midas only after you turn on **Allow local agents**. The socket is readable
only by your user account. An agent still cannot skip a confirmation, read a password field, or
touch an excluded app.

Keys are read from that provider's environment variable, then from the Keychain item for the saved
provider (`api-key.<provider id>` on the service `com.midas.prototype`). They are not written into
the app bundle or the repository.

## Release builds

Disk images from GitHub Releases are ad-hoc signed until a Developer ID notarization is added.
Gatekeeper will warn. Homebrew installs the same image and leaves the download quarantine in place.
If macOS blocks the app, open System Settings → Privacy & Security and choose Open Anyway
(macOS may ask for an administrator password), or run `xattr -cr /Applications/Midas.app`. That warning is expected. An ad-hoc signature also means macOS
will ask for Accessibility, Microphone, and Speech Recognition again after each newly signed build.

A build you make yourself with `./build.sh` uses a self-signed "Midas Local Signing" certificate
on that Mac so those grants survive rebuilds. It is not a notarized identity.
