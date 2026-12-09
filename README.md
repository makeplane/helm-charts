# Plane Helm Charts

This repository contains the official Helm charts for deploying Plane on Kubernetes. The charts are maintained by the Plane team and are intended to provide a consistent, production-ready installation experience across common Kubernetes environments.

Each chart includes defaults, is configurable via `values.yaml`, and follows standard Helm conventions to support repeatable upgrades, rollbacks, and environment-specific customization. For deployment prerequisites, configuration options, and installation/upgrade instructions, refer to the chart-specific documentation linked below.

## Available charts

- **plane-ce**  
   Helm chart for deploying Plane Community Edition.  
   Refer to: [charts/plane-ce/README.md](./charts/plane-ce/README.md)

- **plane-enterprise**  
   Helm chart for deploying Plane Enterprise Edition.  
   Refer to: [charts/plane-enterprise/README.md](./charts/plane-enterprise/README.md)

## Plane version for each chart version

Each plane-enterprise chart installs the Plane version in its row by default (`planeVersion`); use the newest chart in the row.
Every Plane release opens a PR here that bumps the chart and adds the next row.

<!-- plane-compat:start -->
| Plane version | plane-enterprise chart | Plane released |
|---|---|---|
| v4.1.4 | 3.13.14 and later | 2026-12-07 |
| v4.1.3 | 3.13.10 – 3.13.12 | 2026-12-02 |
| v4.1.2 | 3.13.8 – 3.13.9 | 2026-11-24 |
| v4.1.1 | 3.13.7 | 2026-11-20 |
| v4.1.0 | 3.13.6 | 2026-11-17 |
| v4.0.1 | 3.11.2 – 3.13.5 | 2026-10-28 |
| v4.0.0 | 3.11.1 | 2026-10-27 |
| v3.3.3 | 3.10.10 – 3.10.12 | 2026-10-08 |
| v3.3.2 | 3.10.4 – 3.10.9 | 2026-10-07 |
| v3.3.1 | 3.10.3 | 2026-10-06 |
| v3.3.0 | 3.9.1 – 3.10.2 | 2026-09-24 |
| v3.2.3 | 3.8.1 – 3.9.0 | 2026-09-22 |
| v3.2.2 | 3.7.4 – 3.8.0 | 2026-09-17 |
| v3.2.1 | 3.7.3 | 2026-09-16 |
| v3.2.0 | 3.7.0 – 3.7.2 | 2026-09-10 |
| v3.1.4 | 3.5.4 – 3.6.0 | 2026-08-27 |
| v3.1.3 | 3.5.3 | 2026-08-25 |
| v3.1.2 | 3.5.1 – 3.5.2 | 2026-08-20 |
| v3.1.1 | 3.2.1 – 3.5.0 | 2026-08-18 |
| v3.1.0 | 3.2.0 | 2026-08-12 |
| v3.0.1 | 3.0.1 – 3.1.0 | 2026-08-03 |
| v3.0.0 | 3.0.0 | 2026-07-14 |
| v2.6.3 | 2.6.1 – 2.8.1 | 2026-06-19 |
| v2.6.2 | 2.5.1 – 2.6.0 | 2026-06-08 |
| v2.6.1 | 2.4.5 | 2026-05-22 |
| v2.6.0 | 2.4.2 – 2.4.4 | 2026-05-18 |
| v2.5.4 | 2.3.3 – 2.4.1 | 2026-04-30 |
| v2.5.3 | 2.3.2 | 2026-04-14 |
| v2.5.2 | 2.2.7 – 2.3.1 | 2026-03-31 |
| v2.5.1 | 2.2.6 | 2026-03-24 |
| v2.5.0 | 2.2.5 | 2026-03-17 |
| v2.4.2 | 2.2.3 – 2.2.4 | 2026-03-06 |
| v2.4.1 | 2.2.2 | 2026-03-05 |
| v2.4.0 | 2.0.0 – 2.2.1 | 2026-03-01 |
| v2.3.4 | 1.8.5 | 2026-02-10 |
| v2.3.3 | 1.8.4 | 2026-02-04 |
| v2.3.1 | 1.8.3 | 2026-01-28 |
| v2.3.0 | 1.8.2 | 2026-01-27 |
| v2.2.0 | 1.8.0 – 1.8.1 | 2026-01-19 |
| v2.1.2 | 1.6.9 – 1.7.2 | 2025-12-23 |
| v2.1.1 | 1.6.8 | 2025-12-12 |
| v2.1.0 | 1.6.7 | 2025-12-10 |
| v2.0.0 | 1.6.6 | 2025-12-05 |
| v1.17.0 | 1.6.4 – 1.6.5 | 2025-11-14 |
| v1.16.0 | 1.6.3 | 2025-11-05 |
| v1.15.0 | 1.6.1 – 1.6.2 | 2025-10-22 |
| v1.14.1 | 1.4.1 – 1.6.0 | 2025-09-04 |
| v1.14.0 | 1.4.0 | 2025-09-02 |
| v1.13.0 | 1.2.8 – 1.3.3 | 2025-07-25 |
| v1.12.1 | 1.2.7 | 2025-07-11 |
| v1.12.0 | 1.2.6 | 2025-06-30 |
| v1.11.0 | 1.2.5 | 2025-06-03 |
| v1.10.0 | 1.2.3 – 1.2.4 | 2025-05-23 |
| v1.9.2 | 1.2.2 | 2025-05-07 |
| v1.9.1 | 1.2.0 – 1.2.1 | 2025-05-06 |
| v1.9.0 | 1.1.9 | 2025-04-29 |
| v1.8.3 | 1.1.7 – 1.1.8 | 2025-03-19 |
| v1.8.1 | 1.1.6 | 2025-02-21 |
| v1.8.0 | 1.1.4 – 1.1.5 | 2025-02-13 |
| v1.7.0 | 1.1.3 | 2025-01-27 |
| v1.6.0 | 1.1.2 | 2024-12-10 |
| v1.5.1 | 1.1.1 | 2024-11-28 |
| v1.5.0 | 1.1.0 | 2024-11-25 |
| v1.3.1 | 1.0.12 | 2024-09-18 |
| v1.3.0 | 1.0.11 | 2024-09-17 |
| v1.2.1 | 1.0.8 – 1.0.10 | 2024-07-05 |
| v1.0.0 | 1.0.4 – 1.0.7 | 2024-06-04 |
<!-- plane-compat:end -->

