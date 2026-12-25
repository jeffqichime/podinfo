# clusters/flux-sim

Flux CD POC. This folder is what Flux deploys to the minikube cluster `flux-sim`.

**Every microservice here is a Helm chart deployment.** Each file in `apps/` is a Flux
`HelmRelease` that installs the podinfo Helm chart (`charts/podinfo/` in this repo) with its
own values. There are no raw Deployment/Service manifests and no kustomize overlays here:
the chart renders the Deployment and Service.

## Layout

```
clusters/flux-sim/            <- FluxInstance spec.sync.path points here
├── README.md                 (ignored by Flux: only *.yaml is applied)
├── namespace.yaml            Namespace "microservices"
└── apps/                     one HelmRelease per microservice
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
        ▼
Kustomization flux-system      kustomize-controller applies clusters/flux-sim/*.yaml
        │                      -> Namespace + 7 HelmRelease objects
        ▼
HelmRelease <service>          helm-controller
        │ creates HelmChart flux-system/microservices-<service>
        ▼                      source-controller packages ./charts/podinfo -> podinfo-<version>.tgz
helm upgrade --install <service> podinfo-<version>.tgz  (with the merged valuesFiles)
        ▼
Deployment + Service <service> in namespace microservices
```

GitRepository and Kustomization `flux-system` are created by the FluxInstance
(not stored in this repo). See `~/workspace/flux-sim-lab/flux-instance.yaml`.

## Values: overrides + apptag

Each HelmRelease has no inline values. It merges three files from this repo, in order (later wins),
the same way Argo CD uses `helm.valueFiles`:

```
spec.chart.spec.valuesFiles:
  - charts/podinfo/values.yaml                      chart defaults
  - overrides/apps/<svc>/flux-sim.yaml              per-service, per-cluster values (name, backends, ui)
  - overrides/apptags/<svc>/flux-sim/apptag.yaml    appTag: "<image tag>"   <- the deploy bot's file
```

The chart uses `appTag` as the image tag when it is set.

**Deploy a new version of one service** = edit only its apptag, commit, push:

```
# overrides/apptags/weather/flux-sim/apptag.yaml
appTag: "6.9.0"
```

source-controller fetches the commit, the HelmChart re-packages the chart and re-merges the values files
(`reconcileStrategy: Revision`), and helm-controller upgrades weather to image `podinfo:6.9.0`.
The HelmRelease file in `clusters/` does not change.

## Anatomy of one HelmRelease (apps/weather.yaml)

| Field | Meaning |
|---|---|
| `spec.chart.spec.chart: ./charts/podinfo` | Helm chart path inside this repo |
| `spec.chart.spec.sourceRef` | GitRepository `flux-system`, the same repo Flux already fetches |
| `spec.chart.spec.reconcileStrategy: Revision` | Chart version becomes `<Chart.yaml version>+<git sha12>`, so the deployed commit is visible per release (see below) |
| `spec.releaseName` | Helm release name shown by `helm ls -n microservices` |
| `spec.chart.spec.valuesFiles` | Values merged from `overrides/` and `overrides/apptags/` (see above) |
| `fullnameOverride` (overrides file) | Deployment/Service name = service name (not `<name>-podinfo`) |
| `backends` / `grpcBackends` (overrides file) | Replaces the `--backend-url` / `--grpc-backend-url` args from `deploy/microservices/*.yaml` |

## What triggers a deploy

`reconcileStrategy: Revision` stamps the git commit into the chart version, e.g. `7.1.1+715f9f6a55a1`.
Every new commit on `flux-sim` re-packages the chart, so **every commit upgrades every service**,
even when only one file (or only this README) changed.

| Commit changes | Result |
|---|---|
| `overrides/apptags/weather/flux-sim/apptag.yaml` | all services upgrade; only weather gets a new image |
| a non-app file (e.g. `README.md`) | all services upgrade (new SHA = new chart version) |
| a new file in `apps/` | new service installed; existing ones upgrade |
| a file deleted from `apps/` | service uninstalled (Kustomization `prune: true`) |
| `charts/podinfo/Chart.yaml` `version` | all services upgrade |

Deploy proof: `flux get hr -n microservices` (or Web UI > HelmRelease > History) shows
Chart Version `<version>+<sha12>`; compare it with the latest commit on `flux-sim`.

To redeploy only the service whose file changed, use `reconcileStrategy: ChartVersion` instead
(chart version is then just `7.1.1`, without the SHA).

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
flux --context=flux-sim get sources chart -A
flux --context=flux-sim get hr -n microservices
helm --kube-context flux-sim ls -n microservices
```
