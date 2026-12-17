{{/*
Shared partials for the per-service app config rendered into each ConfigMap's
`data.config` block. These are genuinely repeated blocks (HTTP server, DB
storage, AMQP event bus, and OTel), kept separate from Kubernetes resource
helpers on purpose.
*/}}

{{/*
Common server/openapi header. Context dict:
  logsLevel    top-level `logs.level` value
  healthCheck  server.health_check value; key is omitted entirely if unset
  port         service listen port
  sse          `sse_enabled` value; key is omitted entirely if unset (device-manager only)
*/}}
{{- define "lamassu.config.header" -}}
logs:
  level: "{{ .logsLevel }}"

server:
  log_level: "debug"
  {{- if hasKey . "healthCheck" }}
  health_check: {{ .healthCheck }}
  {{- end }}
  listen_address: "0.0.0.0"
  port: {{ .port }}
  protocol: "http" #http | https
{{- if hasKey . "sse" }}

sse_enabled: {{ .sse | default false }}
{{- end }}

openapi:
  enabled: true
{{- end -}}

{{/* Resolve a service's effective port after serviceDefaults and overrides are merged. */}}
{{- define "lamassu.config.servicePort" -}}
{{- $svc := include "lamassu.svc.merged" . | fromYaml -}}
{{- $svc.port -}}
{{- end -}}

{{/*
AMQP event bus block. Context dict:
  root   chart root context ($)
  key    section name, e.g. "publisher_event_bus" | "subscriber_event_bus" | "subscriber_dlq_event_bus"
  dlq    set true to add `exchange: lamassu-dlq`
*/}}
{{- define "lamassu.config.eventbus" -}}
{{ .key }}:
  log_level: "debug"
  enabled: true
  provider: amqp
  protocol: {{ ternary "amqps" "amqp" .root.Values.amqp.tls }}
  hostname: {{ .root.Values.amqp.hostname }}
  port: {{ .root.Values.amqp.port }}
  {{- with .root.Values.amqp.ca.secretName }}
  ca_cert_file: /etc/lamassu/amqp/ca/ca.crt
  {{- end }}
  {{- with .root.Values.amqp.client.secretName }}
  client_tls_auth:
    enabled: true
    cert_file: /etc/lamassu/amqp/client/tls.crt
    key_file: /etc/lamassu/amqp/client/tls.key
  {{- end }}
  {{- if .dlq }}
  exchange: lamassu-dlq
  {{- end }}
  basic_auth:
    enabled: true
{{- end -}}

{{/* PostgreSQL storage block. Context: chart root ($) */}}
{{- define "lamassu.config.storage" -}}
storage:
  log_level: "{{ .Values.postgres.logLevel }}"
  provider: "postgres" #couch_db | postgres | dynamo_db
  hostname: {{ .Values.postgres.hostname }}
  port: {{ .Values.postgres.port }}
{{- end -}}

{{/* Authz client block, used by every service that enforces authorization checks. Context: chart root ($) */}}
{{- define "lamassu.config.authzClient" -}}
authz_client:
  log_level: debug
  auth_mode: noauth
  protocol: http
  hostname: {{ include "lamassu.componentName" (dict "root" . "component" "authz") }}
  port: {{ include "lamassu.config.servicePort" (dict "root" . "svcKey" "authz") }}
{{- end -}}

{{/*
Resolve Authz schema database mappings after applying the chart defaults and
user-provided overrides. The explicit values are copied so the merge cannot
mutate .Values.
*/}}
{{- define "lamassu.authzCredentials" -}}
{{- $authz := .Values.services.authz | default dict -}}
{{- $defaults := dict
  "pki" (dict "database" "pki")
  "authz" (dict "database" ($authz.database | default "authz"))
-}}
{{- $explicit := deepCopy ($authz.credentials | default dict) -}}
{{- toYaml (mergeOverwrite $defaults $explicit) -}}
{{- end -}}

{{/* OTel traces/logging block, guarded by observability.enabled. Context: chart root ($) */}}
{{- define "lamassu.config.otel" -}}
{{- if .Values.observability.enabled }}
otel:
  traces:
    enabled: true
    hostname: {{ .Values.observability.traces.hostname }}
    port: {{ .Values.observability.traces.port }}
    scheme: {{ .Values.observability.traces.scheme }}
    base_path: "{{ .Values.observability.traces.basePath }}"
  logging:
    enabled: true
    hostname: {{ .Values.observability.logs.hostname }}
    port: {{ .Values.observability.logs.port }}
    scheme: {{ .Values.observability.logs.scheme }}
    base_path: "{{ .Values.observability.logs.basePath }}"
  metrics:
    enabled: false
{{- end }}
{{- end -}}
