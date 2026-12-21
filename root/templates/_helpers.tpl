{{/* This repository: every Application reads its own files from here. */}}
{{- define "root.repoURL" -}}https://github.com/shravanbotuku/eks-platform-gitops.git{{- end }}

{{/*
Which version of this repository the environment follows: a branch (dev follows main) or a
tag (qa and prod follow a tag, so a change reaches them only when their pointer moves).
*/}}
{{- define "root.revision" -}}{{ .Values.gitopsRevision }}{{- end }}

{{/*
Sync settings shared by every platform Application:
- automated sync with prune and self-heal, so Git is the only way to change the platform;
- ServerSideApply, because some CRDs are too large for the client-side apply annotation;
- retry, because waves only order when Applications are created, not when they finish
  (see docs/platform.md), so an early sync can fail once before its CRDs exist.
*/}}
{{- define "root.syncPolicy" -}}
automated:
  prune: true
  selfHeal: true
syncOptions:
  - ServerSideApply=true
  - CreateNamespace=true # a no-op for namespaces that exist; external-dns and external-secrets need it
  - RespectIgnoreDifferences=true # honour ignoreDifferences when syncing, not only when comparing
retry:
  limit: 10
  backoff:
    duration: 10s
    factor: 2
    maxDuration: 3m
{{- end }}