## Getting started

Choose the edition you want to deploy and follow the instructions in the corresponding chart README. Each chart README documents:
- supported Kubernetes and Helm versions
- required configuration (ingress, storage, secrets, database, etc.)
- installation and upgrade steps
- values reference and examples

## Verifying a chart

Every chart release is signed, and its provenance file (`.prov`) is published next to the chart
archive. The signing key's public half is at https://helm.plane.so/pgp-public-key.asc, and its
fingerprint is listed on the charts' Artifact Hub pages.

```bash
helm repo add plane https://helm.plane.so/
helm pull plane/plane-enterprise --version <version> --prov   # the .tgz and its .tgz.prov

curl -sO https://helm.plane.so/pgp-public-key.asc
gpg --import pgp-public-key.asc
gpg --fingerprint 298F46AED2651BAD        # compare with the fingerprint on Artifact Hub
gpg --export 298F46AED2651BAD > plane-pubring.gpg

helm verify plane-enterprise-<version>.tgz --keyring plane-pubring.gpg
```

`helm verify` checks the signature on the `.prov` file and that the archive's SHA-256 matches the
one it records. `helm install --verify` and `helm pull --verify` do the same check inline.

## Choosing the right chart

If you are unsure which chart to use, we generally recommend starting with the **plane-enterprise** chart. Plane Enterprise includes a free plan, and you can begin without a commercial license. If you later decide to upgrade to a paid plan, you can do so by adding a license key, there is no need to migrate data or reinstall the deployment.

If you prefer to stay on **plane-ce** indefinitely and want a fully open-source deployment without Enterprise licensing, you can continue using Plane Community Edition with no change required.

For additional guidance on self-hosting Plane, including Kubernetes deployment methods and operational considerations, see the Plane developer documentation: https://developers.plane.so/self-hosting/methods/kubernetes
