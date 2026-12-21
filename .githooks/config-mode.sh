#!/bin/sh
# Manages the 3 environment-specific config files.
#   main          -> PROD config: CORS headers in Web.config, CORS disabled in code
#   other branch  -> DEV config:  CORS in WebApiConfig.cs/OptionsController.cs, Allow-* headers removed from Web.config
# The committed versions are always PROD. Local edits are hidden from git (skip-worktree).
#
# Usage: sh .githooks/config-mode.sh <auto|dev|prod|status|lock|unlock|check-prod <commit>>

ROOT=$(git rev-parse --show-toplevel) || exit 1
cd "$ROOT" || exit 1

WEBCONFIG=UcbBack/Web.config
WEBAPI=UcbBack/App_Start/WebApiConfig.cs
OPTIONS=UcbBack/Controllers/OptionsController.cs
BINCONFIG=UcbBack/bin/UcbBack.dll.config   # build copy of Web.config
FILES="$WEBCONFIG $WEBAPI $OPTIONS $BINCONFIG"
DEVDIR=.githooks/dev-config
ALLOW_RE='Access-Control-Allow-(Origin|Methods|Headers)'

lock()   { git update-index --skip-worktree $FILES; }
unlock() { git update-index --no-skip-worktree $FILES; }

apply_dev() {
    cp "$DEVDIR/WebApiConfig.cs" "$WEBAPI"
    cp "$DEVDIR/OptionsController.cs" "$OPTIONS"
    # Remove only the Allow-* headers; keep Expose-Headers and any local-only tweaks.
    sed -i -E "/$ALLOW_RE/d" "$WEBCONFIG"
    # Let Web API answer CORS preflight (OPTIONS) instead of IIS.
    sed -i 's|<!--remove name="OPTIONSVerbHandler" /-->|<remove name="OPTIONSVerbHandler" />|' "$WEBCONFIG"
    lock
    echo "[config] DEV config applied (CORS handled by WebApiConfig.cs)"
}

apply_prod() {
    git show "HEAD:$WEBAPI" > "$WEBAPI"
    git show "HEAD:$OPTIONS" > "$OPTIONS"
    sed -i 's|<remove name="OPTIONSVerbHandler" />|<!--remove name="OPTIONSVerbHandler" /-->|' "$WEBCONFIG"
    if ! grep -qE "$ALLOW_RE" "$WEBCONFIG"; then
        # Re-insert the committed Allow-* lines just before Expose-Headers (keeps local tweaks).
        tmp=$(mktemp)
        git show "HEAD:$WEBCONFIG" | grep -E "$ALLOW_RE" > "$tmp"
        awk -v f="$tmp" '/Access-Control-Expose-Headers/ { while ((getline l < f) > 0) print l } { print }' \
            "$WEBCONFIG" > "$WEBCONFIG.tmp" && mv "$WEBCONFIG.tmp" "$WEBCONFIG"
        rm -f "$tmp"
    fi
    lock
    echo "[config] PROD config applied (CORS handled by Web.config)"
}

# Fails if the given commit contains dev config. Used by pre-push for main.
check_prod() {
    c="$1"; bad=0
    if ! git show "$c:$WEBCONFIG" | grep -q 'Access-Control-Allow-Origin'; then
        echo "  - $WEBCONFIG is missing the Access-Control-Allow-* headers"; bad=1; fi
    if git show "$c:$WEBCONFIG" | grep -q 'LOCAL ONLY'; then
        echo "  - $WEBCONFIG contains a LOCAL ONLY section"; bad=1; fi
    if git show "$c:$BINCONFIG" 2>/dev/null | grep -q 'LOCAL ONLY'; then
        echo "  - $BINCONFIG contains a LOCAL ONLY section"; bad=1; fi
    # Only uncommented calls count (the prod file keeps the helper inside a /* */ block).
    if git show "$c:$WEBAPI" | grep -qE '^[[:space:]]*(EnableCrossSiteRequests\(config\);|config\.EnableCors\([[:space:]]*\);)'; then
        echo "  - $WEBAPI enables CORS in code"; bad=1; fi
    if git show "$c:$OPTIONS" | grep -qE '^[[:space:]]*response\.Headers\.Add\("Access-Control'; then
        echo "  - $OPTIONS adds CORS headers"; bad=1; fi
    return $bad
}

branch=$(git symbolic-ref --short -q HEAD)

case "$1" in
    auto)
        [ -z "$branch" ] && exit 0          # detached HEAD: leave files alone
        if [ "$branch" = "main" ]; then apply_prod; else apply_dev; fi ;;
    dev)    apply_dev ;;
    prod)   apply_prod ;;
    lock)   lock; echo "[config] files hidden from git" ;;
    unlock) unlock; echo "[config] files visible to git again (run 'lock' when done)" ;;
    check-prod) check_prod "$2" ;;
    status)
        echo "branch: ${branch:-detached}"
        if grep -qE "$ALLOW_RE" "$WEBCONFIG"; then echo "Web.config: PROD (Allow-* headers present)"; else echo "Web.config: DEV (Allow-* headers removed)"; fi
        if grep -qE '^[[:space:]]*EnableCrossSiteRequests\(config\);' "$WEBAPI"; then echo "WebApiConfig.cs: DEV (CORS on)"; else echo "WebApiConfig.cs: PROD (CORS off)"; fi
        git ls-files -v $FILES | sed 's/^S /hidden from git: /; s/^H /TRACKED (not hidden): /' ;;
    *) echo "usage: $0 <auto|dev|prod|status|lock|unlock|check-prod <commit>>"; exit 2 ;;
esac
