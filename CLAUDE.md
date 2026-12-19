# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Overview

This repository contains a collection of Helm charts for Kubernetes deployments. The core chart is `generic-service` (root of the repo), which wraps all helper subcharts. Helper charts live under `charts/` and can also be used standalone.

| Chart | Purpose |
|---|---|
| `generic-service` (root) | Main chart — wraps all helpers below |
| `charts/autoscale` | KEDA-based autoscaling |
| `charts/externalsecrets` | Bitwarden-backed ExternalSecrets |
| `charts/localstorage` | PVCs via local-path-provisioner |
| `charts/longhornstorage` | PVCs via Longhorn |
| `charts/networkpolicy` | Cilium network policies |
| `charts/smbstorage` | SMB/CIFS volume mounts |

## Commands

```bash
# Lint a chart
helm lint .
helm lint charts/smbstorage

# Dry-run template render
helm template test-release . --debug --dry-run
helm template test-release charts/smbstorage --debug --dry-run

# Install helm-unittest plugin (one-time)
helm plugin install https://github.com/helm-unittest/helm-unittest

# Run all unit tests for a chart
helm unittest . --with-subchart=false

# Run a single test file
helm unittest . --with-subchart=false -f tests/deployment_config_test.yaml
```

CI runs lint, template dry-run, and `helm unittest` for every chart in a matrix job (`.github/workflows/ci.yml`).

## Architecture

### generic-service dependency wiring

The root chart declares all helper charts as `dependencies` in `Chart.yaml`. Subchart values are passed through namespaced keys in `values.yaml` (e.g., `smbstorage:`, `longhornstorage:`, `externalsecrets:`, `networkpolicy:`, `autoscale:`).

`templates/deployment.yaml` integrates with subcharts using named template calls like `{{ include "smbstorage.volumeMounts" .Subcharts.smbstorage }}` — subcharts expose named templates for volume/volumeMount injection rather than rendering those pieces themselves.

### Template helpers

Shared label/name helpers follow the pattern `ju-common.*` (e.g., `ju-common.fullname`, `ju-common.labels`, `ju-common.image`). These are defined within the chart's own `_helpers.tpl` (not in a separate library chart). Chart-identity helpers are per-chart (e.g. `generic-cronjob.*` mirrors `ju-common.*` for the cronjob).

One cross-cutting convention helper is owned by the subchart instead: `networkpolicy.workloadLabels` lives in `charts/networkpolicy/templates/_helpers.tpl` and is called from each consumer's **pod template** with the networkpolicy values subtree as context — `include "networkpolicy.workloadLabels" .Values.networkpolicy`. It derives the `custom.network/*` pod labels (from `fromNetworkLabels` / `toNetworkLabels` / `fromExternalIngressController` / `toDefaultPostgresDb`) that peers' policies key on. Passing the subtree (not `.`) keeps it independent of where the block is nested.

### externalsecrets

The `externalsecrets` chart generates `ExternalSecret` resources backed by Bitwarden via ClusterSecretStore. It supports:
- A default secret (all fields under `fields:`) with `commonRemoteKey` as default remote key
- Multiple named secrets under `secrets:` (each inherits top-level settings and can override)

Store names: `bitwarden-login` (username/password), `bitwarden-fields` (custom fields), `bitwarden-notes`, `bitwarden-attachments`.

### smbstorage

Handles SMB mounts with optional Kubernetes Secret or ExternalSecret for credentials. Each volume is a map entry under `volumes:`. The chart renders PV + PVC (static binding) + optional credential secret.

### Config mounting

The `config` key in `values.yaml` supports three mount modes:
- `config.mount.env: true` — inject all keys as env vars via `envFrom`
- `config.mount.path: /some/dir` — mount the ConfigMap as a directory (any number of keys)
- `config.mount.subPath: /exact/file.yaml` — mount a single key as a file at an exact path. **Requires exactly one key** in `config.values`; the template `fail`s on multiple keys (use `path` mode for several files). Note: `keys` returns unordered map order in Helm — always `sortAlpha` before positional access (`first`/`index`).

### networkpolicy preset selector & name

The preset CiliumNetworkPolicy's endpoint selector and resource name are **injectable** so a consumer can scope them to its own workload:
- `preset.useChartEndpointSelector: true` selects via `preset.selectorTemplate` (default `ju-common.selectorLabels`, release-based — used by generic-service).
- `preset.nameTemplate` derives the resource name (default `<release>-preset-cnp`).

Both templates render **in the networkpolicy chart's context**, so a consumer's provider may use only context-independent data — `.Release.*`, `.Values.global.*`, constants — never `.Chart.Name` or local `.Values` (those resolve to the networkpolicy chart). generic-cronjob uses this to give its policy a distinct component-based selector (`generic-cronjob.netpolSelector`) and a non-colliding name (`generic-cronjob.netpolName`). Limitation: the selector/name can't be made unique per-instance across multiple consumers in one release — override `preset.endpointSelector` + `preset.name` explicitly for that.

