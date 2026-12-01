#!/usr/bin/env bash
# tests/run.sh [OUT_DIR] — ShellCheck, sync-ui.sh round trip + hand-edit
# detection (ui/ and preview/), preview/lib.sh plumbing against a fake qs,
# qmllint, and an offscreen quickshell render of tests/fixture (a fake plugin
# that vendors the library with tools/sync-ui.sh). qmllint and qs
# skip themselves when the binary or the Omarchy shell
# (/usr/share/omarchy/shell, override with OMARCHY_SHELL) is missing, so
# the script can run on stock Ubuntu CI.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
shell_dir=${OMARCHY_SHELL:-/usr/share/omarchy/shell}
qmllint=${QMLLINT:-/usr/lib/qt6/bin/qmllint}
out=${1:-$here/tests/out}
mkdir -p "$out"; out=$(cd "$out" && pwd)
fail=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }
# expect NAME CMD...: CMD succeeds. refuse NAME CMD...: CMD fails.
expect() { local n=$1; shift; if "$@"; then ok "$n"; else bad "$n"; fi; }
refuse() { local n=$1; shift; if "$@"; then bad "$n"; else ok "$n"; fi; }
quiet() { "$@" >/dev/null 2>&1; }

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT

# 1. lint. qmllint resolves qs.Commons / qs.Ui like the shell does (a qs/
# import root), and any warning fails. One known false positive is dropped:
# qmllint 6.x says "Theme not declared as singleton in qmldir" when it lints
# Theme.qml itself, although ui/qmldir declares it (and the shell loads it so).
if [ -x "$qmllint" ] && [ -d "$shell_dir/Commons" ] && [ -d "$shell_dir/Ui" ]; then
  mkdir -p "$T/imports/qs"
  ln -s "$shell_dir/Commons" "$T/imports/qs/Commons"; ln -s "$shell_dir/Ui" "$T/imports/qs/Ui"
  lint=$("$qmllint" -I "$T/imports" -I /usr/lib/qt6/qml "$here"/ui/*.qml 2>&1 || true)
  lint=$(grep -v 'Type Theme not declared as singleton in qmldir but using pragma Singleton' <<<"$lint" || true)
  if [ -z "$lint" ]; then ok "qmllint ui/*.qml (no warnings)"; else bad "qmllint ui/*.qml"; echo "$lint"; fi
elif [ -x "$qmllint" ]; then echo "skip qmllint (Omarchy shell not found at $shell_dir)"
else echo "skip qmllint ($qmllint not found)"; fi
shellcheck_bin=${SHELLCHECK:-$(command -v shellcheck || true)}
if [ -n "$shellcheck_bin" ]; then
  if "$shellcheck_bin" "$here/tools/sync-ui.sh" "$here/tests/run.sh" "$here/preview/lib.sh"; then ok "shellcheck"; else bad "shellcheck"; fi
else echo "skip shellcheck (not installed; SHELLCHECK=... to point at one)"; fi

# 2. sync-ui.sh against a throwaway git repo holding the working tree's ui/
mkdir -p "$T/src"; cp -R "$here/ui" "$T/src/ui"; cp -R "$here/preview" "$T/src/preview"
git -C "$T/src" init -q; git -C "$T/src" add -A
git -C "$T/src" -c user.name=t -c user.email=t@t commit -qm test; git -C "$T/src" tag v9.9.9
cp -R "$here/tests/fixture" "$T/fx"; mkdir -p "$T/fx/plugin/tools"
cp "$here/tools/sync-ui.sh" "$T/fx/plugin/tools/"
sync() { YOYO_UI_REPO="$T/src" "$T/fx/plugin/tools/sync-ui.sh" "$@"; }
expect "sync-ui.sh v9.9.9" quiet sync v9.9.9
expect "VERSION pins the commit" grep -q "^commit $(git -C "$T/src" rev-parse HEAD)$" "$T/fx/plugin/vendor/yoyo-ui/VERSION"
expect "--check on a clean copy" quiet sync --check
expect "--check-upstream on a clean copy" quiet sync --check-upstream
v="$T/fx/plugin/vendor/yoyo-ui"
expect "preview/ is vendored next to ui/" test -f "$v/preview/KeyboardPanel.qml" -a -f "$v/preview/lib.sh"
expect "MANIFEST covers preview/" grep -q ' preview/lib.sh$' "$v/MANIFEST"
cp "$v/preview/lib.sh" "$T/keep-lib"; echo "# hand edit" >> "$v/preview/lib.sh"
refuse "--check catches an edited preview file" quiet sync --check
cp "$T/keep-lib" "$v/preview/lib.sh"; rm "$v/preview/KeyboardPanel.qml"
refuse "--check catches a removed preview file" quiet sync --check
sync v9.9.9 >/dev/null 2>&1
cp "$v/ChipRow.qml" "$T/keep"; echo "// hand edit" >> "$v/ChipRow.qml"
refuse "--check catches an edited file" quiet sync --check
cp "$T/keep" "$v/ChipRow.qml"; touch "$v/Extra.qml"
refuse "--check catches an added file" quiet sync --check
rm "$v/Extra.qml"; mv "$v/KeyHints.qml" "$T/kh"
refuse "--check catches a removed file" quiet sync --check
mv "$T/kh" "$v/KeyHints.qml"
# Regenerating MANIFEST by hand fools --check but not --check-upstream.
echo "// hand edit" >> "$v/ChipRow.qml"
(cd "$v" && find . -type f ! -name VERSION ! -name MANIFEST -printf '%P\n' | LC_ALL=C sort | while read -r f; do sha256sum -- "$f"; done) > "$v/MANIFEST"
refuse "--check-upstream catches a forged MANIFEST" quiet sync --check-upstream
resync() { sync v9.9.9 && sync --check && sync --check-upstream; }
expect "re-sync restores the copy" quiet resync
refuse "unknown ref fails" quiet sync nope

# 2b. preview/lib.sh against a fake qs and a fake Omarchy shell: skips without
# qs or the shell, lays out Commons / Ui / the KeyboardPanel stub / plugin/,
# renders, and fails when nothing was saved.
pv=$T/pv; mkdir -p "$pv/bin" "$pv/noqs" "$pv/omarchy/shell/Ui" "$pv/omarchy/shell/Commons" "$pv/plugin/docs" "$pv/out/sub"
echo "// omarchy's real one" > "$pv/omarchy/shell/Ui/KeyboardPanel.qml"; echo "// other" > "$pv/omarchy/shell/Ui/Other.qml"
echo x > "$pv/plugin/Panel.qml"; echo x > "$pv/plugin/preview.png"; echo x > "$pv/plugin/docs/a.png"
cat > "$pv/bin/qs" <<'QS'
#!/usr/bin/env bash
# fake qs: record what the config dir holds, "render" by writing PREVIEW_OUT
cfg=$2
{ cd "$cfg" && find . | LC_ALL=C sort; echo "scale=$QT_SCALE_FACTOR extra=${EXTRA:-}"; echo "panel=$(md5sum < Ui/KeyboardPanel.qml | cut -c1-32)"; } > "$PREVIEW_OUT.tree"
if [ -n "${FAKE_QS_FAIL:-}" ]; then echo oops; exit 1; fi
echo fake > "$PREVIEW_OUT"; echo "saved $PREVIEW_OUT"
QS
chmod +x "$pv/bin/qs"; ln -s "$(command -v dirname)" "$pv/noqs/dirname"
cat > "$pv/run.sh" <<RUN
set -euo pipefail
out=$pv/out
source "$here/preview/lib.sh"
yoyo_preview_init lib-test
trap 'rm -rf "\$tmp"' EXIT
yoyo_preview_stage "$pv/plugin" --exclude='./docs'
yoyo_preview_render one.png . EXTRA=1
RUN
runlib() { env PATH="$pv/bin:$PATH" OMARCHY_PATH="$pv/omarchy" "$@" "$BASH" "$pv/run.sh" 2>&1; }
skip_log=$(env PATH="$pv/noqs" OMARCHY_PATH="$pv/omarchy" "$BASH" "$pv/run.sh" 2>&1 || true)
expect "lib.sh skips without qs" grep -q '^SKIP  render-previews (no qs)$' <<<"$skip_log"
skip_log=$(runlib OMARCHY_PATH="$pv/none" || true)
expect "lib.sh skips without Omarchy's shell" grep -q '^SKIP  render-previews (no Omarchy shell' <<<"$skip_log"
log=$(runlib) || true
expect "lib.sh renders through qs" grep -q "^saved $pv/out/one.png$" <<<"$log"
tree=$(cat "$pv/out/one.png.tree" 2>/dev/null || true)
expect "lib.sh: Commons is linked" grep -qx './Commons' <<<"$tree"
expect "lib.sh: Omarchy's other Ui files are linked" grep -qx './Ui/Other.qml' <<<"$tree"
expect "lib.sh: KeyboardPanel is the stub, not Omarchy's" grep -qx "panel=$(md5sum < "$here/preview/KeyboardPanel.qml" | cut -c1-32)" <<<"$tree"
expect "lib.sh: plugin is copied" grep -qx './plugin/Panel.qml' <<<"$tree"
refuse "lib.sh: docs/ and preview*.png are left out" grep -qE 'docs|preview\.png' <<<"$tree"
expect "lib.sh: scale 2 and extra env reach qs" grep -qx 'scale=2 extra=1' <<<"$tree"
log=$(runlib FAKE_QS_FAIL=1) || true
expect "lib.sh: a render that saves nothing fails" grep -q '^FAIL  render one.png' <<<"$log"

# 3–4. quickshell + logic.qml: skip when qs or the Omarchy shell is missing
# (stock Ubuntu CI has neither).
qs_bin=$(command -v qs || true)
if [ -n "$qs_bin" ] && [ -d "$shell_dir/Commons" ] && [ -d "$shell_dir/Ui" ]; then
  # 3. quickshell: vendored import from the plugin root, from components/ and qualified
  ln -s "$shell_dir/Commons" "$T/fx/Commons"; ln -s "$shell_dir/Ui" "$T/fx/Ui"
  for tint in 0 1; do
    name=$([ $tint = 1 ] && echo preview-tinted || echo preview)
    log=$(env YOYO_TINT=$tint YOYO_OUT="$out/$name.png" QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software QT_SCALE_FACTOR="${QT_SCALE_FACTOR:-2}" timeout 30 qs -p "$T/fx" 2>&1 || true)
    probe=$(grep -o 'probe expected=.*' <<<"$log" || true)
    errs=$(grep -E 'WARN|ERROR' <<<"$log" | grep -vE 'WAYLAND_DISPLAY|QT_QPA_PLATFORM|actually running wayland|window masks|--- WARNING' || true)
    if ! grep -q "saved $out/$name.png" <<<"$log"; then bad "qs render $name"; echo "$log" | tail -20; continue; fi
    ok "qs render $name -> $out/$name.png"
    if [ -z "$errs" ]; then ok "no QML warnings ($name)"; else bad "QML warnings ($name)"; echo "$errs"; fi
    read -r e r c q < <(sed -E 's/probe expected=(\S+) root=(\S+) components=(\S+) qualified=(\S+)/\1 \2 \3 \4/' <<<"$probe")
    if [ -n "${e:-}" ] && [ "$e" = "$r" ] && [ "$e" = "$c" ] && [ "$e" = "$q" ]; then
      ok "one Theme instance: root, components/ and qualified all see $e ($name)"
    else bad "Theme instance mismatch ($name): $probe"; fi
  done

  # 4. behaviour tests (tests/fixture/logic.qml)
  log=$(QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software timeout 30 qs -p "$T/fx/logic.qml" 2>&1 || true)
  grep -oE '(PASS|FAIL) .*' <<<"$log" | sed 's/^PASS/ok  /; s/^FAIL/FAIL/' || true
  grep -q 'FAIL ' <<<"$log" && fail=1
  if ! grep -qE 'logic done [0-9]+ 0$' <<<"$log"; then bad "logic.qml did not finish cleanly"; echo "$log" | grep -E 'WARN|ERROR' | tail -20; fi
  lw=$(grep -E 'WARN|ERROR' <<<"$log" | grep -vE 'WAYLAND_DISPLAY|QT_QPA_PLATFORM|actually running wayland|window masks|--- WARNING' || true)
  if [ -z "$lw" ]; then ok "no QML warnings (logic)"; else bad "QML warnings (logic)"; echo "$lw"; fi
else
  echo "skip qs render (qs or Omarchy shell not found at $shell_dir)"
  echo "skip qs logic (qs or Omarchy shell not found at $shell_dir)"
fi

if [ $fail = 0 ]; then echo "all tests passed"; else echo "some tests FAILED"; exit 1; fi
