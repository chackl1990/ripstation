---
aliases:
  - Network access and sign-in
  - Login log
  - Reverse Proxy
  - IP-Sperren
tags:
  - ripstation/betrieb/netzwerk
---
# Network access and sign-in

[RipStation on GitHub](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/README.md) · [Documentation](README.md) · [Netzwerk und Anmeldung · DE](projektgedaechtnis/netzwerk.md) · [Recovery](#recovery)

RipStation uses one admin password for the dashboard and station API. A signed-in admin can control drives, browse files accessible to the station account and run configured programs. Restrict access to trusted devices and use HTTPS for remote access.

| I want to… | Where to go |
| --- | --- |
| Check a sign-in or act on its IP address | **History & logs → Login log** |
| Add, edit or remove whitelist entries | **Settings → Network & power → IP whitelist** |
| Block an address or release a lock | **Settings → Network & power → Access rules** |
| Verify the address RipStation sees | **Settings → Network & power → Your client IP** |
| Configure a trusted proxy, the listening port or LAN access | Open **Settings → Network & power** on the station PC |

## First sign-in and sessions

1. Open [http://127.0.0.1:8080/](http://127.0.0.1:8080/) directly on the station PC. Use the configured port if you changed it. First setup requires `127.0.0.1` or `localhost` without a proxy.
2. Enter and confirm a password of at least 12 characters. Choose **Set password and sign in**. RipStation saves a random salt and a PBKDF2-HMAC-SHA256 hash with 600,000 iterations in `config/admin.json`.
3. On other devices, use **Sign in** after enabling **LAN access**. Anyone who knows the password has the same admin privileges.

A normal session lasts up to **12 hours** and ends when RipStation restarts. On a trusted device, select **Stay signed in** during setup or sign-in. That browser profile can then reconnect after browser and station restarts for up to **90 days of inactivity**. During use, RipStation renews the expiry at most once an hour.

The browser holds a random session token in an `HttpOnly`, `SameSite=Strict` cookie. HTTPS sets the `Secure` flag when the proxy reports the original scheme. Only a verifier and expiry for each remembered session are stored in `config/sessions.json`. Use **Sign out** in the footer or **System controls** to revoke this browser's session. Running jobs continue. A [password reset](#recovery) revokes all sessions.

## Login log

Open **History & logs → Login log**, or use **Login log** in the network settings. The newest attempts appear first. Search for all or part of an IP address and choose **Successful** or **Failed** to narrow the results. The view shows up to 500 attempts, ten per page. It refreshes about every ten seconds while visible. Use **Refresh** for an immediate check.

| Column | Meaning |
| --- | --- |
| Date and time | Local date and time on the station when the sign-in finished, including the UTC offset at that time. The browser preserves this offset. |
| Client IP | The same address RipStation uses for access rules and failed attempts. **Your IP** identifies the address of the current request. |
| Result | **Successful** means RipStation issued a session. **Failed** includes wrong passwords and soft-locked attempts. **Initial setup** identifies a request to create the password. |
| Actions | Choose **Whitelist**, **Soft lock** or **Hard lock** and confirm the displayed IP. The rule takes effect immediately for that single IP. |

Check **Your IP** before blocking anyone. Several people may share an address through a router or an incorrectly configured proxy. A hard lock on your own address can cut off your access immediately. **Whitelisted**, **Soft locked** and **Hard locked** show the rule that applies now, including matches by network, range or DNS name. Use **Manage access rules** to inspect broader rules and remove locks.

The log records password checks and initial setup requests that reach the sign-in handler. Restoring a remembered session, viewing the login page, signing out and rejected requests that never reach the handler create no entry. A hard lock closes the connection before sign-in. The log stores only the time, IP, result and setup flag. Passwords, session tokens, cookies and forwarded header chains stay out of the log.

## Access rules

**Any signed-in admin can edit the entire IP whitelist, including from the LAN or through a reverse proxy.** Open **Settings → Network & power**. Add one rule per line or separate entries with commas. Edit or remove individual entries, or clear the field to remove every exemption. Choose **Save settings**. Changes apply immediately. Only the station PC can change **Trusted reverse proxies**.

Under **Access rules**, enter a rule, choose a lock and confirm it. You can also promote a soft lock to a hard lock. Use **Unblock** to remove a lock. RipStation saves locks immediately and keeps them across restarts until you remove them.

| Rule | Effect |
| --- | --- |
| IP whitelist | Clients still need the password. Incorrect passwords still incur the five-second delay. Whitelisted addresses are exempt from both kinds of lock and accumulate no new failed attempts. |
| Hard lock | Manual only. RipStation closes new direct connections before reading HTTP and drops later requests on existing connections, including signed-in requests. Behind a trusted proxy it first reads the headers to identify the client. The proxy may report an upstream error. Other clients can continue through the same proxy. |
| Soft lock | Manual or automatic after five consecutive wrong passwords from one client IP. A successful sign-in before the fifth failure clears that IP's count. A locked client gets the same error after five seconds even with the correct password. Existing sessions continue. |
| Trusted reverse proxies | Identifies the peers that may supply client addresses. This list grants no sign-in privileges. Edit it locally and choose **Save settings**. |

**Precedence** is whitelist, then hard lock, then soft lock. A whitelist entry overrides matching locks while it applies. It leaves the stored lock rules in place. Removing an exemption can reactivate an existing lock. Removing a single lock can leave a matching network, range or DNS rule active.

### Rule formats

All four lists support these formats. Use narrow rules, especially when trusting proxies or granting exemptions.

| Type | Example | Matches |
| --- | --- | --- |
| Single IP | `10.0.0.1` or `2001:db8::42` | One IPv4 or IPv6 address |
| CIDR network | `10.0.0.1/24` | The whole `10.0.0.0/24` network, including `10.0.0.255` |
| Inclusive range | `10.0.0.1-10.0.0.12` | Both endpoints and all addresses between them, in ascending order and of the same IP family |
| DNS name | `office.example.org` | Addresses returned by A and AAAA lookups |

DNS rules use the shortest returned TTL with a minimum of 60 seconds. RipStation refreshes an expired entry on its next lookup. A failed lookup matches no address and is retried after 60 seconds. Use DNS names only if you trust whoever controls their records.

## LAN access

By default, Puma listens on `127.0.0.1` on the station PC. Open **Settings → Network & power** directly on the PC. Enable **Allow private IPv4 clients** for a LAN device or a proxy on another private address. Enter any additional hostnames without schemes, ports or paths. Save and restart RipStation after changing LAN access, hostnames or the HTTP port. Restrict Windows Firewall access to your LAN or reverse proxy. Simulation stays local.

## Reverse proxy

Puma handles HTTP inside the RipStation process. Keep HTTPS on the trusted proxy and restrict the station port to trusted callers. Forward JSON posts with `Content-Length`. If a proxy receives chunked requests, enable request buffering so it forwards a fixed-length body. Large settings imports can require up to 64 MiB.

1. Serve RipStation at `/` over HTTPS. Preserve the public `Host` header and configure that hostname on the station. Set `X-Forwarded-Proto: https` for HTTPS requests. A trusted proxy can forward to a local HTTP backend.
2. At the public edge, overwrite incoming `X-Forwarded-For` and `X-Real-IP` with the actual client address. If there are multiple managed proxies, have each internal proxy append its direct peer to the sanitized forwarding chain.
3. On the station PC, add the proxy's address as seen by RipStation under **Trusted reverse proxies**. Include each trusted hop in a chain. Separate rules with commas and save. Trust only addresses you control.
4. Sign in through the proxy. Check **Your client IP** and the newest login row before applying any locks. Try a second connection from a different network if possible.

RipStation starts with the socket peer. It follows `X-Forwarded-For` from right to left while the current hop is trusted, stopping at the first untrusted address. It uses `X-Real-IP` when the trusted proxy omits `X-Forwarded-For`. A direct untrusted peer cannot change the recorded address with these headers. Without proxy trust, everyone behind a proxy shares its address and failure counter.

For example, if the station sees a trusted proxy at `10.0.0.2` and receives `X-Forwarded-For: 203.0.113.8, 10.0.0.3`, it records `203.0.113.8` when both proxies are trusted. With only `10.0.0.2` trusted, it records `10.0.0.3`.

### Password transport

The browser encrypts admin setup, login, [SMB credentials](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/README.md#destinations-and-smb-credentials) and TMDB token requests on **both HTTP and HTTPS**. A single-use challenge expires after 90 seconds and is bound to the operation, client address and session cookie. The browser and server use X25519, HKDF-SHA256 and AES-256-GCM. RipStation rejects plaintext and reused requests.

This protects the submitted fields against passive inspection on the local HTTP hop. HTTP still exposes cookies and allows an active attacker to replace the page or its scripts. Use HTTPS for the browser connection and protect the proxy-to-station link. Windows manages saved SMB credentials separately. A configured TMDB token is stored in plain text in `config/tmdb.token`. Restrict file access to the station account.

## Storage, retention and backups

- `logs/login-YYYY-MM-DD.jsonl` contains the day's sign-in attempts. **Settings → General → Keep daily logs (days)** defaults to 30 days and accepts 1–365. The display limit of 500 does not truncate the daily files.
- Under **History & logs → Logs**, **Delete logs older than 24 hours** and **Delete all logs** also clear the corresponding login entries. This leaves the password, sessions, failures, locks and whitelist intact.
- `config/login-attempts.json` holds failure counts and lock rules separately from the login log. Settings backups exclude these records, the login log, the admin password file and remembered sessions, even with **Include logs** selected.
- `config/settings.json` contains the whitelist and trusted proxy rules. Review both in backup previews. A remote import can replace the whitelist and preserves the station's trusted proxy rules. Keep exported settings private.

## Recovery

**Forgotten password or lost device.** Delete `config/admin.json` on the station PC. Reload the local setup page and set a new password. This invalidates all sessions while preserving jobs, settings and IP locks.

**Locked out of every admin session.** First try an unaffected address and use **Unblock**. If no address can get in, stop RipStation, remove `config/login-attempts.json` on the station PC and start RipStation again. This clears all lock rules and failed-attempt counts. The password, whitelist, proxy settings and login log are preserved.
