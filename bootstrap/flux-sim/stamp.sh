#!/usr/bin/env bash
# Record, per service, the last git commit that changed what it runs (image tag, values or chart).
# Writes overrides/apptags/<service>/flux-sim/version.yaml and commits it. Does not push.
#
#   1. commit your change   2. bootstrap/flux-sim/stamp.sh   3. git push   (both commits together)
#
# Flux shows the value as appVersion in HelmRelease status.history[0].
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
if [ -n "$(git status --porcelain -- overrides charts/podinfo)" ]; then
  echo "Commit your changes in overrides/ and charts/podinfo first." >&2; exit 1
fi
for app in clusters/flux-sim/apps/*.yaml; do
  svc=$(basename "$app" .yaml)
  tag=$(sed -n 's/^appTag: *"\{0,1\}\([^" #]*\).*/\1/p' "overrides/apptags/$svc/flux-sim/apptag.yaml")
  sha=$(git log -1 --format=%H -- "overrides/apps/$svc/flux-sim.yaml" \
    "overrides/apptags/$svc/flux-sim/apptag.yaml" charts/podinfo ':(exclude,glob)charts/podinfo/**/*.md')
  [ -n "$tag" ] && [ -n "$sha" ] || { echo "$svc: no appTag or commit found" >&2; exit 1; }
  printf '# Written by bootstrap/flux-sim/stamp.sh: <image tag>-<last commit that changed this service>\nappVersion: "%s-%s"\n' \
    "$tag" "${sha:0:7}" > "overrides/apptags/$svc/flux-sim/version.yaml"
  echo "$svc $tag-${sha:0:7}"
done
git add overrides/apptags/*/flux-sim/version.yaml
if git diff --cached --quiet -- overrides/apptags; then echo "Already up to date."; exit 0; fi
git commit -q -m "stamp: record last commit per service" -- overrides/apptags
echo "Committed. Now push."
