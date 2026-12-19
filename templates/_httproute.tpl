{{/*
Every HTTPRoute this release renders, normalised into one list. httproute.yaml
loops over the result. Same shape as ju-common.ingress.entries:

Two forms, one per app:
  httpRoute           the simple form, for one route: shorthand for
                      httpRoutes.internal, rendered as <fullname>-internal.
  httpRoutes.<key>    the map form, for several (or a name other than
                      "internal"): each entry renders as <fullname>-<key>.
`httpRoute` counts only while `httpRoutes` is empty. Nothing is shared between
entries, and the key does not pick the preset.

enabled: `httpRoute` renders when it sets subdomain or host, unless `enabled`
is set (false: off; true: a missing host fails). A map entry renders unless it
sets `enabled: false`, so one without a host fails.
Only a boolean counts as set: `enabled: null` (the values.yaml default of the
simple form) means unset. `null` removes an entry.

Returns YAML: {entries: [{name, host, gateway: {name, namespace, sectionName},
path, serviceName, servicePort}]}

Per entry:
  preset   entry.preset, else global.baseSettings.httpRoute.defaultPreset.
  host     entry.host (a full FQDN) or entry.subdomain + "." + preset suffix,
           never both. The Gateway's listener only accepts hosts under its
           *.<suffix>, so host cannot leave the preset's suffix either.
  gateway  the preset's gateway.{name,namespace,sectionName}, the parentRef.
No middlewares, annotations or TLS: an HTTPRoute can only use Middlewares from
its own namespace, the shared ones apply through the Traefik entrypoints, and
the Gateway holds the certificate and the HTTP->HTTPS redirect.

Checks are per entry, as for ingresses; nothing compares entries (or Ingress
hosts) with each other. Those on the app's own values always fail; those on
baseSettings fail unless global.baseSettings.preview is set, then render as
placeholders (ju-common.presetValue).
*/}}
{{- define "ju-common.httpRoute.entries" -}}
{{- $root := . -}}
{{- $bs := .Values.global.baseSettings | default dict -}}
{{- $preview := $bs.preview | default false -}}
{{- $bsRoute := $bs.httpRoute | default dict -}}
{{- $presets := $bsRoute.presets | default dict -}}
{{- $fullname := include "ju-common.fullname" . -}}

{{- /* Pick the form: the map if it has entries, else the simple form. */ -}}
{{- $simple := .Values.httpRoute | default dict -}}
{{- $raw := .Values.httpRoutes | default dict -}}
{{- $mapForm := gt (len $raw) 0 -}}
{{- if $mapForm -}}
  {{- if or $simple.host $simple.subdomain $simple.preset -}}
    {{- fail "httpRoute and httpRoutes are both set: use one form. With httpRoutes, the `httpRoute` block is ignored -- move its host/subdomain/preset into an httpRoutes entry (httpRoutes.internal keeps the name <fullname>-internal)." -}}
  {{- end -}}
{{- else if kindIs "bool" $simple.enabled | ternary $simple.enabled (or $simple.host $simple.subdomain) -}}
  {{- $raw = dict "internal" $simple -}}
{{- end -}}

{{- $entries := list -}}
{{- range $key, $e := $raw -}}
  {{- $where := ternary (printf "httpRoutes.%s" $key) "httpRoute" $mapForm -}}
  {{- if not (or (kindIs "map" $e) (kindIs "invalid" $e)) -}}
    {{- fail (printf "%s must be a map of httpRoute settings (host, subdomain, preset, ...), got %v" $where $e) -}}
  {{- end -}}
  {{- if and (kindIs "map" $e) (kindIs "bool" $e.enabled | ternary $e.enabled true) -}}
    {{- /* preset */ -}}
    {{- $presetName := $e.preset | default $bsRoute.defaultPreset | default "" -}}
    {{- if not (or $preview (hasKey $presets $presetName)) -}}
      {{- fail (printf "%s: httpRoute preset %q not found (known: %v). Set %s.preset, or global.baseSettings.httpRoute.defaultPreset in the central values." $where $presetName (keys $presets | sortAlpha) $where) -}}
    {{- end -}}
    {{- $preset := get $presets $presetName | default dict -}}
    {{- $presetPath := printf "global.baseSettings.httpRoute.presets.%s" ($presetName | default "[defaultPreset]") -}}

    {{- /* host */ -}}
    {{- if and $e.host $e.subdomain -}}
      {{- fail (printf "%s: set either host (a full FQDN) or subdomain, not both" $where) -}}
    {{- end -}}
    {{- $host := $e.host | default "" -}}
    {{- $subdomain := $e.subdomain | default "" -}}
    {{- if $subdomain -}}
      {{- $suffix := include "ju-common.presetValue" (dict "value" $preset.suffix "path" (printf "%s.suffix" $presetPath) "preview" $preview
            "msg" (printf "%s: httpRoute preset %q has no suffix, so subdomain %q cannot become a host" $where $presetName $subdomain)) -}}
      {{- $host = printf "%s.%s" $subdomain ($suffix | trimPrefix ".") -}}
    {{- end -}}
    {{- if not $host -}}
      {{- fail (printf "%s: no host. Set %s.subdomain (becomes <subdomain>.<preset suffix>), or %s.host for a full FQDN." $where $where $where) -}}
    {{- end -}}

    {{- /* gateway (parentRef) */ -}}
    {{- $gw := $preset.gateway | default dict -}}
    {{- $parent := dict -}}
    {{- range $field := list "name" "namespace" "sectionName" -}}
      {{- $_ := set $parent $field (include "ju-common.presetValue" (dict "value" (get $gw $field) "path" (printf "%s.gateway.%s" $presetPath $field) "preview" $preview
            "msg" (printf "%s: httpRoute preset %q has no gateway.%s, so the route has no Gateway to attach to" $where $presetName $field))) -}}
    {{- end -}}

    {{- $entries = append $entries (dict
          "name" (printf "%s-%s" $fullname $key)
          "host" $host
          "gateway" $parent
          "path" (coalesce $e.path "/")
          "serviceName" (include "ju-common.serviceName" $root)
          "servicePort" (coalesce $e.servicePort $root.Values.service.port)) -}}
  {{- end -}}
{{- end -}}
{{ dict "entries" $entries | toYaml }}
{{- end }}
