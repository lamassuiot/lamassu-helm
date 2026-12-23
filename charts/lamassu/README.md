# lamassu

PKI for Industrial IoT for Kubernetes

For production deployments, see [Hardening a Lamassu Helm deployment](docs/hardening.md).

## Maintainers

| Name | Email | Url |
| ---- | ------ | --- |
| lamassuiot |  |  |

## Source Code

* <https://github.com/lamassuiot>
* <https://github.com/lamassuiot/lamassu-kubernetes-chart>

### Template conventions

Every Deployment and StatefulSet is an explicit manifest. Each component owns
its replicas, selectors, containers, probes, ports, volumes, and pod behavior,
so its runtime contract can be read and changed in one file.

Shared helpers are limited to small policies such as effective service values,
metadata, probes, pod placement, Services, HPAs, PDBs, and HTTPRoutes. They do
not render complete workloads or accept pre-rendered YAML. `values.schema.json`
defines the common value types and constraints checked by `helm lint` and
`helm template`.

All chart-owned names are release-scoped and carry the recommended Kubernetes
application labels. Workload pods do not mount service account tokens by
default, use the RuntimeDefault seccomp profile, and drop Linux capabilities.
The chart leaves affinity and topology spread empty unless configured by the
operator.

> **Upgrade notice:** this version changes chart-owned resource names to the
> release-scoped form `<release>-lamassu-<component>`. StatefulSet PVCs are not
> renamed by Kubernetes; plan a data migration or bind existing data before an
> in-place upgrade. The default pod `fsGroup` is `65532`; Kubernetes may apply
> that group to mounted volumes such as VA CRL and KMS crypto-engine storage.
> `fsGroupChangePolicy: OnRootMismatch` limits recursive ownership changes when
> the volume root already has the expected group, but operators should still
> verify access for backup helpers or jobs using a different GID. AWS connectors
> are now configured as a map keyed by their stable connector ID instead of a
> list containing `id` fields.

## AMQP TLS

Set `amqp.tls: true` to use AMQPS and configure `amqp.port` to the broker's TLS
listener. System-trusted CA certificates are used by default. To trust a private
CA, create a Secret in the release namespace containing its PEM certificate and
set `amqp.ca.secretName` (and `certificateKey` if the Secret data key is not
`ca.crt`).

For brokers that require mutual TLS, also create a Secret containing the client
certificate and private key, then set `amqp.client.secretName`. The default
Secret data keys are `tls.crt` and `tls.key`; override them with
`certificateKey` and `privateKeyKey` if needed. The chart mounts configured
Secrets read-only into all AMQP-consuming Lamassu pods. These certificate
options require `amqp.tls: true`; the client private key is mounted with
restrictive permissions.
The AMQP client loads TLS certificates at startup, so restart the consuming
pods after updating either Secret.

```yaml
amqp:
  tls: true
  port: 5671
  ca:
    secretName: rabbitmq-ca
  client:
    secretName: lamassu-amqp-client
```

## Internal mutual TLS

By default (`internalTls.enabled: true`) the services of the PKI authenticate
each other with mutual TLS instead of the `X-Principal-ID: admin-mode` bypass:

- The chart creates a self-signed **service CA** (a Secret generated on first
  install and reused on upgrades) and a cert-manager `Issuer` backed by it.
- Every service (`ca`, `kms`, `va`, `device-manager`, `dms-manager`, `alerts`,
  `authz` and each AWS connector) gets its own certificate whose CN is
  `k8s:workload:<component>` (for example `k8s:workload:ca`) and whose DNS names
  are the release-scoped Service name. It is used as the server certificate and
  as the client certificate of its outgoing calls.
- Service certificates are ECDSA P-384 (the gateway is configured to offer P-384,
  not P-256, when it connects to the services).
- Services listen on HTTPS with `mutual_tls.validation_mode: strict`: a client
  without a certificate signed by the service CA is rejected in the handshake.
- The API Gateway reaches the services over TLS too: it presents its own
  client certificate (`EnvoyProxy.spec.backendTLS`) and verifies each service
  with a `BackendTLSPolicy`. This includes the `ext_authz` call to `authz`.
- One `x509` principal per service identity is seeded in authz
  (`match_mode: cn_and_ca`, pinned to the service CA by fingerprint) with the
  policies in `internalTls.principals.policyIds`, by default Super Admin.
- Kubernetes probes become TCP checks, because the kubelet cannot present a
  client certificate.

Things to know:

- **Requires images that include lamassuiot #831 and #939.** Without #939 the
  gateway's certificate is taken as the identity of every user request; without
  #831 the services do not use the service CA or their certificate when they
  call `authz`. Only set `internalTls.enabled: false` with older images.
- **Do not disable it with images that include lamassuiot #942.** They no longer
  have the `admin-mode` bypass, so without a client certificate every
  service-to-service call is denied (401/403).
- Services read their certificate at startup. Renewal (`internalTls.certificate`)
  needs a pod restart, for example with a Secret reloader.
- Authz bootstrap never updates an existing principal. If the service CA
  changes, delete the old `x509:*` principals from authz and restart it so they
  are re-seeded against the new CA. Until then internal calls are denied and
  certificates signed by the old CA keep their access. The same applies when the
  CN changes.
