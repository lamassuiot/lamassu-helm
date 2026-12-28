# Hardening a Lamassu Helm deployment

Use this guide to review the chart's security defaults and check whether your
configuration meets your cluster's admission policy before installing or upgrading.

## Chart versions covered

This guide describes the chart in the same Git revision as this page. In
particular, the development branch has hardening changes that are not in the
published `lamassu-3.8.0` tag, even though its chart metadata also says `3.8.0`.
Render the exact chart package and values you plan to deploy rather than
assuming the defaults below apply to an older release.

If you are upgrading from 3.8.0 to 4.0.0, follow the
[migration guide](../CHANGELOG/3.8.0-%3E4.0.0.md), especially
the storage migration steps for KMS and VA deployments that use local PVCs.

## Secure defaults

- The main service containers, including WFX, default to UID and GID `65532`
  with `runAsNonRoot: true`. They disallow privilege escalation, drop all
  Linux capabilities, and inherit the pod's `RuntimeDefault` seccomp profile.
- The default ServiceAccount disables automatic token mounting.
- Main service containers do not use read-only root filesystems by default.
  The Helm connectivity test does.

Review the effective settings when using custom values or images. In particular,
verify that custom images can start with the configured UID and GID and write to
any required volumes.

## Secrets management

- **Keep credentials out of Helm values and Git.** Use the chart's
  `existingSecret` settings to reference Kubernetes Secrets in the release
  namespace. For production, use External Secrets Operator (ESO) with a real
  secrets provider and grant it access only to the credentials it needs. Follow
  the [chart's ESO setup](../README.md#secret-management) for the
  expected Secret names and keys; its Fake provider is for testing only.
- **Encrypt Kubernetes Secrets at rest in etcd.** ESO syncs credentials into
  Kubernetes Secret objects, so provider-side encryption does not replace
  [Kubernetes API encryption at rest](https://kubernetes.io/docs/tasks/administer-cluster/encrypt-data/).
  On a managed cluster, verify your provider's encryption settings for
  Kubernetes Secrets. On a self-managed cluster, configure API server encryption
  for Secrets and rewrite existing Secret objects after enabling it so they are
  encrypted too. Protect etcd backups and encryption keys separately.
- **Restrict access and test rotation.** Limit who can read Secrets or create
  workloads that can use them in the release namespace. After rotating a
  provider credential, verify that ESO updates the Kubernetes Secret and that
  Lamassu uses the new value. Pods that consume the Secret through environment
  variables must be recreated to pick up the change.

KMS crypto engine entries reject inline `client_secret`, `secret_access_key`,
`session_token`, and `pin` regardless of engine type or field capitalization.
Use `credentialsSecret` for Azure and AWS credentials, and `pinSecret` for
PKCS#11 PINs.

Every KMS crypto engine entry must use the exact key `type` and a lowercase
value with no leading or trailing whitespace (for example, `type: pkcs11`).
Helm rejects malformed values and alternate keys such as `Type` or `TYPE`,
even if a valid `type` key is also present.

## Pod Security compatibility and exceptions

Do not assume that every install or upgrade satisfies the Kubernetes
[Restricted Pod Security Standard](https://kubernetes.io/docs/concepts/security/pod-security-standards/#restricted).
Check init containers, sidecars, and Helm hook Jobs and Pods as well as the main
service containers. The chart's defaults do not enforce a namespace admission
policy.

PKCS#11 compatibility depends on how the client module is provided. A
configuration that uses a root init container to stage the p11-kit client
module does not satisfy Restricted. If your namespace enforces Restricted, use a
module-staging configuration that runs as non-root with compliant capabilities,
and verify it before deploying.

## Network exposure and TLS

- **Expose only the endpoints your clients need.** Review the rendered
  `Gateway`, `HTTPRoute`, and `Service` resources. Decide which enrollment and
  revocation endpoints need to be reachable from outside the cluster. Keep
  administrative and observability endpoints private where possible, and
  require authentication and authorization where access is needed. An HTTPS
  listener does not make a route private.
- **Check each TLS connection separately.** Verify the gateway certificate,
  hostnames, and trust chain. Where policy requires TLS from the gateway to a
  backend, verify that connection independently: TLS termination at the
  gateway does not encrypt the backend connection. For enrollment flows that
  require mutual TLS, test that enrollment succeeds with a trusted client
  certificate and is rejected without one.
- **Keep internal mutual TLS enabled.** `internalTls.enabled` (the default)
  makes every service require a client certificate from the chart's service CA
  and registers the services as `x509` principals in authz, so service-to-service
  calls are authenticated and attributable instead of relying on `admin-mode`.
  Protect the CA Secret (`internalTls.ca.existingSecret` lets you supply your
  own), restrict who can read the service certificate Secrets, and plan a
  restart after certificate renewal. A principal's grants, by default Super
  Admin, apply to anyone holding that service's key.
- **Restrict who can create cert-manager `Certificate` and `CertificateRequest`
  resources in the release namespace.** The service CA `Issuer` signs any common
  name it is asked for, so whoever can create them can obtain a certificate for
  `k8s:workload:<component>` and act as that service, by default with Super
  Admin. Treat that permission like read access to the CA key.
- **Treat a service CA rotation as a revocation.** Replacing the CA does not
  revoke the old one: authz never updates existing principals, so certificates
  signed by the old CA keep their access until you delete the old `x509:*`
  principals and restart authz to re-seed them. If the old key may have leaked,
  delete them immediately.
- **Verify reachability after deployment.** From an intended client network,
  check that required endpoints work. From outside the trusted network, check
  that private endpoints are not reachable, including through any separately
  exposed Services. If you restrict pod traffic with NetworkPolicy, test the
  required dependencies as well as the paths that should be blocked.

## Backups and recovery

Back up PostgreSQL and any persistent storage used by filesystem-backed KMS or
VA. For HSM-backed keys, follow the HSM provider's backup and recovery process:
a Kubernetes or PVC backup does not recover keys held by the HSM. Encrypt
backups and restrict access to them, especially backups containing signing keys.

Before a major upgrade, test a restore in an isolated environment. Verify that
KMS can access its keys and that VA can serve the expected CRLs. For the 3.8.0
to 4.0.0 upgrade, follow the PVC steps in the migration guide linked under
[Chart versions covered](#chart-versions-covered).

## Production image pinning

Use approved image references pinned by digest in production. Several
development chart defaults use mutable tags such as `dev-v4`; the same tag
can point to a different image without a chart change. Review every image in
the rendered manifests, including init containers, sidecars, and Helm hook
Jobs and Pods. Update and verify pinned digests as part of your security
patching process.

## Verify the rendered manifests

From a checkout of the chart revision you plan to deploy, render it with your
actual release name, namespace, and values:

```shell
helm lint charts/lamassu -f /path/to/values.yaml
helm template lamassu charts/lamassu \
  --namespace lamassu \
  -f /path/to/values.yaml > rendered.yaml
```

Inspect the effective pod and container security contexts, ServiceAccount token
mounting, and required writable volumes. Repeat the check for optional
configurations you deploy, and validate the resulting objects against the
target namespace's admission policy. Rendering and linting alone do not prove
admission or successful startup. Treat the rendered manifests as sensitive:
they may contain deployment credentials.
