# OneLogin Portal

Wrapper: `wrapper/sites/onelogin`. Start URL defaults to `https://{Target.AssetNetworkAddress}/login` (redirects to `/login2/?return=...`).

| Page | Selector | Verified |
|---|---|---|
| Username | `#username` (`input[name="username"]`, `autocomplete="username"`), Continue `button[type="submit"]` | 2026-12-16 live probe on `jakeslab.onelogin.com` |
| Password | `#password` (`input[name="password"]`, `autocomplete="current-password"`), Continue `button[type="submit"]` | 2026-12-16 live probe on `jakeslab.onelogin.com` |
| Error banner | `[role="alert"], [data-testid="error-message"]` | 2026-12-16 |
| TOTP (optional) | `#otp, input[name="otp"], input[name="otp_token"], input[autocomplete="one-time-code"]`, Continue `button[type="submit"]` | fallback selectors for MFA-enrolled users |

## Notes

- OneLogin's `/login2/` React flow is two-step: `#username` is removed from the DOM after clicking **Continue** and replaced with `#password` plus a **Not you?** button.
- Unlike Entra ID, OneLogin does not park the previous username view in the DOM, so `core.Submit` transitions cleanly once `#password` becomes visible.
- Set the Safeguard asset's `NetworkAddress` to the tenant hostname (e.g. `jakeslab.onelogin.com`). The wrapper automatically normalizes bare hostnames to `https://<host>/login`. Override with `-url` if needed.
- If the user has a TOTP authenticator enrolled in Safeguard (`Target.TotpCodes`), the wrapper injects the code after password submission; push/WebAuthn MFA is completed manually by the user in the recorded session.

## SPP / RDS Publishing

- **Alias:** `onelogin` (SPP `ApplicationAlias`: `||onelogin`)
- **Display Name:** `OneLogin Portal`
- **Launcher command line (via `publish-remoteapp.ps1`):**
  ```text
  --use-stdin --cmd "%WRAPPER_DIR%\onelogin.exe" --args "-incognito"
  ```
