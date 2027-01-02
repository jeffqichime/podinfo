# clusters/flux-sim

Flux CD POC. This folder is what Flux deploys to the minikube cluster `flux-sim`.

**Every microservice here is a Helm chart deployment.** Each file in `apps/` has a Flux
`ArtifactGenerator` (which files belong to the service) and a `HelmRelease` that installs the podinfo
Helm chart (`charts/podinfo/` in this repo) with its own values. There are no raw Deployment/Service manifests and no kustomize overlays here:
the chart renders the Deployment and Service.

## Layout

```
clusters/flux-sim/            <- FluxInstance spec.sync.path points here
├── README.md                 (ignored by Flux: only *.yaml is applied)
├── namespace.yaml            Namespace "microservices"
├── infra/argo-rollouts.yaml  Argo Rollouts (CRD "Rollout" + controller), installed by Flux
└── apps/                     one ArtifactGenerator + HelmRelease per microservice
    ├── station.yaml
    ├── satellite.yaml
    ├── radar.yaml
    ├── forecast.yaml
    ├── climate.yaml
    ├── nowcast.yaml          backends: station, satellite, radar
    └── weather.yaml          backends: nowcast, forecast, climate
```

## How a file becomes a running service

```
GitRepository flux-system      source-controller polls this repo (branch flux-sim, every 1m)
        │ new commit SHA
        ├─► Kustomization flux-system   kustomize-controller applies clusters/flux-sim/*.yaml
        │                               -> Namespace + 7 ArtifactGenerators + 7 HelmReleases
        ▼
ArtifactGenerator <service>    source-watcher copies the chart, merges the values, computes a hash
        │ creates
        ▼
ExternalArtifact <service>     package (chart + merged values); revision = hash of its files
        │ only when the hash changed
        ▼
HelmRelease <service>          helm-controller runs helm upgrade --install <service>
        ▼
Deployment + Service <service> in namespace microservices
```

GitRepository and Kustomization `flux-system` are created by the FluxInstance in
`bootstrap/flux-sim/flux-instance.yaml`, which is applied by hand. It must include the
`source-watcher` component, or the cluster does not know the `ArtifactGenerator` type.

## Values: overrides + apptag

Each HelmRelease has no inline values. The ArtifactGenerator merges three files from this repo, in order (later wins),
the same way Argo CD uses `helm.valueFiles`:

```
spec.artifacts[].copy (merged into the package's values.yaml):
  - charts/podinfo/values.yaml                      chart defaults
  - overrides/apps/<svc>/flux-sim.yaml              per-service, per-cluster values (name, backends, ui)
  - overrides/apptags/<svc>/flux-sim/apptag.yaml    appTag: "<image tag>"   <- the deploy bot's file
```

The chart uses `appTag` as the image tag when it is set.

**Deploy a new version of one service** = edit only its apptag, commit, push:

```
# overrides/apptags/weather/flux-sim/apptag.yaml
appTag: "7.0.0"
```

source-controller fetches the commit, source-watcher rebuilds weather's package with a new hash,
and helm-controller upgrades weather to image `podinfo:7.0.0`. The other services' hashes do not change.
The HelmRelease file in `clusters/` does not change.

## Anatomy of one service (apps/weather.yaml)

| Field | Meaning |
|---|---|
| ArtifactGenerator `spec.sources` | GitRepository `flux-system`, the same repo Flux already fetches, called `@repo-v1` |
| ArtifactGenerator `spec.artifacts[].name` | Name of the ExternalArtifact it creates; must match `chartRef.name` |
| ArtifactGenerator `originRevision: "@repo-v1"` | Records the git commit on the ExternalArtifact; not part of the hash |
| ArtifactGenerator `copy` | Chart first, then values merged from `overrides/` and `overrides/apptags/` (see above) |
| HelmRelease `spec.chartRef` | Installs the chart from that ExternalArtifact |
| HelmRelease `spec.releaseName` | Helm release name shown by `helm ls -n microservices` |
| `fullnameOverride` (overrides file) | Deployment/Service name = service name (not `<name>-podinfo`) |
| `backends` / `grpcBackends` (overrides file) | Replaces the `--backend-url` / `--grpc-backend-url` args from `deploy/microservices/*.yaml` |

## What triggers a deploy

The chart version is `<Chart.yaml version>+<package hash>`. The hash covers the chart (without `*.md`)
and the merged values of one service, so **a commit upgrades only the services whose files changed**.

| Commit changes | Expected result |
|---|---|
| `overrides/apptags/weather/flux-sim/apptag.yaml` | only weather upgrades |
| a file no service copies (e.g. `README.md`) | nothing upgrades |
| a template or value in `charts/podinfo/` | all services upgrade |
| a new file in `apps/` | new service installed; existing ones unchanged |
| a file deleted from `apps/` | service uninstalled (Kustomization `prune: true`) |

## Deployment or Rollout

The chart creates a Deployment by default. With `rolloutsEnabled: true` in a service's values it creates an
Argo Rollouts `Rollout` with the same pods and a canary (`rollout.steps` in `charts/podinfo/values.yaml`).
Flux applies it; the Argo Rollouts controller runs the canary.

A service with a `Rollout` also needs `healthCheckExprs` in its HelmRelease (see `apps/weather.yaml`). Flux cannot
read a Rollout's status by itself and would report every canary as failed after the timeout. The HelmRelease
`timeout` (default 5m) must be longer than the whole canary.

## Which commit changed a service?

Flux does not show it: the version is a package hash, and the commit on the ExternalArtifact moves with
every commit on the branch. Use git:

```
git log -1 --oneline -- overrides/apps/weather overrides/apptags/weather charts/podinfo
```

## Changing an ArtifactGenerator

Editing the files it lists (image tag, values, chart) needs nothing special: commit and push.

When you change the ArtifactGenerator itself, e.g. add a values file, also bump its source alias in the
same commit, everywhere in that file: `repo-v1` -> `repo-v2`. Otherwise source-watcher v2.3.2 can skip the
change: the service stays outdated but shows Ready, and Reconcile does not help.

## Add or change a service

- Deploy a new image: edit `appTag` in `overrides/apptags/<service>/flux-sim/apptag.yaml`.
- Change config: edit `overrides/apps/<service>/flux-sim.yaml`.
- Add: copy `apps/<svc>.yaml`, `overrides/apps/<svc>/` and `overrides/apptags/<svc>/` to the new name,
  replace the name inside them, commit, push.
- Remove: delete the file, commit, push.

No `kubectl apply` or `helm install` is needed; Flux picks the change up within about a minute.

## Check

```
flux --context=flux-sim get sources git -A
flux --context=flux-sim get ks -A
kubectl --context=flux-sim -n microservices get artifactgenerator,externalartifact
flux --context=flux-sim get hr -n microservices
helm --kube-context flux-sim ls -n microservices
```
