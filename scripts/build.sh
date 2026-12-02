#!/usr/bin/env bash
# Build Windows wrapper exe(s).  Usage: scripts/build.sh <site> [<site>...] | all
# Output: dist/<site>.exe (+ .sha256).  Requires Go >= 1.22 on PATH.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT/wrapper"
# $GO_BIN_DIR lets you point at a Go toolchain that is not on PATH.
[ -n "${GO_BIN_DIR:-}" ] && export PATH="$GO_BIN_DIR:$PATH"
command -v go >/dev/null || { echo "Go >= 1.22 not found on PATH; install it or set GO_BIN_DIR"; exit 1; }
[ $# -ge 1 ] || { echo "usage: $0 <site>...|all"; ls sites | grep -v '^_'; exit 1; }
sites=("$@"); [ "$1" = all ] && mapfile -t sites < <(ls sites | grep -v '^_')
# Validate launch manifests (sites/<s>/remoteapp.json) and keep paths out of comments.
python3 - "${sites[@]}" <<'PY'
import json, re, sys, pathlib
bad = 0
for s in sys.argv[1:]:
    d = pathlib.Path("sites") / s
    try:
        m = json.loads((d / "remoteapp.json").read_text())
    except Exception as e:
        print(f"{s}: remoteapp.json missing/invalid: {e}"); bad += 1; continue
    for k in ("site", "alias", "displayName", "defaultProfile", "profiles"):
        if k not in m: print(f"{s}: remoteapp.json lacks '{k}'"); bad += 1
    if m.get("site") != s: print(f"{s}: remoteapp.json site != dir name"); bad += 1
    if m.get("defaultProfile") not in m.get("profiles", {}): print(f"{s}: defaultProfile not in profiles"); bad += 1
    for p, v in m.get("profiles", {}).items():
        a = v.get("args", "")
        if '"' in a or re.search(r"(?i)-password\b|\{password\}", a): print(f"{s}/{p}: args contain quotes or a password"); bad += 1
    src = (d / "main.go").read_text()
    if re.search(r'--cmd\s+"[A-Za-z]:\\', src): print(f"{s}: main.go hard-codes a drive path in --cmd; use %WRAPPER_DIR%"); bad += 1
sys.exit(1 if bad else 0)
PY
go mod tidy
go vet ./core/... "${sites[@]/#/./sites/}"
go test ./core/...
mkdir -p "$ROOT/dist"
VER="$(git -C "$ROOT" describe --always --dirty 2>/dev/null || echo dev)"
for s in "${sites[@]}"; do
  out="$ROOT/dist/$s.exe"
  GOOS=windows GOARCH=amd64 CGO_ENABLED=0 go build -trimpath \
    -ldflags "-s -w -X main.version=$VER" -o "$out" "./sites/$s"
  cp "sites/$s/remoteapp.json" "$ROOT/dist/$s.remoteapp.json"
  (cd "$ROOT/dist" && sha256sum "$s.exe" > "$s.exe.sha256")
  echo "built $out ($(du -h "$out" | cut -f1))"
done