- Each internal principal is named `<Component> Workload (k8s resource)` (for
  example `AuthZ Workload (k8s resource)`) and described as
  `k8s:workload:<component>`. This needs an authz image that supports
  `description` in bootstrap entries (lamassuiot #941); older images ignore it.
- Rendering without cluster access (`helm template`, GitOps tools that do not
  support `lookup`) generates a new CA on every render. Create the CA Secret
  yourself and set `internalTls.ca.existingSecret` and `internalTls.ca.certificate`.
  If the PEM holds a chain, the CA that signs must come first.
- cert-manager must be installed, also when `tls.type` is `external`.

## Secret management

The chart consumes Kubernetes Secrets in the Lamassu release namespace. Use
`existingSecret` and key names in Helm values; do not put passwords in the
values file. The database migration hook needs its Secrets before Helm starts,
so wait for ESO synchronization before `helm install` or `helm upgrade`.

The chart does not install ESO or configure a provider. The example below uses
ESO's Fake provider for local testing; the sample values are stored in the
`ClusterSecretStore` and must not be used in production.

### Install ESO and create test Secrets

Install ESO and its CRDs:

```bash
helm repo add external-secrets https://charts.external-secrets.io
helm repo update
helm upgrade --install external-secrets external-secrets/external-secrets \
  --version 0.20.2 \
  --namespace external-secrets --create-namespace \
  --set installCRDs=true \
  --wait --timeout 5m
```

Create the release namespace:

```bash
kubectl create namespace lamassu --dry-run=client -o yaml | kubectl apply -f -
```

Apply one Fake `ClusterSecretStore` and two `ExternalSecret` resources. Use
sample credentials that match the PostgreSQL and RabbitMQ services in your test
environment:

```bash
kubectl apply -f - <<'EOF'
apiVersion: external-secrets.io/v1
kind: ClusterSecretStore
metadata:
  name: lamassu-example-fake
spec:
  provider:
    fake:
      data:
        - key: /lamassu/postgres/username
          value: "admin"
        - key: /lamassu/postgres/password
          value: "test-postgres-password"
        - key: /lamassu/amqp/username
          value: "admin"
        - key: /lamassu/amqp/password
          value: "test-amqp-password"
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: lamassu-postgres
  namespace: lamassu
spec:
  refreshInterval: 1h
  secretStoreRef:
    name: lamassu-example-fake
    kind: ClusterSecretStore
  target:
    name: lamassu-postgres
    creationPolicy: Owner
  data:
    - secretKey: username
      remoteRef:
        key: /lamassu/postgres/username
    - secretKey: password
      remoteRef:
        key: /lamassu/postgres/password
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: lamassu-amqp
  namespace: lamassu
spec:
  refreshInterval: 1h
  secretStoreRef:
    name: lamassu-example-fake
    kind: ClusterSecretStore
  target:
    name: lamassu-amqp
    creationPolicy: Owner
  data:
    - secretKey: username
      remoteRef:
        key: /lamassu/amqp/username
    - secretKey: password
      remoteRef:
        key: /lamassu/amqp/password
EOF
```

Wait for ESO to create both Secrets before installing the chart:

```bash
for name in lamassu-postgres lamassu-amqp; do
  kubectl wait --for=condition=Ready "externalsecret/$name" \
    --namespace lamassu --timeout=2m
  kubectl get secret "$name" --namespace lamassu
done
```

Reference the generated Secrets in your values file. Set the service hostnames
and ports to match your environment:

```yaml
postgres:
  hostname: postgresql
  existingSecret: lamassu-postgres
  usernameKey: username
  passwordKey: password

amqp:
  hostname: rabbitmq
  existingSecret: lamassu-amqp
  usernameKey: username
  passwordKey: password
```

Install or upgrade Lamassu after the Secrets are ready:

```bash
helm upgrade --install lamassu ./charts/lamassu \
  --namespace lamassu \
  --values lamassu-values.yaml
```

This values file configures Lamassu; it does not create database users or
configure PostgreSQL/RabbitMQ. Configure those services with matching
credentials. SMTP can use the same pattern with
`services.alerts.smtp_server.existingSecret`.

For production, replace the Fake store's `provider.fake` block with the
provider-specific configuration for your ESO `SecretStore` or
`ClusterSecretStore`; adjust `remoteRef.key` to match that backend. The target
Secret names and data keys, plus the Lamassu `existingSecret` values, can stay
the same. See the [ESO provider documentation](https://external-secrets.io/latest/provider/)
for provider setup. ESO synchronizes credentials; it does not create database
accounts or configure the services that consume them.

### Per-schema Authz credentials

The chart configures the `pki` and `authz` schema mappings automatically when
`services.authz.credentials` is omitted:

```yaml
services:
  authz:
    database: authz
    credentials:
      pki:
        database: pki
      authz:
        database: authz
```

The `authz` schema database follows `services.authz.database`, while the PKI
schema uses the `pki` database by default. Authz schema credentials use the
global PostgreSQL Secret and key names unless overridden. A schema can reference
a separate Secret:

```yaml
services:
  authz:
    credentials:
      pki:
        database: pki
        existingSecret: lamassu-authz-pki
        usernameKey: user
        passwordKey: pass
      authz:
        database: authz
```

In this example, `pki` uses the `user` and `pass` keys from
`lamassu-authz-pki`; `authz` inherits the global PostgreSQL Secret. Every
referenced Secret must exist before the migration hook starts.

### Security and rotation

Kubernetes Secrets require appropriate RBAC and encryption-at-rest
configuration; authorized namespace users can read them. Lamassu receives
Secret values through environment variables, so restart affected pods after
rotation. Inline AWS connector credentials, other KMS crypto-engine settings,
and VA S3 settings remain ConfigMap-backed and should have appropriate access
controls.

### AWS connector credentials

Prefer IAM workload identity (for example IRSA or EKS Pod Identity) over
static credentials. To use AWS credentials from an existing Kubernetes Secret
instead, set `credentialsSecret` alongside the connector's `credentials` block
and use `auth_method: default`:

```yaml
services:
  connectors:
    aws-production:
      type: awsiot
      image: ghcr.io/lamassuiot/lamassu-aws-connector:dev-v4
      credentials:
        auth_method: default
        region: eu-west-1
      credentialsSecret:
        name: lamassu-aws-connector
        accessKeyIDKey: access_key_id
        secretAccessKeyKey: secret_access_key
```

The chart injects `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` only into
that connector's pod. The key names shown above are the defaults. For temporary
credentials, also set `credentialsSecret.sessionTokenKey` to the Secret key
that holds the token; the chart injects it as `AWS_SESSION_TOKEN`.

The Secret must exist in the release namespace before installation or upgrade.
Restart the connector after rotating its contents. For existing installations,
follow the [inline AWS credential migration steps](CHANGELOG/3.8.0-%3E4.0.0.md#move-inline-aws-connector-credentials-to-secrets)
to remove the old values and verify the upgraded connector.

Connector instances using IAM roles or another default credential-chain
provider can omit `credentialsSecret`.

### AWS crypto engine credentials

Prefer workload identity or IAM roles. AWS crypto engines can share a workload
identity with `auth_method: default` and no `credentialsSecret`, or select a
role per engine with `auth_method: role` and `role_arn`.

Inline `secret_access_key` and `session_token` are rejected for both `aws_kms`
and `aws_secrets_manager`. A referenced Secret must already exist in the
release namespace.

**Static authentication.** With `auth_method: static`,
keep `access_key_id` in Helm values and reference an existing Kubernetes Secret
for the secret access key and optional session token. This requires a KMS image that includes
[lamassuiot/lamassuiot#912](https://github.com/lamassuiot/lamassuiot/pull/912).

```yaml
services:
  kms:
    cryptoEngines:
      defaultEngineID: aws-prod.1
      engines:
        - id: aws-prod.1
          type: aws_kms
          region: eu-west-1
          auth_method: static
          access_key_id: EXAMPLE_ACCESS_KEY_ID
          credentialsSecret:
            name: aws-kms-credentials
```

**Default authentication with a Secret.** If the KMS workload has exactly one
AWS crypto engine, use the same example with `auth_method: default` (or omit
`auth_method`), remove `access_key_id`, and put it in the Secret instead. The
chart injects `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, and optionally
`AWS_SESSION_TOKEN` into the KMS container. It rejects this configuration if
a second AWS engine is present, because these variables are shared by the
whole container. Non-AWS engines do not count toward this limit.

The chart reads the Secret keys `access_key_id` (default auth only) and
`secret_access_key` unless you set `credentialsSecret.accessKeyIDKey` or
`credentialsSecret.secretAccessKeyKey`, respectively.
For temporary credentials, also set `credentialsSecret.sessionTokenKey` to
the key holding the session token. Restart KMS pods after rotating the Secret.
If upgrading from inline credentials, follow the
[AWS crypto engine migration steps](CHANGELOG/3.8.0-%3E4.0.0.md#move-inline-aws-crypto-engine-credentials-to-secrets).

### Azure Key Vault crypto engine credentials

For `azure_keyvault` and `azure_keyvault_secrets` engines using `auth_method: secret`,
keep the tenant and client IDs in Helm values and put the client secret in an existing
Kubernetes Secret in the Helm release namespace.

```yaml
services:
  kms:
    cryptoEngines:
      defaultEngineID: azure-prod.1
      engines:
        - id: azure-prod.1
          type: azure_keyvault
          vault_url: https://example.vault.azure.net
          auth_method: secret
          tenant_id: example-tenant-id
          client_id: example-client-id
          credentialsSecret:
            name: azure-key-vault-credentials
```

The chart reads the `client_secret` key unless you set `credentialsSecret.clientSecretKey`.
It injects the Secret reference into the KMS container, not the ConfigMap. Remove any
inline `client_secret` when using `credentialsSecret`. Restart the KMS pods after
rotating the Secret so the process picks up the new value.

#### Mount an Azure client certificate and key with kubectl

Use these steps if you're adding an Azure crypto engine with certificate
authentication to an existing Helm release. Azure crypto engines are new in
4.0.0, so this is optional setup, not a 3.8.0 upgrade requirement. The chart
does not mount Azure certificate Secrets automatically; patch the KMS workload
to mount the Secret read-only, regardless of how it was created.

You need a PEM certificate registered on the Microsoft Entra application and
its matching PEM RSA private key, plus permission to provision the Secret
and patch the KMS workload in the release namespace.

1. Make sure a Secret named `azure-kms-client-cert` exists in the Helm release
   namespace with the certificate under `tls.crt` and the private key under
   `tls.key`. Either create it directly from local files or use ESO:

   - **Directly from local files:**

     ```sh
     kubectl -n lamassu create secret tls azure-kms-client-cert \
       --cert=./client.crt --key=./client.key
     ```

     Replace `lamassu` with your release namespace.
   - **With ESO:** Use an `ExternalSecret` backed by a real secret provider
     to create the same Kubernetes Secret with those two data keys. Wait
     until the `ExternalSecret` reports `Ready` before continuing. Skip the
     `kubectl create secret tls` command; don't put a real private key in
     the Fast Lane Fake store.

2. Look up the KMS workload, using your release name and namespace:

   ```sh
   NAMESPACE=lamassu
   RELEASE=lamassu

   kubectl -n "$NAMESPACE" get deployment,statefulset \
     -l "app.kubernetes.io/instance=$RELEASE,app.kubernetes.io/component=kms" \
     -o name
   ```

3. Set `KMS_WORKLOAD` to the exact resource printed above, then patch it and
   wait for the rollout. This example uses the chart's default pod `fsGroup`
   to give the non-root KMS process read access to the files.

   ```sh
   KMS_WORKLOAD=deployment.apps/lamassu-kms

   kubectl -n "$NAMESPACE" patch "$KMS_WORKLOAD" --type=strategic --patch '
   spec:
     template:
       spec:
         volumes:
           - name: azure-kms-client-cert
             secret:
               secretName: azure-kms-client-cert
               defaultMode: 288
         containers:
           - name: kms
             volumeMounts:
               - name: azure-kms-client-cert
                 mountPath: /etc/lamassuiot/azure-client
                 readOnly: true
   '

   kubectl -n "$NAMESPACE" rollout status "$KMS_WORKLOAD"
   ```

   `288` is decimal for file mode `0440`.

4. In your Helm values, configure the Azure engine entry with `id`, `type`,
   `vault_url`, `tenant_id`, and `client_id`, plus the fields below. Do not
   set `credentialsSecret` or an inline `client_secret` for certificate auth.

   ```yaml
   auth_method: certificate
   certificate_path: /etc/lamassuiot/azure-client/tls.crt
   key_path: /etc/lamassuiot/azure-client/tls.key
   ```

   Apply the values with your usual Helm upgrade, confirm the mount is still present,
   and run `kubectl -n "$NAMESPACE" rollout status "$KMS_WORKLOAD"` again. Test an
   operation against that Azure engine to verify authentication.

The `kubectl` patch is not part of the Helm release. For repeatable deployments,
apply the same workload patch with a Helm post-renderer. Restart KMS after rotating
the certificate or key so it reads the new files. Keep private key material out of
Helm values and ConfigMaps.

### Fast-lane testing

The fast-lane script installs ESO Fake by default and creates test-only
credentials for its dependencies. Do not use that Fake store in production;
see the repository
[fast-lane instructions](../../README.md#option-2-fast-lane-installation).

## Values

The complete generated values reference is maintained in [VALUES.md](VALUES.md).

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| global.imagePullPolicy | string | `"Always"` | Image pull policy for all containers |
| global.imagePullSecrets | list | `[]` | Image pull secrets applied to every Lamassu pod |
| nameOverride | string | `""` | Partially override release-scoped names |
| fullnameOverride | string | `""` | Fully override the release-scoped name prefix |
| commonLabels | object | `{}` | Labels added to chart-managed resources |
| commonAnnotations | object | `{}` | Annotations added to chart-managed resources |
| serviceAccount.create | bool | `true` | Create a release-scoped ServiceAccount |
| serviceAccount.automountServiceAccountToken | bool | `false` | Mount the Kubernetes API token into Lamassu pods |
| **TLS Configuration** | | | |
| tls.type | string | `"certManager"` | TLS certificate provider. Allowed values: `certManager`, `external` |
| tls.certManagerOptions.clusterIssuer | string | `""` | CertManager ClusterIssuer to use to sign the certificate |
| tls.certManagerOptions.issuer | string | `""` | CertManager Issuer to use (ignored if clusterIssuer is set) |
| tls.certManagerOptions.certSpec.commonName | string | `"dev.lamassu.io"` | Common name for the certificate |
| tls.certManagerOptions.certSpec.hostnames | list | `["dev.lamassu.io"]` | DNS names to include in the certificate |
| tls.certManagerOptions.certSpec.addresses | list | `[]` | IP addresses to include in the certificate |
| tls.certManagerOptions.certSpec.duration | string | `"2160h"` | Certificate validity duration (90 days) |
| tls.externalOptions.secretName | string | `""` | Secret name for external TLS certificate (must have `tls.crt` and `tls.key` keys) |
| **Gateway Configuration** | | | |
| internalTls.ca.certificate | string | `""` | PEM of the CA certificate in `existingSecret`. Optional when the chart can read the Secret from the cluster; required when rendering without cluster access (`helm template`, GitOps tools), because authz principals are pinned to this certificate. If it holds a chain, the CA that signs must come first. Setting it without `existingSecret` is an error. |
| internalTls.ca.commonName | string | `"k8s-lamassu-services"` | Common name of the generated service CA. |
| internalTls.ca.existingSecret | string | `""` | Use your own CA instead of generating one: name of an existing Secret in the release namespace with the CA certificate and private key (`tls.crt` and `tls.key`). cert-manager signs the service certificates with it. |
| internalTls.ca.validityDays | int | `3650` | Validity of the generated service CA, in days. The CA is not rotated automatically. |
| internalTls.certificate.duration | string | `"8760h"` | Validity of each service certificate. Services read their certificate at startup, so restart them (for example with a Secret reloader) after renewal. 8760h == 365 days |
| internalTls.certificate.renewBefore | string | `"720h"` | How long before expiry cert-manager renews a service certificate. 720h == 30 days |
| internalTls.clusterDomain | string | `"cluster.local"` | DNS suffix of the cluster, used for the fully-qualified names in service certificates. |
| internalTls.enabled | bool | `true` | Serve every Lamassu service over HTTPS with strict client-certificate validation, authenticate service-to-service calls with mTLS, and make the API Gateway reach the services over mTLS. |
| internalTls.principals.policyIds | list | `["lamassu.a6811b60-5f89-4ce7-badb-78ea234794d3"]` | authz policies granted to every internal service principal. The default is the Super Admin policy, the same access the services had through admin-mode. |
| gateway.className | string | `"eg"` | GatewayClass used by the generated Gateway |
| gateway.addresses | list | `[]` | IP addresses for Envoy Gateway (for non-LoadBalancer scenarios) |
| gateway.ports.http | int | `80` | HTTP port for the Gateway |
| gateway.ports.https | int | `443` | HTTPS port for the Gateway |
| gateway.extraRouting | list | `[]` | Additional HTTP routes to expose through the Gateway |
| gateway.responseOverride.unauthorized | object | `{"enabled":true,"contentType":"application/json","body":"{\"error\": \"Unauthorized\"}"}` | Rewrite 401 responses with a custom body on routes behind external authorization (auth=external) |
| gateway.responseOverride.forbidden | object | `{"enabled":true,"contentType":"application/json","body":"{\"error\": \"Forbidden\"}"}` | Rewrite 403 responses with a custom body on routes behind external authorization (auth=external) |
| **Database Configuration** | | | |
| postgres.hostname | string | `""` | PostgreSQL server hostname |
| postgres.port | int | `5432` | PostgreSQL server port |
| postgres.existingSecret | string | `""` | Existing Secret containing PostgreSQL credentials. Prefer this over username/password. |
| postgres.username | string | `""` | PostgreSQL username fallback for local testing. Prefer existingSecret in shared or production values. |
| postgres.usernameKey | string | `"username"` | Secret data key containing the PostgreSQL username. |
| postgres.password | string | `""` | PostgreSQL password fallback for local testing. Do not commit plaintext credentials; prefer existingSecret. |
| postgres.passwordKey | string | `"password"` | Secret data key containing the PostgreSQL password. |
| **Message Queue Configuration** | | | |
| amqp.hostname | string | `""` | AMQP server hostname |
| amqp.port | int | `5672` | AMQP server port |
| amqp.existingSecret | string | `""` | Existing Secret containing AMQP credentials. Prefer this over username/password. |
| amqp.username | string | `""` | AMQP username fallback for local testing. Prefer existingSecret in shared or production values. |
| amqp.usernameKey | string | `"username"` | Secret data key containing the AMQP username. |
| amqp.password | string | `""` | AMQP password fallback for local testing. Do not commit plaintext credentials; prefer existingSecret. |
| amqp.passwordKey | string | `"password"` | Secret data key containing the AMQP password. |
| amqp.tls | bool | `false` | Enable AMQP over TLS (AMQPS). Set `port` to the broker's TLS listener port if it differs from `5672`. |
| amqp.ca.secretName | string | `""` | Existing Secret in the release namespace containing the private CA certificate trusted for the AMQP broker. Leave empty to use system-trusted CAs. |
| amqp.ca.certificateKey | string | `"ca.crt"` | Secret data key containing the CA certificate in PEM format. |
| amqp.client.secretName | string | `""` | Existing Secret in the release namespace containing the client certificate and private key for AMQP mutual TLS. Leave empty when the broker does not require a client certificate. |
| amqp.client.certificateKey | string | `"tls.crt"` | Secret data key containing the client certificate in PEM format. |
| amqp.client.privateKeyKey | string | `"tls.key"` | Secret data key containing the client private key in PEM format. |
| **Authentication & Authorization** | | | |
| auth.oidc.frontend.clientId | string | `"frontend"` | OIDC client ID for the frontend |
| auth.oidc.frontend.authority | string | `"https://${window.location.host}/auth/realms/lamassu"` | OIDC provider base URL (can be a JS expression) |
| auth.externalAuthorization.enabled | bool | `true` | Protect routes labeled `auth=external` with Envoy Gateway external authorization |
| auth.externalAuthorization.serviceName | string | `""` | Kubernetes Service name for external authorization; empty derives the release-scoped authz Service |
| auth.externalAuthorization.servicePort | int or null | `null` | Kubernetes Service port for the external authorization endpoint. Defaults to the effective `services.authz.port` |
| auth.externalAuthorization.path | string | `"/v1/ext_authz/check"` | HTTP path that replaces the original request path for the external authorization check. Requires Envoy Gateway v1.8.0+ |
| auth.externalAuthorization.failOpen | bool | `false` | Allow traffic when the external authorization service cannot be reached |
| **Service Images** | | | |
| services.ui.image | string | `"ghcr.io/lamassuiot/lamassu-ui:dev"` | Docker image for UI component |
| services.ca.image | string | `"ghcr.io/lamassuiot/lamassu-ca:dev-v4"` | Docker image for CA component |
| services.va.image | string | `"ghcr.io/lamassuiot/lamassu-va:dev-v4"` | Docker image for VA component |
| services.kms.image | string | `"ghcr.io/lamassuiot/lamassu-kms:dev-v4"` | Docker image for KMS component |
| services.deviceManager.image | string | `"ghcr.io/lamassuiot/lamassu-devmanager:dev-v4"` | Docker image for Device Manager component |
| services.dmsManager.image | string | `"ghcr.io/lamassuiot/lamassu-dmsmanager:dev-v4"` | Docker image for DMS Manager component |
| services.authz.jwkUrl | string | `"http://auth-keycloak/auth/realms/lamassu/protocol/openid-connect/certs"` | JWKS endpoint used by authz to validate JWTs |
| services.authz.insecureSkipJwtVerify | bool | `false` | Skip OIDC JWT signature verification in authz. Unset/false keeps verification ON against services.authz.jwkUrl (production). true is for development/testing only: tokens are parsed without checking signatures. |
| services.wfx.enabled | bool | `true` | Enable the Siemens WFX workflow service |
| services.wfx.image | string | `"ghcr.io/siemens/wfx@sha256:a4c369a086ee82828c3858f2c330b4cb1762d7ae2830a4cb5aba56830d86f678"` | Docker image for WFX component, pinned by digest |
| services.wfx.clientPort | int | `9080` | WFX southbound/client API port |
| services.wfx.managementPort | int | `9081` | WFX northbound/management API port |
| services.wfx.logs.format | string | `"json"` | WFX log format |
| services.wfx.logs.level | string | `"debug"` | WFX log level |
| services.wfx.postgres.database | string | `"wfx"` | PostgreSQL database name for WFX |
| services.wfx.postgres.sslmode | string | `"disable"` | PostgreSQL SSL mode for WFX |
| services.wfx.postgres.iamAuth.enabled | bool | `false` | Enable AWS RDS IAM authentication for PostgreSQL |
| services.wfx.postgres.iamAuth.region | string | `""` | AWS region used for PostgreSQL IAM authentication |
| services.wfx.routing.enabled | bool | `true` | Expose WFX through the Lamassu Gateway |
| services.wfx.routing.sbiPath | string | `"/api/wfx/sbi/"` | Gateway path for the WFX southbound/client API |
| services.wfx.routing.nbiPath | string | `"/api/wfx/nbi/"` | Gateway path for the WFX northbound/management API |
| services.wfx.routing.rewritePath | string | `"/api/wfx/"` | Path used when rewriting Gateway routes to WFX |
| services.wfx.extraEnv | list | `[]` | Additional WFX container environment variables |
| services.wfx.extraArgs | list | `[]` | Additional WFX command line arguments |
| services.alerts.image | string | `"ghcr.io/lamassuiot/lamassu-alerts:dev-v4"` | Docker image for Alerts component |
| **Replicas & Autoscaling** | | | |
| services.\<svc\>.replicaCount | int | `1` | Number of replicas for the service. Ignored when `autoscaling.enabled` is `true`. Applies to all services, including `authz` and `wfx` |
| services.\<svc\>.autoscaling.enabled | bool | `false` | Enable HorizontalPodAutoscaler for the service. When `true`, the `replicas` field is omitted from the Deployment/StatefulSet and managed by the HPA |
| services.\<svc\>.autoscaling.minReplicas | int | `1` | Minimum number of replicas for the HPA |
| services.\<svc\>.autoscaling.maxReplicas | int | `5` | Maximum number of replicas for the HPA |
| services.\<svc\>.autoscaling.targetCPUUtilizationPercentage | int | `80` | Target CPU utilization percentage for HPA scaling |
| services.\<svc\>.autoscaling.targetMemoryUtilizationPercentage | int | `80` | Target memory utilization percentage for HPA scaling |
| **PodDisruptionBudget** | | | |
| services.\<svc\>.pdb.minAvailable | int | `1` | Minimum number of pods that must remain available during node drains and rolling upgrades. PDB is only created when the effective replica count is greater than 1. Applies to all services, including `authz` and `wfx` |
| **Pod Affinity & Topology Spread** | | | |
| services.\<svc\>.affinity | object | `{}` | Kubernetes affinity configuration; no policy is injected by default |
| services.\<svc\>.topologySpreadConstraints | list | `[]` | Kubernetes topology spread constraints; none are injected by default |
| services.\<svc\>.livenessProbe | object | see `values.yaml` | Independent liveness probe configuration |
| services.\<svc\>.readinessProbe | object | see `values.yaml` | Independent readiness probe configuration |
| services.\<svc\>.startupProbe | object | see `values.yaml` | Startup probe configuration for slow-starting services |
| **Resource Requests & Limits** | | | |
| services.\<svc\>.resources.requests.cpu | string | `"100m"` | Default CPU request used by pods and utilization-based HPA metrics |
| services.\<svc\>.resources.requests.memory | string | `"128Mi"` | Default memory request used by pods and utilization-based HPA metrics |
| services.\<svc\>.resources.limits.cpu | string | `"500m"` | Default CPU limit for service containers |
| services.\<svc\>.resources.limits.memory | string | `"512Mi"` | Default memory limit for service containers |
| **⚠️ KMS HA Constraint** | | | |
| — | — | — | `services.kms.replicaCount > 1` and `services.kms.autoscaling.enabled: true` are both blocked when the `filesystem` crypto engine is configured (uses a `ReadWriteOnce` PVC). Switch to an external engine (`hashicorp_vault`, `aws_kms`, `aws_secrets_manager`, `azure_keyvault`, `azure_keyvault_secrets`, `pkcs11`) to enable multiple KMS replicas |
| **⚠️ VA HA Constraint** | | | |
| — | — | — | `services.va.replicaCount > 1` requires `fileStore.type` to be changed from `local` to a shared backend (e.g., S3). With `local`, each replica has its own volume and CRL files are not shared across replicas |
| **AWS Connector Replicas & Autoscaling** | | | |
| services.connectors.\<id\>.type | string | required | Connector type; the map key is the stable connector ID |
| services.connectors.\<id\>.image | string | required | Connector container image |
| services.connectors.\<id\>.replicaCount | int | `1` | Number of replicas for a connector instance. Ignored when `autoscaling.enabled` is `true` |
| services.connectors.\<id\>.autoscaling.enabled | bool | `false` | Enable HorizontalPodAutoscaler for the connector instance |
| **CA Service Configuration** | | | |
| services.ca.domains | list | `["dev.lamassu.io"]` | Domains for signing/generating CAs and certificates |
| services.ca.monitoring.frequency | string | `"* * * * *"` | CA health check frequency (CRON syntax, can include seconds) |
| **VA Service Configuration** | | | |
| services.va.fileStore.id | string | `"local-1"` | Unique identifier for the file storage engine instance |
| services.va.fileStore.type | string | `"local"` | Storage backend type. Allowed values: `local`, `s3`. Must be `s3` (or another shared backend) when `replicaCount > 1` |
| services.va.fileStore.local.storageDirectory | string | `"/data/crl"` | Directory on the pod filesystem where CRL files are stored. Only used when `fileStore.type: local`. Backed by a `ReadWriteOnce` PVC — incompatible with `replicaCount > 1` |
| services.va.fileStore.s3 | object | `{}` | Free-form map of S3 config keys injected directly into the `filesystem_storage` config block. Only used when `fileStore.type: s3`. Keys map to `s3.AWSS3FilesystemConfig` + `sharedAWS.AWSSDKConfig` mapstructure field names (e.g. `bucket_name`, `auth_method`, `region`, `access_key_id`, `role_arn`). |
| services.va.job.crl.frequency | string | `"* * * * *"` | CRL computation job frequency (CRON syntax) |
| **KMS Service Configuration** | | | |
| — | — | — | `cryptoEngines` must live under `services.kms`; `services.ca.cryptoEngines` is rejected by the schema |
| services.kms.cryptoEngines.defaultEngineID | string | `"filesystem-1"` | Default crypto engine ID to use |
| services.kms.cryptoEngines.engines[0].id | string | `"filesystem-1"` | Crypto engine ID |
| services.kms.cryptoEngines.engines[0].type | string | `"filesystem"` | Engine type: `filesystem`, `pkcs11`, `hashicorp_vault`, `aws_kms`, `aws_secrets_manager`, `azure_keyvault`, `azure_keyvault_secrets` |
| services.kms.cryptoEngines.engines[0].storage_directory | string | `"/crypto/fs"` | Storage directory for filesystem engine |
| services.kms.command | list | `[]` | Optional command override for the KMS container, useful for waiting on a forwarded PKCS#11 socket before launch |
| services.kms.args | list | `[]` | Optional arguments override for the KMS container |
| services.kms.pkcs11Sidecar.enabled | bool | `false` | Deploy a sidecar that creates a PKCS#11 socket on a shared volume for KMS. Requires Kubernetes 1.29+ |
| services.kms.pkcs11Sidecar.image | string | `""` | Sidecar image used to create the forwarded PKCS#11 socket |
| services.kms.pkcs11Sidecar.imagePullPolicy | string | `"IfNotPresent"` | Image pull policy for the PKCS#11 sidecar |
| services.kms.pkcs11Sidecar.securityContext | object | `{}` (merged from KMS's 65532:65532 security context) | Security context for the PKCS#11 sidecar. Defaults to KMS's own; its forwarded socket is mode-0660 and accessible to KMS through the pod's fsGroup |
| services.kms.pkcs11Sidecar.socketDir | string | `"/run/p11-kit"` | Shared directory where the sidecar should create the PKCS#11 socket |
| services.kms.pkcs11Sidecar.command | list | `[]` | Command for the PKCS#11 sidecar |
| services.kms.pkcs11Sidecar.args | list | `[]` | Arguments for the PKCS#11 sidecar |
| services.kms.pkcs11Sidecar.env | list | `[]` | Extra environment variables for the PKCS#11 sidecar |
| services.kms.pkcs11Sidecar.volumeMounts | list | `[]` | Extra sidecar volume mounts, for example SSH key secrets |
| services.kms.pkcs11Sidecar.volumes | list | `[]` | Extra pod volumes needed by the PKCS#11 sidecar |
| services.kms.pkcs11Sidecar.resources | object | `{}` | Resource requests and limits for the PKCS#11 sidecar |
| services.kms.pkcs11Modules | list | `[]` | Optional PKCS#11 modules injected into KMS at runtime by short-lived init containers. Each entry supports `name`, `image`, `imagePullPolicy`, `securityContext`, `command`, `args`, `env`, and `mountPath` |
| **Multi-HSM Deployment** | | | |
| services.kms.cryptoEngines.engines[0].module_path | string | `"/usr/lib/x86_64-linux-gnu/pkcs11/p11-kit-client.so"` | PKCS#11 client module to use when the HSM socket is forwarded |
| services.kms.pkcs11Sidecar.socketDir | string | `"/run/p11-kit"` | Shared directory used by the sidecar and the KMS container for the forwarded socket |

When the KMS image is responsible for the PKCS#11 client environment, the chart
only needs to make the forwarded socket available inside the pod. Enable the
sidecar and have it create the socket in the shared directory.

For multiple HSMs, deploy multiple KMS releases instead of trying to multiplex
them inside a single pod. Each release should point at exactly one HSM/socket
pair, for example:

- Release `kms-a` mounts `/run/p11-kit-a` and its sidecar forwards HSM `a`
- Release `kms-b` mounts `/run/p11-kit-b` and its sidecar forwards HSM `b`

This keeps token state, socket ownership, and failure domains isolated.

| **Alerts Service Configuration** | | | |
| services.alerts.smtp_server.from | string | `""` | Email address for alert sender |
| services.alerts.smtp_server.host | string | `""` | SMTP server hostname |
| services.alerts.smtp_server.port | int | `25` | SMTP server port |
| services.alerts.smtp_server.existingSecret | string | `""` | Existing Secret containing SMTP credentials. Prefer this over username/password. |
| services.alerts.smtp_server.username | string | `""` | SMTP username fallback for local testing. Prefer existingSecret in shared or production values. |
| services.alerts.smtp_server.usernameKey | string | `"username"` | Secret data key containing the SMTP username. |
| services.alerts.smtp_server.password | string | `""` | SMTP password fallback for local testing. Do not commit plaintext credentials; prefer existingSecret. |
| services.alerts.smtp_server.passwordKey | string | `"password"` | Secret data key containing the SMTP password. |
| services.alerts.smtp_server.enable_ssl | bool | `true` | Enable TLS for SMTP connection |
| services.alerts.smtp_server.insecure | bool | `false` | Skip TLS certificate verification |
| **Connectivity Test & Migrations** | | | |
| connectivityTest.image | string | `"curlimages/curl@sha256:58adaa4e8dca9c988bae2aba4ab3434a0bb2da16bbe3f92dec39ec7785166777"` | Image for the `helm test` connectivity-check hook |
| connectivityTest.securityContext | object | `{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]},"readOnlyRootFilesystem":true,"runAsGroup":65532,"runAsNonRoot":true,"runAsUser":65532}` | Security context for the connectivity-check hook container |
| migrations.db.image | string | `"ghcr.io/lamassuiot/lamassu-lamassu-db-migration:dev-v4"` | Docker image for database migrations |
| migrations.db.databases | list | `["kms", "ca", "va", "devicemanager", "dmsmanager", "alerts"]` | Schemas to migrate, in order. `kms` must come before `ca`, and `ca` before `va` |
| migrations.caToKms.image | string | `"ghcr.io/lamassuiot/lamassu-ca-to-kms-migration:dev-v4"` | Docker image for the CA-to-KMS migration tool |

### In-Cluster HSM over `p11-kit`

Use this mode when the HSM endpoint is another pod or StatefulSet inside the
cluster and only the KMS sidecar should connect to it.

The flow is:

1. The HSM pod runs `p11-kit server` and `sshd`.
2. The KMS PKCS#11 sidecar opens an SSH session to the internal HSM Service.
3. That sidecar forwards the HSM socket into the shared `socketDir` with
   `ssh -L`.
4. Lamassu KMS uses `p11-kit-client.so` and `P11_KIT_SERVER_ADDRESS` to talk
   to the forwarded token.

The sidecar defines a `readinessProbe` that checks for the forwarded socket,
and Kubernetes' native-sidecar semantics (1.29+) block the main KMS container
from starting until that probe passes — no extra wait-loop or command
override is needed on the KMS container itself for the tunnel to be ready in
time.

Example values: [ci/pkcs11-incluster-hsm-values.yaml](ci/pkcs11-incluster-hsm-values.yaml)

Before installing or upgrading, create the PIN Secret in the release namespace
with a non-empty PIN at the key named by `pinSecret.key`. If upgrading from
inline `pin`, follow the [PKCS#11 PIN migration steps](CHANGELOG/3.8.0->4.0.0.md#move-inline-pkcs11-pins-to-secrets).
Do not override the generated PIN environment variables in
`services.kms.extraEnv` or an engine's `module_extra_options.env`.

Build the proxy image from [ci/softhsm/proxy.dockerfile](../../../ci/softhsm/proxy.dockerfile), then configure:

```yaml
services:
  kms:
    # The sidecar forwards the socket as mode 0660. Set fsGroup to the
    # sidecar's group when KMS and the sidecar use different UIDs.
    podSecurityContext:
      fsGroup: 0
    pkcs11Sidecar:
      enabled: true
      securityContext:
        runAsGroup: 0
      image: ghcr.io/lamassuiot/p11-kit-ssh-sidecar:ci-test
      env:
        - name: SSH_DESTINATION
          value: root@hsm-softhsm
        - name: SSH_IDENTITY_FILE
          value: /etc/p11-kit-ssh/id_ed25519
      volumeMounts:
        - name: kms-pkcs11-ssh-key
          mountPath: /etc/p11-kit-ssh
          readOnly: true
      volumes:
        - name: kms-pkcs11-ssh-key
          secret:
            secretName: kms-pkcs11-sidecar-ssh-key
    # Stage a p11-kit-client.so that matches the HSM's p11-kit server version
    # into a shared, read-only volume with a pkcs11Modules init container (see
    # charts/lamassu/ci/pkcs11-incluster-hsm-values.yaml for the full staging script).
    pkcs11Modules:
      - name: p11-kit-client
        image: ubuntu:26.04
        mountPath: /run/p11-kit-modules
        # ... stages p11-kit-client.so and its non-core dependencies, see the example values file
    cryptoEngines:
      defaultEngineID: pkcs11-1
      engines:
        - id: pkcs11-1
          type: pkcs11
          token: "your-token-label"
          pinSecret:
            secretName: hsm-credentials
            key: user-pin
          module_path: "/run/p11-kit-modules/p11-kit-client.so"
          module_extra_options:
            env:
              P11_KIT_SERVER_ADDRESS: "unix:path=/run/p11-kit/pkcs11"
              LD_LIBRARY_PATH: "/run/p11-kit-modules"
```

On the proxy sidecar, the image runs an SSH client roughly equivalent to:

```bash
ssh -N \
  -o ExitOnForwardFailure=yes \
  -o StreamLocalBindUnlink=yes \
  -L /run/p11-kit/pkcs11:/run/p11-kit/pkcs11 \
  -i /etc/p11-kit-ssh/id_ed25519 \
  root@hsm-softhsm
```

Notes:

- Kubernetes 1.29 or newer is required when `services.kms.pkcs11Sidecar.enabled=true`.
  This feature relies on native sidecar initContainer semantics (`restartPolicy: Always`).
- The HSM Service can stay `ClusterIP`; no KMS-side SSH Service is required.
- The HSM pod must accept the sidecar's SSH public key and expose port `22`
  internally.
- `p11-kit-client.so` must be RPC-compatible with the HSM's `p11-kit server`;
  mixing minor versions fails (for example, a 0.24 client against a 0.26
  server returns `CKR_DEVICE_MEMORY` on key generation). The bundled SoftHSM
  image ships p11-kit 0.26 (`ubuntu:26.04`); KMS images built before the
  matching client update bundle 0.24, so stage the client as shown above.
- If KMS starts before the tunnel is ready, use `services.kms.command/args`
  to wait until `/run/p11-kit/pkcs11` exists before launching the real binary.
