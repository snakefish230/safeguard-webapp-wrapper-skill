// onelogin — Safeguard RDP-app wrapper for OneLogin portals (<subdomain>.onelogin.com).
//
// Launcher (>= 3.0.1):
//   --use-stdin --cmd "%WRAPPER_DIR%\onelogin.exe" --args "-incognito"
//   %WRAPPER_DIR% = folder the wrapper is installed in on the RDS host (publish-remoteapp.ps1 -RemoteDir).
//   Canonical launch profiles live in remoteapp.json; publish-remoteapp.ps1 builds the command line from it.
// Safeguard values used: username, password, Target.AssetNetworkAddress (or asset), optional Target.TotpCodes.
// Selectors verified on: 2026-12-16 (see references/sites/onelogin.md)
package main

import (
	"flag"
	"strings"
	"time"

	"github.com/chromedp/chromedp"
	"sgwrap/core"
)

const (
	userSel   = `#username, input[name="username"]`
	passSel   = `#password, input[name="password"]`
	submitBtn = `button[type="submit"]`
	otpSel    = `#security-code, input[data-testid="security-code"], #otp, input[name="otp"], input[name="otp_token"], input[autocomplete="one-time-code"]`
	errSel    = `[role="alert"], [data-testid="error-message"]`
)

func loginURL(flagURL string, in *core.Input) string {
	raw := strings.TrimSpace(flagURL)
	if raw == "" {
		raw = strings.TrimSpace(in.Get("Target.AssetNetworkAddress"))
	}
	if raw == "" {
		raw = strings.TrimSpace(in.Get("asset"))
	}
	if raw == "" {
		return ""
	}
	if !strings.HasPrefix(raw, "http://") && !strings.HasPrefix(raw, "https://") {
		raw = "https://" + raw
	}
	trimmed := strings.TrimRight(raw, "/")
	if i := strings.Index(trimmed, "://"); i >= 0 && !strings.Contains(trimmed[i+3:], "/") {
		return trimmed + "/login"
	}
	return raw
}

func main() {
	fs := flag.NewFlagSet("onelogin", flag.ContinueOnError)
	urlFlag := fs.String("url", "", "OneLogin login URL or tenant hostname (default: https://{Target.AssetNetworkAddress}/login)")
	totpMin := fs.Int("totp-min-valid", 10, "min seconds a TOTP code must remain valid when picked")
	totpTries := fs.Int("totp-attempts", 2, "how many TOTP codes to try before giving up")
	opts := core.StdFlags(fs, core.Options{Incognito: true})
	in := core.Load("onelogin", fs)
	o := opts()

	url := loginURL(*urlFlag, in)
	if url == "" {
		core.Fatal(flag.ErrHelp)
	}

	user := in.Must("username")
	pass := in.Must("password")
	totp := in.Get("Target.TotpCodes")

	passNext := ""
	if totp != "" {
		passNext = otpSel
	}

	steps := []chromedp.Action{
		core.Type(userSel, user),
		core.Submit(userSel, submitBtn, passSel, errSel, 20*time.Second),
		core.Secret(passSel, pass),
		core.Submit(passSel, submitBtn, passNext, errSel, 20*time.Second),
	}
	if totp != "" {
		steps = append(steps,
			core.TOTPSubmit(otpSel, submitBtn, "", errSel, totp, *totpMin, *totpTries),
		)
	}
	core.Run(o, url, steps...)
}
