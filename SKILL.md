---
name: safeguard-webapp-wrapper
description: "Use when building a Safeguard RDP-app web wrapper (Go/chromedp .exe) for a site. Generates, tests, builds and documents a Windows exe that the OI-SG-RemoteApp-Launcher runs on the RDS jump host to open a browser and inject Safeguard credentials."
version: 1.5.0
metadata:
  hermes:
    tags: [safeguard, one-identity, pam, rdp-applications, chromedp, go]
---

# Safeguard Web App Wrapper Builder

Produces `dist/<site>.exe`: a Windows wrapper that the **One Identity Safeguard
RemoteApp Launcher** (`OI-SG-RemoteApp-Launcher.exe`) starts on the RDS jump host.
It launches Chrome/Edge, opens the login URL, injects the credential released by
Safeguard (username/password/TOTP), and stays alive until the browser is closed,
so the SPS recording covers the whole session.

Upstream reference: https://github.com/OneIdentity/SafeguardAutomation (`RDP Applications/Go chromedp`).

## Layout
```
wrapper/core/        shared runtime: stdin/flag input, browser launch, step helpers, TOTP
wrapper/sites/<name>/remoteapp.json  launch manifest: alias, displayName, launch profiles (--args)
schema/remoteapp.schema.json   manifest schema
wrapper/sites/<name>/main.go   one wrapper per site (aws, generic, _template)
scripts/publish-remoteapp.ps1 copy+verify+register RemoteApp on jump host via WinRM (Windows)
scripts/sg_winrm.py  same job from Linux; needs an API token (see scripts/sg_token.py)
scripts/sg_token.py  interactive Safeguard login -> cached 0600 bearer token, never printed
scripts/build.sh <site>|all    vet + unit tests + GOOS=windows build -> dist/<site>.exe(+.sha256)
tests/e2e/run.sh     real Chrome + Xvfb against a mock 3-step login (proves the core works)
references/          launcher contract, deployment, diagnosing, testing, scalus-launch,
                     safeguard-config (MCP/API), per-site selectors
```

## Which credential path to use

Everything that touches the jump host needs a privileged credential, and it must
come out of Safeguard rather than out of chat. There are two supported routes and
one that is always wrong:

| From | Use | Auth |
|---|---|---|
| Windows | `scripts/publish-remoteapp.ps1` | `safeguard-ps`, in-process. No token file. **Preferred.** |
| Linux | `scripts/sg_winrm.py` | Cached API bearer token from `scripts/sg_token.py`. |
| anywhere | `Safeguard_RetrieveCredential` / `POST .../CheckOutPassword` via MCP | **Never.** The password lands in the model context and the transcript. |

`sg_token.py` prompts for the password with `getpass`, exchanges it through
`RSTS/oauth2/token` → `v4/Token/LoginResponse`, and writes the result to
`~/.safeguard/token` with mode 0600. The token is never printed; `--check`
reports only whether it still works and who it belongs to. Tokens are
short-lived — `sg_winrm.py` turns a 401 into the exact refresh command rather
than an opaque API error.

Both publishing scripts check the password out, use it, and check the request
back in. Neither prints it.

## Workflow (for "build a wrapper for <site>")

1. **Gather facts** (ask only if not inferable): login URL (fixed SaaS URL vs. per-asset
   `https://{asset}/...`), tenant/account identifier and where it comes from (asset address
   vs. `-set key=value` in `--args`), username format (`{username}`, UPN
   `{username}@{Target.AccountDomainName}`), MFA (TOTP via `Target.TotpCodes`? push/FIDO can't
   be automated — user completes it), Chrome or Edge, self-signed cert (`-insecure`).
2. **Discover selectors live** with `browser_exec`: open the login URL, walk each page
   (username → Next → password → MFA), and for each input/button record a stable CSS selector
   (prefer `#id`, `[name=]`, `[data-testid=]`, `[autocomplete=username]`; avoid generated
   classes). Note page transitions and optional interstitials (cookie banner, account picker,
   "Stay signed in?"). Never submit real credentials during discovery. Record findings in
   `references/sites/<site>.md` with the date.
