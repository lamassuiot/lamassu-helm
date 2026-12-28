{{/*
Config file content (the "config" key) of a single AWS connector's ConfigMap.
Takes "root", "connectorID" and "instance". Shared by the ConfigMap and the
Deployment's checksum so that each connector only hashes its own config.
*/}}
{{- define "lamassu.awsConnector.config" -}}
logs:
  level: "info"

{{- include "lamassu.config.eventbus" (dict "root" .root "key" "subscriber_event_bus") | nindent 0 }}

{{- include "lamassu.config.eventbus" (dict "root" .root "key" "subscriber_dlq_event_bus" "dlq" true) | nindent 0 }}

{{- include "lamassu.config.serviceClient" (dict "root" .root "key" "dms_manager_client" "component" "dms-manager" "svcKey" "dmsManager") | nindent 0 }}

{{- include "lamassu.config.serviceClient" (dict "root" .root "key" "device_manager_client" "component" "device-manager" "svcKey" "deviceManager") | nindent 0 }}

{{- include "lamassu.config.serviceClient" (dict "root" .root "key" "ca_client" "component" "ca" "svcKey" "ca") | nindent 0 }}

connector_id: {{ .connectorID }}
aws_config:
  {{- $credentials := .instance.credentials | default dict -}}
  {{- if (dig "credentialsSecret" "name" "" .instance) -}}
    {{- if ne ($credentials.auth_method | default "default") "default" -}}
      {{- fail (printf "AWS connector %q: credentialsSecret requires credentials.auth_method: default" .connectorID) -}}
    {{- end -}}
    {{- $credentials = omit $credentials "access_key_id" "secret_access_key" "session_token" -}}
  {{- end }}
  {{ $credentials | toYaml | nindent 2 }}
{{- end }}
