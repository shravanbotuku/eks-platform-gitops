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

{{/* The image by digest when there is one, else by tag. One of them is required. */}}
{{- define "app.image" -}}
{{- if .Values.image.digest -}}
{{ .Values.image.repository }}@{{ .Values.image.digest }}
{{- else if .Values.image.tag -}}
{{ .Values.image.repository }}:{{ .Values.image.tag }}
{{- else -}}
{{ fail "image.digest or image.tag is required" }}
{{- end -}}
{{- end }}