3. **Generate the site**: copy `wrapper/sites/_template/` → `wrapper/sites/<site>/`, remove the
   `//go:build ignore` line, fill in URL + steps using core helpers:
   `Type`, `Secret` (not logged), `Click`, `Enter`,
   `Submit(field, btn, next, errSel, d)` to advance a login form (prefer it over bare `Click`
   — see the third MFA rule below), `ClickIfPresent(sel, d)` for optional
   prompts, `ClickIfPresentUnless(sel, skip, skipWait, d)` when that optional control also
   exists on the page you are heading for, `FirstVisible(map[sel]action)` for branching forms,
   `TOTPSubmit(sel, btn, okSel, json, minValid, attempts)`,
   `WaitVisible`, `WaitURLContains`. Site-specific non-secret options become flags
   (`fs.String/Bool`), read after `core.Load`. If the site fits a plain form, just emit a
   `generic.exe` command line instead of new code.
   **Also fill `remoteapp.json`** (from the template): `alias`, `displayName`, `defaultProfile`,
   and one `profiles` entry per recommended launch (e.g. `default`, `sso`, `root`) whose `args`
   are the Launcher `--args`. It is the single source of truth for the command line. Put
   deployment-specific values as `<name>` placeholders; `{token}` is reserved for Launcher
   tokens like `{asset}`. In main.go comments write `--cmd "%WRAPPER_DIR%\<site>.exe"`, never a
   drive path. build.sh fails on hard-coded paths or a missing/invalid manifest.

   Two MFA rules, both learned the hard way on Entra (see `references/sites/azure.md`):
   - **Never pick a TOTP code before its field is visible.** The code has ~30s of life and any
     page transition you wait through is spent out of it, so a correct code arrives expired.
     `TOTPSubmit` waits, then picks. Prefer it over bare `TOTP`.
   - **A "use another method" link is often on the code page as well.** Clicking it
     unconditionally detours through the method picker and back. Gate it on the OTP field not
     already being present.
   - **Never treat a field disappearing as proof a step worked.** Entra parks the view you
     came from, so the username box is still in the DOM and still reports a visible box on the
     password page. Every "has it gone yet" check then answers no forever: each step burns its
     full timeout, and since SPP mints TOTP codes at session start with 30s lives, the codes
     are all dead by the time you reach the box. Always wait for a *positive* signal — pass
     `next` to `Submit` and `okSel` to `TOTPSubmit`, naming every page that step can legitimately
     land on. Pass `errSel` too: a *rejected* credential also leaves the field on screen, and
     resubmitting there spends a second attempt and walks the account towards a lockout, so
     `Submit` stays its hand when that error is visible.
4. **Build & test**: `scripts/build.sh <site>`; run `tests/e2e/run.sh` after any change to
   `core/`. If you are fixing a reported bug, write the test first and **confirm it fails
   without the fix** — and model the site's awkward behaviour, not its polite behaviour. A mock
   that is kinder than the real site is how this project shipped a broken sign-in with a green
   suite for days. See `references/testing.md`.

   Optionally smoke-test the site wrapper on Linux against the real login page with
   dummy creds (build without GOOS, pipe stdin JSON, `DISPLAY` via Xvfb, Chrome wrapped
   with `--no-sandbox`) and confirm it reaches
   the "invalid password" state, which proves every selector before the final submit.
5. **Deliver**: `dist/<site>.exe` + `.sha256` + `.remoteapp.json`, the Launcher publishing line
   (`publish-remoteapp.ps1 -Wrapper dist/<site>.exe [-LaunchProfile p] -ShowCommandLine`), and the SPP
   policy notes from `references/deployment.md`. Commit with git (`git add -A && git commit`), then make sure it is pushed (see Repo hygiene).
