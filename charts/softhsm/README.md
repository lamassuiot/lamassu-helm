# softhsm

![Version: 1.4.0](https://img.shields.io/badge/Version-1.4.0-informational?style=flat-square) ![Type: application](https://img.shields.io/badge/Type-application-informational?style=flat-square) ![AppVersion: 1.0.0](https://img.shields.io/badge/AppVersion-1.0.0-informational?style=flat-square)

SoftHSM exposed over a p11-kit Unix socket forwarded via SSH, and optional Nitrokey NetHSM

## Usage

Create the release namespace if it doesn't already exist, then create the PIN
Secret before installing. Skip the namespace command if the namespace already
exists. This example reads the PINs from protected files containing only the
PIN, with no trailing newline:

```bash
kubectl create namespace lamassu

kubectl create secret generic hsm-credentials -n lamassu \
  --from-file=user-pin=/secure/path/to/user-pin \
  --from-file=so-pin=/secure/path/to/so-pin

helm upgrade --install hsm ./charts/softhsm -n lamassu --wait \
  --set-string softhsm.existingSecret=hsm-credentials \
  --set-string ssh.authorizedKeys="$(cat ~/.ssh/id_ed25519.pub)"
```

If KMS uses this token, point its `pinSecret` at the `user-pin` key in the
same Secret. KMS does not need the Security Officer PIN.

Inline `softhsm.pin` and `softhsm.so_pin` are no longer supported. Before
upgrading a release that used them, create the Secret with the existing token
PINs, remove both fields from all values files and `--set` overrides, and
upgrade with the cleaned values instead of `--reuse-values`. Moving the PINs
into a Secret does not rotate them or remove them from older Helm revisions.

Uninstall:

```bash
helm uninstall hsm -n lamassu
```

This chart exposes PKCS#11 over a Unix socket at `/run/p11-kit/pkcs11` inside
the pod. It always exposes an internal SSH port so a KMS sidecar can forward
that socket from this pod over `ssh -L` (see `charts/lamassu`'s
`services.kms.pkcs11Sidecar`). There is no directly reachable TCP PKCS#11
endpoint.

For security, no default SSH public key is installed. Set `ssh.authorizedKeys`
to your own key(s) before using SSH tunneling.

## NetHSM

This chart can optionally deploy a [Nitrokey NetHSM](https://docs.nitrokey.com/nethsm/)
alongside SoftHSM. Create the SoftHSM PIN Secret as above. Before installing
or upgrading with NetHSM enabled, create a separate provisioning Secret in
the same namespace. Each passphrase must be 10–200 bytes. As with the PIN
files, the files below should contain only the passphrase with no trailing
newline:

```bash
kubectl create secret generic nethsm-credentials -n lamassu \
  --from-file=unlockPassphrase=/secure/path/to/unlock-passphrase \
  --from-file=adminPassphrase=/secure/path/to/admin-passphrase \
  --from-file=operatorPassphrase=/secure/path/to/operator-passphrase

helm upgrade --install hsm ./charts/softhsm -n lamassu --wait \
  --set-string softhsm.existingSecret=hsm-credentials \
  --set nethsm.enabled=true \
  --set-string nethsm.provision.existingSecret=nethsm-credentials
```

When enabled, the chart deploys a NetHSM `StatefulSet`, an HTTPS `Service`, and
a post-install/upgrade provisioning `Job` that adds an `Operator` user. With
release name `hsm`, its in-cluster endpoint is `hsm-nethsm:8443`.

When upgrading from inline values, use the existing passphrases and give the
new Secret a different name from the old Helm-managed Secret (`hsm-nethsm-provision`
for release `hsm`). Remove `nethsm.provision.unlockPassphrase`,
`nethsm.provision.adminPassphrase`, and `nethsm.provision.operator.passphrase`
from your values and overrides. Update any KMS references to the old Secret
as part of the upgrade and avoid `--reuse-values`. This migration does not
rotate the passphrases or remove them from older Helm release revisions.

The `nitrokey/nethsm:testing` image is ephemeral. To retain NetHSM data across
restarts, enable `nethsm.persistence.enabled` and use a persistent image.

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| softhsm.label | string | `"lamassuHSM"` |  |
| softhsm.existingSecret | string | `""` | Required. Existing Secret in the release namespace containing both SoftHSM PINs |
| softhsm.pinKey | string | `"user-pin"` | User PIN key in the existing Secret |
| softhsm.soPinKey | string | `"so-pin"` | Security Officer PIN key in the existing Secret |
| softhsm.slot | string | `"0"` |  |
| image | string | `"ghcr.io/lamassuiot/softhsm:dev"` |  |
| ssh.port | int | `22` | Service port for the internal SSH endpoint |
| ssh.authorizedKeys | string | `""` | Authorized public keys for the in-cluster SSH endpoint |
| nethsm.enabled | bool | `false` | Deploy a Nitrokey NetHSM alongside SoftHSM |
| nethsm.image | string | `"nitrokey/nethsm:testing"` | NetHSM container image |
| nethsm.port | int | `8443` | HTTPS REST API port exposed by NetHSM |
| nethsm.tokenLabel | string | `"LocalHSM"` | Token/slot label exposed by the p11nethsm PKCS#11 module |
| nethsm.persistence.enabled | bool | `false` | Persist the NetHSM `/data` directory |
| nethsm.persistence.size | string | `"2Gi"` | Size of the NetHSM data volume |
| nethsm.persistence.storageClassName | string | `""` | Storage class for the NetHSM data volume. Empty uses the cluster's default StorageClass |
| nethsm.provision.image | string | `"curlimages/curl:8.11.0"` | Image used by the provisioning Job |
| nethsm.provision.existingSecret | string | `""` | Existing Secret with `unlockPassphrase`, `adminPassphrase`, and `operatorPassphrase` keys. Required when `nethsm.enabled=true` |
| nethsm.provision.systemTime | string | `"2026-01-01T00:00:00Z"` | System time set during provisioning (UTC) |
| nethsm.provision.operator.userId | string | `"operator"` | Operator user ID |
| nethsm.provision.operator.realName | string | `"Lamassu Operator"` | Operator user real name |
