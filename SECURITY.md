# Security

Reach lets a phone see and control a Mac, so security problems matter a lot here. Thank you for reporting them
carefully.

## Reporting a problem

Please **don't open a public issue**. Report it privately instead:
[Security › Report a vulnerability](https://github.com/clintOnSky/reach/security/advisories/new). Only the maintainer
can see the report.

Say what an attacker could do, what they need (same Wi-Fi, a paired phone, physical access…), and the steps to show
it. This is a personal project maintained in spare time, so replies are best-effort. You'll get an answer and credit
in the fix's release notes, unless you'd rather not be named.

## What's in scope

- Pairing and the phone tokens, and anything that gets past them
- The HTTPS server, the WebSocket and the `/api` endpoints
- The local certificate authority Reach creates and asks phones to trust
- Installing and removing the "Reach Microphone" audio driver (which needs an administrator password)
- Anything that lets a phone act on the Mac when "Let phones control this Mac" is off

Only the latest release gets fixes.