6. **Publish (optional, remote)**: `scripts/publish-remoteapp.ps1` copies the exe to the jump
   host over WinRM, verifies its SHA256, locks down the folder ACL, and registers the Launcher
   as a RemoteApp (Registry mode = standalone host, Collection mode = RDS Connection Broker).
   It prints the SPP Application Alias (`||<Alias>`) and Display Name. Run it from a Windows
   admin box with WinRM to the host. Supports `-WhatIf`, `-Force` (overwrite), and `-Remove`.
   The command line, alias and display name come from the site's `remoteapp.json`: pick a
   profile with `-LaunchProfile`, fill `<placeholders>` with `-ArgValues @{name='...'}`, or
   override with `-WrapperArgs/-Alias/-DisplayName`. Show the user the `-ShowCommandLine`
   output before publishing.

   **Ask where the wrapper should live on the jump host** (`-RemoteDir`). The script's default
   is `C:\OI_Custom` (this is what `%WRAPPER_DIR%` in site docs means), but hosts may differ
   and all wrappers on a host should sit together. Confirm the directory with
   the user before publishing, and use the same path in the Launcher `--cmd` line.

   **Credential for the jump host: use the Safeguard checkout, never chat.** Ask the user:
   *"Which SPP account should be used to administer the RDS host (name, and the asset it's on)?"*
   Then use the Safeguard MCP to check requestability. These are read-only calls and return
   metadata only:
   - `GET /v4/Me/AccessRequestAssets?filter=Name eq '<asset>' or NetworkAddress eq '<asset>'` → assetId
   - `GET /v4/Me/RequestEntitlements?assetIds=<assetId>&accessRequestType=Password` → is the
     account listed (Account.Name)? Which policy?
   - `GET /v4/Me/ActionableRequests`, or `GET /v4/AccessRequests?filter=AccountName eq '<acct>' and AccessRequestType eq 'Password'`
     and look for State RequestAvailable/PasswordCheckedOut/PendingApproval/Approved → is there
     already an open request?

   Then branch:
   - **Open request exists** → tell the user its ID/state; the script will reuse it.
   - **Requestable, no open request** → ask *"Create a Password access request for <acct>?"*
     If yes, pass `-CreateAccessRequest` to the script, which creates it under the user's own
     identity so the audit trail is right. If the policy needs approval, say so; the script exits
     12 and can be re-run after approval.
   - **Not requestable** (no policy grants the user Password access) → ask *"There's no access
     policy that lets you check out <acct>. Create one?"* If yes, follow
     `references/safeguard-config.md` → "Jump host credential policy", confirming each POST.
     Then continue as above.

   Then give the user the command to run. The checkout happens inside the script with
   `safeguard-ps` (password → SecureString → PSCredential). It's never printed and is checked
   in at exit:
   ```powershell
   ./publish-remoteapp.ps1 -ComputerName rds-host.example.com -Wrapper ..\dist\azure.exe -Alias AzurePortal `
     -DisplayName "Azure Portal" -SafeguardAppliance spp.example.com -SafeguardAsset rds-host.example.com `
     -SafeguardAccount Administrator [-CreateAccessRequest] [-SafeguardAuth Browser|DeviceCode|Certificate]
   ```
   `-SafeguardStatusOnly` prints requestability and the open request as JSON, a quick pre-check
   without the MCP. Exit codes: 10 not requestable, 11 no request and no
   `-CreateAccessRequest`, 12 pending approval.
   **Never** use `Safeguard_RetrieveCredential` or `POST .../CheckOutPassword` through the MCP
   for this. Hermes doesn't honour MCP `audience` annotations, so the password would land in
   the model context and transcript.

7. **Configure Safeguard (optional, needs the Safeguard MCP)**. Follow
   `references/safeguard-config.md`. Check that a `Safeguard_*` MCP tool exists first; if it
   doesn't, explain how to install https://github.com/OneIdentity/safeguard-mcp and stop this
   step. Ask the user which appliance (MCP server) to use, then `Safeguard_Connect`. Make the
   decisions below in **one** clarify call where possible:
   - Target asset/account for the web app: existing (look it up and confirm) or **create**?
   - Jump host asset/account: existing or **create**?
   - Entitlement: **new** (name + members) or **add to existing** (pick from list)?
   - Approval required? Release duration? Reason comment required?
   Then: Step 0 lookups → create any missing assets/accounts → role → access policy (type
   `RemoteDesktopApplication`, ApplicationDisplayName/Alias from step 6) → scope item for the
   target account → verify `InvalidConnectionPolicy=false`. Show each POST body to the user and
   get confirmation before running any write. Record the IDs you create so a rollback never
   touches existing objects.

8. **Check how the user will actually launch it.** A correct wrapper and a correct policy can
   still fail to start. Confirm *both* routes work: the downloaded `.rdp` **and** "Start RDP
   Session" in the SPP GUI, which goes through SCALUS on the operator's workstation. They do
   not fail together — the `rdp://` URL is ~29 characters longer than the `.rdp` file, and the
   RDP protocol caps the username at 255, so the download can work while the GUI button
   reports `0x904` "can't connect". That error names the network and means nothing of the
   kind. Keep asset names short for cloud targets with long UPNs.
   See `references/scalus-launch.md`.

9. **Hand over the diagnostics.** Tell the user where the wrapper's log lives and how to turn
   on `-debug`, because the first real-world failure will need it and the flag is not where
   anyone expects (the RDS RemoteApp registration, not the SPP policy). See
   `references/diagnosing.md`.

## Repo hygiene (GitHub: snakefish230/safeguard-webapp-wrapper-skill, branch master)
The repo is edited from more than one machine (container + workstation). **Before changing
anything, run `scripts/repo-sync.sh`.** It fetches and fast-forwards/rebases onto origin and
refuses to continue with an unfinished rebase/merge or uncommitted changes. Resolve those
first (prefer the upstream version for files the other machine reworked, then re-apply local
intent), never paper over them. **After committing, push**: the `post-commit` hook
(`scripts/repo-sync.sh install`, once per clone) pushes automatically. Otherwise run
`scripts/repo-sync.sh push`. Finish with `git status -sb` showing `## master...origin/master`
(not ahead/behind) and report it.