### Security context presets

By default, pods run with `runAsNonRoot: true`, UID 1000, GID 3000, fsGroup 2000, and `seccompProfile: RuntimeDefault`. Containers drop all capabilities with `allowPrivilegeEscalation: false`. These presets can be replaced by setting `podSecurityContext` / `containerSecurityContext` directly.

Pods also render `automountServiceAccountToken: false` explicitly (both `generic-service` and `generic-cronjob`) so no API credential is mounted into workloads that never talk to the Kubernetes API. Set `serviceAccount.automountToken: true` to opt in. The field is always rendered — a pod-level value overrides whatever the ServiceAccount object says — and falls back to `false` if the value is nulled out, since an unset field means "mount it".

### Ingress

The ingress helpers live in `templates/_ingress.tpl`. `ju-common.ingress.entries` normalises every Ingress of the release into one list; `templates/ingress.yaml` only loops over it.

- **Two forms, one per app:** `ingress` (the simple form, rendered as `<fullname>-internal`) is shorthand for `ingresses.internal`; `ingresses.<key>` (the map form, `<fullname>-<key>`) is for several ingresses or another name. `ingress` counts only while `ingresses` is empty; setting `ingress.host`/`subdomain`/`preset` next to `ingresses` fails, the rest of `ingress` is then ignored. All entries have the same fields and defaults, nothing is shared between them, and the key does not pick the preset. A `null` entry is removed.
- **Presets** (`global.baseSettings.ingress.presets.<name>`) bundle `suffix`, `issuer`, `className` and `middlewares`. An entry uses `preset:` if set, else `global.baseSettings.ingress.defaultPreset`. The chart ships no presets: they come from central values (the gitops private overlay), and a render without them fails rather than producing a plausible wrong host.
- **Host:** `subdomain` (→ `<subdomain>.<preset suffix>`) or `host` (full FQDN), never both, no default.
- **enabled:** `ingress` renders when it sets `subdomain` or `host`; `values.yaml` deliberately has no `enabled` default, so `enabled: false` switches a configured ingress off and `enabled: true` makes a missing host fail. A map entry renders unless it sets `enabled: false`, so one without a host fails.
- Per-entry `className` and `tls.clusterIssuer` override the preset's. Middlewares: preset's (unless `traefik.disableDefaultMiddlewares`), then the https redirect (TLS + `traefik.httpsRedirect`), then `traefik.middlewares`.
- **Checks** stay within one entry; nothing compares entries with each other (a duplicate host is left to Traefik). Checks on the app's own values always fail: both forms used, an entry that is not a map, host and subdomain both set, no host. Checks on baseSettings (unknown preset, missing suffix, missing issuer with TLS on) fail too, except under `global.baseSettings.preview: true`, where they render as placeholders `<preview:global.baseSettings.ingress.presets.<name>.<field>>` (via `ju-common.presetValue`, which takes the full value path from its caller). Preview is for renders without the central values, e.g. the gitops PR diff.
- CI's dry-run passes `ci/test-values.yaml` (an ingress and an httpRoute with neutral presets) and stays in hard mode on purpose, so it exercises real preset resolution.

### HTTPRoute

`templates/_httproute.tpl` (`ju-common.httpRoute.entries`) and `templates/httproute.yaml` mirror the ingress pair for Gateway API `HTTPRoute`s: `httpRoute` (simple form, `<fullname>-internal`) or `httpRoutes.<key>`, with the same form, `enabled`, host, `null` and per-entry check rules as ingresses.

- **Presets** live separately, under `global.baseSettings.httpRoute.presets.<name>` (default `global.baseSettings.httpRoute.defaultPreset`): `suffix` and `gateway.{name,namespace,sectionName}`, which becomes the route's `parentRef`. A preset may also carry `gateway.issuer`; that is read by the Gateway's own chart, not here.
- **Fields:** `subdomain` | `host`, `preset`, `path` (a `PathPrefix` match, default `/`), `servicePort`. The backend is always the release's Service. No `className`, `annotations`, `tls` or `traefik`: an HTTPRoute can only use Middlewares from its own namespace, the shared ones apply through the Traefik entrypoints, and the Gateway holds the certificate and the HTTPS redirect. `host` cannot leave the preset's suffix in practice: the Gateway listener only accepts `*.<suffix>`.
- Nothing compares Ingress and HTTPRoute hosts either; preview placeholders read `<preview:global.baseSettings.httpRoute.presets.<name>.<field>>`.

## Test structure

Tests live in `tests/` (for `generic-service`) and `charts/<name>/tests/` (for subcharts). Each file is a `helm-unittest` suite targeting specific template files. Tests use `set:` to provide values and `asserts:` with JSONPath matchers.
