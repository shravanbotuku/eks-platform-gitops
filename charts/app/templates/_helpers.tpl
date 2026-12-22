{{- define "app.labels" -}}
app.kubernetes.io/name: {{ .Values.app }}
app.kubernetes.io/part-of: {{ .Values.application }}
platform.io/team: {{ .Values.team }}
app.kubernetes.io/managed-by: argocd
{{- end }}

{{- define "app.selector" -}}
app.kubernetes.io/name: {{ .Values.app }}
app.kubernetes.io/component: server
{{- end }}

{{/*
The image: the platform's registry host, the service's image name, and the digest when there is one,
else the tag. One of digest and tag is required. With a platform registry the name must not bring
a host of its own (a first part with a dot, a colon, capitals and so on), or the address would be wrong.
*/}}
{{- define "app.image" -}}
{{- $name := .Values.image.repository -}}
{{- with .Values.imageRegistry -}}
{{- if regexMatch "^[^/]*[^a-z0-9/-][^/]*/" $name -}}
{{ fail (printf "image.repository must be the name only, without a registry host: %s" $name) }}
{{- end -}}
{{- $name = printf "%s/%s" . $name -}}
{{- end -}}
{{- if .Values.image.digest -}}
{{ $name }}@{{ .Values.image.digest }}
{{- else if .Values.image.tag -}}
{{ $name }}:{{ .Values.image.tag }}
{{- else -}}
{{ fail "image.digest or image.tag is required" }}
{{- end -}}
{{- end }}
