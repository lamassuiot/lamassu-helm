{{- define "lamassu.networkPolicy.header" -}}
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: {{ include "lamassu.componentName" (dict "root" .root "component" (printf "%s-network-policy" .component)) }}
  {{- include "lamassu.resourceMetadata" . | nindent 2 }}
spec:
  podSelector:
    matchLabels:
      app.kubernetes.io/instance: {{ .root.Release.Name | quote }}
      app.kubernetes.io/component: {{ .component | quote }}
  policyTypes:
    - Ingress
  ingress:
{{- end -}}

{{- define "lamassu.networkPolicy.sameReleaseIngress" -}}
{{- range .callers }}
- from:
    - podSelector:
        matchLabels:
          app.kubernetes.io/instance: {{ $.root.Release.Name | quote }}
          app.kubernetes.io/component: {{ . | quote }}
  ports:
    - protocol: TCP
      port: {{ $.port }}
{{- end }}
{{- end -}}

{{- define "lamassu.networkPolicy.envoyIngress" -}}
- from:
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: {{ .root.Values.networkPolicy.envoyNamespace | quote }}
      podSelector:
        matchLabels:
          gateway.envoyproxy.io/owning-gateway-name: {{ include "lamassu.componentName" (dict "root" .root "component" "gateway") | quote }}
          gateway.envoyproxy.io/owning-gateway-namespace: {{ .root.Release.Namespace | quote }}
  ports:
    - protocol: TCP
      port: {{ .port }}
{{- end -}}

{{- define "lamassu.networkPolicy.awsIoTIngress" -}}
{{- range $connectorID, $instance := .root.Values.services.connectors }}
{{- if eq $instance.type "awsiot" }}
{{ include "lamassu.networkPolicy.sameReleaseIngress" (dict "root" $.root "port" $.port "callers" (list (printf "aws-connector-%s" ($connectorID | replace "aws." "")))) }}
{{- end }}
{{- end }}
{{- end -}}
