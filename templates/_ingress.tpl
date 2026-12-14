{{/*
Every Ingress this release renders, normalised into one list. ingress.yaml
loops over the result and knows nothing about where a field came from, so there
is exactly one code path for host, class, issuer and middlewares.

Two forms, one per app:
  ingress           the simple form, for one ingress: shorthand for
                    ingresses.internal, rendered as <fullname>-internal.
  ingresses.<key>   the map form, for several (or a name other than
                    "internal"): each entry renders as <fullname>-<key>.
`ingress` counts only while `ingresses` is empty. Every entry has the same
fields and defaults; nothing is shared between entries, and the key does not
pick the preset.

Returns YAML: {entries: [{name, host, className, issuer, tlsEnabled,
middlewares, annotations, path, pathType, serviceName, servicePort}]}

Per entry:
  preset   entry.preset, else global.baseSettings.ingress.defaultPreset.
  host     entry.host (a full FQDN) or entry.subdomain + "." + preset suffix,
           never both.
  class    entry.className, else the preset's className.
  issuer   entry.tls.clusterIssuer, else the preset's issuer.
  middlew. the preset's middlewares (unless traefik.disableDefaultMiddlewares),
           the https redirect, then entry.traefik.middlewares.

Checks are per entry. Those on the app's own values (both forms used, an entry
that is not a map, host vs. subdomain, no host) always fail. Those on
baseSettings (preset, suffix, issuer) fail too, unless global.baseSettings.preview
is set: then a missing value renders as a placeholder naming it (see
ju-common.ingress.presetValue).
*/}}
{{- define "ju-common.ingress.entries" -}}
{{- $root := . -}}
{{- $bs := .Values.global.baseSettings | default dict -}}
{{- $preview := $bs.preview | default false -}}
{{- $bsIngress := $bs.ingress | default dict -}}
{{- $presets := $bsIngress.presets | default dict -}}
{{- $redirect := dig "traefik" "httpsRedirectMiddleware" "" $bs -}}
{{- $fullname := include "ju-common.fullname" . -}}

{{- /* Pick the form: the map if it has entries, else the simple form. */ -}}
{{- $simple := .Values.ingress | default dict -}}
{{- $raw := .Values.ingresses | default dict -}}
{{- $mapForm := gt (len $raw) 0 -}}
{{- if $mapForm -}}
  {{- if or $simple.host $simple.subdomain $simple.preset -}}
    {{- fail "ingress and ingresses are both set: use one form. With ingresses, the `ingress` block is ignored -- move its host/subdomain/preset into an ingresses entry (ingresses.internal keeps the name <fullname>-internal)." -}}
  {{- end -}}
{{- else if $simple.enabled -}}
  {{- $raw = dict "internal" $simple -}}
{{- end -}}

