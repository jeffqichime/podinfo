#!/usr/bin/env bash
# Keeps two generated values correct for every service. Commits them, does not push.
#
# 1. overrides/apptags/<service>/flux-sim/version.yaml
#    appVersion = <image tag>-<last commit that changed the service's image, values or chart>.
#    Flux shows it in HelmRelease status.history[0].appVersion.
# 2. The source alias in clusters/flux-sim/apps/<service>.yaml: repo-<hash of the ArtifactGenerator>.
#    source-watcher v2.3.2 can skip a changed ArtifactGenerator when the git commit changes at the same
#    time ("No drift detected"), and then stays outdated while Ready. The alias is part of its
#    drift check, so a new alias forces the rebuild. The alias does not affect the package hash.
#
#   stamp.sh           commit the values; push yourself afterwards (both commits together)
#   stamp.sh --push    same, then git push
#   stamp.sh --check   only verify, exit 1 if something is missing
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
check=false; push=false
case "${1:-}" in --check) check=true ;; --push) push=true ;; "") ;; *) echo "usage: stamp.sh [--check|--push]" >&2; exit 2 ;; esac
paths=(overrides clusters/flux-sim/apps charts/podinfo)
if [ -n "$(git status --porcelain -- "${paths[@]}")" ]; then
  echo "Commit your changes in ${paths[*]} first." >&2; exit 1
fi
stale=0
put() { # file, new content
  if [ -f "$1" ] && [ "$(cat "$1")" = "$2" ]; then return; fi
  stale=1
  if $check; then echo "out of date: $1" >&2; else printf '%s\n' "$2" > "$1"; echo "updated $1"; fi
}
for app in clusters/flux-sim/apps/*.yaml; do
  svc=$(basename "$app" .yaml); tags="overrides/apptags/$svc/flux-sim"

  tag=$(sed -n 's/^appTag: *"\{0,1\}\([^" #]*\).*/\1/p' "$tags/apptag.yaml")
  sha=$(git log -1 --format=%H -- "overrides/apps/$svc/flux-sim.yaml" "$tags/apptag.yaml" \
    charts/podinfo ':(exclude,glob)charts/podinfo/**/*.md')
  [ -n "$tag" ] && [ -n "$sha" ] || { echo "$svc: no appTag or commit found" >&2; exit 1; }
  put "$tags/version.yaml" "# Written by bootstrap/flux-sim/stamp.sh: <image tag>-<last commit that changed this service>
appVersion: \"$tag-${sha:0:7}\""

  # Hash the ArtifactGenerator (first YAML document) without comments and without the alias itself.
  hash=$(sed -e '/^---$/,$d' -e 's/ *#.*$//' -e 's/repo-[0-9a-f]\{8\}/repo/g' "$app" | git hash-object --stdin)
  put "$app" "$(sed -E "s/(@|alias: )repo(-[0-9a-f]{8})?(\/|\"|\$)/\1repo-${hash:0:8}\3/g" "$app")"
done
if [ $stale = 0 ]; then echo "Up to date."; if $push; then git push; fi; exit 0; fi
if $check; then echo "Run bootstrap/flux-sim/stamp.sh, then push again." >&2; exit 1; fi
git add overrides/apptags clusters/flux-sim/apps
git commit -q -m "stamp: update commit per service and generator aliases" -- overrides/apptags clusters/flux-sim/apps
if $push; then git push; else echo "Committed. Now push."; fi
