{{/*
Every Ingress this release renders, normalised into one list -- the primary
`ingress` first, then each `extraIngresses` entry by name. ingress.yaml loops
over the result and knows nothing about where a field came from, so there is
exactly one code path for host, class, issuer and middlewares.

Returns YAML: {entries: [{name, host, className, issuer, tlsEnabled,
middlewares, annotations, path, pathType, serviceName, servicePort}]}

Per entry:
  preset   entry.preset, else global.baseSettings.ingress.defaultPreset.
  host     entry.host (a full FQDN) or entry.subdomain + "." + preset suffix,
           never both. The primary alone falls back to global.ingress.host /
           global.ingress.subdomain (same exclusivity).
  class    entry.className, else the preset's className.
  issuer   entry.tls.clusterIssuer, else the preset's issuer.
  middlew. the preset's middlewares (unless traefik.disableDefaultMiddlewares),
           the https redirect, then entry.traefik.middlewares.
Extras take path, pathType, serviceName and servicePort from the primary
unless they set their own; annotations are never inherited.

Checks are per entry. Those on the app's own values (host vs. subdomain, no
host, reserved name) always fail. Those on baseSettings (preset, suffix,
issuer) fail too, unless global.baseSettings.preview is set: then a missing
value renders as a placeholder naming it (see ju-common.ingress.presetValue).
*/}}
{{- define "ju-common.ingress.entries" -}}
{{- $root := . -}}
{{- $bs := .Values.global.baseSettings | default dict -}}
{{- $preview := $bs.preview | default false -}}
{{- $bsIngress := $bs.ingress | default dict -}}
{{- $presets := $bsIngress.presets | default dict -}}
{{- $redirect := dig "traefik" "httpsRedirectMiddleware" "" $bs -}}
{{- $globalIngress := .Values.global.ingress | default dict -}}
{{- $primary := .Values.ingress | default dict -}}
{{- $baseName := include "ju-common.ingressName" . -}}

{{- /* Collect [key, values] pairs: primary first, then extras in name order. */ -}}
{{- $raw := list -}}
{{- if $primary.enabled -}}
  {{- $raw = append $raw (list "internal" $primary) -}}
{{- end -}}
{{- range $key, $extra := .Values.extraIngresses | default dict -}}
  {{- if eq $key "internal" -}}
    {{- fail "extraIngresses.internal is reserved: the primary `ingress` renders as <name>-internal. Pick another name." -}}
  {{- end -}}
  {{- $extra = $extra | default dict -}}
  {{- if (hasKey $extra "enabled" | ternary $extra.enabled true) -}}
    {{- $raw = append $raw (list $key $extra) -}}
  {{- end -}}
{{- end -}}

{{- $entries := list -}}
{{- range $r := $raw -}}
  {{- $key := index $r 0 -}}
  {{- $e := index $r 1 -}}
  {{- $isPrimary := eq $key "internal" -}}
  {{- $where := ternary "ingress" (printf "extraIngresses.%s" $key) $isPrimary -}}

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
  {{- if and $isPrimary (not (or $host $subdomain)) -}}
    {{- if and $globalIngress.host $globalIngress.subdomain -}}
      {{- fail "global.ingress: set either host or subdomain, not both" -}}
    {{- end -}}
    {{- $host = $globalIngress.host | default "" -}}
    {{- $subdomain = $globalIngress.subdomain | default "" -}}
  {{- end -}}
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
        "name" (printf "%s-%s" $baseName $key)
        "host" $host
        "className" (coalesce $e.className $preset.className "")
        "issuer" $issuer
        "tlsEnabled" $tlsEnabled
        "middlewares" $middlewares
        "annotations" ($e.annotations | default dict)
        "path" (coalesce $e.path $primary.path "/")
        "pathType" (coalesce $e.pathType $primary.pathType "Prefix")
        "serviceName" (coalesce $e.serviceName $primary.serviceName (include "ju-common.serviceName" $root))
        "servicePort" (coalesce $e.servicePort $primary.servicePort $root.Values.service.port)) -}}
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

{{- define "ju-common.ingressName" -}}
{{ .Values.ingress.name | default (include "ju-common.fullname" .) }}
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