{{- $entries := list -}}
{{- range $key, $e := $raw -}}
  {{- $where := ternary (printf "ingresses.%s" $key) "ingress" $mapForm -}}
  {{- /* null removes an entry, e.g. from one environment's values */ -}}
  {{- if not (or (kindIs "map" $e) (kindIs "invalid" $e)) -}}
    {{- fail (printf "%s must be a map of ingress settings (host, subdomain, preset, ...), got %v" $where $e) -}}
  {{- end -}}
  {{- if and (kindIs "map" $e) (hasKey $e "enabled" | ternary (get $e "enabled") true) -}}
    {{- /* preset */ -}}
    {{- $presetName := $e.preset | default $bsIngress.defaultPreset | default "" -}}
    {{- if not (or $preview (hasKey $presets $presetName)) -}}
      {{- fail (printf "%s: ingress preset %q not found (known: %v). Set %s.preset, or global.baseSettings.ingress.defaultPreset in the central values." $where $presetName (keys $presets | sortAlpha) $where) -}}
    {{- end -}}
    {{- $preset := get $presets $presetName | default dict -}}
    {{- $fact := dict "preview" $preview "preset" ($presetName | default "[defaultPreset]") -}}

    {{- /* host */ -}}
    {{- if and $e.host $e.subdomain -}}
      {{- fail (printf "%s: set either host (a full FQDN) or subdomain, not both" $where) -}}
    {{- end -}}
    {{- $host := $e.host | default "" -}}
    {{- $subdomain := $e.subdomain | default "" -}}
    {{- if $subdomain -}}
      {{- $suffix := include "ju-common.ingress.presetValue" (merge (dict "field" "suffix" "value" $preset.suffix
            "msg" (printf "%s: ingress preset %q has no suffix, so subdomain %q cannot become a host" $where $presetName $subdomain)) $fact) -}}
      {{- $host = printf "%s.%s" $subdomain ($suffix | trimPrefix ".") -}}
    {{- end -}}
    {{- if not $host -}}
      {{- fail (printf "%s: no host. Set %s.subdomain (becomes <subdomain>.<preset suffix>), or %s.host for a full FQDN." $where $where $where) -}}
    {{- end -}}

    {{- /* tls, class, middlewares */ -}}
    {{- $tls := $e.tls | default dict -}}
    {{- $tlsEnabled := hasKey $tls "enabled" | ternary $tls.enabled true -}}
    {{- $issuer := "" -}}
    {{- if $tlsEnabled -}}
      {{- $issuer = include "ju-common.ingress.presetValue" (merge (dict "field" "issuer" "value" (coalesce $tls.clusterIssuer $preset.issuer "")
            "msg" (printf "%s: TLS is enabled but neither %s.tls.clusterIssuer nor preset %q sets an issuer" $where $where $presetName)) $fact) -}}
    {{- end -}}
    {{- $traefik := $e.traefik | default dict -}}
    {{- if not (hasKey $traefik "httpsRedirect") -}}
      {{- $traefik = merge (dict "httpsRedirect" true) $traefik -}}
    {{- end -}}
    {{- $middlewares := include "ju-common.traefik.computeMiddlewares" (dict "defaultMiddlewares" $preset.middlewares "traefikConfig" $traefik "tlsEnabled" $tlsEnabled "httpsRedirectMiddleware" $redirect) -}}

    {{- $entries = append $entries (dict
          "name" (printf "%s-%s" $fullname $key)
          "host" $host
          "className" (coalesce $e.className $preset.className "")
          "issuer" $issuer
          "tlsEnabled" $tlsEnabled
          "middlewares" $middlewares
          "annotations" ($e.annotations | default dict)
          "path" (coalesce $e.path "/")
          "pathType" (coalesce $e.pathType "Prefix")
          "serviceName" (coalesce $e.serviceName (include "ju-common.serviceName" $root))
          "servicePort" (coalesce $e.servicePort $root.Values.service.port)) -}}
  {{- end -}}
{{- end -}}
{{ dict "entries" $entries | toYaml }}
{{- end }}

{{/*
A value an ingress needs from its preset (baseSettings). Returns .value if set.
Otherwise fails with .msg -- or, when global.baseSettings.preview is on, returns
a placeholder naming the missing value, so a render without the central values
still shows what would go there. The placeholder is not a valid hostname or
issuer: should it ever reach a cluster, the API server rejects it.
Call with a dict: "value" "field" "preset" "preview" "msg".
*/}}
{{- define "ju-common.ingress.presetValue" -}}
{{- if .value -}}
{{ .value }}
{{- else if .preview -}}
<preview:global.baseSettings.ingress.presets.{{ .preset }}.{{ .field }}>
{{- else -}}
{{ fail .msg }}
{{- end -}}
{{- end -}}

{{/*
Compute the final Traefik middleware annotation value.
Call with a dict: "defaultMiddlewares" <string|list> "traefikConfig" <map>
  "tlsEnabled" <bool> "httpsRedirectMiddleware" <string>
Order: defaultMiddlewares, httpsRedirectMiddleware (when TLS+httpsRedirect), chart middlewares
Both defaultMiddlewares and traefikConfig.middlewares accept a comma-separated string or a list.
*/}}
{{- define "ju-common.traefik.computeMiddlewares" -}}
{{- $traefikConfig := .traefikConfig | default dict }}
{{- $middlewareParts := list }}
{{- if not $traefikConfig.disableDefaultMiddlewares }}
  {{- if kindIs "slice" .defaultMiddlewares }}
    {{- $middlewareParts = concat $middlewareParts .defaultMiddlewares }}
  {{- else if .defaultMiddlewares }}
    {{- $middlewareParts = append $middlewareParts .defaultMiddlewares }}
  {{- end }}
{{- end }}
{{- if and .tlsEnabled $traefikConfig.httpsRedirect .httpsRedirectMiddleware }}
  {{- $middlewareParts = append $middlewareParts .httpsRedirectMiddleware }}
{{- end }}
{{- if kindIs "slice" $traefikConfig.middlewares }}
  {{- $middlewareParts = concat $middlewareParts $traefikConfig.middlewares }}
{{- else if $traefikConfig.middlewares }}
  {{- $middlewareParts = append $middlewareParts $traefikConfig.middlewares }}
{{- end }}
{{- join "," $middlewareParts }}
{{- end }}