## Launcher contract (summary — full details in references/launcher-contract.md)
Publish the **Launcher** as the RemoteApp, wrapper as `--cmd`:
```
--use-stdin --cmd "%WRAPPER_DIR%\aws.exe" --args "-set account=123456789012 -incognito"
```
`%WRAPPER_DIR%` is documentation notation for the install folder (`-RemoteDir`). The Launcher
does not expand it; publish-remoteapp.ps1 registers the resolved path.
With `--use-stdin` (Launcher ≥ 3.0.1) the Launcher writes one JSON line to stdin containing
`username`, `password`, `asset`, `Target.*` (e.g. `Target.AssetNetworkAddress`,
`Target.AccountDomainName`, `Target.TotpCodes`) and `cli_args` (= `--args`). core parses
`cli_args` as the wrapper's flags. Legacy mode (`--args "-username {username} -password
{password} ..."`) still works but exposes the password in the process list. Don't use it.

## When something doesn't work
Get the evidence before forming a theory: the exact error text or a screenshot, then the
wrapper's `-debug` log. `references/diagnosing.md` has the log locations, how to turn `-debug`
on (it lives in the RDS RemoteApp registration, not the SPP policy), and a symptom → cause
table for the failures already seen in the field.

## Rules / pitfalls
- **Pin chromedp v0.14.2.** v0.21+ rewrote `Action` as a generic type, so the classic API and
  the upstream One Identity samples no longer compile. Building from a stale go.sum mixes
  versions; if that happens, reset go.mod/go.sum and run `go get chromedp@v0.14.2`.
- `chromedp.SetValue(sel,"")` failed on real Chrome ("could not set value on node"); use
  `chromedp.Clear`.
- With `-no-wait` the process exits (killing the browser) right after the last step. Add a
  `WaitVisible`/`WaitURLContains` success step so the final submit actually lands. In
  production, leave the default wait-for-browser-close.
- Never log values; `core` logs only key names. Never set `dumpStdinToLog`-style options.
- Default to incognito/InPrivate so no session or cookie carries over between users on the
  shared jump host; the browser is also told not to offer to save passwords.
- A failed step leaves the browser open for manual completion instead of exiting, so the
  user isn't dropped from the session.
- Push/FIDO/number-matching MFA can't be injected. Stop after password and let the user approve.
- Windows Defender may flag freshly built Go exes (seen upstream); sign them or add an exclusion.
- WinRM to an **IP address** uses NTLM. The admin box needs `Set-Item WSMan:\localhost\Client\TrustedHosts <ip>`
  (or HTTPS listener + `-UseSSL`); Kerberos/keytab doesn't work against a bare IP. The script
  logs in as `<ComputerName>\<account>` for local accounts (override with `-SafeguardLoginName`).
- publish-remoteapp.ps1 refuses `-password`/`{password}` and double quotes in -WrapperArgs.
  Credentials always go via `--use-stdin`. Legacy `--args "{username} {password}"` substitution
  puts the real password on a command line, which is exposed to any process listing
  (`Win32_Process`, Task Manager) and captured by 4688-with-command-line, Sysmon and most EDR;
  `--use-stdin` keeps it on an in-process pipe. Existing apps on a host may still use the legacy
  form — check before assuming the host is clean. It sets `CommandLineSetting=2`, so only the exact
  registered command line can run. Registry value names follow standard Windows RemoteApp
  behaviour; diff them against one app made by the Publisher the first time it's used.
- pwsh can syntax-check the PowerShell without Windows; on a container without libicu set
  `DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1`. Parser-only — remoting needs a real Windows host.
- Safeguard config: **never** set passwords or TOTP seeds through the MCP or chat. The user
  enters them in the SPP UI; verify with `HasPassword` / `HasTotpAuthenticator`. Call
  `Safeguard_Schema` before the first POST on each appliance, because fields vary by SPP
  version. Entitlement = `/v4/Roles`. RDP-app settings live in
  `SessionProperties.RemoteDesktopApplicationProperties`, and the alias has a `||` prefix.
- Toolchain: Go >= 1.22 and a Chrome/Chromium on `PATH`. If either lives somewhere unusual,
  set `GO_BIN_DIR` and `CHROME`; the build and e2e scripts both honour them. The e2e scripts
  use Xvfb when present and fall back to `$DISPLAY`, which flashes a real browser window.
