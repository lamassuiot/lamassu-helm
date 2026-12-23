
## Unreleased

### Breaking changes

- Chart-owned Kubernetes resources now use release-scoped names in the form
  `<release>-lamassu-<component>`. Existing StatefulSet PVCs keep their old
  names, so upgrades must explicitly migrate or rebind persistent data.
- `services.connectors` is now a map keyed by connector ID. Move each former
  list item's `id` to the map key.
- The chart no longer injects pod anti-affinity or topology spread rules.
  Configure `affinity` and `topologySpreadConstraints` explicitly when needed.
- The gateway now rewrites 401 and 403 responses with a JSON body
  (`{"error": "Unauthorized"}` / `{"error": "Forbidden"}`) by default on the
  routes behind external authorization (`auth: external`). Other routes,
  including `gateway.extraRouting`
  targets such as Keycloak, keep their own error bodies. Set
  `gateway.responseOverride.unauthorized.enabled` and/or
  `gateway.responseOverride.forbidden.enabled` to `false` to keep the previous
  bodies.

- Service-to-service traffic now uses mutual TLS by default
  (`internalTls.enabled: true`). The chart creates a self-signed service CA,
  one certificate per service, and one `x509` authz principal per service with
  the Super Admin policy. Services listen on HTTPS and require client
  certificates, probes become TCP checks, and the API Gateway reaches them over
  TLS (`BackendTLSPolicy`, `EnvoyProxy.spec.backendTLS`). cert-manager is now
  required even with `tls.type: external`, and this needs images that include
  lamassuiot #831 and #939. Set `internalTls.enabled: false` only with older
  images: those that include #942 removed the `admin-mode` bypass and deny
  service-to-service calls without a client certificate. See "Internal mutual
  TLS" in the chart README.

### Improvements

- Adds standard Helm labels, secure pod defaults, optional ServiceAccount
  creation, independent startup/readiness/liveness probes, and config checksum
  rollouts.
- Uses Gateway API `v1`, validates values with JSON Schema, and validates
  rendered built-in resources with kubeconform in CI.
- Generates `VALUES.md` from `values.yaml` with helm-docs.

<a name="lamassu-3.8.0"></a>
## [lamassu-3.8.0](https://github.com/lamassuiot/lamassu-helm/compare/lamassu-3.7.0...lamassu-3.8.0) (2026-06-11)
