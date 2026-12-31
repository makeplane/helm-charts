## Pre-requisite

- A working Kubernetes cluster
- `kubectl` and `helm` on the client system that you will use to install our Helm charts

### Installing Traefik Ingress Controller (optional)

If you plan to use Traefik as your ingress controller, install it before deploying Plane.

1. Add the Traefik Helm chart repo and update it.

   ```bash
   helm repo add traefik https://traefik.github.io/charts
   helm repo update
   ```

2. Install Traefik into your cluster.

   ```bash
   helm upgrade --install traefik traefik/traefik \
       --create-namespace \
       --namespace traefik \
       --wait
   ```

   > Once installed, set `ingress.ingressClass=traefik` when deploying Plane.

## Migrating the Ingress Controller

The chart renders one of three ingress templates — nginx, Traefik or OpenShift.
**Which one** is chosen by the *controller type*, kept separate from the *class
name*, so a class name your controller happens to use (e.g. `nginx-new`) no longer
has to double as the template selector.

`ingress.controller` selects the resource kind:

| `ingress.controller` value        | Template rendered                  | Resource kind                                |
| --------------------------------- | ---------------------------------- | -------------------------------------------- |
| `traefik` (or starts with it)     | `templates/ingress-traefik.yaml`   | `traefik.io/v1alpha1 IngressRoute`           |
| `openshift`                       | `templates/ingress-openshift.yaml` | `route.openshift.io/v1 Route` (one per path) |
| `nginx`                           | `templates/ingress-nginx.yaml`     | `networking.k8s.io/v1 Ingress`               |

> **nginx, Traefik and OpenShift are the supported configurations.** The value is
> only a selector and is never written into a manifest; the class name comes from
> `ingress.ingressClass` (`spec.ingressClassName`), which can be any string your
> controller exposes. Any `controller` value other than `traefik*`/`openshift`
> renders the same standard `Ingress` as `nginx` — that is how a class name like
> `nginx-new` is served — but only the three above are tested.

> **No body-size limit on Routes.** `ingress.traefik.maxRequestBodyBytes` has no
> OpenShift equivalent; HAProxy Routes cannot cap request bodies. Enforce upload
> limits in the application or at a WAF/CDN in front of the router.

#### If you leave `ingress.controller` empty

The selection falls back to `ingress.ingressClass`, and is **exactly** what it was
before this value existed:

| `ingressClass` with no `controller`     | Renders                      |
| --------------------------------------- | ---------------------------- |
| `traefik`, or anything starting with it | Traefik `IngressRoute`       |
| `openshift`                             | OpenShift `Route`s           |
| `nginx`                                 | Standard `Ingress`           |
| **anything else**                       | **nothing at all, silently** |

> ⚠️ **Any class other than `nginx`, `openshift` or `traefik*` renders no ingress**
> while `ingress.controller` is empty — `nginx-new`, `openshift-default`, a custom
> `IngressClass` name or an empty string included. `helm install` succeeds and
> nothing is reachable. **Set `ingress.controller: nginx`** to get a standard
> `Ingress` carrying your class name, or `ingress.enabled: false` if you manage the
> ingress yourself.

This no-op is kept on purpose rather than widened: an operator on such a class today
gets no ingress from the chart and will have their own in place, so making the
fallback render one would create a second, conflicting `<release>-ingress` on
upgrade — or fail the upgrade outright if theirs shares that name. Opting in via
`ingress.controller` keeps upgrades inert until you ask for the change.

The default is a Traefik `IngressRoute` (`ingressClass: traefik`, no `controller`).
If you are switching to a standard ingress controller, follow the migration steps
below.

### Configuration snippets

Every snippet below is the `ingress` block of your `values.yaml`. All of them also
need `license.licenseDomain` set — no ingress of any kind renders without it:

```yaml
license:
  licenseDomain: plane.example.com
```

#### Already supported — no `ingress.controller` needed

These four worked before `ingress.controller` existed and are unchanged. Leave
`controller` out entirely.

**1. Traefik `IngressRoute` — the chart default**

```yaml
ingress:
  enabled: true
  ingressClass: 'traefik'
  traefik:
    maxRequestBodyBytes: 20971520   # 20 MiB upload cap
    entryPoints: []                 # empty = derive from your ssl.* settings
```

Renders `IngressRoute` + `Middleware`. Requires the Traefik CRDs. Any class
starting with `traefik` works here (`traefik-v2`, `traefikee`, ...).

**2. Standard `Ingress` with ingress-nginx**

```yaml
ingress:
  enabled: true
  ingressClass: 'nginx'
  ingress_annotations:
    nginx.ingress.kubernetes.io/proxy-body-size: '20m'
    nginx.ingress.kubernetes.io/proxy-buffer-size: '16k'   # avoids 502 "too big header"
```

Renders one `Ingress` with `ingressClassName: nginx`. The class must be exactly
`nginx` for this to work without `controller`.

**3. OpenShift Route's**

```yaml
ingress:
  enabled: true
  ingressClass: 'openshift'
  openshift:
    timeout: '300s'      # router default is 30s and severs /live/ WebSockets
    termination: 'edge'  # edge | reencrypt (passthrough cannot do path routing)
    insecureEdgeTerminationPolicy: 'Redirect'
```

Renders one `Route` per path. See [`examples/values-openshift.yaml`](examples/values-openshift.yaml)
for a complete OpenShift values file.

**4. No chart-managed ingress — bring your own**

```yaml
ingress:
  enabled: false
```

Renders nothing at all. Use this when you expose Plane through your own `Ingress`,
`HTTPRoute`, `LoadBalancer` Service, Cloudflare Tunnel or service mesh. This is the
right setting if you are managing the ingress yourself — do not rely on an
unrecognised `ingressClass` to suppress it.

#### Newly possible — set `ingress.controller`

Each of these rendered **no ingress at all** before this change, because the class
name was not one of the three the chart recognised. `controller` picks the resource
kind; `ingressClass` is then used verbatim as `spec.ingressClassName`.

**5. Standard `Ingress` with a class name that is not `nginx`** — e.g. a second
ingress-nginx install, or an nginx build that exposes its own `IngressClass`

```yaml
ingress:
  enabled: true
  controller: 'nginx'        # any value but traefik*/openshift selects the Ingress
  ingressClass: 'nginx-new'  # whatever your controller actually exposes
  ingress_annotations:
    nginx.ingress.kubernetes.io/proxy-body-size: '20m'
```

Renders one `Ingress` with `ingressClassName: nginx-new`.

**6. Traefik `IngressRoute` with a class name that is not `traefik*`**

```yaml
ingress:
  enabled: true
  controller: 'traefik'
  ingressClass: 'internal-lb'   # unused by the IngressRoute; kept for your own bookkeeping
```

Renders `IngressRoute` + `Middleware`. Useful when your platform's naming convention
does not allow a class called `traefik`.

**7. OpenShift Route's with a class name that is not `openshift`**

```yaml
ingress:
  enabled: true
  controller: 'openshift'
  ingressClass: 'ocp-internal'   # unused by Routes
  openshift:
    timeout: '300s'
```

Renders one `Route` per path.

**8. OpenShift, letting the ingress-to-route controller convert a plain `Ingress`**

```yaml
ingress:
  enabled: true
  controller: 'nginx'                 # emit a standard Ingress...
  ingressClass: 'openshift-default'   # ...for OpenShift's router to convert
```

Renders one `Ingress` with `ingressClassName: openshift-default`. Note this path gets
**no** per-route HAProxy timeout, so `/live/` WebSockets are subject to the router's
30s default — prefer snippet 3 or 9 unless you specifically need the conversion.

### Switching from Traefik to a standard Ingress controller (e.g. nginx)

1. **Install your target ingress controller** if it is not already running.

2. **Set `ingress.controller` and `ingress.ingressClass`** in your `values.yaml`:

   ```yaml
   ingress:
     controller: "nginx"      # selects templates/ingress-nginx.yaml
     ingressClass: "nginx"    # spec.ingressClassName — whichever class your controller exposes (e.g. "nginx-new")
   ```

3. **Run `helm upgrade`**:

   ```bash
   helm upgrade plane-app plane/plane-enterprise \
     --namespace plane-ns \
     -f values.yaml \
     --wait
   ```

   After the upgrade the `IngressRoute` and `Middleware` resources are no longer rendered and will be orphaned — delete them manually:

   ```bash
   kubectl delete ingressroute -n plane-ns -l app.kubernetes.io/instance=plane-app
   kubectl delete middleware    -n plane-ns -l app.kubernetes.io/instance=plane-app
   ```

4. **Verify** that the new `Ingress` is admitted and routes traffic before removing the old Traefik resources.

### Switching from a standard Ingress controller to Traefik

1. **Install Traefik** with CRD support enabled (see [Installing Traefik Ingress Controller](#installing-traefik-ingress-controller-optional) above).

2. **Set `ingress.controller`**:

   ```yaml
   ingress:
     controller: "traefik"
     ingressClass: "traefik"   # unused by the IngressRoute, kept for clarity
   ```

3. **Run `helm upgrade`**. The old `Ingress` resource is orphaned — delete it:

   ```bash
   kubectl delete ingress -n plane-ns plane-app-ingress
   ```

### Key values controlling template selection

| Value                                 | Default    | Effect                                                                                    |
| ------------------------------------- | ---------- | ----------------------------------------------------------------------------------------- |
| `ingress.enabled`                     | `true`     | Master switch — set to `false` to render no ingress at all.                               |
| `ingress.controller`                  | `''`       | Selects the resource kind: `traefik` → IngressRoute, `openshift` → Routes, `nginx` → standard `Ingress` with your class name. Empty = legacy selection from `ingressClass`, where only `nginx`/`openshift`/`traefik*` render anything. |
| `ingress.ingressClass`                | `traefik`  | Free-form `spec.ingressClassName` on the standard `Ingress`. Also drives the legacy selection while `controller` is empty. Unused by Traefik and OpenShift. |
| `ingress.traefik.maxRequestBodyBytes` | `20971520` | Max request body size for Traefik's buffering middleware. Ignored when not using Traefik. |
| `ingress.traefik.entryPoints`         | `[]`       | Traefik entrypoints for the `IngressRoute`. Empty means derive from your SSL settings — see below. Ignored when not using Traefik. |
| `ingress.traefik.ingressClassName`    | `''`       | The `IngressRoute`'s class: `spec.ingressClassName` (Traefik v3.7+) and the `kubernetes.io/ingress.class` annotation (older Traefik), for a Traefik that filters with `--providers.kubernetescrd.ingressClass`. Leave empty otherwise: a Traefik without that flag ignores any class but empty or `traefik`, silently. Ignored when not using Traefik. |
| `ingress.ingress_annotations`         | `{}`       | Standard `Ingress` annotations (e.g. cert-manager). Rendered only on the standard `Ingress`; the `openshift` path uses `ingress.openshift.route_annotations` and Traefik ignores them. |
| `ingress.openshift.timeout`           | `300s`     | HAProxy per-route timeout. The router default of 30s severs `/live/` WebSockets and `/pi/` streaming. |
| `ingress.openshift.termination`       | `edge`     | Route TLS termination (`edge` or `reencrypt`; `passthrough` cannot do path routing).      |
| `ingress.openshift.externalCertificate` | `''`     | Name of a TLS Secret for the router to serve instead of its wildcard cert. OpenShift 4.16+. |
| `ingress.openshift.route_annotations`  | `{}`      | Extra annotations on every Route, e.g. `haproxy.router.openshift.io/rewrite-target`.      |

### TLS options: choosing how HTTPS is handled

TLS is **optional**. Your `ssl.*` settings drive two *separate* derivations —
separate because "users are on HTTPS" and "this chart holds the certificate" are
different facts:

1. whether a `tls:` block is emitted, and which Traefik entrypoint the
   `IngressRoute` binds to — both from whether **this chart** terminates TLS;
2. the scheme of every URL Plane is told about itself — `WEB_URL`,
   `APP_BASE_URL`, `PI_BASE_URL`, `PLANE_FRONTEND_URL`, `PLANE_API_HOST`,
   `PLANE_OAUTH_REDIRECT_URI`, `SILO_API_BASE_URL`, `EXPORT_DOWNLOAD_BASE_URL`.
   The instance's own origin in `CORS_ALLOWED_ORIGINS` follows the same rule: with TLS on, or with an `https://`
   `env.web_url`, the chart writes only `https://<domain>`. Origins set in `env.cors_allowed_origins` are appended as given, and `*` is kept as `*`.

Find the row that matches your environment:

| Your setup | Set | Entrypoint | `tls:` block | App URLs |
| --- | --- | :---: | :---: | :---: |
| No certificate yet — trial, internal network | *nothing* (default) | `web` | — | `http://` |
| You already hold a TLS Secret | `ssl.tls_secret_name` | `websecure` | your Secret | `https://` |
| Let cert-manager issue one | `ssl.createIssuer` + `ssl.generateCerts` | `websecure` | `<release>-ssl-cert` | `https://` |
| TLS terminated upstream (ALB, NLB TLS listener, Cloudflare) | `ssl.externalTermination: true` | `web` | — | `https://` |
| TLS terminated by Traefik's own entrypoint | `ssl.externalTermination: true` + `ingress.traefik.entryPoints: ['websecure']` | `websecure` | — | `https://` |

Only the `tls:` block requires a Secret this chart can actually see, which is why
the last two rows emit none — the chart never names a Secret it does not create.

Note the last two rows share a scheme but need **opposite entrypoints**: an
upstream terminator forwards cleartext, which arrives on `web`, whereas a Traefik
entrypoint carrying its own certificate serves TLS on `websecure`. That is why
`ssl.externalTermination` sets the URL scheme only and never moves the
entrypoint.

#### Option 1 — No TLS, plain HTTP

The default. Nothing to set; leave the `ssl` block alone and Plane is reachable at
`http://<licenseDomain>`:

```yaml
license:
  licenseDomain: plane.example.com
ingress:
  ingressClass: traefik
```

Good for a quick trial, an air-gapped or internal network, or while you are still
sorting out DNS and certificates. **Read the entrypoint caveat below before
relying on it** — and terminate TLS somewhere before exposing Plane on the public
internet.

#### Option 2 — Bring your own certificate

Create a `kubernetes.io/tls` Secret in the release namespace and name it:

```bash
kubectl create secret tls my-tls-secret \
  --cert=fullchain.pem --key=privkey.pem -n plane-ns
```

```yaml
ssl:
  tls_secret_name: my-tls-secret
```

#### Option 3 — Let cert-manager issue the certificate

Requires cert-manager in the cluster. **Both** flags are needed — `createIssuer`
alone creates an Issuer but no Certificate, and the chart then treats the install
as having no certificate at all:

```yaml
ssl:
  createIssuer: true
  generateCerts: true
  issuer: http          # or cloudflare / digitalocean
  email: you@example.com
  # token: <dns-provider-api-token>   # required for cloudflare / digitalocean
```

The Certificate is written to `<release-name>-ssl-cert` and the `IngressRoute`
references it.

#### Option 4 — TLS terminated in front of Plane

Use this when something ahead of Plane already terminates TLS and this chart
manages no certificate. `ssl.externalTermination` renders every app URL
`https://` and emits no `tls:` block. It does **not** move the entrypoint, so
pick the sub-case that matches where TLS actually ends.

**4a — an upstream terminator forwards cleartext** (ALB with an ACM cert, NLB
with a TLS listener, Cloudflare, most service meshes). Traffic reaches Traefik as
plain HTTP, so the route stays on `web` — the default:

```yaml
ssl:
  externalTermination: true
```

**4b — Traefik's own entrypoint terminates TLS** (`websecure.http.tls=true`, an
ACME `certResolver`, or a default `TLSStore`). Traffic reaches Traefik as TLS, so
the route must bind `websecure` as well:

```yaml
ssl:
  externalTermination: true
ingress:
  traefik:
    entryPoints: ['websecure']
```

Getting the sub-case wrong is a routing failure, not a certificate failure: a
route bound only to `websecure` never matches cleartext arriving on `web`, so
requests 404 instead of reaching Plane.

Leave `externalTermination` `false` if you set `ssl.tls_secret_name` or
`ssl.generateCerts`; those already imply HTTPS. Use it *only* for TLS this chart
cannot see. Without it, such an install would advertise `http://` URLs to itself
while being served over HTTPS, breaking OAuth callbacks and export download
links.

#### Overriding the entrypoint names

Only needed if your Traefik installation renamed the default `web` / `websecure`
entrypoints, or you want to serve both schemes at once:

```yaml
ingress:
  traefik:
    entryPoints: ['websecure', 'web']   # a bare string also works
```

Leave it empty (the default) to derive the entrypoint from the table above. This
setting controls the entrypoint *only* — whether a `tls:` block is emitted still
follows your `ssl.*` configuration. It is also how you select `websecure` for
option 4b, where TLS ends at Traefik itself.

#### Caveat: check your Traefik entrypoints before relying on plain HTTP

Many Traefik installations redirect `web` to HTTPS in Traefik's own static
configuration:

```text
--entryPoints.web.http.redirections.entryPoint.to=:443
--entryPoints.web.http.redirections.entryPoint.scheme=https
--entryPoints.websecure.http.tls=true
```

Check yours with:

```bash
kubectl get deploy -n traefik <traefik-deployment> \
  -o jsonpath='{.spec.template.spec.containers[0].args}' | tr ',' '\n' | grep -i redirect
```

If the redirection is present, every plain-HTTP request is answered with a
permanent redirect *before* it reaches a route, so Option 1 cannot serve Plane on
that cluster. Either drop the redirection, or use Option 2/3/4.

#### A note on the standard `Ingress` path (`ingress.controller: nginx`)

The `ssl.*` settings above drive the standard `Ingress` path too — everything in
the table applies except the **Entrypoint** column, which is Traefik-only:

- Options 2 and 3 emit the `Ingress` `tls:` block, exactly as before.
- Option 4 (`ssl.externalTermination`) emits **no** `tls:` block and only sets
  the URL scheme — which is what you want when an ALB, an NLB TLS listener, or
  nginx-ingress in front of Plane holds the certificate.

```yaml
ingress:
  controller: nginx
  ingressClass: nginx
  ingress_annotations: { "nginx.ingress.kubernetes.io/proxy-body-size": "5m" }
ssl:
  externalTermination: true    # ALB/NLB/Cloudflare terminates; no Secret here
```

`ingress.ingress_annotations` is optional here — earlier releases called `len` on
it and failed to render with `error calling len: len of nil pointer` when it was
left commented out, so `ingressClass: nginx` needed at least one annotation to
work at all. That is fixed; the annotation above is shown because it is useful,
not because it is required.

#### Upgrading from 3.3.0 or earlier

If you configure TLS through `ssl.tls_secret_name` or `ssl.generateCerts` +
`ssl.createIssuer`, the rendered ingress is unchanged and no action is needed.

One case needs a value added. Earlier releases always bound the Traefik
`IngressRoute` to `websecure` and always emitted a `tls:` block, even when no
certificate was configured — pointing at a `<release>-ssl-cert` Secret that was
never created, so Traefik fell back to its built-in self-signed certificate. If
you relied on that, or on TLS terminated at Traefik itself, adopt Option 4b —
both settings, since `externalTermination` alone leaves the route on `web`:

```yaml
ssl:
  externalTermination: true
ingress:
  traefik:
    entryPoints: ['websecure']
```

## Plane version for each chart version

Each chart version installs the Plane version in its row by default (`planeVersion`). For a given Plane version, use the newest chart in its row.

<!-- Rows are added by plane-ee's release workflow (helm_chart_pr); keep the plane-compat markers. -->
<!-- plane-compat:start -->
| Plane version | plane-enterprise chart | Plane released |
|---|---|---|
| v4.3.0 | 4.1.0 and later | 2026-12-29 |
| v4.2.1 | 4.0.3 | 2026-12-17 |
| v4.2.0 | 4.0.0 – 4.0.2 | 2026-12-14 |
| v4.1.4 | 3.13.14 – 3.15.1 | 2026-12-07 |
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

## Upgrading RabbitMQ from 3.13 to 4.2

This chart now ships `rabbitmq:4.2.9-management-alpine`. RabbitMQ 3.x is end-of-life and no longer receives security updates.

> [!IMPORTANT]
> **Upgrade the application before, or together with, this chart — not after.** RabbitMQ 4.2 refuses any AMQP connection that negotiates
> a `frame_max` below 8192, and the `amqplib` client used by `silo`, `live` and `flux` defaulted to 4096 until 0.10.6. On a Plane build
> older than the one carrying that bump, moving the broker to 4.2.9 silently kills those consumers: the broker logs
> `failed to negotiate connection parameters: negotiated frame_max = 4096 is lower than the minimum allowed value (8192)`, integrations
> and exports stop, and **every pod still reports `Ready`**. Celery and the pika-based consumers are unaffected, which makes the failure
> easy to miss. Verified end to end — `plane-exports`, `silo-api` and `silo-integrations` all dropped to 0 consumers.
>
> If you must stage them, pin `services.rabbitmq.image` to `rabbitmq:3.13.6-management-alpine` when taking this chart, upgrade
> `planeVersion`, then remove the pin.
>
> **The chart enforces this.** `services.rabbitmq.minPlaneVersion` is the lowest `planeVersion` known to work with a broker
> that enforces the `frame_max` floor, and ships as `4.2.0` — the first release whose images carry `amqplib` 0.10.9. Set a
> lower `planeVersion` while this chart deploys a broker tagged `4.1` or newer and rendering fails with an explanation rather
> than deploying a broken stack. A `4.0.x` broker is not gated: the `frame_max` minimum arrived in 4.1.0. Branch, preview and
> prerelease tags are always allowed through — they cannot be compared here. Set the floor to `''` to bypass the check.

**If you are upgrading an existing install with `services.rabbitmq.local_setup: true`, do this first.** The chart upgrade restarts the broker StatefulSet against the same volume, and RabbitMQ requires all stable feature flags to be enabled *before* a major upgrade — otherwise the 4.2 node refuses to start and your queues are unreachable until you roll back.

```bash
# 0. Snapshot the RabbitMQ volume. This upgrade cannot be reversed and
#    `helm rollback` will not undo it -- see the notes below.

# 1. While still on 3.13, enable every stable feature flag.
kubectl -n <namespace> exec <release>-rabbitmq-wl-0 -- rabbitmqctl enable_feature_flag all

# 2. Confirm nothing stable is left disabled. On 3.13 `khepri_db` is an
#    EXPERIMENTAL flag, so step 1 does not touch it -- and it must stay
#    disabled here: a 3.13 node with Khepri enabled cannot be upgraded to
#    4.x at all and needs a blue-green migration instead.
kubectl -n <namespace> exec <release>-rabbitmq-wl-0 -- rabbitmqctl list_feature_flags

# 3. Now run the chart upgrade, then confirm the broker came back.
kubectl -n <namespace> exec <release>-rabbitmq-wl-0 -- rabbitmqctl status | grep 'RabbitMQ version'
```

Notes:

- **Step 1 will normally report nothing to do.** A node whose data directory was created by 3.13 enables every stable flag at birth (measured on a fresh 3.13.7: all stable flags enabled, only experimental `khepri_db` disabled), which is the case for any install this chart created. Disabled stable flags come from a volume carried across older series. Run it to confirm, not to change anything. On 3.13 the command cannot turn Khepri on, because `khepri_db` is *experimental* there — that is **not** true on 4.2, where the same flag is stable (see below).
- **Do not jump straight to 4.3.** RabbitMQ does not support a direct 3.13 → 4.3 upgrade ([version upgradability](https://www.rabbitmq.com/docs/upgrade#rabbitmq-version-upgradability)); 4.2 is the supported hop, and a later chart release will move to 4.3. Two further things break on 4.3 but not on 4.2: Celery's control/event queues (fixed in the application by `CELERY_CONTROL_QUEUE_EXCLUSIVE` / `CELERY_EVENT_QUEUE_EXCLUSIVE`), and `x-consumer-timeout` on classic queues.
- **This upgrade is one-way. Snapshot the volume first.** Once a 4.2 node has started on a data directory, 3.13 cannot start on it again — and this is **not** conditional on enabling `khepri_db`. Measured: after a 3.13.7 → 4.2.9 upgrade the node still reported `khepri_db` *disabled* and was still using Mnesia, with no Khepri directories on disk, and 3.13.7 still refused to come back up. The failure mode is the awkward one — the container does **not** exit, it sits in `Waiting for Khepri projections` indefinitely, so there is no CrashLoopBackOff to alert on, only a pod that never becomes Ready. A `helm rollback` will not save you, because the data directory is what changed. Your only way back is a **pre-upgrade volume snapshot**, or a blue-green migration onto a fresh volume.
- **The broker's readiness probe checks that it is actually serving.** It runs `rabbitmq-diagnostics check_running` (the app is booted, not merely listening) followed by `check_port_connectivity`, every 15s with a `failureThreshold` of 3 — so a broker that boots but never finishes leaves the pod NotReady within ~45s and is taken out of the Service. Note that `rabbitmq-diagnostics ping` is **not** sufficient here: it passes against a node stuck mid-boot, because the runtime is alive even though the broker is not.
- **No queue changes are required for the broker this chart deploys.** Existing queues keep their arguments and are re-declared as-is by the application; durable messages survive the restart. Verified end to end on a 3.13.6 → 4.2.9 in-place upgrade with pre-existing queues. This holds because the chart runs a **single-node** broker, where classic queue mirroring — removed in 4.0 — cannot be in effect. Plane sets no `ha-mode` policy itself.
- **Using an external broker?** If `services.rabbitmq.local_setup: false` and you point `external_rabbitmq_url` at a managed or clustered broker (Amazon MQ, CloudAMQP, your own cluster), this chart does not manage its version — upgrade it on the provider side, following the same feature-flag prerequisite. Check for mirrored classic queues first, because 4.0 removed mirroring and any still-mirrored queue silently loses its replicas:

  ```bash
  rabbitmq-queues check_if_cluster_has_classic_queue_mirroring_policy
  ```

  If that reports a policy, migrate those queues to quorum queues (or do a blue-green migration) before upgrading.

### Reaching 4.3 later: the 4.2 feature flags

A node upgraded in place to 4.2 leaves the flags 4.2 introduced **disabled** — measured on a 3.13.7 → 4.2.9 upgrade: `khepri_db`, `rabbitmq_4.0.0`, `rabbitmq_4.1.0`, `rabbitmq_4.2.0` and `rabbit_exchange_type_local_random` were all disabled afterwards, and the node kept using Mnesia. RabbitMQ 4.3 requires them, so they have to be enabled before that hop.

**Do this as a deliberate step once 4.2 has been running cleanly — not as part of the upgrade.** On 4.2 `khepri_db` is *stable*, so `enable_feature_flag all` enables it, which converts the metadata store from Mnesia to Khepri. That conversion cannot be undone within 4.x either, so take a fresh volume snapshot before running it. (The route back to 3.13 is already gone by this point — see the one-way note above.)

```bash
kubectl -n <namespace> exec <release>-rabbitmq-wl-0 -- rabbitmqctl enable_feature_flag all
kubectl -n <namespace> exec <release>-rabbitmq-wl-0 -- rabbitmqctl list_feature_flags
```

Until you run this the broker is fully supported on 4.2 and Plane works normally; the only thing you cannot do is upgrade to 4.3.

## Installing Plane

1. Open Terminal or any other command-line app that has access to Kubernetes tools on your local system.
2. Set the following environment variables.

   Copy the format of constants below, paste it on Terminal to start setting environment variables, set values for each variable, and hit ENTER or RETURN.

   ```bash
   PLANE_VERSION=v4.3.0 # or the last released version
   DOMAIN_NAME=<subdomain.domain.tld or domain.tld>
   ```

3. Add Plane helm chart repo

   Continue to be on the same Terminal window as with the previous steps, copy the code below, paste it on Terminal, and hit ENTER or RETURN.

   ```bash
   helm repo add plane https://helm.plane.so/
   ```

4. Set-up and customization

   - Quick set-up

     This is the fastest way to deploy Plane with default settings. This will create stateful deployments for Postgres, Rabbitmq, Redis/Valkey, and Minio with a persistent volume claim using the default storage class. This also sets up the ingress routes for you using `traefik` ingress class.

     > To customize this, see `Custom ingress routes` below.

     Continue to be on the same Terminal window as you have so far, copy the code below, and paste it on your Terminal screen.

     ```bash
     helm upgrade --install plane-app plane/plane-enterprise \
         --create-namespace \
         --namespace plane \
         --set license.licenseDomain=${DOMAIN_NAME} \
         --set planeVersion=${PLANE_VERSION} \
         --set ingress.enabled=true \
         --set ingress.ingressClass=traefik \
         --timeout 10m \
         --wait \
         --wait-for-jobs
     ```

     > This is the basic setup required for Plane-EE. You can customize the default values for namespace and appname as needed. Additional settings can be configured by referring to the Configuration Settings section.<br>

     Using a Custom StorageClass

     To specify a custom StorageClass for Plane-Enterprise components, add the following options to the above `helm upgrade --install` command:

     ```bash
     --set env.storageClass=<your-storageclass-name>
     ```

   - Advance set-up

     For more control over your set-up, run the script below to download the `values.yaml` file and and edit using any editor like Vim or Nano.

     ```bash
     helm  show values plane/plane-enterprise > values.yaml
     vi values.yaml
     ```

     Make sure you set the minimum required values as below.

     - `planeVersion: v4.3.0 <or the last released version>`
     - `license.licenseDomain: <The domain you have specified to host Plane>`
     - `ingress.enabled: <true | false>`
     - `ingress.controller: <traefik | openshift | nginx — required unless ingressClass is exactly nginx/openshift/traefik*>`
     - `ingress.ingressClass: <traefik or any other ingress class configured in your cluster>`
     - `env.storageClass: <a storage class in your cluster, or empty for the cluster's default>`

       > See `Available customizations` for more details.

     After saving the `values.yaml` file, continue to be on the same Terminal window as on the previous steps, copy the code below, and paste it on your Terminal screen.

     ```bash
     helm upgrade --install plane-app plane/plane-enterprise \
         --create-namespace \
         --namespace plane \
         -f values.yaml \
         --timeout 10m \
         --wait \
         --wait-for-jobs
     ```

## Available customizations

### License

| Setting               |      Default      | Required | Description                                                                                                                                                                          |
| --------------------- | :---------------: | :------: | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| planeVersion          |      v4.3.0       |   Yes    | Specifies the version of Plane to be deployed. Copy this from prime.plane.so.                                                                                                        |
| license.licenseDomain | plane.example.com |   Yes    | The fully-qualified domain name (FQDN) in the format `sudomain.domain.tld` or `domain.tld` that the license is bound to. It is also attached to your `ingress` host to access Plane. |
| license.licenseServer | https://prime.plane.so | | License server the instance activates and syncs with. Keep the default for online installs. |

### Air-gapped Settings

| Setting                 | Default | Required | Description                                                                                                                                                                                                                                                                                                          |
| ----------------------- | :-----: | :------: | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| airgapped.enabled       |  false  |    No    | Specifies the airgapped mode the Plane API runs in.                                                                                                                                                                                                                                                                  |
| airgapped.s3Secrets     |   []    |    No    | **(Deprecated, backward compatibility)** Custom S3 CA configuration moved to the top-level `customCA` section and no longer requires airgapped mode. Still honored as a fallback when `customCA.*` is unset. Prefer `customCA.s3Secrets`.                                                                              |
| airgapped.s3SecretName  |   ""    |    No    | **(Deprecated, backward compatibility)** Single-secret fallback. Used only when no `customCA.*` and no `airgapped.s3Secrets` are set. Prefer `customCA.s3Secrets`.                                                                                                                                                    |
| airgapped.s3SecretKey   |   ""    |    No    | **(Deprecated, backward compatibility)** Key (filename) of the cert file for the deprecated single-secret fallback. Set together with `airgapped.s3SecretName`.                                                                                                                                                       |

### FIPS

Set `fips.enabled: true` to run every default `makeplane/*-commercial` image under its FIPS
build, without overriding `services.<svc>.image` on each one individually — so a new workload
added later doesn't silently run non-FIPS because nobody remembered to override it. It also
renders `PLANE_REQUIRE_FIPS=1` into the shared app env, and lets you steer every workload
(including the migrator and other one-shot Jobs) onto FIPS-capable nodes with one
`nodeSelector`/`tolerations` pair instead of setting it per service.

| Setting           | Default | Required | Description                                                                                                                                                                                                                 |
| ------------------ | :-----: | :------: | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| fips.enabled       |  false  |    No    | Appends `fips.imageSuffix` to every default `makeplane/*-commercial` image repo and renders `PLANE_REQUIRE_FIPS` (see `fips.requireFips`). A `services.<svc>.image` already pointed at a custom repo is used as-is, with no suffix. |
| fips.imageSuffix   | "-fips" |    No    | Suffix appended to the default repo of every commercial image when `fips.enabled`, e.g. `makeplane/backend-commercial` → `makeplane/backend-commercial-fips`.                                                             |
| fips.requireFips   |  true   |    No    | Renders `PLANE_REQUIRE_FIPS=1` into the shared app env when `fips.enabled`.                                                                                                                                                 |
| fips.nodeSelector  |   {}    |    No    | When `fips.enabled`, merged into every workload's `nodeSelector`, including the migrator and other one-shot Jobs. A conflicting key already set on `services.<svc>.nodeSelector` wins. Ignored when `fips.enabled` is false. |
| fips.tolerations   |   []    |    No    | When `fips.enabled`, merged into every workload's `tolerations`, including the migrator and other one-shot Jobs. Ignored when `fips.enabled` is false.                                                                     |

Every image the toggle switches has a published FIPS build, `makeplane/argus-commercial-fips`
included. The one exception is the offline docs image (`services.docs`): it has its own version
tag and no FIPS build, so `fips.enabled` leaves it as-is. It serves static pages and does no
cryptography of its own. Third-party images (`iframely`, `drawio`, `plane-mcp-server`) and the
bundled datastores are not `makeplane/*-commercial` images and are never suffixed.

### Custom CA Certificates

Use this when Plane makes outbound TLS calls to a service (S3-compatible storage, an LLM gateway, SMTP, a self-hosted Git server, an identity provider, webhook receivers) whose certificate is signed by a private or internal CA. It is **independent of `airgapped.enabled`** — set it in any deployment (including non-airgapped). It works the same whether pods run as root, as a non-root UID (`securityContext.enabled`), under an OpenShift-assigned UID, or on the FIPS images.

How it works: each Plane workload that makes outbound TLS calls gets an init container, `plane-ca-bundle`, that runs the workload's own image and writes the image's system CA bundle plus your certificates into a pod-local `emptyDir` at `/plane-ca`. Every TLS stack in the pod is pointed at that file: `SSL_CERT_FILE`, `REQUESTS_CA_BUNDLE`, `CURL_CA_BUNDLE`, `AWS_CA_BUNDLE` and `GRPC_DEFAULT_SSL_ROOTS_FILE_PATH` at `/plane-ca/ca-bundle.crt`, and `NODE_EXTRA_CA_CERTS` at `/plane-ca/custom-ca.crt` (your certificates only, added to Node.js's built-in store). Public CAs stay trusted. The image's own trust store is never modified, which is why no root access is needed, and no extra image has to be mirrored for airgapped installs.

- Workloads covered: api, external-api, worker, worker-importers, beat-worker, automation-consumer, webhook-consumer, outbox-poller, agent-consumer, the migrator and search-index Jobs, pi-api/beat/worker/migrator, email, runner, mcp-server, iframely, space and live-exporter. `live` and `silo` keep their existing `NODE_EXTRA_CA_CERTS` init container (`services.live.init_image`). `argus` is a static Go binary in a shell-less image, so it reads the mounted certificates directly through `SSL_CERT_DIR=/s3-custom-ca` and needs them in PEM form. web, admin, docs and drawio serve static files and make no outbound calls.
- Certificates may be PEM (one or more per file) or DER, except for `live`, `silo`, `email` and `argus`, which need PEM: `live` and `silo` pass the files to Node unchecked, the email image has no tool to convert DER, and Go reads PEM only. A file that is not a usable certificate is skipped with a `plane: WARNING` line in the `plane-ca-bundle` container's log, and the service still starts with its image's own CAs — check that log if a private endpoint is not trusted.
- Each certificate is also mounted at `/s3-custom-ca/<key>` for settings that take a file path (e.g. a Postgres `sslrootcert`).
- Setting the same variables in `extraEnv` overrides the chart's values, because `extraEnv` is rendered last.

| Setting               | Default | Required | Description                                                                                                                                                                                                                                                                                            |
| --------------------- | :-----: | :------: | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| customCA.s3Secrets    |   []    |    No    | List of Kubernetes Secrets containing CA certificates to install. Each item must have `name` (Secret name) and `key` (file key in the Secret). Example: `kubectl -n plane create secret generic plane-s3-ca --from-file=s3-custom-ca.crt=/path/to/ca.crt`. Supports multiple certs (e.g. S3 + internal CA). |
| customCA.s3SecretName |   ""    |    No    | Single-secret form. Name of a Kubernetes Secret containing the CA cert. Used only when `customCA.s3Secrets` is empty. Prefer `customCA.s3Secrets`.                                                                                                                                                       |
| customCA.s3SecretKey  |   ""    |    No    | Key (filename) of the cert file inside the Secret. Used only when `customCA.s3Secrets` is empty. Set together with `customCA.s3SecretName`.                                                                                                                                                              |

Resolution precedence is: `customCA.s3Secrets` → `customCA.s3SecretName`/`s3SecretKey` → `airgapped.s3Secrets` → `airgapped.s3SecretName`/`s3SecretKey`.

A changed CA Secret takes effect when the pods restart: the Node.js services (live, live-exporter, silo) build their CA bundle once, at start. With Stakater Reloader, annotate them (`services.<name>.annotations: {reloader.stakater.com/auto: "true"}`) so a CA rotation restarts them.

Example:

```yaml
customCA:
  s3Secrets:
    - name: plane-s3-ca
      key: s3-custom-ca.crt
    - name: plane-internal-ca
      key: internal-ca.crt
```

#### Backward compatibility (upgrading from older charts)

If you previously configured custom CA certs under `airgapped.*` (`airgapped.s3Secrets`, or `airgapped.s3SecretName`/`s3SecretKey`), they continue to work as a fallback — **no change is required when upgrading**. To migrate, move the same values to the `customCA` section:

```yaml
# Before
airgapped:
  enabled: true
  s3Secrets:
    - name: plane-s3-ca
      key: s3-custom-ca.crt

# After
customCA:
  s3Secrets:
    - name: plane-s3-ca
      key: s3-custom-ca.crt
# airgapped.s3* can be removed; airgapped.enabled is no longer required for custom CA
```

### Pod Security (PSA `restricted`)

Plane's first-party images run as non-root, so the chart can render a hardened
pod- and container-level `securityContext` that satisfies the Kubernetes
[Pod Security Admission](https://kubernetes.io/docs/concepts/security/pod-security-admission/)
`restricted` profile. This is the Helm equivalent of the kustomize
`nonroot-security-context` component, and is **opt-in** (`securityContext.enabled=false`
by default) so existing installs are unchanged.

When enabled, the context is applied to all first-party Plane workloads (api, web,
space, admin, live, worker, beat-worker, automation-consumer, outbox-poller, silo,
iframely, runner, argus, pi-api/beat/worker, the migration Jobs) and to the bundled
drawio. Init containers get the same container context.

web, admin, pi-beat and drawio can write their runtime paths only as their image's
own UID or as group 0. Under any other pinned UID (a custom UID such as `10001`, or
uid `1000` on the FIPS web/admin images, whose nginx user is `998`) their pods also
get `supplementalGroups: [0]`; set `podSecurityContext.supplementalGroups` yourself,
even to `[]`, to turn that off.

`readOnlyRootFilesystem` is not supported: several images write into their own
filesystem at runtime, and the chart mounts no writable volumes over those paths.

It is **not** applied to the bundled local infrastructure (postgres, redis, rabbitmq,
minio, opensearch), which use third-party images with their own UID/GID requirements
and are intended for local/dev use — run those externally in hardened clusters and
leave `local_setup` off. The email service also keeps its own `securityContext`
(its image pins UID 100; the FIPS image's user is 999, but 100 works there too).

| Setting                                  |     Default      | Required | Description                                                                                    |
| ---------------------------------------- | :--------------: | :------: | ---------------------------------------------------------------------------------------------- |
| securityContext.enabled                  |      false       |    No    | Master switch. When `true`, renders the pod- and container-level `securityContext` blocks.     |
| securityContext.podSecurityContext       | see `values.yaml`|    No    | Map rendered at `spec.template.spec.securityContext`. Defaults to PSA `restricted` settings.   |
| securityContext.containerSecurityContext | see `values.yaml`|    No    | Map rendered at each container's/initContainer's `securityContext`. PSA `restricted` defaults. |

Enable with PSA-restricted defaults (UID/GID `1000`):

```bash
helm upgrade --install plane-app plane/plane-enterprise \
    --namespace plane \
    --set securityContext.enabled=true
```

To pin a specific UID (e.g. `10001`), override the relevant keys:

```yaml
securityContext:
  enabled: true
  podSecurityContext:
    runAsUser: 10001
    runAsGroup: 10001
    fsGroup: 10001
  containerSecurityContext:
    runAsUser: 10001
```

### OpenShift (`restricted-v2` SCC)

OpenShift is the inverse case: it refuses to let you choose the UID at all. The
`restricted-v2` SCC ignores the image's `USER`, assigns an arbitrary UID from the
namespace's range, and places the process in group 0. It also validates the pod's
own request, using a *different* strategy for each field:

- **`runAsUser` — `MustRunAsRange`.** Must fall inside the namespace's
  `openshift.io/sa.scc.uid-range` annotation.
- **`fsGroup` — `MustRunAs`.** Must match the range or value derived from
  `openshift.io/sa.scc.supplemental-groups`, falling back to the UID range when
  that annotation is absent.

Either way, a manifest naming a *specific* `runAsUser` or `fsGroup` outside what
the namespace allows is **rejected at admission**, so enabling the block above
with its defaults means nothing schedules.

Keep the hardening and drop only the IDs. A `null` in a values file removes the key
during Helm's coalescing, so the rendered `securityContext` keeps `runAsNonRoot`,
`seccompProfile` and the dropped capabilities while carrying no UID:

```bash
helm upgrade --install plane-app plane/plane-enterprise \
    --namespace plane \
    -f my-values.yaml \
    -f examples/values-openshift.yaml
```

[`examples/values-openshift.yaml`](examples/values-openshift.yaml) applies that,
un-pins the email service's uid 100, selects the OpenShift ingress path, and forces
the bundled datastores off. Three things to know before you use it:

- **Image requirement.** The images must grant group 0 write access to the paths
  they write at runtime. Older images crash under an arbitrary UID — nginx exits
  with `mkdir() "/var/cache/nginx/client_temp" failed (13: Permission denied)`.
- **Datastores must be external.** `postgres`, `redis`, `rabbitmq`, `minio` and
  `opensearch` are third-party images with baked-in UID and data-directory
  ownership; they cannot run under an arbitrary UID and the chart deliberately does
  not apply the hardened context to them. Use managed services and leave
  `local_setup` off, or grant those ServiceAccounts a relaxed SCC.
- **Upgrading an existing deployment: verify before you rely on it.** Moving a
  running install from the pinned-uid-1000 posture to this one *often* needs no
  data migration, because kubelet re-applies `fsGroup` to volume contents on
  mount — but that is not guaranteed, and a PVC left owned by uid/gid 1000 is
  unwritable by the SCC-assigned identity. Whether it happens depends on the CSI
  driver:
  - `fsGroupPolicy: ReadWriteOnceWithFSType` (the default) only relabels
    `ReadWriteOnce` volumes with a defined `fsType` — an **RWX** volume (NFS,
    EFS, Azure Files) gets nothing.
  - `fsGroupPolicy: None` disables it entirely.
  - A driver advertising `VOLUME_MOUNT_GROUP` takes ownership over itself, and
    both `fsGroupPolicy` and `fsGroupChangePolicy` are ignored.

  Check yours with
  `kubectl get csidriver <driver> -o jsonpath='{.spec.fsGroupPolicy}'`, and
  rehearse the upgrade against a **snapshot or clone** of the real PVCs before
  doing it in production. If ownership is not relabelled, `chown -R` the volume
  to the namespace's assigned GID from a maintenance pod.

### Docker Registry

| Setting                      | Default              | Required | Description                                                                                                                                                                                                                                                                                                                        |
| ---------------------------- | :------------------: | :------: | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| dockerRegistry.enabled       | false                |    No    | Enable to configure image pull secrets for pulling images from a private docker registry. When enabled, you can either provide credentials to create a new secret or use an existing Kubernetes secret.                                                                                                                            |
| dockerRegistry.existingSecret|                      |    No    | Name of an existing Kubernetes secret containing docker registry credentials. When specified, the chart will use this secret for `imagePullSecrets` instead of creating a new one. The secret should be of type `kubernetes.io/dockerconfigjson`. If left empty, credentials below will be used to create a new secret.            |
| dockerRegistry.registry      | index.docker.io/v1/  |    No    | Docker registry URL. Only used when `dockerRegistry.existingSecret` is empty.                                                                                                                                                                                                                                                       |
| dockerRegistry.loginid       |                      |    No    | Login ID / Username for the docker registry. Only used when `dockerRegistry.existingSecret` is empty.                                                                                                                                                                                                                               |
| dockerRegistry.password      |                      |    No    | Password or Token for the docker registry. Only used when `dockerRegistry.existingSecret` is empty.                                                                                                                                                                                                                                 |

### Image registry mirror (chart 3.15.0 and later)

| Setting               | Default | Required | Description                                                                                                                                                                                                                                          |
| --------------------- | :-----: | :------: | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| global.imageRegistry  |   ""    |    No    | Pull every Docker Hub image this chart uses from this registry instead, e.g. a Harbor proxy cache. Image names and tags are kept, so a chart upgrade brings the new tags with no edits. Images that already name another registry are left as they are. |

```yaml
global:
  imageRegistry: harbor.internal/docker.io
```

```
makeplane/backend-commercial (planeVersion v4.1.4) → harbor.internal/docker.io/makeplane/backend-commercial:v4.1.4
makeplane/drawio:v2.6.0                            → harbor.internal/docker.io/makeplane/drawio:v2.6.0
postgres:15.7-alpine                               → harbor.internal/docker.io/library/postgres:15.7-alpine
docker.io/pgsty/silo:RELEASE.…                     → harbor.internal/docker.io/pgsty/silo:RELEASE.…
busybox:1.38.0 (init containers)                   → harbor.internal/docker.io/library/busybox:1.38.0
```

- Docker Hub official images (`postgres`, `rabbitmq`, `busybox`) get `library/`, which is where Harbor and other Docker Hub proxy caches serve them.
- `fips.enabled` still switches to the `-fips` images; they move to the mirror too.
- Pull credentials still come from `dockerRegistry` or your own `imagePullSecrets`.

**Per-service image blocks and digests.** Every `services.<svc>.image` (and `image_mc`, `init_image`) still takes the one-line form, and also accepts a block:

```yaml
services:
  api:
    image:
      repository: makeplane/backend-commercial
      digest: sha256:<digest>          # the tag still comes from planeVersion
  drawio:
    image:
      registry: registry.corp.example  # a registry here overrides global.imageRegistry
      repository: tools/drawio
      tag: v2.6.0
```

- Fields you leave out fall back to the chart default; the Plane images take their tag from `planeVersion`. The third-party images in `values.yaml` (postgres, redis, rabbitmq, opensearch, minio) need `repository` and `tag` or `digest` in a block.
- A digest pins the exact image and also works in the one-line form: `makeplane/drawio:v2.6.0@sha256:<digest>`. With `fips.enabled`, pin the digest of the `-fips` image.
- With `fips.enabled`, `-fips` is added to a block with no `registry` whose `repository` is the chart default. A block that sets `registry` is used as-is, like a one-line override.
- Helm prints one `destination for … is a table` line for each block whose chart default is a one-line string. It is informational; the block is used.

### Postgres

| Setting                             |       Default        | Required | Description                                                                                                                                                                                                                                                                                                                                                                             |
| ----------------------------------- | :------------------: | :------: | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| services.postgres.local_setup       |         true         |          | Plane uses `postgres` as the primary database to store all the transactional data. This database can be hosted within kubernetes as part of helm chart deployment or can be used as hosted service remotely (e.g. aws rds or similar services). Set this to `true` when you choose to setup stateful deployment of `postgres`. Mark it as `false` when using a remotely hosted database |
| services.postgres.image             | postgres:15.7-alpine |          | Using this key, user must provide the docker image name to setup the stateful deployment of `postgres`. (must be set when `services.postgres.local_setup=true`)                                                                                                                                                                                                                         |
| services.postgres.pullPolicy        |     IfNotPresent     |          | Using this key, user can set the pull policy for the stateful deployment of `postgres`. (must be set when `services.postgres.local_setup=true`)                                                                                                                                                                                                                                         |
| services.postgres.servicePort       |         5432         |          | This key sets the default port number to be used while setting up stateful deployment of `postgres`.                                                                                                                                                                                                                                                                                    |
| services.postgres.volumeSize        |         2Gi          |          | While setting up the stateful deployment, while creating the persistant volume, volume allocation size need to be provided. This key helps you set the volume allocation size. Unit of this value must be in Mi (megabyte) or Gi (gigabyte)                                                                                                                                             |
| env.default_cluster_domain          |    cluster.local     |          | Kubernetes internal cluster domain used to build in-cluster service URLs (`<service>.<namespace>.svc.<domain>`). Override this if your cluster uses a non-default domain.                                                                                                                                                                                                                |
| env.pgdb_username                   |        plane         |          | Database credentials are requried to access the hosted stateful deployment of `postgres`. Use this key to set the username for the stateful deployment.                                                                                                                                                                                                                                 |
| env.pgdb_password                   |        plane         |          | Database credentials are requried to access the hosted stateful deployment of `postgres`. Use this key to set the password for the stateful deployment.                                                                                                                                                                                                                                 |
| env.pgdb_name                       |        plane         |          | Database name to be used while setting up stateful deployment of `Postgres`                                                                                                                                                                                                                                                                                                             |
| services.postgres.assign_cluster_ip |        false         |          | Set it to `true` if you want to assign `ClusterIP` to the service                                                                                                                                                                                                                                                                                                                       |
| services.postgres.nodeSelector      |          {}          |          | This key allows you to set the node selector for the stateful deployment of `postgres`. This is useful when you want to run the deployment on specific nodes in your Kubernetes cluster.                                                                                                                                                                                                |
| services.postgres.tolerations       |          []          |          | This key allows you to set the tolerations for the stateful deployment of `postgres`. This is useful when you want to run the deployment on nodes with specific taints in your Kubernetes cluster.                                                                                                                                                                                      |
| services.postgres.affinity          |          {}          |          | This key allows you to set the affinity rules for the stateful deployment of `postgres`. This is useful when you want to control how pods are scheduled on nodes in your Kubernetes cluster.                                                                                                                                                                                            |
| services.postgres.labels            |          {}          |          | This key allows you to set custom labels for the stateful deployment of `postgres`. This is useful for organizing and selecting resources in your Kubernetes cluster.                                                                                                                                                                                                                   |
| services.postgres.annotations       |          {}          |          | This key allows you to set custom annotations for the stateful deployment of `postgres`. This is useful for adding metadata or configuration hints to your resources.                                                                                                                                                                                                                   |
| env.pgdb_remote_url                 |                      |          | Users can also decide to use the remote hosted database and link to Plane deployment. Ignoring all the above keys, set `services.postgres.local_setup` to `false` and set this key with remote connection url.                                                                                                                                                                          |
| env.pgdb_host                       |                      |          | Hostname of a remote Postgres, used with `external_secrets.database` instead of `env.pgdb_remote_url` — the username and password then come from the external Secret and never appear in this file. Ignored when `services.postgres.local_setup=true`. |
| env.pgdb_port                       |         5432         |          | Port of a remote Postgres, used with `external_secrets.database`. |
| external_secrets.database.secretName |                     |          | Name of an existing Secret holding the Postgres username and password — typically an RDS/CloudSQL managed-rotation secret mirrored verbatim into the cluster. See "Keeping credentials out of values.yaml". |
| external_secrets.database.usernameKey | username            |          | Key inside that Secret holding the username. The defaults match the JSON that RDS and CloudSQL produce. |
| external_secrets.database.passwordKey | password            |          | Key inside that Secret holding the password. |
| external_secrets.database.hostKey / portKey / dbNameKey | |         | Optional. Set only when the Secret also carries the endpoint (RDS non-master rotation secrets do); those keys then override `env.pgdb_host` / `pgdb_port` / `pgdb_name`. |
| services.postgres.read_replica.enabled | false | | Send read queries to a read replica: set `services.postgres.read_replica.remote_url`, or the endpoint and credentials below. |
| env.pgdb_read_replica_host / pgdb_read_replica_port / pgdb_read_replica_name | '' / 5432 / `env.pgdb_name` | | Replica endpoint when credentials come from `external_secrets.database`. The host is required unless `readReplica.hostKey` is set. |
| external_secrets.database.readReplica.* | | | Replica credentials. `secretName`, `usernameKey` and `passwordKey` default to the primary's; `hostKey` / `portKey` / `dbNameKey` read the endpoint from the Secret. |

### Redis/Valkey Setup

| Setting                          |           Default           | Required | Description                                                                                                                                                                                                                                                                                                                                                                      |
| -------------------------------- | :-------------------------: | :------: | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| services.redis.local_setup       |            true             |          | Plane uses `valkey` to cache the session authentication and other static data. This database can be hosted within kubernetes as part of helm chart deployment or can be used as hosted service remotely (e.g. aws rds or similar services). Set this to `true` when you choose to setup stateful deployment of `redis`. Mark it as `false` when using a remotely hosted database |
| services.redis.image             | valkey/valkey:8.1.13-alpine |          | Using this key, user must provide the docker image name to setup the stateful deployment of `redis`. (must be set when `services.redis.local_setup=true`)                                                                                                                                                                                                                        |
| services.redis.pullPolicy        |        IfNotPresent         |          | Using this key, user can set the pull policy for the stateful deployment of `redis`. (must be set when `services.redis.local_setup=true`)                                                                                                                                                                                                                                        |
| services.redis.servicePort       |            6379             |          | This key sets the default port number to be used while setting up stateful deployment of `redis`.                                                                                                                                                                                                                                                                                |
| services.redis.volumeSize        |            500Mi            |          | While setting up the stateful deployment, while creating the persistant volume, volume allocation size need to be provided. This key helps you set the volume allocation size. Unit of this value must be in Mi (megabyte) or Gi (gigabyte)                                                                                                                                      |
| services.redis.assign_cluster_ip |            false            |          | Set it to `true` if you want to assign `ClusterIP` to the service                                                                                                                                                                                                                                                                                                                |
| services.redis.nodeSelector      |             {}              |          | This key allows you to set the node selector for the stateful deployment of `redis`. This is useful when you want to run the deployment on specific nodes in your Kubernetes cluster.                                                                                                                                                                                            |
| services.redis.tolerations       |             []              |          | This key allows you to set the tolerations for the stateful deployment of `redis`. This is useful when you want to run the deployment on nodes with specific taints in your Kubernetes cluster.                                                                                                                                                                                  |
| services.redis.affinity          |             {}              |          | This key allows you to set the affinity rules for the stateful deployment of `redis`. This is useful when you want to control how pods are scheduled on nodes in your Kubernetes cluster.                                                                                                                                                                                        |
| services.redis.labels            |             {}              |          | This key allows you to set custom labels for the stateful deployment of `redis`. This is useful for organizing and selecting resources in your Kubernetes cluster.                                                                                                                                                                                                               |
| services.redis.annotations       |             {}              |          | This key allows you to set custom annotations for the stateful deployment of `redis`. This is useful for adding metadata or configuration hints to your resources.                                                                                                                                                                                                               |
| env.remote_redis_url             |                             |          | Users can also decide to use the remote hosted database and link to Plane deployment. Ignoring all the above keys, set `services.redis.local_setup` to `false` and set this key with remote connection url.                                                                                                                                                                      |
| env.redis_host                   |                             |          | Hostname of a remote Redis/Valkey, used with `external_secrets.redis` instead of `env.remote_redis_url` — the password then comes from the external Secret. Ignored when `services.redis.local_setup=true`. Requires `planeVersion` v3.2.0+.                                                                                                                                       |
| env.redis_port                   |            6379             |          | Port of a remote Redis, used with `external_secrets.redis`.                                                                                                                                                                                                                                                                                                                       |
| env.redis_ssl                    |            false            |          | Set `true` to connect over TLS (`rediss://`) — required by ElastiCache with in-transit encryption and by Azure Cache for Redis. Also applies to the data nodes in Sentinel mode.                                                                                                                                                                                                  |
| external_secrets.redis.secretName |                            |          | Name of an existing Secret holding the Redis password / auth token. See "Keeping credentials out of values.yaml".                                                                                                                                                                                                                                                                  |
| external_secrets.redis.passwordKey |          password          |          | Key inside that Secret holding the password. `hostKey` / `portKey` are also available when the Secret carries the endpoint.                                                                                                                                                                                                                                                        |
| external_secrets.redis.usernameKey |                            |          | Sentinel mode only. Key inside that Secret holding the data nodes' ACL username (`REDIS_USERNAME`), used only together with a password. Takes precedence over `env.redis_username`. Needs planeVersion v5.0.0+. |
| external_secrets.redis.sentinelUsernameKey |                    |          | Sentinel mode only. Key holding the sentinels' username (`REDIS_SENTINEL_USERNAME`). Takes precedence over `env.redis_sentinel_username`. |
| external_secrets.redis.sentinelPasswordKey |                    |          | Sentinel mode only. Key holding the sentinels' password (`REDIS_SENTINEL_PASSWORD`). Takes precedence over `env.redis_sentinel_password`. |
| external_secrets.redis.mcpPasswordKey |                          |          | Optional. Key holding the password for `services.mcp_server.redis_url`, the MCP server's own Redis (`REDIS_PASSWORD` on the MCP server only). Takes precedence over `services.mcp_server.redis_password`. Needs `external_secrets.redis.secretName`, and can't be used with `external_secrets.mcp_server_env_existingSecret` (the render fails). |
| env.redis_sentinels              |                             |          | Connect to a Redis Sentinel **you run** (the chart never deploys Sentinel). Comma-separated `host:port` list, e.g. `s1:26379,s2:26379,s3:26379` (port defaults to 26379). It is rendered in plain text, so an entry with `@` or `/` (a URL with credentials) fails the render. Non-empty turns Sentinel mode on for api, workers, beat, consumers, migrator, live and silo; Plane AI isn't part of Sentinel mode, and the MCP server needs `services.mcp_server.redis_url`. `REDIS_URL` is then rendered empty. Requires `services.redis.local_setup=false` (the default is `true`) and an empty `env.remote_redis_url`; the render fails otherwise. Needs planeVersion v5.0.0+. See [Redis Sentinel](#redis-sentinel-bring-your-own). |
| env.redis_sentinel_master        |                             | Sentinel | Master (service) name the sentinels monitor. Required in Sentinel mode. |
| env.redis_sentinel_username      |                             |          | Username for the sentinels, if they use ACLs (Redis 6.2+). Used only together with a password. |
| env.redis_sentinel_password      |                             |          | Password for the sentinels. Plain value, written to the services' Secrets; ignored when `external_secrets.redis.sentinelPasswordKey` is set. |
| env.redis_username               |                             |          | Sentinel mode only. ACL username for the data nodes, used only together with a password. Ignored with a single Redis; with `env.remote_redis_url`, put the username in the URL. Needs planeVersion v5.0.0+. |
| env.redis_password               |                             |          | Password for the data nodes in Sentinel mode without `external_secrets.redis`. Plain value, written to the services' Secrets. |
| env.redis_db                     |              0              |          | Database index in Sentinel mode. |
| env.redis_sentinel_ssl           |                             |          | TLS to the sentinels. Empty = same as `env.redis_ssl`. |
| env.redis_ssl_verify             |            false            |          | Sentinel mode only. Verify the data-node and sentinel TLS certificates, for every Redis consumer except the MCP server, which has its own Redis. Ignored with a single Redis, where each service checks certificates as it always has. For a private CA, list it in `customCA`: every Redis consumer installs it. Needs planeVersion v5.0.0+. |

### RabbitMQ Setup

| Setting                                 |              Default              | Required | Description                                                                                                                                                                                                                                                                                                                                |
| --------------------------------------- | :-------------------------------: | :------: | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| services.rabbitmq.local_setup           |               true                |          | Plane uses `rabbitmq` as message queuing system. This can be hosted within kubernetes as part of helm chart deployment or can be used as hosted service remotely (e.g. aws mq or similar services). Set this to `true` when you choose to setup stateful deployment of `rabbitmq`. Mark it as `false` when using a remotely hosted service |
| services.rabbitmq.image                 | rabbitmq:4.2.9-management-alpine |          | Using this key, user must provide the docker image name to setup the stateful deployment of `rabbitmq`. (must be set when `services.rabbitmq.local_setup=true`)                                                                                                                                                                            |
| services.rabbitmq.minPlaneVersion     |                4.2.0                 |          | Lowest `planeVersion` whose `amqplib` can reach a broker that enforces the `frame_max` floor. When this chart deploys a broker tagged `4.1` or newer and `planeVersion` is an exact release below this floor, rendering fails instead of deploying a stack whose silo/live consumers cannot connect. `4.0.x` is not gated (the minimum arrived in 4.1.0). Branch, preview and prerelease tags are not compared. Set to `''` to disable the check. |
| services.rabbitmq.pullPolicy            |           IfNotPresent            |          | Using this key, user can set the pull policy for the stateful deployment of `rabbitmq`. (must be set when `services.rabbitmq.local_setup=true`)                                                                                                                                                                                            |
| services.rabbitmq.servicePort           |               5672                |          | This key sets the default port number to be used while setting up stateful deployment of `rabbitmq`.                                                                                                                                                                                                                                       |
| services.rabbitmq.managementPort        |               15672               |          | This key sets the default management port number to be used while setting up stateful deployment of `rabbitmq`.                                                                                                                                                                                                                            |
| services.rabbitmq.volumeSize            |               100Mi               |          | While setting up the stateful deployment, while creating the persistant volume, volume allocation size need to be provided. This key helps you set the volume allocation size. Unit of this value must be in Mi (megabyte) or Gi (gigabyte)                                                                                                |
| services.rabbitmq.default_user          |               plane               |          | Credentials are requried to access the hosted stateful deployment of `rabbitmq`. Use this key to set the username for the stateful deployment. Ignored when `external_secrets.rabbitmq.secretName` is set.                                                                                                                                                                                             |
| services.rabbitmq.default_password      |               plane               |          | Credentials are requried to access the hosted stateful deployment of `rabbitmq`. Use this key to set the password for the stateful deployment. Ignored when `external_secrets.rabbitmq.secretName` is set.                                                                                                                                                                                             |
| services.rabbitmq.assign_cluster_ip     |               false               |          | Set it to `true` if you want to assign `ClusterIP` to the service                                                                                                                                                                                                                                                                          |
| services.rabbitmq.nodeSelector          |                {}                 |          | This key allows you to set the node selector for the stateful deployment of `rabbitmq`. This is useful when you want to run the deployment on specific nodes in your Kubernetes cluster.                                                                                                                                                   |
| services.rabbitmq.tolerations           |                []                 |          | This key allows you to set the tolerations for the stateful deployment of `rabbitmq`. This is useful when you want to run the deployment on nodes with specific taints in your Kubernetes cluster.                                                                                                                                         |
| services.rabbitmq.affinity              |                {}                 |          | This key allows you to set the affinity rules for the stateful deployment of `rabbitmq`. This is useful when you want to control how pods are scheduled on nodes in your Kubernetes cluster.                                                                                                                                               |
| services.rabbitmq.labels                |                {}                 |          | This key allows you to set custom labels for the stateful deployment of `rabbitmq`. This is useful for organizing and selecting resources in your Kubernetes cluster.                                                                                                                                                                      |
| services.rabbitmq.annotations           |                {}                 |          | This key allows you to set custom annotations for the stateful deployment of `rabbitmq`. This is useful for adding metadata or configuration hints to your resources.                                                                                                                                                                      |
| services.rabbitmq.external_rabbitmq_url |                                   |          | Users can also decide to use the remote hosted service and link to Plane deployment. Ignoring all the above keys, set `services.rabbitmq.local_setup` to `false` and set this key with remote connection url.                                                                                                                              |
| env.rabbitmq_host                       |            |          | Hostname of a remote RabbitMQ, used with `external_secrets.rabbitmq` instead of `services.rabbitmq.external_rabbitmq_url` — the credentials then come from the external Secret. Ignored when `services.rabbitmq.local_setup=true` (so are `rabbitmq_port`, `rabbitmq_vhost` and `rabbitmq_ssl`). |
| env.rabbitmq_port                       |    5672    |          | Port of a remote RabbitMQ, used with `external_secrets.rabbitmq`. Use `5671` for AMQPS (Amazon MQ). |
| env.rabbitmq_vhost                      |     /      |          | Virtual host of a remote RabbitMQ, used with `external_secrets.rabbitmq`. |
| external_secrets.rabbitmq.secretName    |            |          | Name of an existing Secret holding the RabbitMQ username and password. Works with a remote broker (`local_setup=false`) or the bundled one (`local_setup=true`): the bundled StatefulSet then takes its first-boot user from the same Secret — see [Bundled RabbitMQ with credentials from a Secret](#bundled-rabbitmq-with-credentials-from-a-secret). Separate from `external_secrets.rabbitmq_existingSecret`, which only configures the bundled broker. |
| external_secrets.rabbitmq.usernameKey   |  username  |          | Key inside that Secret holding the username. `passwordKey`, and optionally `hostKey` / `portKey` / `vhostKey`, work the same way. |

### OpenSearch Setup

| Setting                                 |              Default              | Required | Description                                                                                                                                                                                                                                                                                                                                 |
| --------------------------------------- | :-------------------------------: | :------: | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| services.opensearch.local_setup         |               false               |          | Plane uses `opensearch` as the search and analytics engine. This can be hosted within kubernetes as part of helm chart deployment or can be used as hosted service remotely (e.g. AWS OpenSearch Service or similar services). Set this to `true` when you choose to setup stateful deployment of `opensearch`. Mark it as `false` when using a remotely hosted service |
| services.opensearch.image                | opensearchproject/opensearch:3.3.2 |          | Using this key, user must provide the docker image name to setup the stateful deployment of `opensearch`. (must be set when `services.opensearch.local_setup=true`)                                                                                                                                                                                                                                    |
| services.opensearch.pullPolicy          |           IfNotPresent            |          | Using this key, user can set the pull policy for the stateful deployment of `opensearch`. (must be set when `services.opensearch.local_setup=true`)                                                                                                                                                                                                                                                    |
| services.opensearch.servicePort         |               9200                |          | This key sets the default port number to be used while setting up stateful deployment of `opensearch`.                                                                                                                                                                                                                                   |
| services.opensearch.volumeSize         |               5Gi                 |          | While setting up the stateful deployment, while creating the persistant volume, volume allocation size need to be provided. This key helps you set the volume allocation size. Unit of this value must be in Mi (megabyte) or Gi (gigabyte)                                                                                                |
| services.opensearch.runAsUser / fsGroup | 1000 / 1000 | | UID and fsGroup for the bundled OpenSearch. Set to `null` on platforms that assign UIDs (OpenShift). |
| services.opensearch.username            |               plane               |          | Credentials are requried to access the hosted stateful deployment of `opensearch`. Use this key to set the username for the stateful deployment.                                                                                                                                                                                             |
| services.opensearch.password            |      Secure@Pass#123!%^&*         |          | Credentials are requried to access the hosted stateful deployment of `opensearch`. Use this key to set the password for the stateful deployment. **Password Complexity Requirements:** Must be at least 8 characters long and contain at least one uppercase letter, one lowercase letter, one digit, and one special character (e.g., `!@#$%^&*`). |
| services.opensearch.memoryLimit         |               3Gi                 |          | Every deployment in kubernetes can be set to use maximum memory they are allowed to use. This key sets the memory limit for this deployment to use.                                                                                                                                                                                         |
| services.opensearch.cpuLimit            |               750m                |          | Every deployment in kubernetes can be set to use maximum cpu they are allowed to use. This key sets the cpu limit for this deployment to use.                                                                                                                                                                                               |
| services.opensearch.memoryRequest       |               2Gi                 |          | Every deployment in kubernetes can be set to use minimum memory they are allowed to use. This key sets the memory request for this deployment to use.                                                                                                                                                                                       |
| services.opensearch.cpuRequest          |               500m                |          | Every deployment in kubernetes can be set to use minimum cpu they are allowed to use. This key sets the cpu request for this deployment to use.                                                                                                                                                                                             |
| services.opensearch.javaOpts            |        -Xms768m -Xmx768m          |          | `OPENSEARCH_JAVA_OPTS` for the bundled OpenSearch, which sets its JVM heap. Raise `services.opensearch.memoryLimit` (and `memoryRequest`) to match a bigger heap, leaving room for off-heap memory.                                                                                                    |
| services.opensearch.extraEnv            |                []                 |          | Extra environment variables for the bundled OpenSearch container only, rendered after the global `extraEnv`. For example, Plane AI vector workloads may need `plugins.ml_commons.only_run_on_ml_node: "false"` and `plugins.ml_commons.native_memory_threshold: "99"`.                       |
| services.opensearch.assign_cluster_ip    |               false               |          | Set it to `true` if you want to assign `ClusterIP` to the service                                                                                                                                                                                                                                                                          |
| services.opensearch.nodeSelector         |                {}                 |          | This key allows you to set the node selector for the stateful deployment of `opensearch`. This is useful when you want to run the deployment on specific nodes in your Kubernetes cluster.                                                                                                                                                   |
| services.opensearch.tolerations         |                []                 |          | This key allows you to set the tolerations for the stateful deployment of `opensearch`. This is useful when you want to run the deployment on nodes with specific taints in your Kubernetes cluster.                                                                                                                                         |
| services.opensearch.affinity            |                {}                 |          | This key allows you to set the affinity rules for the stateful deployment of `opensearch`. This is useful when you want to control how pods are scheduled on nodes in your Kubernetes cluster.                                                                                                                                               |
| services.opensearch.labels               |                {}                 |          | This key allows you to set custom labels for the stateful deployment of `opensearch`. This is useful for organizing and selecting resources in your Kubernetes cluster.                                                                                                                                                                      |
| services.opensearch.annotations         |                {}                 |          | This key allows you to set custom annotations for the stateful deployment of `opensearch`. This is useful for adding metadata or configuration hints to your resources.                                                                                                                                                                      |
| env.opensearch_remote_url               |                                   |          | Users can also decide to use the remote hosted service and link to Plane deployment. Ignoring all the above keys, set `services.opensearch.local_setup` to `false` and set this key with remote connection url.                                                                                                                          |
| env.opensearch_remote_username           |                                   |          | Username for remote OpenSearch service. Required when `services.opensearch.local_setup=false` and `env.opensearch_remote_url` is set. Note: This is not a secret and should be configured in values.yaml, not in external secrets.                                                                                                                                                                                                      |
| env.opensearch_remote_password           |                                   |          | Password for remote OpenSearch service. Required when `services.opensearch.local_setup=false` and `env.opensearch_remote_url` is set. This can be configured in values.yaml or provided via external secrets (`opensearch_existingSecret` with `OPENSEARCH_PASSWORD`). **Password Complexity Requirements:** Must be at least 8 characters long and contain at least one uppercase letter, one lowercase letter, one digit, and one special character (e.g., `!@#$%^&*`). |
| env.opensearch_index_prefix              |              plane_               |          | Prefix to be used for OpenSearch indices. This helps organize indices in a multi-tenant or multi-environment setup.                                                                                                                                                                                                                        |
| env.opensearch_embedding_dimension       |               1536                |          | Embedding vector dimension used for OpenSearch semantic/vector indexing.                                                                                                                                                                                                                               |

#### Search indexes

Plane does not create its OpenSearch indexes itself, and workspace search returns HTTP 500 while one is missing. When OpenSearch can be on, the chart runs a `post-install,post-upgrade` hook Job, `<release>-api-search-index`, that:

1. exits without doing anything unless the pod's `OPENSEARCH_ENABLED` is exactly `1`,
2. waits for the database and for migrations (`wait_for_db`, `wait_for_migrations`),
3. waits, bounded to about 10 minutes, for `python manage.py manage_search_index list` to succeed (the bundled cluster may still be starting),
4. runs `python manage.py manage_search_index index create --force --ignore-error`, which creates the missing registered indexes (names include `env.opensearch_index_prefix`), skips the ones that exist, and then creates `docs_semantic` if missing,
5. runs `manage_search_index list` again and fails unless every registered index is listed as `[X]`. `--ignore-error` also hides real errors such as a 403, and this check catches them.

"OpenSearch can be on" means any of `services.opensearch.local_setup`, `env.opensearch_remote_url`, `external_secrets.opensearch_existingSecret`, or a global `extraEnv` entry `OPENSEARCH_ENABLED` whose value is `1`/`true` (any case) or that uses `valueFrom` (the chart cannot read it, so it renders the Job and lets the runtime check decide).

Existing indexes are never changed, so the Job is safe on every upgrade. If an index is still missing or OpenSearch returns an error, the Job fails, and with it the Helm release. The Job uses the Plane service account, so SigV4 (IRSA / Pod Identity) applies to Amazon OpenSearch as it does for the api.

Helm waits for hook Jobs, and this one waits for migrations, so on a fresh install raise `helm install --timeout` (Terraform `helm_release.timeout`) to cover migrations plus index creation.

Mapping updates and rebuilds of existing indexes stay manual, from an api pod: `python manage.py manage_search_index index update --indices <name> --force` or `... index rebuild --indices <name> --force`, then `python manage.py manage_search_index document index --force` to reindex.

| Setting                                         | Default | Required | Description |
| ----------------------------------------------- | :-----: | :------: | ----------- |
| services.api.searchIndexJob.enabled             |  true   |          | Run the search-index hook Job described above. Set `false` to manage indexes yourself |
| services.api.searchIndexJob.activeDeadlineSeconds |  3600   |          | Upper bound for the Job, retries and the wait for migrations included |

### Doc Store (Minio/S3/GCS/Azure Blob) Setup

| Setting                               |      Default       | Required | Description                                                                                                                                                                                                                                                                                                                                           |
| ------------------------------------- | :----------------: | :------: | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| services.minio.local_setup            |        true        |          | Plane uses `minio` as the default file storage drive. This storage can be hosted within kubernetes as part of helm chart deployment or can be used as hosted service remotely (e.g. aws S3 or similar services). Set this to `true` when you choose to setup stateful deployment of `minio`. Mark it as `false` when using a remotely hosted database |
| services.minio.image | docker.io/pgsty/silo:RELEASE.2026-09-16T00-00-00Z | | Using this key, user must provide the docker image name to setup the stateful deployment of `minio`. (must be set when `services.minio.local_setup=true`) |
| services.minio.image_mc | docker.io/pgsty/mc:RELEASE.2026-09-16T00-00-00Z | | Using this key, user must provide the docker image name to setup the job deployment of `minio client`. (must be set when `services.minio.local_setup=true`) |
| services.minio.init_image             |      busybox:1.38.0       |          | Using this key, user must provide the docker image name used by the init container of the `minio client` job, which waits for `minio` to become resolvable. (must be set when `services.minio.local_setup=true`)                                                                                                                                      |
| services.minio.pullPolicy             |    IfNotPresent    |          | Using this key, user can set the pull policy for the `minio` StatefulSet and its bucket-setup Job (`image_mc`). (must be set when `services.minio.local_setup=true`)                                                                                                                                                                                                             |
| services.minio.volumeSize             |        3Gi         |          | While setting up the stateful deployment, while creating the persistant volume, volume allocation size need to be provided. This key helps you set the volume allocation size. Unit of this value must be in Mi (megabyte) or Gi (gigabyte)                                                                                                           |
| services.minio.root_user              |       admin        |          | Storage credentials are requried to access the hosted stateful deployment of `minio`. Use this key to set the username for the stateful deployment.                                                                                                                                                                                                   |
| services.minio.root_password          |                    |          | Root password of the bundled `minio`, also used by the app. Empty keeps the password this release already has; a first `helm install` generates one. An upgrade never changes it, and renders without cluster access (`helm template`, GitOps) use the old `password`, so set it there with `openssl rand -hex 20` (MinIO accepts at most 40 characters). Changing it on a running install is safe: `minio` and the app restart with the new value and every file stays. |
| services.minio.anonymous_object_read  |        true        |          | `true` lets anonymous clients download a file by its path, which links written before Plane's v2 asset endpoints (v0.23) still need. Listing the bucket is never allowed. `false` turns public reads off completely. |
| services.minio.env.minio_endpoint_ssl |       false        |          | (Optional) Env to enforce HTTPS when connecting to minio uploads bucket                                                                                                                                                                                                                                                                               |
| services.minio.idle_timeout           |                    |          | Sets `MINIO_IDLE_TIMEOUT`: how long MinIO keeps a stalled or idle connection open. Empty keeps MinIO's 30s default. Set e.g. `1h` if a large import fails with `ECONNRESET "aborted"`; off by default because any client can then hold a connection that long.                                                                                        |
| env.docstore_bucket                   |      uploads       |   Yes    | Storage bucket name is required as part of configuration. This is where files will be uploaded irrespective of if you are using `Minio` or external `S3` (or compatible) storage service                                                                                                                                                              |
| env.doc_upload_size_limit             |      5242880       |   Yes    | Document Upload Size Limit (default to 5Mb)                                                                                                                                                                                                                                                                                                           |
| services.minio.assign_cluster_ip      |       false        |          | Set it to `true` if you want to assign `ClusterIP` to the service                                                                                                                                                                                                                                                                                     |
| services.minio.nodeSelector           |         {}         |          | This key allows you to set the node selector for the stateful deployment of `minio`. This is useful when you want to run the deployment on specific nodes in your Kubernetes cluster.                                                                                                                                                                 |
| services.minio.tolerations            |         []         |          | This key allows you to set the tolerations for the stateful deployment of `minio`. This is useful when you want to run the deployment on nodes with specific taints in your Kubernetes cluster.                                                                                                                                                       |
| services.minio.affinity               |         {}         |          | This key allows you to set the affinity rules for the stateful deployment of `minio`. This is useful when you want to control how pods are scheduled on nodes in your Kubernetes cluster.                                                                                                                                                             |
| services.minio.labels                 |         {}         |          | This key allows you to set custom labels for the stateful deployment of `minio`. This is useful for organizing and selecting resources in your Kubernetes cluster.                                                                                                                                                                                    |
| services.minio.annotations            |         {}         |          | This key allows you to set custom annotations for the stateful deployment of `minio`. This is useful for adding metadata or configuration hints to your resources.                                                                                                                                                                                    |
| env.aws_access_key                    |                    |          | External `S3` (or compatible) storage service provides `access key` for the application to connect and do the necessary upload/download operations. To be provided when `services.minio.local_setup=false`                                                                                                                                            |
| env.aws_secret_access_key             |                    |          | External `S3` (or compatible) storage service provides `secret access key` for the application to connect and do the necessary upload/download operations. To be provided when `services.minio.local_setup=false`                                                                                                                                     |
| env.aws_region                        |                    |          | External `S3` (or compatible) storage service providers creates any buckets in user selected region. This is also shared with the user as `region` for the application to connect and do the necessary upload/download operations. To be provided when `services.minio.local_setup=false`                                                             |
| env.aws_s3_endpoint_url               |                    |          | External `S3` (or compatible) storage service providers shares a `endpoint_url` for the integration purpose for the application to connect and do the necessary upload/download operations. To be provided when `services.minio.local_setup=false`                                                                                                    |
| env.use_storage_proxy                 |       false        |          | When set to `true`, all S3 (or compatible) file GET requests from the browser are proxied through Plane's API service instead of accessing the S3 endpoint directly. Enable this if your storage endpoint is not accessible publicly or you want to control/download access through the API. Default is `false`. **Recommended `true` when `storage_provider=GCS`** so browser uploads are proxied server-side and the GCS bucket needs no CORS configuration. **Required `true` when `storage_provider=AZURE`**; the render fails otherwise. |
| env.storage_provider                  |         S3         |          | Storage backend selection. `S3` (default) covers MinIO and any S3-compatible service; `MINIO` and `AWS` are accepted as `S3`. Set to `GCS` to use Google Cloud Storage native mode, or `AZURE` for Azure Blob Storage native mode. When `GCS` or `AZURE`, MinIO is disabled and the `env.gcs_*` or `env.azure_storage_*` settings below are used. Plane AI (`services.pi`) reads the same settings and supports `GCS` from the Plane release that adds GCS support to Plane AI, and `AZURE` from the first Plane release with Azure Blob support; earlier Plane AI releases support S3-compatible storage only. Any other value fails the render.                                                                                                                                |
| env.gcs_bucket_name                   |                    |          | GCS bucket name. Used only when `storage_provider=GCS`. Falls back to `env.docstore_bucket` when left empty.                                                                                                                                                                                                                                          |
| env.gcs_project_id                    |                    |          | (Optional) GCP project ID for the GCS client. Used only when `storage_provider=GCS`.                                                                                                                                                                                                                                                                 |
| env.gcs_credentials_json              |                    |          | (Optional) Inline service-account JSON, stored in the doc-store Secret and passed as `GCS_CREDENTIALS_JSON`. Highest-priority credential source. Used only when `storage_provider=GCS`.                                                                                                                                                               |
| env.gcs_credentials_path              |                    |          | (Optional) In-container path to a service-account file (e.g. `/etc/gcs/service-account.json`) that you mount yourself. Used when `gcs_credentials_json` is empty. If both are empty, Application Default Credentials (e.g. GKE Workload Identity) are used. Used only when `storage_provider=GCS`.                                                       |
| env.azure_storage_account_name        |                    |          | Azure storage account name, rendered as `AZURE_STORAGE_ACCOUNT_NAME`. Required when `storage_provider=AZURE`. See [Azure Blob Storage](#azure-blob-storage) below. |
| env.azure_storage_container_name      |                    |          | Blob container name. Used only when `storage_provider=AZURE`. Falls back to `env.docstore_bucket` when left empty. |
| env.azure_storage_blob_endpoint       |                    |          | (Optional) Blob service endpoint for sovereign clouds or Azurite. Defaults to `https://<account>.blob.core.windows.net`. Used only when `storage_provider=AZURE`. |
| env.allow_all_attachment_types       |       false        |          | When set to `true`, allows all file types as attachments. When `false`, only permitted types are allowed. Default is `false`.                                                                                                                                                        |
| env.enable_drf_spectacular            |       false        |          | When set to `true`, enables drf-spectacular OpenAPI schema generation for the API (`ENABLE_DRF_SPECTACULAR`). Default is `false`.                                                                                                                                                       |

#### Azure Blob Storage

`storage_provider: AZURE` stores uploads in an Azure Blob container. It needs the first Plane release with Azure Blob support or later. Earlier images do not read the `AZURE_STORAGE_*` settings.

- **Proxy-only.** Every upload and download goes through the API, so the render fails unless `env.use_storage_proxy: true`. The account needs no CORS rules and no public access.
- **Workload Identity.** Annotate the ServiceAccount with `azure.workload.identity/client-id` and set the pod label `azure.workload.identity/use: 'true'` (see [Cloud workload identity](#1-cloud-workload-identity-no-credentials-anywhere)). Grant that identity *Storage Blob Data Contributor* on the account or container.
- **No S3 settings.** The doc-store Secret carries `STORAGE_PROVIDER`, `USE_MINIO=0` and the `AZURE_STORAGE_*` keys only; no `AWS_*`, `GCS_*` or `MINIO_*` keys, and the bundled MinIO is not deployed.
- **Connection string (dev only).** For Azurite or a non-Azure host, put the connection string in a Secret and set `external_secrets.storage.secretName` and `azureConnectionStringKey`.
- **Plane AI** stores attachments in the same container, under the same identity. It needs the same release or later. The account stays private, so its file URLs and mobile upload forms point at Plane AI itself (`/pi/api/v1/blob/`), signed with `PI_INTERNAL_SECRET`. Set that secret to a value of your own, at least 32 characters (`openssl rand -hex 32`): with an empty, short or public example value Plane AI refuses to sign, and file uploads stay off. Keep the ingress body limit (`proxy-body-size` or `ingress.traefik.maxRequestBodyBytes`) at least as large as `env.doc_upload_size_limit` for `/pi/` too.

See [`examples/azure-blob/values.yaml`](examples/azure-blob/values.yaml).

#### Bundled MinIO: login and public reads

The ingress forwards `/<env.docstore_bucket>` to MinIO's S3 API, because the browser downloads files with signed URLs on the app host. That makes the MinIO login usable from outside the cluster.

- **Password.** Since 3.13.12, while `services.minio.root_password` is empty, an upgrade keeps the password that `<release>-doc-store-secrets` already holds. A release installed with an older chart and no password set holds `password`, the old default, and `NOTES.txt` warns while it does. When there is none to keep, the chart generates one: on a first `helm install`, and on an upgrade that switches from external storage to the bundled MinIO. Setting `services.minio.root_password` replaces the password on that upgrade, so to rotate it, set it (`openssl rand -hex 20`) and upgrade. MinIO keeps every file across a password change, and the chart restarts MinIO and the app with the new value. Anything else that uses the MinIO login (backup jobs, scripts, the console) needs the new value too.
- **Renders without cluster access.** `helm template`, `--dry-run=client` and GitOps renderers can neither read a stored password nor keep a generated one, so they render `password` unless `services.minio.root_password` is set, and fail instead with `env.requireExplicitSecrets: true`. `helm install --create-namespace` checks for the `kube-system` Namespace to tell a live install from an offline render, so its installer needs `get` on Namespaces; without it the install fails, and you must set `services.minio.root_password`.
- **Public reads.** The bucket Job used to run `mc anonymous set download`, which let anyone list and download the whole bucket. It now allows only downloading a file by its path, which old direct links from before Plane's v2 asset endpoints still need, and never listing. Set `services.minio.anonymous_object_read: false` to turn public reads off completely. Set it here rather than with `mc`: the Job re-applies the policy on every upgrade.

### Web Deployment

| Setting                        |                   Default                   | Required | Description                                                                                                                                                                                                     |
| ------------------------------ | :-----------------------------------------: | :------: | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| services.web.replicas          |                      1                      |   Yes    | Kubernetes helps you with scaling up/down the deployments. You can run 1 or more pods for each deployment. This key helps you setting up number of replicas you want to run for this deployment. It must be >=1 |
| services.web.memoryLimit       |                   1000Mi                    |          | Every deployment in kubernetes can be set to use maximum memory they are allowed to use. This key sets the memory limit for this deployment to use.                                                             |
| services.web.cpuLimit          |                    500m                     |          | Every deployment in kubernetes can be set to use maximum cpu they are allowed to use. This key sets the cpu limit for this deployment to use.                                                                   |
| services.web.memoryRequest     |                    128Mi                    |          | Every deployment in kubernetes can be set to use minimum memory they are allowed to use. This key sets the memory request for this deployment to use.                                                           |
| services.web.cpuRequest        |                    100m                     |          | Every deployment in kubernetes can be set to use minimum cpu they are allowed to use. This key sets the cpu request for this deployment to use.                                                                 |
| services.web.image             | makeplane/web-commercial |          | This deployment needs a preconfigured docker image to function. Docker image name is provided by the owner and must not be changed for this deployment                                                          |
| services.web.pullPolicy        |                   Always                    |          | Using this key, user can set the pull policy for the deployment of `web`.                                                                                                                                       |
| services.web.assign_cluster_ip |                    false                    |          | Set it to `true` if you want to assign `ClusterIP` to the service                                                                                                                                               |
| services.web.nodeSelector      |                     {}                      |          | This key allows you to set the node selector for the deployment of `web`. This is useful when you want to run the deployment on specific nodes in your Kubernetes cluster.                                      |
| services.web.tolerations       |                     []                      |          | This key allows you to set the tolerations for the deployment of `web`. This is useful when you want to run the deployment on nodes with specific taints in your Kubernetes cluster.                            |
| services.web.affinity          |                     {}                      |          | This key allows you to set the affinity rules for the deployment of `web`. This is useful when you want to control how pods are scheduled on nodes in your Kubernetes cluster.                                  |
| services.web.labels            |                     {}                      |          | Custom labels to add to the web deployment                                                                                                                                                                      |
| services.web.annotations       |                     {}                      |          | Custom annotations to add to the web deployment                                                                                                                                                                 |

### Space Deployment

| Setting                          |                    Default                    | Required | Description                                                                                                                                                                                                     |
| -------------------------------- | :-------------------------------------------: | :------: | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| services.space.replicas          |                       1                       |   Yes    | Kubernetes helps you with scaling up/down the deployments. You can run 1 or more pods for each deployment. This key helps you setting up number of replicas you want to run for this deployment. It must be >=1 |
| services.space.memoryLimit       |                    1000Mi                     |          | Every deployment in kubernetes can be set to use maximum memory they are allowed to use. This key sets the memory limit for this deployment to use.                                                             |
| services.space.cpuLimit          |                     500m                      |          | Every deployment in kubernetes can be set to use maximum cpu they are allowed to use. This key sets the cpu limit for this deployment to use.                                                                   |
| services.space.memoryRequest     |                    256Mi                      |          | Every deployment in kubernetes can be set to use minimum memory they are allowed to use. This key sets the memory request for this deployment to use.                                                           |
| services.space.cpuRequest        |                     100m                      |          | Every deployment in kubernetes can be set to use minimum cpu they are allowed to use. This key sets the cpu request for this deployment to use.                                                                 |
| services.space.image             | makeplane/space-commercial |          | This deployment needs a preconfigured docker image to function. Docker image name is provided by the owner and must not be changed for this deployment                                                          |
| services.space.pullPolicy        |                    Always                     |          | Using this key, user can set the pull policy for the deployment of `space`.                                                                                                                                     |
| services.space.assign_cluster_ip |                     false                     |          | Set it to `true` if you want to assign `ClusterIP` to the service                                                                                                                                               |
| services.space.nodeSelector      |                      {}                       |          | This key allows you to set the node selector for the deployment of `space`. This is useful when you want to run the deployment on specific nodes in your Kubernetes cluster.                                    |
| services.space.tolerations       |                      []                       |          | This key allows you to set the tolerations for the deployment of `space`. This is useful when you want to run the deployment on nodes with specific taints in your Kubernetes cluster.                          |
| services.space.affinity          |                      {}                       |          | This key allows you to set the affinity rules for the deployment of `space`. This is useful when you want to control how pods are scheduled on nodes in your Kubernetes cluster.                                |
| services.space.labels            |                      {}                       |          | Custom labels to add to the space deployment                                                                                                                                                                    |
| services.space.annotations       |                      {}                       |          | Custom annotations to add to the space deployment                                                                                                                                                               |

### Admin Deployment

| Setting                          |                    Default                    | Required | Description                                                                                                                                                                                                     |
| -------------------------------- | :-------------------------------------------: | :------: | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| services.admin.replicas          |                       1                       |   Yes    | Kubernetes helps you with scaling up/down the deployments. You can run 1 or more pods for each deployment. This key helps you setting up number of replicas you want to run for this deployment. It must be >=1 |
| services.admin.memoryLimit       |                    1000Mi                     |          | Every deployment in kubernetes can be set to use maximum memory they are allowed to use. This key sets the memory limit for this deployment to use.                                                             |
| services.admin.cpuLimit          |                     500m                      |          | Every deployment in kubernetes can be set to use maximum cpu they are allowed to use. This key sets the cpu limit for this deployment to use.                                                                   |
| services.admin.memoryRequest     |                    128Mi                      |          | Every deployment in kubernetes can be set to use minimum memory they are allowed to use. This key sets the memory request for this deployment to use.                                                           |
| services.admin.cpuRequest        |                     100m                      |          | Every deployment in kubernetes can be set to use minimum cpu they are allowed to use. This key sets the cpu request for this deployment to use.                                                                 |
| services.admin.image             | makeplane/admin-commercial |          | This deployment needs a preconfigured docker image to function. Docker image name is provided by the owner and must not be changed for this deployment                                                          |
| services.admin.pullPolicy        |                    Always                     |          | Using this key, user can set the pull policy for the deployment of `admin`.                                                                                                                                     |
| services.admin.assign_cluster_ip |                     false                     |          | Set it to `true` if you want to assign `ClusterIP` to the service                                                                                                                                               |
| services.admin.nodeSelector      |                      {}                       |          | This key allows you to set the node selector for the deployment of `admin`. This is useful when you want to run the deployment on specific nodes in your Kubernetes cluster.                                    |
| services.admin.tolerations       |                      []                       |          | This key allows you to set the tolerations for the deployment of `admin`. This is useful when you want to run the deployment on nodes with specific taints in your Kubernetes cluster.                          |
| services.admin.affinity          |                      {}                       |          | This key allows you to set the affinity rules for the deployment of `admin`. This is useful when you want to control how pods are scheduled on nodes in your Kubernetes cluster.                                |
| services.admin.labels            |                      {}                       |          | Custom labels to add to the admin deployment                                                                                                                                                                    |
| services.admin.annotations       |                      {}                       |          | Custom annotations to add to the admin deployment                                                                                                                                                               |

### Live Service Deployment

| Setting                            |                   Default                    | Required | Description                                                                                                                                                                                                     |
| ---------------------------------- | :------------------------------------------: | :------: | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| services.live.replicas             |                      1                       |   Yes    | Kubernetes helps you with scaling up/down the deployments. You can run 1 or more pods for each deployment. This key helps you setting up number of replicas you want to run for this deployment. It must be >=1 |
| services.live.memoryLimit          |                    2000Mi                    |          | Every deployment in kubernetes can be set to use maximum memory they are allowed to use. This key sets the memory limit for this deployment to use.                                                             |
| services.live.cpuLimit             |                     500m                     |          | Every deployment in kubernetes can be set to use maximum cpu they are allowed to use. This key sets the cpu limit for this deployment to use.                                                                   |
| services.live.memoryRequest        |                    512Mi                     |          | Every deployment in kubernetes can be set to use minimum memory they are allowed to use. This key sets the memory request for this deployment to use.                                                           |
| services.live.cpuRequest           |                     100m                     |          | Every deployment in kubernetes can be set to use minimum cpu they are allowed to use. This key sets the cpu request for this deployment to use.                                                                 |
| services.live.image                | makeplane/live-commercial |          | This deployment needs a preconfigured docker image to function. Docker image name is provided by the owner and must not be changed for this deployment                                                          |
| services.live.init_image           |                   busybox:1.38.0                    |          | Using this key, user can provide the docker image used by the `live` init container, which assembles the custom S3 CA bundle. Only rendered when a custom CA is configured (`customCA.*`, or the legacy `airgapped.s3*` keys). An override must be BusyBox-compatible: the init script needs `/bin/sh`, `ls`, `cat`, and `touch`. If any is missing the init container fails and `live` never starts |
| services.live.pullPolicy           |                    Always                    |          | Using this key, user can set the pull policy for the deployment of `live`.                                                                                                                                      |
| env.live_sentry_dsn                |                                              |          | (optional) Live service deployment comes with some of the preconfigured integration. Sentry is one among those. Here user can set the Sentry provided DSN for this integration.                                 |
| env.live_sentry_environment        |                                              |          | (optional) Live service deployment comes with some of the preconfigured integration. Sentry is one among those. Here user can set the Sentry environment name (as configured in Sentry) for this integration.   |
| env.live_sentry_traces_sample_rate |                                              |          | (optional) Live service deployment comes with some of the preconfigured integration. Sentry is one among those. Here user can set the Sentry trace sample rate (as configured in Sentry) for this integration.  |
| env.live_server_secret_key         |      htbqvBJAgpm9bzvf3r4urJer0ENReatceh      |          | Live Server Secret Key                                                                                                                                                                                          |
| env.export_queue_name              |                 plane-exports                |          | RabbitMQ queue name for background PDF/DOCX export jobs consumed by the `live-exporter` service.                                                                                                                |
| env.external_iframely_url          |                      ""                      |          | External Iframely service URL. If provided, the local Iframely deployment will be skipped and the live service will use this external URL                                                                       |
| services.live.assign_cluster_ip    |                    false                     |          | Set it to `true` if you want to assign `ClusterIP` to the service                                                                                                                                               |
| services.live.nodeSelector         |                      {}                      |          | This key allows you to set the node selector for the deployment of `live`. This is useful when you want to run the deployment on specific nodes in your Kubernetes cluster.                                     |
| services.live.tolerations          |                      []                      |          | This key allows you to set the tolerations for the deployment of `live`. This is useful when you want to run the deployment on nodes with specific taints in your Kubernetes cluster.                           |
| services.live.affinity             |                      {}                      |          | This key allows you to set the affinity rules for the deployment of `live`. This is useful when you want to control how pods are scheduled on nodes in your Kubernetes cluster.                                 |
| services.live.labels               |                      {}                      |          | Custom labels to add to the live deployment                                                                                                                                                                     |
| services.live.annotations          |                      {}                      |          | Custom annotations to add to the live deployment                                                                                                                                                                |

### Live Exporter Deployment

| Setting                                   |          Default           | Required | Description                                                                                                                                                                            |
| ----------------------------------------- | :------------------------: | :------: | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| services.live_exporter.enabled            |            true            |          | Enable or disable the background PDF/DOCX export worker. Reuses the `live` image but boots in `exporter` mode (pure queue consumer, no HTTP port).                                    |
| services.live_exporter.replicas           |             1              |   Yes    | Number of exporter pods. PDF render footprint is 500MB–2GB per job; scale horizontally rather than increasing concurrency per pod.                                                     |
| services.live_exporter.memoryLimit        |           2000Mi           |          | Memory limit for the exporter pod. Set higher if rendering large documents.                                                                                                            |
| services.live_exporter.cpuLimit           |           1000m            |          | CPU limit for the exporter pod.                                                                                                                                                        |
| services.live_exporter.memoryRequest      |           256Mi            |          | Memory request for the exporter pod.                                                                                                                                                   |
| services.live_exporter.cpuRequest         |           100m             |          | CPU request for the exporter pod.                                                                                                                                                      |
| services.live_exporter.image              | makeplane/live-commercial  |          | Docker image for the exporter. Must match the `live` service image.                                                                                                                    |
| services.live_exporter.nodeSelector       |             {}             |          | Node selector for the exporter pod.                                                                                                                                                    |
| services.live_exporter.tolerations        |             []             |          | Tolerations for the exporter pod.                                                                                                                                                      |
| services.live_exporter.affinity           |             {}             |          | Affinity rules for the exporter pod.                                                                                                                                                   |
| services.live_exporter.pullPolicy | Always | | Image pull policy for the live exporter deployment |
| services.live_exporter.labels | {} | | Custom labels to add to the live exporter deployment |
| services.live_exporter.annotations | {} | | Custom annotations to add to the live exporter deployment |

### API Deployment

| Setting                        |                     Default                     | Required | Description                                                                                                                                                                                                     |
| ------------------------------ | :---------------------------------------------: | :------: | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| services.api.replicas          |                        1                        |   Yes    | Kubernetes helps you with scaling up/down the deployments. You can run 1 or more pods for each deployment. This key helps you setting up number of replicas you want to run for this deployment. It must be >=1 |
| services.api.memoryLimit       |                      2Gi                        |          | Every deployment in kubernetes can be set to use maximum memory they are allowed to use. This key sets the memory limit for this deployment to use.                                                             |
| services.api.cpuLimit          |                     1000m                       |          | Every deployment in kubernetes can be set to use maximum cpu they are allowed to use. This key sets the cpu limit for this deployment to use.                                                                   |
| services.api.memoryRequest     |                     512Mi                       |          | Every deployment in kubernetes can be set to use minimum memory they are allowed to use. This key sets the memory request for this deployment to use.                                                           |
| services.api.cpuRequest        |                     200m                        |          | Every deployment in kubernetes can be set to use minimum cpu they are allowed to use. This key sets the cpu request for this deployment to use.                                                                 |
| services.api.image             | makeplane/backend-commercial |          | This deployment needs a preconfigured docker image to function. Docker image name is provided by the owner and must not be changed for this deployment                                                          |
| services.api.pullPolicy        |                     Always                      |          | Using this key, user can set the pull policy for the deployment of `api`.                                                                                                                                       |
| env.sentry_dsn                 |                                                 |          | (optional) API service deployment comes with some of the preconfigured integration. Sentry is one among those. Here user can set the Sentry provided DSN for this integration.                                  |
| env.sentry_environment         |                                                 |          | (optional) API service deployment comes with some of the preconfigured integration. Sentry is one among those. Here user can set the Sentry environment name (as configured in Sentry) for this integration.    |
| env.api_key_rate_limit         |                    60/minute                    |          | (optional) User can set the maximum number of requests the API can handle in a given time frame.                                                                                                                |
| env.web_url                    |                                                 |          | (optional) Custom Web URL for the application. If not set, it will be auto-generated based on the license domain and SSL settings                                 |
| env.webhook_allowed_ips        |                                                 |          | (optional) Comma-separated list of IPs/CIDRs that webhooks are allowed to target. Leave empty to allow all.                                                                                                      |
| env.webhook_allowed_hosts      |                                                 |          | (optional) Comma-separated hostnames that webhooks may target, bypassing the SSRF and disallowed-domain checks (e.g. `plane.example.com,hooks.example.com`). Use bare hostnames, not URLs. If not set, it defaults to the license domain. |
| env.gunicorn_workers           |                        1                        |          | Number of Gunicorn worker processes for the API server. Increase for higher concurrency (e.g. `2 * CPU cores + 1`).                                                                                             |
| env.gunicorn_max_requests      |                      1000                       |          | Maximum requests a gunicorn worker handles before restart. Set to `0` to disable rotation.                                                                                                                       |
| env.gunicorn_max_requests_jitter |                     150                        |          | Random jitter added to `GUNICORN_MAX_REQUESTS` to stagger worker restarts across replicas. Set to `0` when rotation is disabled.                                                                                |
| env.celery_task_publish_retry  |                      true                       |          | When `true`, Celery retries task publishing on transient AMQP failures instead of silently dropping tasks. Prevents stuck export/import records caused by brief broker reconnect windows.                        |
| env.celery_broker_pool_limit   |                       10                        |          | Bounds the Celery broker connection pool. Prevents stale connections from accumulating without bound; tune relative to worker concurrency.                                                                        |
| services.api.assign_cluster_ip |                      false                      |          | Set it to `true` if you want to assign `ClusterIP` to the service                                                                                                                                               |
| services.api.nodeSelector      |                       {}                        |          | This key allows you to set the node selector for the deployment of `api`. This is useful when you want to run the deployment on specific nodes in your Kubernetes cluster.                                      |
| services.api.tolerations       |                       []                        |          | This key allows you to set the tolerations for the deployment of `api`. This is useful when you want to run the deployment on nodes with specific taints in your Kubernetes cluster.                            |
| services.api.affinity          |                       {}                        |          | This key allows you to set the affinity rules for the deployment of `api`. This is useful when you want to control how pods are scheduled on nodes in your Kubernetes cluster.                                  |
| services.api.labels            |                       {}                        |          | Custom labels to add to the API deployment                                                                                                                                                                      |
| services.api.annotations       |                       {}                        |          | Custom annotations to add to the API deployment                                                                                                                                                                 |

### External API Deployment

| Setting                                 | Default | Required | Description                                                                                                                                                                                                     |
| --------------------------------------- | :-----: | :------: | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| services.external_api.enabled           |  false  |          | Set it to `true` to deploy a dedicated API workload (same backend image and entrypoint as `api`) for serving external/public API traffic.                                                                       |
| services.external_api.replicas          |    1    |   Yes    | Kubernetes helps you with scaling up/down the deployments. You can run 1 or more pods for each deployment. This key helps you setting up number of replicas you want to run for this deployment. It must be >=1 |
| services.external_api.memoryLimit       |   2Gi   |          | Every deployment in kubernetes can be set to use maximum memory they are allowed to use. This key sets the memory limit for this deployment to use.                                                             |
| services.external_api.cpuLimit          | 1000m   |          | Every deployment in kubernetes can be set to use maximum cpu they are allowed to use. This key sets the cpu limit for this deployment to use.                                                                   |
| services.external_api.memoryRequest     | 512Mi   |          | Every deployment in kubernetes can be set to use minimum memory they are allowed to use. This key sets the memory request for this deployment to use.                                                           |
| services.external_api.cpuRequest        | 200m    |          | Every deployment in kubernetes can be set to use minimum cpu they are allowed to use. This key sets the cpu request for this deployment to use.                                                                 |
| services.external_api.assign_cluster_ip |  false  |          | Set it to `true` if you want to assign `ClusterIP` to the service                                                                                                                                               |
| services.external_api.nodeSelector      |   {}    |          | This key allows you to set the node selector for the deployment of `external_api`. This is useful when you want to run the deployment on specific nodes in your Kubernetes cluster.                            |
| services.external_api.tolerations       |   []    |          | This key allows you to set the tolerations for the deployment of `external_api`. This is useful when you want to run the deployment on nodes with specific taints in your Kubernetes cluster.                  |
| services.external_api.affinity          |   {}    |          | This key allows you to set the affinity rules for the deployment of `external_api`. This is useful when you want to control how pods are scheduled on nodes in your Kubernetes cluster.                        |
| services.external_api.labels            |   {}    |          | Custom labels to add to the external API deployment                                                                                                                                                             |
| services.external_api.annotations       |   {}    |          | Custom annotations to add to the external API deployment                                                                                                                                                        |

### Silo Deployment

| Setting                                       |                   Default                    |                            Required                             | Description                                                                                                                                                                                                     |
| --------------------------------------------- | :------------------------------------------: | :-------------------------------------------------------------: | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| services.silo.replicas                        |                      1                       |                               Yes                               | Kubernetes helps you with scaling up/down the deployments. You can run 1 or more pods for each deployment. This key helps you setting up number of replicas you want to run for this deployment. It must be >=1 |
| services.silo.memoryLimit                     |                     2Gi                      |                                                                 | Every deployment in kubernetes can be set to use maximum memory they are allowed to use. This key sets the memory limit for this deployment to use.                                                             |
| services.silo.cpuLimit                        |                    2000m                     |                                                                 | Every deployment in kubernetes can be set to use maximum cpu they are allowed to use. This key sets the cpu limit for this deployment to use.                                                                   |
| services.silo.memoryRequest                   |                    256Mi                     |                                                                 | Every deployment in kubernetes can be set to use minimum memory they are allowed to use. This key sets the memory request for this deployment to use.                                                           |
| services.silo.cpuRequest                      |                    100m                      |                                                                 | Every deployment in kubernetes can be set to use minimum cpu they are allowed to use. This key sets the cpu request for this deployment to use.                                                                  |
| services.silo.image                           | makeplane/silo-commercial |                                                                 | This deployment needs a preconfigured docker image to function. Docker image name is provided by the owner and must not be changed for this deployment                                                          |
| services.silo.init_image                      |                   busybox:1.38.0                    |                                                                 | Using this key, user can provide the docker image used by the `silo` init containers, which wait for the bundled RabbitMQ to accept connections (when `services.rabbitmq.local_setup=true`, unless `external_secrets.silo_env_existingSecret` or `external_secrets.rabbitmq.hostKey` is set) and (when a custom S3 CA is configured) assemble the CA bundle. An override must be BusyBox-compatible: the init scripts need `/bin/sh`, `nc` (with `-z`), `sleep`, `ls`, `cat`, and `touch`. If any is missing the affected init container fails and `silo` never starts |
| services.silo.pullPolicy                      |                    Always                    |                                                                 | Using this key, user can set the pull policy for the deployment of `silo`.                                                                                                                                      |
| services.silo.assign_cluster_ip               |                    false                     |                                                                 | Set it to `true` if you want to assign `ClusterIP` to the service                                                                                                                                               |
| services.silo.nodeSelector                    |                      {}                      |                                                                 | This key allows you to set the node selector for the deployment of `silo`. This is useful when you want to run the deployment on specific nodes in your Kubernetes cluster.                                     |
| services.silo.tolerations                     |                      []                      |                                                                 | This key allows you to set the tolerations for the deployment of `silo`. This is useful when you want to run the deployment on nodes with specific taints in your Kubernetes cluster.                           |
| services.silo.affinity                        |                      {}                      |                                                                 | This key allows you to set the affinity rules for the deployment of `silo`. This is useful when you want to control how pods are scheduled on nodes in your Kubernetes cluster.                                 |
| services.silo.labels                          |                      {}                      |                                                                 | Custom labels to add to the silo deployment                                                                                                                                                                     |
| services.silo.annotations                     |                      {}                      |                                                                 | Custom annotations to add to the silo deployment                                                                                                                                                                |
| services.silo.connectors.slack.enabled        |                    false                     |                                                                 | Slack Integration                                                                                                                                                                                               |
| services.silo.connectors.slack.client_id      |                      ""                      | required if `services.silo.connectors.slack.enabled` is `true`  | Slack Client ID                                                                                                                                                                                                 |
| services.silo.connectors.slack.client_secret  |                      ""                      | required if `services.silo.connectors.slack.enabled` is `true`  | Slack Client Secret                                                                                                                                                                                             |
| services.silo.connectors.slack.base_url       |                      ""                      |                                                                 | Base URL for the Slack API (`SLACK_BASE_URL`, e.g. `https://slack.com`), stored in the silo Secret; used when the Slack connector is enabled                                                                    |
| services.silo.connectors.slack.signing_secret |                      ""                      |                                                                 | Slack Signing Secret (`SLACK_SIGNING_SECRET`) used to verify webhook request authenticity; stored in the silo Secret                                                                                            |
| services.silo.connectors.github.enabled       |                    false                     |                                                                 | Github App Integration                                                                                                                                                                                          |
| services.silo.connectors.github.client_id     |                      ""                      | required if `services.silo.connectors.github.enabled` is `true` | Github Client ID                                                                                                                                                                                                |
| services.silo.connectors.github.client_secret |                      ""                      | required if `services.silo.connectors.github.enabled` is `true` | Github Client Secret                                                                                                                                                                                            |
| services.silo.connectors.github.app_name      |                      ""                      | required if `services.silo.connectors.github.enabled` is `true` | Github App Name                                                                                                                                                                                                 |
| services.silo.connectors.github.app_id        |                      ""                      | required if `services.silo.connectors.github.enabled` is `true` | Github App ID                                                                                                                                                                                                   |
| services.silo.connectors.github.private_key   |                      ""                      | required if `services.silo.connectors.github.enabled` is `true` | Github Private Key                                                                                                                                                                                              |
| services.silo.connectors.github.webhook_secret |                     ""                      |                                                                 | GitHub Webhook Secret (`GITHUB_WEBHOOK_SECRET`) used to verify webhook payload signatures; stored in the silo Secret                                                                                            |
| services.silo.connectors.gitlab.enabled       |                    false                     |                                                                 | Gitlab App Integration                                                                                                                                                                                          |
| services.silo.connectors.gitlab.client_id     |                      ""                      | required if `services.silo.connectors.gitlab.enabled` is `true` | Gitlab Client ID                                                                                                                                                                                                |
| services.silo.connectors.gitlab.client_secret |                      ""                      | required if `services.silo.connectors.gitlab.enabled` is `true` | Gitlab Client Secret                                                                                                                                                                                            |
| services.silo.connectors.sentry.enabled       |                    false                     |                                                                 | Sentry App Integration                                                                                                                                                                                          |
| services.silo.connectors.sentry.base_url      |                      ""                      | required if `services.silo.connectors.sentry.enabled` is `true` | Sentry Base URL                                                                                                                                                                                                 |
| services.silo.connectors.sentry.client_id     |                      ""                      | required if `services.silo.connectors.sentry.enabled` is `true` | Sentry Client ID                                                                                                                                                                                                |
| services.silo.connectors.sentry.client_secret |                      ""                      | required if `services.silo.connectors.sentry.enabled` is `true` | Sentry Client Secret                                                                                                                                                                                            |
| services.silo.connectors.sentry.integration_slug |                   ""                      | required if `services.silo.connectors.sentry.enabled` is `true` | Sentry Integration Slug                                                                                                                                                                                         |
| services.silo.connectors.bitbucket.enabled    |                    false                     |                                                                 | Bitbucket Integration                                                                                                                                                                                           |
| services.silo.connectors.bitbucket.client_id  |                      ""                      | required if `services.silo.connectors.bitbucket.enabled` is `true` | Bitbucket OAuth Client ID                                                                                                                                                                                    |
| services.silo.connectors.bitbucket.client_secret |                    ""                      | required if `services.silo.connectors.bitbucket.enabled` is `true` | Bitbucket OAuth Client Secret                                                                                                                                                                                |
| services.silo.connectors.bitbucket.webhook_secret |                   ""                      |                                                                 | Bitbucket Webhook Secret (`BITBUCKET_WEBHOOK_SECRET`) for verifying incoming webhook payloads                                                                                                                   |
| services.silo.connectors.hubspot.enabled      |                    false                     |                                                                 | HubSpot Integration                                                                                                                                                                                             |
| services.silo.connectors.hubspot.client_id    |                      ""                      | required if `services.silo.connectors.hubspot.enabled` is `true` | HubSpot OAuth Client ID                                                                                                                                                                                       |
| services.silo.connectors.hubspot.client_secret |                     ""                      | required if `services.silo.connectors.hubspot.enabled` is `true` | HubSpot OAuth Client Secret                                                                                                                                                                                   |
| env.silo_envs.mq_prefetch_count               |                      10                      |                                                                 | Prefetch count for RabbitMQ                                                                                                                                                                                     |
| env.silo_envs.batch_size                      |                      60                      |                                                                 | Batch size for Silo                                                                                                                                                                                             |
| env.silo_envs.request_interval                |                     400                      |                                                                 | Request interval for Silo                                                                                                                                                                                       |
| env.silo_envs.importers_queue_name            |                    celery                    |                                                                 | Celery queue name used for importer jobs (`IMPORTERS_QUEUE_NAME`)                                                                                                                                               |
| env.silo_envs.sentry_dsn                      |                                              |                                                                 | Sentry DSN                                                                                                                                                                                                      |
| env.silo_envs.sentry_environment              |                                              |                                                                 | Sentry Environment                                                                                                                                                                                              |
| env.silo_envs.sentry_traces_sample_rate       |                                              |                                                                 | Sentry Traces Sample Rate                                                                                                                                                                                       |
| env.silo_envs.hmac_secret_key                 |         &lt;random-32-bit-string&gt;         |                                                                 | HMAC Secret Key                                                                                                                                                                                                 |
| env.silo_envs.aes_secret_key                  |      "dsOdt7YrvxsTIFJ37pOaEVvLxN8KGBCr"      |                                                                 | AES Secret Key                                                                                                                                                                                                  |
| env.silo_envs.aes_salt | '' | | Salt paired with `aes_secret_key`, shared by api, silo and Plane AI. Empty keeps the built-in default. Never change it once data is encrypted. |
| env.silo_envs.jira_server_issues_page_size    |                      50                      |                                                                 | Page size used when fetching issues from Jira Server during imports                                                                                                                                             |
| env.silo_envs.jira_server_issues_parallel_pages |                     1                      |                                                                 | Number of Jira Server issue pages fetched in parallel during imports                                                                                                                                            |
| env.silo_envs.cursor_webhook_secret           |      "TTqazTcoBajYKzIAeIKFZeTX9czAoUsG"      |                                                                 | Webhook secret for the Cursor agent integration (`CURSOR_WEBHOOK_SECRET`), stored in the silo Secret                                                                                                            |
| env.silo_envs.cors_allowed_origins | '' | | Extra origins allowed to call silo (CORS). |

### Argus Deployment (Sensitive Data & PII Scanner)

Argus is disabled by default. Enabling it renders a `Service` + `Deployment` (`templates/workloads/argus.deployment.yaml`), a schema-migration `Job` (`templates/workloads/argus-migrator.job.yaml`), a `ConfigMap` + `Secret` pair (`templates/config-secrets/argus-env.yaml`), and an `/argus/` route on whichever ingress is active (nginx, Traefik or OpenShift).

```yaml
services:
  argus:
    enabled: true
env:
  argus_envs:
    # openssl rand -hex 32
    fingerprint_secret: '<unique-per-deployment>'
```

**`env.argus_envs.fingerprint_secret` has no default and the chart refuses to render without one** (unless `external_secrets.argus_env_existingSecret` supplies `ARGUS_FINGERPRINT_SECRET`). That is deliberate: a value shipped in this chart would be identical on every install, and anyone with read access to `argus.finding` could then brute-force the PII behind the HMAC fingerprints. Generate one per deployment with `openssl rand -hex 32`, and keep it stable — rotating it invalidates every stored fingerprint, which breaks finding dedup, staling, `group_by=fingerprint` and existing triage decisions.

| Setting                                         |          Default           |                Required                | Description                                                                                                                                                                                                                   |
| ----------------------------------------------- | :------------------------: | :------------------------------------: | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| services.argus.enabled                          |           false            |                                        | Install the Argus sensitive-data & PII scanner. Pinned to a single replica with `strategy: Recreate` (see the operational notes below); there is intentionally no `replicas` key.                                             |
| services.argus.image                            | makeplane/argus-commercial |                                        | This deployment needs a preconfigured docker image to function. With `fips.enabled`, the default resolves to `makeplane/argus-commercial-fips`; a value set here is used as-is, with no suffix.                                                                       |
| services.argus.pullPolicy                       |           Always           |                                        | Using this key, user can set the pull policy for the deployment of `argus`.                                                                                                                                                   |
| services.argus.memoryLimit                      |           1000Mi           |                                        | Every deployment in kubernetes can be set to use maximum memory they are allowed to use. This key sets the memory limit for this deployment to use.                                                                           |
| services.argus.cpuLimit                         |            500m            |                                        | Every deployment in kubernetes can be set to use maximum cpu they are allowed to use. This key sets the cpu limit for this deployment to use.                                                                                 |
| services.argus.memoryRequest                    |           250Mi            |                                        | Every deployment in kubernetes can be set to use minimum memory they are allowed to use. This key sets the memory request for this deployment to use.                                                                         |
| services.argus.cpuRequest                       |            50m             |                                        | Every deployment in kubernetes can be set to use minimum cpu they are allowed to use. This key sets the cpu request for this deployment to use.                                                                               |
| services.argus.assign_cluster_ip                |           false            |                                        | Set it to `true` if you want to assign `ClusterIP` to the service                                                                                                                                                             |
| services.argus.termination_grace_period_seconds |             60             |                                        | Argus drains in-flight scan workers before its 10s HTTP drain, so the 30s Kubernetes default can cut a shutdown short mid-scan.                                                                                               |
| services.argus.nodeSelector                     |             {}             |                                        | This key allows you to set the node selector for the deployment of `argus`.                                                                                                                                                   |
| services.argus.tolerations                      |             []             |                                        | This key allows you to set the tolerations for the deployment of `argus`.                                                                                                                                                     |
| services.argus.affinity                         |             {}             |                                        | This key allows you to set the affinity rules for the deployment of `argus`.                                                                                                                                                  |
| services.argus.labels                           |             {}             |                                        | Custom labels to add to the argus deployment                                                                                                                                                                                  |
| services.argus.annotations                      |             {}             |                                        | Custom annotations to add to the argus deployment                                                                                                                                                                             |
| env.argus_envs.fingerprint_secret               |             ""             | Yes (if `services.argus.enabled=true`) | HKDF master key for finding fingerprints (`ARGUS_FINGERPRINT_SECRET`), at least 32 characters and unique per deployment: `openssl rand -hex 32`. Stored in the argus Secret.                                                   |
| env.argus_envs.internal_secret                  | LgMZ9h1vNO4XMOCawFvy1Ux9OmItCQ0i |                                        | Reserved for service-to-service routes (`ARGUS_INTERNAL_SECRET`, unused in v1). Stored in the argus Secret.                                                                                                                   |
| env.argus_envs.database_url                     |             ""             |                                        | Plane database DSN (`ARGUS_DATABASE_URL`). Argus owns its own schema inside the Plane database, so leave empty to derive it from `services.postgres` / `env.pgdb_*`. Stored in the argus Secret.                               |
| env.argus_envs.content_database_url             |             ""             |                                        | Optional read replica for content scans (`ARGUS_CONTENT_DATABASE_URL`). Empty falls back to `services.postgres.read_replica.remote_url` when the replica is enabled, else to the main DSN. Stored in the argus Secret.         |
| env.argus_envs.schema                           |           argus            |                                        | Schema Argus creates and owns inside the Plane database (`ARGUS_SCHEMA`). Plane's own tables are never written.                                                                                                               |
| env.argus_envs.base_path                        |           /argus           |                                        | Route mount prefix (`ARGUS_BASE_PATH`); also the ingress path. Every route including `/healthz` is served under it, so it must equal the web build's `VITE_ARGUS_BASE_PATH` (defaults to `/argus`) or every call 404s.         |
| env.argus_envs.data_dir                         |             ""              |                                        | Directory findings-export CSVs are written to (`ARGUS_DATA_DIR`); the chart mounts an `emptyDir` there so it is writable under any UID. Empty resolves to `/home/nonroot/data`, or `/app/data` when `fips.enabled`; set explicitly to override either way.                     |
| env.argus_envs.cors_allowed_origins             |             ""             |                                        | Browser origins allowed to call Argus cross-origin (`CORS_ALLOWED_ORIGINS`). Empty is correct for the path-routed (same-origin) setup; `*` is rejected at startup because Argus always sends credentials.                      |
| env.argus_envs.trusted_proxies                  |             ""             |                                        | Comma-separated IPs/CIDRs of your ingress (`ARGUS_TRUSTED_PROXIES`), e.g. `10.0.0.0/8,172.16.0.0/12`. Empty trusts no proxy, so audit rows record the ingress IP rather than the end user's.                                   |
| env.argus_envs.metrics_addr                     |       127.0.0.1:9100       |                                        | Private `/metrics` listener (`ARGUS_METRICS_ADDR`), never on the browser-facing port. The loopback default is unreachable from a cluster scraper; use `:9100` to expose it on the pod network, or `""` to disable metrics.    |
| env.argus_envs.worker_pool                      |             ""             |                                        | Scan worker pool size (`ARGUS_WORKER_POOL`). Empty uses Argus' own default of `min(8, NumCPU)`.                                                                                                                               |
| env.argus_envs.default_rate_rps                 |            500             |                                        | Default per-scan rate limit (`ARGUS_DEFAULT_RATE_RPS`).                                                                                                                                                                       |
| env.argus_envs.max_rate_rps                     |           10000            |                                        | Ceiling for the per-scan rate limit (`ARGUS_MAX_RATE_RPS`).                                                                                                                                                                   |

Operational notes:

| Topic | Behaviour |
|-------|-----------|
| Replicas | Pinned to `1` with `strategy: Recreate`, and there is no `replicas` value. Export CSVs are written to and served from the pod's own filesystem, and the startup reapers (`ReapInterruptedExports`, `ReapInterruptedScanRuns`) are unscoped, so a second pod would fail the first pod's running exports and re-queue its running scans. |
| Base path | `env.argus_envs.base_path` (default `/argus`) must equal the web build's `VITE_ARGUS_BASE_PATH` — the web image defaults that to `/argus`. A mismatch 404s every call, including the health probes. |
| Migrations | `argus start` deliberately does not migrate. The `argus-migrate-<timestamp>` Job runs `argus migrate`, which only ever creates and writes `env.argus_envs.schema` (default `argus`) inside the Plane database — Plane's own tables are never written. Like the other migrator Jobs in this chart it carries no Helm hook, so the Deployment is created alongside it and the pod may restart a few times until the schema exists. |
| Exports | Findings-export CSVs live in an `emptyDir` mounted at `env.argus_envs.data_dir` and are lost on restart. Their one-time download tokens expire after 15 minutes, so this is not persisted. |
| Metrics | `/metrics` is served on a private listener, never on the browser-facing router. The default `env.argus_envs.metrics_addr` of `127.0.0.1:9100` is unreachable from a cluster scraper — set it to `:9100` to expose it on the pod network (and restrict it at the network layer), or to `''` to disable metrics. |
| Audit client IPs | `env.argus_envs.trusted_proxies` is empty by default, which trusts no proxy, so audit rows record the ingress IP rather than the end user's. Set it to the CIDRs your ingress connects from to record real client IPs. |
| Pod Security / OpenShift | The image is distroless and runs as a static binary, so it works under `securityContext.enabled=true` and under an OpenShift-assigned UID; the `emptyDir` data mount is what keeps exports writable when the UID differs from the image's own. |

### Plane AI (PI) Deployment

| Setting                                |                       Default                        | Required | Description                                                                                                                                                                                                     |
| -------------------------------------- | :--------------------------------------------------: | :------: | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| services.pi.enabled                    |                        false                         |    No    | Set to `true` to enable the Plane AI service and its API, worker, beat, and migrator workloads.                                                                                                 |
| services.pi.replicas                   |                           1                          |   Yes    | Number of replicas for the Plane AI (PI) API deployment. It must be >=1.                                                                                                                                                    |
| services.pi.memoryLimit                |                         2Gi                          |          | Memory limit for the Plane AI (PI) API deployment.                                                                                                                                                                         |
| services.pi.cpuLimit                   |                        1000m                         |          | CPU limit for the Plane AI (PI) API deployment.                                                                                                                                                                             |
| services.pi.memoryRequest              |                        512Mi                         |          | Memory request for the Plane AI (PI) API deployment.                                                                                                                                                                        |
| services.pi.cpuRequest                 |                        200m                          |          | CPU request for the Plane AI (PI) API deployment.                                                                                                                                                                            |
| services.pi.image                      | makeplane/plane-pi-commercial     |          | Docker image for the Plane AI (PI) service.                                                                                                                                                                                 |
| services.pi.pullPolicy                 |                        Always                        |          | Image pull policy for the Plane AI (PI) workloads: pi-api, pi-beat, pi-worker and the pi migrator Job.                                                                                                                                                                         |
| services.pi.assign_cluster_ip          |                        false                         |          | Set it to `true` if you want to assign `ClusterIP` to the Plane AI (PI) API service.                                                                                                                                        |
| services.pi.nodeSelector               |                          {}                          |          | Node selector for the Plane AI (PI) API deployment.                                                                                                                                                                         |
| services.pi.tolerations                |                          []                          |          | Tolerations for the Plane AI (PI) API deployment.                                                                                                                                                                           |
| services.pi.affinity                   |                          {}                          |          | Affinity rules for the Plane AI (PI) API deployment.                                                                                                                                                                        |
| services.pi.labels                     |                          {}                          |          | Custom labels to add to the Plane AI (PI) API deployment.                                                                                                                                                                   |
| services.pi.annotations                |                          {}                          |          | Custom annotations to add to the Plane AI (PI) API deployment.                                                                                                                                                              |
| env.pg_pi_db_name                      |                        plane_pi                      |          | PostgreSQL database name used by Plane AI (PI) when `postgres.local_setup=true`.                                                                                                                                            |
| env.pg_pi_db_remote_url                |                           ""                         |          | PostgreSQL connection URL for Plane AI (PI) when using a remote database. Required when `postgres.local_setup=false` and Plane AI (PI) is enabled.                                                                                    |
| env.pi_envs.internal_secret            |         tyfvfqvBJAgpm9bzvf3r4urJer0Ehfdubk           |          | Internal secret used by Plane AI (PI) for OAuth and internal APIs.                                                                                                                                                           |
| env.pi_envs.plane_api_host             |                           ""                         |          | Override for the Plane API host URL used by Plane AI (PI). Defaults to the license domain.                                                                                                                                 |
| env.pi_envs.cors_allowed_origins       |                           ""                         |          | CORS allowed origins for Plane AI (PI) API. Defaults to the license domain.                                                                                                                                                 |
| env.pi_envs.log_level                  |                        DEBUG                         |          | Log level for Plane AI (PI) API (e.g. DEBUG, INFO, WARNING, ERROR).                                                                                                                                                        |
| env.pi_envs.ai_usage_agent_max_tokens_budget |                         10000000                         |          | Max token budget for a single Plane AI agent run.                                                                                                                                                                                             |
| env.pi_envs.ai_usage_credits_per_usd   |                         100                          |          | Number of Plane AI usage credits granted per US dollar.                                                                                                                                                                    |
| env.pi_envs.ai_usage_enforcement_enabled | true | | Block AI requests once a member or workspace has spent its monthly budget. `false` keeps metering but stops blocking. |
| env.pi_envs.plane_oauth.state_expiry_seconds | 82800 | | Lifetime of the Plane OAuth `state` used by Plane AI's sign-in flow. |
| env.pi_envs.celery.vector_sync_enabled / vector_sync_interval | false / 3 | | Periodic sync of work items into the vector index for semantic search. Interval in seconds. |
| env.pi_envs.celery.workspace_plan_sync_enabled / workspace_plan_sync_interval | false / 86400 | | Periodic sync of workspace plans; it queues workspace vectorization. Interval in seconds. |
| env.pi_envs.celery.docs_sync_enabled / docs_sync_interval | false / 86400 | | Periodic documentation sync. Interval in seconds. |
| services.pi.ai_providers.openai.enabled |                        false                         |          | Enable OpenAI as a Plane AI provider.                                                                                                                                                                                      |
| services.pi.ai_providers.openai.base_url |                           ""                         |          | OpenAI API base URL (optional override).                                                                                                                                                                                   |
| services.pi.ai_providers.openai.api_key |                           ""                         | required if `services.pi.ai_providers.openai.enabled` is `true` | OpenAI API key.                                                                                                                                                                                                     |
| services.pi.ai_providers.claude.enabled |                        false                         |          | Enable Anthropic Claude as a Plane AI provider.                                                                                                                                                                            |
| services.pi.ai_providers.claude.base_url |                           ""                         |          | Claude API base URL (optional override).                                                                                                                                                                                  |
| services.pi.ai_providers.claude.api_key |                           ""                         | required if `services.pi.ai_providers.claude.enabled` is `true` | Claude API key.                                                                                                                                                                                                     |
| services.pi.ai_providers.groq.enabled  |                        false                         |          | Enable Groq as a Plane AI provider.                                                                                                                                                                                        |
| services.pi.ai_providers.groq.base_url   |                           ""                         |          | Groq API base URL (optional override).                                                                                                                                                                                      |
| services.pi.ai_providers.groq.api_key    |                           ""                         | required if `services.pi.ai_providers.groq.enabled` is `true` | Groq API key.                                                                                                                                                                                                       |
| services.pi.ai_providers.cohere.enabled |                        false                         |          | Enable Cohere as a Plane AI provider.                                                                                                                                                                                      |
| services.pi.ai_providers.cohere.base_url |                           ""                         |          | Cohere API base URL (optional override).                                                                                                                                                                                  |
| services.pi.ai_providers.cohere.api_key |                           ""                         |          | Cohere API key (optional if Cohere is disabled).                                                                                                                                                                           |
| services.pi.ai_providers.bedrock.enabled | false | | Enable Amazon Bedrock as an LLM provider. See [AI providers, including Amazon Bedrock](#ai-providers-including-amazon-bedrock). |
| services.pi.ai_providers.bedrock.api_key | | | Bedrock API key (`AWS_BEARER_TOKEN_BEDROCK`). Leave empty to use the pod's IAM identity. |
| services.pi.ai_providers.bedrock.region | | | Bedrock region. Falls back to `env.aws_region`. |
| services.pi.ai_providers.bedrock.inference_profile_arn / inference_profile_id | | | Inference profile to call, by ARN or by ID. |
| services.pi.ai_providers.custom_llm.enabled |                    false                         |          | Enable a custom LLM backend for Plane AI.                                                                                                                                                                                    |
| services.pi.ai_providers.custom_llm.api_key |                           ""                         | required if `services.pi.ai_providers.custom_llm.enabled` is `true` | Custom LLM API key.                                                                                                                                                                                             |
| services.pi.ai_providers.custom_llm.base_url |                           ""                         |          | Custom LLM base URL.                                                                                                                                                                                                       |
| services.pi.ai_providers.custom_llm.model_key |                  gpt-oss-120b                    |          | Model identifier key for the custom LLM.                                                                                                                                                                                   |
| services.pi.ai_providers.custom_llm.name |                  GPT-OSS-120B                    |          | Display name for the custom LLM.                                                                                                                                                                                           |
| services.pi.ai_providers.custom_llm.max_tokens |                  128000                      |          | Maximum tokens for the custom LLM.                                                                                                                                                                                         |
| services.pi.ai_providers.custom_llm.provider |                           ""                         |          | Custom LLM provider identifier.                                                                                                                                                                                            |
| services.pi.ai_providers.custom_llm.aws_region |                           ""                         |          | AWS region when the custom LLM is hosted on AWS.                                                                                                                                                                           |
| services.pi.ai_providers.embedding_model.enabled |                    false                         |          | Enable OpenSearch embedding model integration (AWS / OpenSearch ML).                                                                                                                                                      |
| services.pi.ai_providers.embedding_model.name |                           ""                         | required if `services.pi.ai_providers.embedding_model.enabled` is `true` | Embedding model name.                                                                                                                                                                                     |
| services.pi.ai_providers.embedding_model.model_id |                           ""                         | required if `services.pi.ai_providers.embedding_model.enabled` is `true` | OpenSearch ML model ID (`OPENSEARCH_ML_MODEL_ID`).                                                                                                                                                        |
| services.pi.ai_providers.embedding_model.embedding_dimension |                          1536                         | required if `services.pi.ai_providers.embedding_model.enabled` is `true` | OpenSearch embedding vector dimension (must match the model).                                                                                                                                              |
| services.pi.ai_providers.embedding_model.aws_access_key |                           ""                         | required if `services.pi.ai_providers.embedding_model.enabled` is `true` | AWS access key ID for the embedding model (`BR_AWS_ACCESS_KEY_ID`).                                                                                                                                         |
| services.pi.ai_providers.embedding_model.aws_secret_access_key |                           ""                         | required if `services.pi.ai_providers.embedding_model.enabled` is `true` | AWS secret access key for the embedding model (also `BR_AWS_SECRET_ACCESS_KEY` in external secrets).                                                                                                        |
| services.pi.ai_providers.embedding_model.aws_region |                  us-east-1                     |          | AWS region for the embedding model (`BR_AWS_REGION`).                                                                                                                                                                      |
| services.pi.ai_providers.embedding_model.aws_session_token |                           ""                         |          | AWS session token when using temporary credentials (`BR_AWS_SESSION_TOKEN`).                                                                                                                                               |

#### Celery broker: RabbitMQ (chart 3.13.13 and later)

Plane AI's api, worker, beat and migrator use RabbitMQ as their Celery broker, the same RabbitMQ as the rest of Plane, whatever the Redis setup (bundled, `env.remote_redis_url` or `external_secrets.redis`). The chart sends Plane AI no Redis settings. RabbitMQ is required when `services.pi.enabled` is `true`: `services.rabbitmq.local_setup` (the default), `services.rabbitmq.external_rabbitmq_url`, or `external_secrets.rabbitmq`, whose `RABBITMQ_*` parts Plane AI gets like the api does. Without one, the chart renders an empty `AMQP_URL` and `helm install` and `helm upgrade` print a warning.

Upgrading from 3.13.12 or earlier: those charts gave Plane AI Redis as its broker, unless `external_secrets.redis` was set together with the bundled RabbitMQ or `services.rabbitmq.external_rabbitmq_url` (then it already used RabbitMQ, and nothing below applies). When it was Redis:

- Tasks still queued in Redis when Plane AI switches over aren't moved to RabbitMQ and don't run. These are background jobs queued in the minutes before the upgrade, such as vectorization, search-index updates and agent runs. Periodic jobs are queued again on their next run. To keep them, drain the queues first, as below.
- With `external_secrets.pi_api_env_existingSecret`, the broker comes from your Secret: leave `CELERY_BROKER_URL` out of it or empty, and set `AMQP_URL` to your RabbitMQ. A Redis URL in `CELERY_BROKER_URL` keeps Plane AI on Redis.

##### Draining Plane AI's Redis queues before the upgrade

Plane AI's worker keeps reading Redis until the upgrade replaces it, so stop new tasks and let it finish the queued ones first. The examples use release `plane-app` in namespace `plane-ns`.

1. Stop the Plane AI api and beat, which queue the tasks, and wait until their pods are gone: a pod that is still shutting down can queue one more. Plane AI is unavailable in the app from here until the upgrade finishes.

   ```bash
   kubectl -n plane-ns scale deployment plane-app-pi-api-wl plane-app-pi-beat-wl --replicas=0
   kubectl -n plane-ns wait --for=delete pod -l 'app.name in (plane-ns-plane-app-pi-api,plane-ns-plane-app-pi-beat)' --timeout=5m
   ```

2. Wait until the worker has emptied the queues. Check the Redis database that Plane AI used: the bundled Redis, or the one in `env.remote_redis_url` or your `CELERY_BROKER_URL`. All three counts must be `0`, which usually takes a few minutes. `unacked` counts the tasks of every Celery app on that database. Plane runs no other there, so a count that stays above `0` means another app of yours shares it; check that app's tasks are not Plane AI's.

   ```bash
   # Bundled Redis. For a remote one, run redis-cli -u '<its URL>' LLEN plane_pi_queue, and so on.
   kubectl -n plane-ns exec plane-app-redis-wl-0 -- redis-cli LLEN plane_pi_queue
   kubectl -n plane-ns exec plane-app-redis-wl-0 -- redis-cli LLEN plane_pi_agent_queue
   kubectl -n plane-ns exec plane-app-redis-wl-0 -- redis-cli HLEN unacked
   ```

3. Wait 15 more minutes. An agent run leaves the queue as soon as it starts, so a run still in progress doesn't show in these counts, and 15 minutes is its time limit (`CELERY_AGENT_TASK_TIME_LIMIT`, 900 seconds by default). If you upgrade sooner, a run the upgrade stops is marked stale within a few minutes and can be started again.

4. Run `helm upgrade` as usual. It starts the api and beat again, now on RabbitMQ.

Already upgraded without draining? The tasks stay in Redis until something reads them. Point the worker back at Redis until the counts above reach `0`, wait 15 more minutes for any agent run in progress (as in step 3), then remove the override. Removing it restarts the worker. Tasks queued in the meantime wait in RabbitMQ and run once it's removed.

```bash
kubectl -n plane-ns set env deployment/plane-app-pi-worker-wl CELERY_BROKER_URL='<the Redis URL Plane AI used before>'
# once all three counts are 0 and 15 more minutes have passed:
kubectl -n plane-ns set env deployment/plane-app-pi-worker-wl CELERY_BROKER_URL-
```

A later `helm upgrade` doesn't remove a variable set this way, so remove it yourself.

### Plane AI (PI) Worker Deployment

| Setting                             | Default | Required | Description                                                                                                                                                                                                     |
| ----------------------------------- | :-----: | :------: | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| services.pi_worker.replicas         |    1    |   Yes    | Kubernetes helps you with scaling up/down the deployments. You can run 1 or more pods for the Plane AI (PI) worker. This key helps you set the number of replicas. It must be >=1.                                        |
| services.pi_worker.memoryLimit      | 1000Mi  |          | Every deployment in kubernetes can be set to use maximum memory they are allowed to use. This key sets the memory limit for the Plane AI (PI) worker deployment to use.                                                    |
| services.pi_worker.cpuLimit        |  500m   |          | Every deployment in kubernetes can be set to use maximum cpu they are allowed to use. This key sets the cpu limit for the Plane AI (PI) worker deployment to use.                                                           |
| services.pi_worker.memoryRequest   | 256Mi   |          | Every deployment in kubernetes can be set to use minimum memory they are allowed to use. This key sets the memory request for the Plane AI (PI) worker deployment to use.                                                    |
| services.pi_worker.cpuRequest      | 100m    |          | Every deployment in kubernetes can be set to use minimum cpu they are allowed to use. This key sets the cpu request for the Plane AI (PI) worker deployment to use.                                                         |
| services.pi_worker.nodeSelector    |   {}    |          | This key allows you to set the node selector for the deployment of `pi_worker`. This is useful when you want to run the deployment on specific nodes in your Kubernetes cluster.                                |
| services.pi_worker.tolerations      |   []    |          | This key allows you to set the tolerations for the deployment of `pi_worker`. This is useful when you want to run the deployment on nodes with specific taints in your Kubernetes cluster.                    |
| services.pi_worker.affinity         |   {}    |          | This key allows you to set the affinity rules for the deployment of `pi_worker`. This is useful when you want to control how pods are scheduled on nodes in your Kubernetes cluster.                          |
| services.pi_worker.labels          |   {}    |          | Custom labels to add to the Plane AI (PI) worker deployment                                                                                                                                                                |
| services.pi_worker.annotations     |   {}    |          | Custom annotations to add to the Plane AI (PI) worker deployment                                                                                                                                                           |


### Plane AI (PI) Beat-Worker Deployment

| Setting                                  | Default | Required | Description                                                                                                                                                                                                     |
| ---------------------------------------- | :-----: | :------: | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| services.pi_beat_worker.replicas         |    1    |   Yes    | Kubernetes helps you with scaling up/down the deployments. You can run 1 or more pods for the Plane AI (PI) beat-worker. This key helps you set the number of replicas. It must be >=1.                                    |
| services.pi_beat_worker.memoryLimit      | 1000Mi  |          | Every deployment in kubernetes can be set to use maximum memory they are allowed to use. This key sets the memory limit for the Plane AI (PI) beat-worker deployment to use.                                              |
| services.pi_beat_worker.cpuLimit         |  500m   |          | Every deployment in kubernetes can be set to use maximum cpu they are allowed to use. This key sets the cpu limit for the Plane AI (PI) beat-worker deployment to use.                                                     |
| services.pi_beat_worker.memoryRequest   | 256Mi   |          | Every deployment in kubernetes can be set to use minimum memory they are allowed to use. This key sets the memory request for the Plane AI (PI) beat-worker deployment to use.                                                |
| services.pi_beat_worker.cpuRequest      | 100m    |          | Every deployment in kubernetes can be set to use minimum cpu they are allowed to use. This key sets the cpu request for the Plane AI (PI) beat-worker deployment to use.                                                   |
| services.pi_beat_worker.nodeSelector     |   {}    |          | This key allows you to set the node selector for the deployment of `pi_beat_worker`. This is useful when you want to run the deployment on specific nodes in your Kubernetes cluster.                           |
| services.pi_beat_worker.tolerations      |   []    |          | This key allows you to set the tolerations for the deployment of `pi_beat_worker`. This is useful when you want to run the deployment on nodes with specific taints in your Kubernetes cluster.                 |
| services.pi_beat_worker.affinity         |   {}    |          | This key allows you to set the affinity rules for the deployment of `pi_beat_worker`. This is useful when you want to control how pods are scheduled on nodes in your Kubernetes cluster.                       |
| services.pi_beat_worker.labels           |   {}    |          | Custom labels to add to the Plane AI (PI) beat-worker deployment                                                                                                                                                           |
| services.pi_beat_worker.annotations      |   {}    |          | Custom annotations to add to the Plane AI (PI) beat-worker deployment                                                                                                                                                      |

### Worker Deployment

| Setting                       | Default | Required | Description                                                                                                                                                                                                     |
| ----------------------------- | :-----: | :------: | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| services.worker.replicas      |    1    |   Yes    | Kubernetes helps you with scaling up/down the deployments. You can run 1 or more pods for each deployment. This key helps you setting up number of replicas you want to run for this deployment. It must be >=1 |
| services.worker.memoryLimit   |   2Gi   |          | Every deployment in kubernetes can be set to use maximum memory they are allowed to use. This key sets the memory limit for this deployment to use.                                                             |
| services.worker.cpuLimit      | 1000m   |          | Every deployment in kubernetes can be set to use maximum cpu they are allowed to use. This key sets the cpu limit for this deployment to use.                                                                   |
| services.worker.memoryRequest | 1Gi     |          | Every deployment in kubernetes can be set to use minimum memory they are allowed to use. This key sets the memory request for this deployment to use.                                                           |
| services.worker.cpuRequest    | 200m    |          | Every deployment in kubernetes can be set to use minimum cpu they are allowed to use. This key sets the cpu request for this deployment to use.                                                                 |
| services.worker.nodeSelector  |   {}    |          | This key allows you to set the node selector for the deployment of `worker`. This is useful when you want to run the deployment on specific nodes in your Kubernetes cluster.                                   |
| services.worker.tolerations   |   []    |          | This key allows you to set the tolerations for the deployment of `worker`. This is useful when you want to run the deployment on nodes with specific taints in your Kubernetes cluster.                         |
| services.worker.affinity      |   {}    |          | This key allows you to set the affinity rules for the deployment of `worker`. This is useful when you want to control how pods are scheduled on nodes in your Kubernetes cluster.                               |
| services.worker.labels        |   {}    |          | Custom labels to add to the worker deployment                                                                                                                                                                   |
| services.worker.annotations   |   {}    |          | Custom annotations to add to the worker deployment                                                                                                                                                              |

### Importer Worker Deployment

| Setting                                 | Default | Required | Description                                                                                                                                                                                                     |
| --------------------------------------- | :-----: | :------: | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| services.worker_importers.enabled       |  false  |          | Set it to `true` to deploy a dedicated celery worker for the `celery.importer` queue, so imports run on their own worker instead of the default one.                                                            |
| services.worker_importers.replicas      |    1    |   Yes    | Kubernetes helps you with scaling up/down the deployments. You can run 1 or more pods for each deployment. This key helps you setting up number of replicas you want to run for this deployment. It must be >=1 |
| services.worker_importers.memoryLimit   |   2Gi   |          | Every deployment in kubernetes can be set to use maximum memory they are allowed to use. This key sets the memory limit for this deployment to use.                                                             |
| services.worker_importers.cpuLimit      | 1000m   |          | Every deployment in kubernetes can be set to use maximum cpu they are allowed to use. This key sets the cpu limit for this deployment to use.                                                                   |
| services.worker_importers.memoryRequest | 512Mi   |          | Every deployment in kubernetes can be set to use minimum memory they are allowed to use. This key sets the memory request for this deployment to use.                                                           |
| services.worker_importers.cpuRequest    | 200m    |          | Every deployment in kubernetes can be set to use minimum cpu they are allowed to use. This key sets the cpu request for this deployment to use.                                                                 |
| services.worker_importers.nodeSelector  |   {}    |          | This key allows you to set the node selector for the deployment of `worker_importers`. This is useful when you want to run the deployment on specific nodes in your Kubernetes cluster.                        |
| services.worker_importers.tolerations   |   []    |          | This key allows you to set the tolerations for the deployment of `worker_importers`. This is useful when you want to run the deployment on nodes with specific taints in your Kubernetes cluster.              |
| services.worker_importers.affinity      |   {}    |          | This key allows you to set the affinity rules for the deployment of `worker_importers`. This is useful when you want to control how pods are scheduled on nodes in your Kubernetes cluster.                    |
| services.worker_importers.labels        |   {}    |          | Custom labels to add to the importer worker deployment                                                                                                                                                          |
| services.worker_importers.annotations   |   {}    |          | Custom annotations to add to the importer worker deployment                                                                                                                                                     |

### Beat-Worker deployment

| Setting                           | Default | Required | Description                                                                                                                                                                                                     |
| --------------------------------- | :-----: | :------: | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| services.beatworker.replicas      |    1    |   Yes    | Kubernetes helps you with scaling up/down the deployments. You can run 1 or more pods for each deployment. This key helps you setting up number of replicas you want to run for this deployment. It must be >=1 |
| services.beatworker.memoryLimit   |   2Gi   |          | Every deployment in kubernetes can be set to use maximum memory they are allowed to use. This key sets the memory limit for this deployment to use.                                                             |
| services.beatworker.cpuLimit      |  500m   |          | Every deployment in kubernetes can be set to use maximum cpu they are allowed to use. This key sets the cpu limit for this deployment to use.                                                                   |
| services.beatworker.memoryRequest | 512Mi   |          | Every deployment in kubernetes can be set to use minimum memory they are allowed to use. This key sets the memory request for this deployment to use.                                                           |
| services.beatworker.cpuRequest    | 100m    |          | Every deployment in kubernetes can be set to use minimum cpu they are allowed to use. This key sets the cpu request for this deployment to use.                                                                 |
| services.beatworker.nodeSelector  |   {}    |          | This key allows you to set the node selector for the deployment of `beatworker`. This is useful when you want to run the deployment on specific nodes in your Kubernetes cluster.                               |
| services.beatworker.tolerations   |   []    |          | This key allows you to set the tolerations for the deployment of `beatworker`. This is useful when you want to run the deployment on nodes with specific taints in your Kubernetes cluster.                     |
| services.beatworker.affinity      |   {}    |          | This key allows you to set the affinity rules for the deployment of `beatworker`. This is useful when you want to control how pods are scheduled on nodes in your Kubernetes cluster.                           |
| services.beatworker.labels        |   {}    |          | Custom labels to add to the beat-worker deployment                                                                                                                                                              |
| services.beatworker.annotations   |   {}    |          | Custom annotations to add to the beat-worker deployment                                                                                                                                                         |

### Email Service Deployment

| Setting                              |                    Default                    | Required | Description                                                                                                                                                                                    |
| ------------------------------------ | :-------------------------------------------: | :------: | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| services.email_service.enabled       |                     false                     |          | Set to `true` to enable the email service deployment                                                                                                                                           |
| services.email_service.replicas      |                       1                       |          | Number of replicas for the email service deployment                                                                                                                                            |
| services.email_service.memoryLimit   |                    1000Mi                     |          | Memory limit for the email service deployment                                                                                                                                                  |
| services.email_service.cpuLimit      |                     500m                      |          | CPU limit for the email service deployment                                                                                                                                                     |
| services.email_service.memoryRequest |                    128Mi                      |          | Memory request for the email service deployment                                                                                                                                                |
| services.email_service.cpuRequest    |                     100m                      |          | CPU request for the email service deployment                                                                                                                                                   |
| services.email_service.image         | makeplane/email-commercial |          | Docker image for the email service deployment                                                                                                                                                  |
| services.email_service.pullPolicy    |                    Always                     |          | Image pull policy for the email service deployment                                                                                                                                             |
| services.email_service.runAsUser | 100 | | UID the email service runs as (its image pins UID 100). Set to `null` on platforms that assign UIDs (OpenShift). |
| services.email_service.nodeSelector  |                      {}                       |          | This key allows you to set the node selector for the deployment of `email_service`. This is useful when you want to run the deployment on specific nodes in your Kubernetes cluster.           |
| services.email_service.tolerations   |                      []                       |          | This key allows you to set the tolerations for the deployment of `email_service`. This is useful when you want to run the deployment on nodes with specific taints in your Kubernetes cluster. |
| services.email_service.affinity      |                      {}                       |          | This key allows you to set the affinity rules for the deployment of `email_service`. This is useful when you want to control how pods are scheduled on nodes in your Kubernetes cluster.       |
| services.email_service.labels        |                      {}                       |          | Custom labels to add to the email service deployment                                                                                                                                           |
| services.email_service.annotations   |                      {}                       |          | Custom annotations to add to the email service deployment (the Deployment, not the Service; see `services.email_service.service.annotations`)                                                  |
| services.email_service.service.type  |                 LoadBalancer                  |          | Type of the `<release>-email-service` Service: `ClusterIP`, `NodePort` or `LoadBalancer`. `ClusterIP` runs the email service without a load balancer                                          |
| services.email_service.service.annotations |                  {}                     |          | Annotations on the email Service, e.g. `service.beta.kubernetes.io/aws-load-balancer-nlb-target-type: ip` and `service.beta.kubernetes.io/aws-load-balancer-scheme: internet-facing` for the AWS Load Balancer Controller |
| services.email_service.service.loadBalancerClass |            ''                     |          | `spec.loadBalancerClass`, e.g. `service.k8s.aws/nlb`. Rendered only for `type: LoadBalancer`; empty leaves it to the cluster default. Immutable on an existing LoadBalancer Service, so changing it fails `helm upgrade`: set it on first install, or to change it later upgrade with `type: ClusterIP`, then back to `LoadBalancer` with the new class (or delete the Service, then upgrade) |
| services.email_service.service.loadBalancerSourceRanges |      []                     |          | CIDRs allowed to reach the load balancer. Rendered only for `type: LoadBalancer`                                                                                                              |
| services.email_service.service.externalTrafficPolicy |         Local                     |          | `Local` keeps the client source IP, which the mail server uses for spam checks. Rendered only for `NodePort` and `LoadBalancer`                                                                 |
| services.email_service.service.nodePorts |                   {}                       |          | Optional fixed node ports by port name (`smtp`, `smtps`, `submission`), e.g. `{smtp: 30025}`. Unset ports are allocated by Kubernetes. Rendered only for `NodePort` and `LoadBalancer`         |
| services.email_service.tls_secret_name |                     ''                      |          | Existing `kubernetes.io/tls` Secret (`tls.crt`/`tls.key`) to mount as the SMTP certificate. When set, the chart renders no email Certificate                                                    |
| services.email_service.generateCert  |                     true                      |          | With `env.email_service_envs.smtp_domain` set (and no `tls_secret_name`), render a cert-manager Certificate for that domain into `<release>-mail-tls-secret` and mount it. Set `false` to skip it; the email app then generates a self-signed certificate at startup |
| services.email_service.certIssuerRef.name |                  ''                        |          | Issuer for the email Certificate. Empty uses the chart's namespaced `<release>-cert-issuer` (created only while `ssl.tls_secret_name` is empty). Set it to use an existing issuer; the chart then stops creating `<release>-cert-issuer` for the email service |
| services.email_service.certIssuerRef.kind |                  ''                        |          | `Issuer` or `ClusterIssuer`; empty means cert-manager's default, `Issuer`                                                                                                                     |
| env.email_service_envs.smtp_domain   |                                               |   Yes    | The SMTP Domain to be used with email service                                                                                                                                                  |
| env.email_service_envs.max_attachment_size | 10485760 (10MB)                         |          | Maximum email attachment size in bytes                                                                                                                                                          |

Note: The SMTP certificate comes from, in order: `services.email_service.tls_secret_name`; else the cert-manager Certificate the chart renders when `env.email_service_envs.smtp_domain` is set and `generateCert` is true (issued by `<release>-cert-issuer`, which the chart creates while `ssl.tls_secret_name` is empty, or by `certIssuerRef`); else a self-signed certificate that the email app generates at startup in an `emptyDir`.

Example: no load balancer, self-signed SMTP certificate

```yaml
services:
  email_service:
    enabled: true
    service:
      type: ClusterIP
    generateCert: false
env:
  email_service_envs:
    smtp_domain: mail.plane.example.com
```

Example: AWS NLB through the AWS Load Balancer Controller, certificate from an existing ClusterIssuer

```yaml
services:
  email_service:
    enabled: true
    service:
      type: LoadBalancer
      loadBalancerClass: service.k8s.aws/nlb
      annotations:
        service.beta.kubernetes.io/aws-load-balancer-nlb-target-type: ip
        service.beta.kubernetes.io/aws-load-balancer-scheme: internet-facing
    certIssuerRef:
      name: letsencrypt-prod
      kind: ClusterIssuer
env:
  email_service_envs:
    smtp_domain: mail.plane.example.com
```

### Automations

Automations that run on a work item event (created, updated, state changed, and so on) need **both** the outbox poller and the automation consumer. Both are off by default. Without them you can create and enable automations in the UI, but they never run.

| Trigger                      | Services it needs                                            |
| ---------------------------- | ------------------------------------------------------------ |
| Work item events             | `outbox_poller` + `automation_consumer` + worker + RabbitMQ  |
| Schedules (time-based rules) | worker + beat-worker only                                    |

How an event reaches an automation: a change to a work item writes a row to the `outbox` table. The outbox poller publishes it to the `plane.event_stream` exchange in RabbitMQ. The automation consumer reads the `plane.event_stream.automations` queue and queues the automation on the worker. The webhook and agent consumers read the same exchange. Both services use the RabbitMQ the rest of the chart uses (`services.rabbitmq.local_setup`, or your external broker), so nothing else needs to be configured.

**Turning them on in an existing install.** Do it in two upgrades:

1. Set `services.outbox_poller.enabled: true` and upgrade.
2. Wait for the backlog to drain. `SELECT count(*) FROM outbox WHERE processed_at IS NULL;` should reach 0.
3. Set `services.automation_consumer.enabled: true` and upgrade again.

The order matters. While the poller is off, unprocessed events pile up in `outbox`. A daily cleanup deletes the ones older than 2 days, so 2 to 3 days of events are waiting at any time, and the poller publishes all of them when it starts. If the automation consumer is already listening, automations run against changes made days earlier. Started first, the poller publishes that backlog before the automation queue exists, so automations never receive it.

On a new install with no work items yet, you can turn both on together.

**Check that it works:** the automation consumer logs `Starting Automation Consumer` on startup, and the `plane.event_stream.automations` queue appears in RabbitMQ. A work item change that matches an enabled automation should then run it, and the run appears in the automation's activity panel.

### Outbox Poller Service Deployment

| Setting                                           | Default | Required | Description                                                                                                                                                                                    |
| ------------------------------------------------- | :-----: | :------: | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| services.outbox_poller.enabled                    |  false  |          | Set to `true` to enable the outbox poller service deployment. Required for event-triggered automations; see [Automations](#automations) for the order to turn it on in                       |
| services.outbox_poller.replicas                   |    1    |          | Number of replicas for the outbox poller service deployment                                                                                                                                    |
| services.outbox_poller.memoryLimit                | 1000Mi  |          | Memory limit for the outbox poller service deployment                                                                                                                                          |
| services.outbox_poller.cpuLimit                   |  500m   |          | CPU limit for the outbox poller service deployment                                                                                                                                             |
| services.outbox_poller.memoryRequest              | 256Mi   |          | Memory request for the outbox poller service deployment                                                                                                                                        |
| services.outbox_poller.cpuRequest                 | 100m    |          | CPU request for the outbox poller service deployment                                                                                                                                           |
| services.outbox_poller.pullPolicy                 | Always  |          | Image pull policy for the outbox poller service deployment                                                                                                                                     |
| services.outbox_poller.assign_cluster_ip          |  false  |          | Set it to `true` if you want to assign `ClusterIP` to the service                                                                                                                              |
| services.outbox_poller.nodeSelector               |   {}    |          | This key allows you to set the node selector for the deployment of `outbox_poller`. This is useful when you want to run the deployment on specific nodes in your Kubernetes cluster.           |
| services.outbox_poller.tolerations                |   []    |          | This key allows you to set the tolerations for the deployment of `outbox_poller`. This is useful when you want to run the deployment on nodes with specific taints in your Kubernetes cluster. |
| services.outbox_poller.affinity                   |   {}    |          | This key allows you to set the affinity rules for the deployment of `outbox_poller`. This is useful when you want to control how pods are scheduled on nodes in your Kubernetes cluster.       |
| services.outbox_poller.labels                     |   {}    |          | Custom labels to add to the outbox poller deployment                                                                                                                                           |
| services.outbox_poller.annotations                |   {}    |          | Custom annotations to add to the outbox poller deployment                                                                                                                                      |
| env.outbox_poller_envs.memory_limit_mb            |   400   |          | Memory limit in MB for the outbox poller                                                                                                                                                       |
| env.outbox_poller_envs.interval_min               |  0.25   |          | Minimum interval in seconds between polls                                                                                                                                                      |
| env.outbox_poller_envs.interval_max               |    2    |          | Maximum interval in seconds between polls; the poller backs off to this when the outbox is empty                                                                                              |
| env.outbox_poller_envs.batch_size                 |   250   |          | Batch size for processing outbox messages                                                                                                                                                      |
| env.outbox_poller_envs.memory_check_interval      |   30    |          | Memory check interval in seconds                                                                                                                                                               |
| env.outbox_poller_envs.pool.size                  |    4    |          | Pool size for database connections                                                                                                                                                             |
| env.outbox_poller_envs.pool.min_size              |    2    |          | Minimum pool size for database connections                                                                                                                                                     |
| env.outbox_poller_envs.pool.max_size              |   10    |          | Maximum pool size for database connections                                                                                                                                                     |
| env.outbox_poller_envs.pool.timeout               |  30.0   |          | Pool timeout in seconds                                                                                                                                                                        |
| env.outbox_poller_envs.pool.max_idle              |  300.0  |          | Maximum idle time for connections in seconds                                                                                                                                                   |
| env.outbox_poller_envs.pool.max_lifetime          |  3600   |          | Maximum lifetime for connections in seconds                                                                                                                                                    |
| env.outbox_poller_envs.pool.reconnect_timeout     |   5.0   |          | Reconnect timeout in seconds                                                                                                                                                                   |
| env.outbox_poller_envs.pool.health_check_interval |   60    |          | Health check interval in seconds                                                                                                                                                               |

### Automation Consumer Deployment

| Setting                                              |             Default              | Required | Description                                                                                                                                                                                          |
| ---------------------------------------------------- | :------------------------------: | :------: | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| services.automation_consumer.enabled                 |              false               |          | Set to `true` to enable the automation consumer service deployment. Required for event-triggered automations, together with `services.outbox_poller.enabled`; see [Automations](#automations)       |
| services.automation_consumer.replicas                |                1                 |          | Number of replicas for the automation consumer service deployment                                                                                                                                    |
| services.automation_consumer.memoryLimit             |              1000Mi              |          | Memory limit for the automation consumer service deployment                                                                                                                                          |
| services.automation_consumer.cpuLimit                |               500m               |          | CPU limit for the automation consumer service deployment                                                                                                                                             |
| services.automation_consumer.memoryRequest           |              256Mi               |          | Memory request for the automation consumer service deployment                                                                                                                                        |
| services.automation_consumer.cpuRequest              |              100m                |          | CPU request for the automation consumer service deployment                                                                                                                                           |
| services.automation_consumer.assign_cluster_ip       |              false               |          | Set it to `true` if you want to assign `ClusterIP` to the service                                                                                                                                    |
| services.automation_consumer.nodeSelector            |                {}                |          | This key allows you to set the node selector for the deployment of `automation_consumer`. This is useful when you want to run the deployment on specific nodes in your Kubernetes cluster.           |
| services.automation_consumer.tolerations             |                []                |          | This key allows you to set the tolerations for the deployment of `automation_consumer`. This is useful when you want to run the deployment on nodes with specific taints in your Kubernetes cluster. |
| services.automation_consumer.affinity                |                {}                |          | This key allows you to set the affinity rules for the deployment of `automation_consumer`. This is useful when you want to control how pods are scheduled on nodes in your Kubernetes cluster.       |
| services.automation_consumer.labels                  |                {}                |          | Custom labels to add to the automation consumer deployment                                                                                                                                           |
| services.automation_consumer.annotations             |                {}                |          | Custom annotations to add to the automation consumer deployment                                                                                                                                      |
| env.automation_consumer_envs.event_stream_queue_name | "plane.event_stream.automations" |          | Event stream queue name for automations                                                                                                                                                              |
| env.automation_consumer_envs.event_stream_prefetch   |                10                |          | Event stream prefetch count                                                                                                                                                                          |
| env.automation_consumer_envs.exchange_name           |       "plane.event_stream"       |          | Exchange name for event stream                                                                                                                                                                       |
| env.automation_consumer_envs.event_types             |             "issue"              |          | Not read by the application: the consumer always processes work item events (`workitem.*` and `issue.*`). Kept for compatibility                                                                     |

### Webhook Consumer Deployment

| Setting                                           |    Default     | Required | Description                                                                                                                                                                                       |
| ------------------------------------------------- | :------------: | :------: | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| services.webhook_consumer.enabled                 |     false      |          | Set to `true` to enable the webhook consumer service deployment                                                                                                                                   |
| services.webhook_consumer.replicas                |       1        |          | Number of replicas for the webhook consumer service deployment                                                                                                                                    |
| services.webhook_consumer.memoryLimit             |     1000Mi     |          | Memory limit for the webhook consumer service deployment                                                                                                                                          |
| services.webhook_consumer.cpuLimit                |      500m      |          | CPU limit for the webhook consumer service deployment                                                                                                                                             |
| services.webhook_consumer.memoryRequest           |     256Mi      |          | Memory request for the webhook consumer service deployment                                                                                                                                        |
| services.webhook_consumer.cpuRequest              |      100m      |          | CPU request for the webhook consumer service deployment                                                                                                                                           |
| services.webhook_consumer.assign_cluster_ip       |     false      |          | Set it to `true` if you want to assign `ClusterIP` to the service                                                                                                                                 |
| services.webhook_consumer.nodeSelector            |       {}       |          | This key allows you to set the node selector for the deployment of `webhook_consumer`. This is useful when you want to run the deployment on specific nodes in your Kubernetes cluster.            |
| services.webhook_consumer.tolerations             |       []       |          | This key allows you to set the tolerations for the deployment of `webhook_consumer`. This is useful when you want to run the deployment on nodes with specific taints in your Kubernetes cluster. |
| services.webhook_consumer.affinity                |       {}       |          | This key allows you to set the affinity rules for the deployment of `webhook_consumer`. This is useful when you want to control how pods are scheduled on nodes in your Kubernetes cluster.        |
| services.webhook_consumer.labels                  |       {}       |          | Custom labels to add to the webhook consumer deployment                                                                                                                                           |
| services.webhook_consumer.annotations             |       {}       |          | Custom annotations to add to the webhook consumer deployment                                                                                                                                      |
| env.webhook_consumer_envs.queue_name              | "plane.webhook" |          | RabbitMQ queue name the webhook consumer reads from                                                                                                                                              |
| env.webhook_consumer_envs.prefetch_count          |       10       |          | Prefetch count for the webhook consumer                                                                                                                                                           |

### Agent Consumer Deployment

| Setting                                         |    Default    | Required | Description                                                                                                                                                                                     |
| ------------------------------------------------ | :------------: | :------: | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| services.agent_consumer.enabled                 |     false      |          | Set to `true` to enable the agent consumer service deployment                                                                                                                                   |
| services.agent_consumer.replicas                |       1        |          | Number of replicas for the agent consumer service deployment                                                                                                                                    |
| services.agent_consumer.memoryLimit             |     1000Mi     |          | Memory limit for the agent consumer service deployment                                                                                                                                          |
| services.agent_consumer.cpuLimit                |      500m      |          | CPU limit for the agent consumer service deployment                                                                                                                                             |
| services.agent_consumer.memoryRequest           |     256Mi      |          | Memory request for the agent consumer service deployment                                                                                                                                        |
| services.agent_consumer.cpuRequest              |      100m      |          | CPU request for the agent consumer service deployment                                                                                                                                           |
| services.agent_consumer.assign_cluster_ip       |     false      |          | Set it to `true` if you want to assign `ClusterIP` to the service                                                                                                                                |
| services.agent_consumer.nodeSelector            |       {}       |          | This key allows you to set the node selector for the deployment of `agent_consumer`. This is useful when you want to run the deployment on specific nodes in your Kubernetes cluster.           |
| services.agent_consumer.tolerations             |       []       |          | This key allows you to set the tolerations for the deployment of `agent_consumer`. This is useful when you want to run the deployment on nodes with specific taints in your Kubernetes cluster. |
| services.agent_consumer.affinity                |       {}       |          | This key allows you to set the affinity rules for the deployment of `agent_consumer`. This is useful when you want to control how pods are scheduled on nodes in your Kubernetes cluster.       |
| services.agent_consumer.labels                  |       {}       |          | Custom labels to add to the agent consumer deployment                                                                                                                                           |
| services.agent_consumer.annotations             |       {}       |          | Custom annotations to add to the agent consumer deployment                                                                                                                                      |
| env.agent_consumer_envs.queue_name              |  "plane.agent"  |          | RabbitMQ queue name the agent consumer reads from                                                                                                                                                |
| env.agent_consumer_envs.prefetch_count          |       10       |          | Prefetch count for the agent consumer                                                                                                                                                            |

### Iframely Deployment

| Setting                             |                   Default                    | Required | Description                                                                                                                                                                               |
| ----------------------------------- | :------------------------------------------: | :------: | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| services.iframely.enabled           |                    false                     |          | Set to `true` to enable the Iframely service deployment                                                                                                                                   |
| services.iframely.replicas          |                      1                       |          | Number of replicas for the Iframely service deployment                                                                                                                                    |
| services.iframely.memoryLimit       |                    1000Mi                    |          | Memory limit for the Iframely service deployment                                                                                                                                          |
| services.iframely.cpuLimit          |                    1000m                     |          | CPU limit for the Iframely service deployment                                                                                                                                             |
| services.iframely.memoryRequest     |                    256Mi                     |          | Memory request for the Iframely service deployment                                                                                                                                        |
| services.iframely.cpuRequest        |                    100m                      |          | CPU request for the Iframely service deployment                                                                                                                                           |
| services.iframely.image             | makeplane/iframely:v2.5.8 |          | Docker image for the Iframely service deployment                                                                                                                                          |
| services.iframely.pullPolicy        |                    Always                    |          | Image pull policy for the Iframely service deployment                                                                                                                                     |
| services.iframely.assign_cluster_ip |                    false                     |          | Set it to `true` if you want to assign `ClusterIP` to the service                                                                                                                         |
| services.iframely.nodeSelector      |                      {}                      |          | This key allows you to set the node selector for the deployment of `iframely`. This is useful when you want to run the deployment on specific nodes in your Kubernetes cluster.           |
| services.iframely.tolerations       |                      []                      |          | This key allows you to set the tolerations for the deployment of `iframely`. This is useful when you want to run the deployment on nodes with specific taints in your Kubernetes cluster. |
| services.iframely.affinity          |                      {}                      |          | This key allows you to set the affinity rules for the deployment of `iframely`. This is useful when you want to control how pods are scheduled on nodes in your Kubernetes cluster.       |
| services.iframely.labels            |                      {}                      |          | Custom labels to add to the iframely deployment                                                                                                                                           |
| services.iframely.annotations       |                      {}                      |          | Custom annotations to add to the iframely deployment                                                                                                                                      |

### Draw.io Deployment

Self-hosted [draw.io](https://www.drawio.com/) for the Wiki editor's diagram extension. Like the other bundled services it is gated by `services.drawio.local_setup` (default `false`). With `local_setup: true` the nginx, Traefik and OpenShift ingress templates serve it on the `/drawio/` path prefix of the license domain and `DRAWIO_EMBED_URL` is set to `<scheme>://<licenseDomain>/drawio`. With `local_setup: false`, `DRAWIO_EMBED_URL` comes from `env.drawio_remote_url`, and when that is empty too the editor uses the diagrams.net cloud. The image serves its webapp at `/`, so the ingress strips the `/drawio` prefix before forwarding, and a request for exactly `/drawio` is redirected to `/drawio/` (Traefik `<release>-drawio-redirect` Middleware; nginx `<release>-drawio-redirect` Ingress). OpenShift Routes cannot redirect, so there drawio runs under the `/drawio` Tomcat context instead (`DRAWIO_SERVER_URL`), its Route forwards `/drawio` unchanged, and Tomcat redirects the bare path itself. On nginx this uses a separate `<release>-drawio` Ingress with `rewrite-target`, which switches ingress-nginx to regex path matching for the whole host. `makeplane/drawio` is versioned independently of `planeVersion`.

| Setting                                  |         Default          | Required | Description                                                                                                                                                                             |
| ---------------------------------------- | :----------------------: | :------: | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| services.drawio.local_setup              |          false           |          | Set to `true` to deploy draw.io in the chart and route `/drawio/` to it. Mark it as `false` to use a remotely hosted drawio (`env.drawio_remote_url`) or the diagrams.net cloud            |
| services.drawio.replicas                 |            1             |          | Number of replicas for the draw.io deployment                                                                                                                                           |
| services.drawio.memoryLimit              |          512Mi           |          | Memory limit for the draw.io deployment                                                                                                                                                 |
| services.drawio.cpuLimit                 |           500m           |          | CPU limit for the draw.io deployment                                                                                                                                                    |
| services.drawio.memoryRequest            |          256Mi           |          | Memory request for the draw.io deployment                                                                                                                                               |
| services.drawio.cpuRequest               |           100m           |          | CPU request for the draw.io deployment                                                                                                                                                  |
| services.drawio.image                    | makeplane/drawio:v2.6.0  |          | Docker image for the draw.io deployment                                                                                                                                                 |
| services.drawio.pullPolicy               |       IfNotPresent       |          | Image pull policy for the draw.io deployment                                                                                                                                            |
| services.drawio.assign_cluster_ip        |          false           |          | Set it to `true` if you want to assign `ClusterIP` to the service                                                                                                                       |
| services.drawio.nodeSelector             |            {}            |          | Node selector for the draw.io deployment                                                                                                                                                |
| services.drawio.tolerations              |            []            |          | Tolerations for the draw.io deployment                                                                                                                                                  |
| services.drawio.affinity                 |            {}            |          | Affinity rules for the draw.io deployment                                                                                                                                               |
| services.drawio.topologySpreadConstraints|            []            |          | Topology spread constraints for the draw.io pods                                                                                                                                        |
| services.drawio.podDisruptionBudget      |            {}            |          | Per-workload PodDisruptionBudget override (see `podDisruptionBudget`)                                                                                                                  |
| services.drawio.labels                   |            {}            |          | Custom labels to add to the draw.io deployment                                                                                                                                          |
| services.drawio.annotations              |            {}            |          | Custom annotations to add to the draw.io deployment                                                                                                                                     |
| env.drawio_remote_url                    |            ""            |          | URL of a drawio hosted outside this chart, rendered as `DRAWIO_EMBED_URL`. Ignored when `services.drawio.local_setup=true`. Leave empty (with `local_setup: false`) to use the diagrams.net cloud |

### Offline Docs Deployment

A copy of [docs.plane.so](https://docs.plane.so) (served at `/`) and [developers.plane.so](https://developers.plane.so) (served at `/developers/`) for installs that cannot reach the internet. It is off by default and gated by `services.docs.enabled`. The site is built to be served at `/`, so it gets a host of its own, `ingress.docsHost`, which the nginx, Traefik and OpenShift ingress templates route to the `<release>-docs` service; with `ssl.generateCerts` that host is added to the certificate. Search runs in the browser, and images and links between the two sites resolve on the same host, so nothing is fetched from the internet apart from embedded interactive demos, which stay blank offline. The api gets `DOCS_BASE_URL=<scheme>://<ingress.docsHost>`, so the app's documentation links open the local copy (needs a Plane release that reads `DOCS_BASE_URL`; older releases ignore it). `services.docs.version` picks the docs release to run: any published tag of `makeplane/plane-docs-commercial`, independent of `planeVersion`. The image runs as uid 1000, gid 0, and also works under an arbitrary UID.

| Setting                                  |                Default                 | Required | Description |
| ---------------------------------------- | :------------------------------------: | :------: | ----------- |
| services.docs.enabled                    |                 false                  |          | Set to `true` to deploy the offline docs and route `ingress.docsHost` to them. Requires `ingress.docsHost` when `ingress.enabled` is `true` |
| services.docs.replicas                   |                   1                    |          | Number of replicas for the docs deployment. It must be >=1 (0 renders 1); turn the docs off with `services.docs.enabled: false` |
| services.docs.memoryLimit                |                 256Mi                  |          | Memory limit for the docs deployment |
| services.docs.cpuLimit                   |                  250m                  |          | CPU limit for the docs deployment |
| services.docs.memoryRequest              |                  32Mi                  |          | Memory request for the docs deployment |
| services.docs.cpuRequest                 |                  10m                   |          | CPU request for the docs deployment |
| services.docs.version                    |                 v3.0.0                 |          | Docs release to deploy, a tag of `makeplane/plane-docs-commercial`. Independent of `planeVersion` |
| services.docs.image                      |    makeplane/plane-docs-commercial     |          | Docker image repository for the docs deployment, without a tag (the tag is `services.docs.version`) |
| services.docs.pullPolicy                 |              IfNotPresent              |          | Image pull policy for the docs deployment |
| services.docs.assign_cluster_ip          |                 false                  |          | Set it to `true` if you want to assign `ClusterIP` to the service |
| services.docs.nodeSelector               |                   {}                   |          | Node selector for the docs deployment |
| services.docs.tolerations                |                   []                   |          | Tolerations for the docs deployment |
| services.docs.affinity                   |                   {}                   |          | Affinity rules for the docs deployment |
| services.docs.topologySpreadConstraints  |                   []                   |          | Topology spread constraints for the docs pods |
| services.docs.podDisruptionBudget        |                   {}                   |          | Per-workload PodDisruptionBudget override (see `podDisruptionBudget`) |
| services.docs.labels                     |                   {}                   |          | Custom labels to add to the docs deployment |
| services.docs.annotations                |                   {}                   |          | Custom annotations to add to the docs deployment |
| env.docs_remote_url                      |                   ""                   |          | URL of docs hosted outside this chart, rendered as `DOCS_BASE_URL` for in-app documentation links. Ignored when `services.docs.enabled=true`, where `DOCS_BASE_URL` is `<scheme>://<ingress.docsHost>`. Leave empty to link to docs.plane.so |

### MCP Server Deployment

Runs the [Plane MCP server](https://github.com/makeplane/plane-mcp-server) inside the release and routes `services.mcp_server.path_prefix` (default `/mcp`) on the Plane host to it. The server's HTTP transport authenticates MCP clients through a Plane OAuth application and does not start without one, so `plane_oauth.client_id` and `plane_oauth.client_secret` are required whenever `services.mcp_server.enabled` is `true` (`helm template` / `helm upgrade` fail with the reason otherwise); they can also come from `external_secrets.mcp_server_env_existingSecret`. Register the application in Plane (workspace settings > Integrations) with the redirect URIs `https://<licenseDomain><path_prefix>/http/auth/callback` and `https://<licenseDomain><path_prefix>/auth/callback`, which with the default prefix are `https://<licenseDomain>/mcp/http/auth/callback` and `https://<licenseDomain>/mcp/auth/callback`.

| Setting                             |                   Default                    | Required | Description                                                                                                                                                                               |
| ----------------------------------- | :------------------------------------------: | :------: | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| services.mcp_server.enabled         |                    false                     |          | Set to `true` to run the Plane MCP server (`makeplane/plane-mcp-server`) inside the release. When enabled, the chart also routes `services.mcp_server.path_prefix` on the Plane ingress to it. |
| services.mcp_server.replicas        |                      1                       |          | Number of replicas for the MCP server deployment.                                                                                                                                              |
| services.mcp_server.memoryLimit     |                    1000Mi                    |          | Memory limit for the MCP server deployment.                                                                                                                                                    |
| services.mcp_server.cpuLimit        |                     500m                     |          | CPU limit for the MCP server deployment.                                                                                                                                                       |
| services.mcp_server.memoryRequest   |                    150Mi                     |          | Memory request for the MCP server deployment.                                                                                                                                                  |
| services.mcp_server.cpuRequest      |                     100m                     |          | CPU request for the MCP server deployment.                                                                                                                                                     |
| services.mcp_server.image           |     makeplane/plane-mcp-server:v4.2.0        |          | Docker image (with tag) for the MCP server. Set explicitly rather than derived from `planeVersion`, so it can be pinned independently of the app.                                                                        |
| services.mcp_server.pullPolicy      |                    Always                    |          | Image pull policy for the MCP server deployment.                                                                                                                                                |
| services.mcp_server.assign_cluster_ip |                   false                    |          | Set it to `true` if you want to assign `ClusterIP` to the service                                                                                                                              |
| services.mcp_server.path_prefix     |                    /mcp                      |          | URL path prefix (`MCP_PATH_PREFIX`) the MCP server is mounted on. The nginx, Traefik and OpenShift ingress templates route this prefix on the Plane host to the MCP server.                     |
| services.mcp_server.plane_base_url  |                      ""                      |          | Public Plane URL (`PLANE_BASE_URL`) the MCP server advertises. Leave empty to derive it from `license.licenseDomain` and the ingress TLS setting.                                               |
| services.mcp_server.plane_internal_base_url |                ""                    |          | In-cluster Plane API URL (`PLANE_INTERNAL_BASE_URL`). Leave empty to use the release's own `api` service.                                                                                       |
| services.mcp_server.redis_url       |                      ""                      | required in Sentinel mode if `services.mcp_server.enabled` is `true` | The MCP server's own Redis for its OAuth tokens (`REDIS_URL`, e.g. `redis://host:6379/1`; `rediss://` for TLS), stored in the MCP server Secret. When set, the MCP server gets none of the shared Redis settings. Required in Sentinel mode, which the MCP server doesn't use (the render fails without it, unless `external_secrets.mcp_server_env_existingSecret` is set). Empty outside Sentinel mode keeps the shared Redis. With `external_secrets.mcp_server_env_existingSecret`, put `REDIS_URL` in that Secret instead: the render fails if both are set. |
| services.mcp_server.redis_password  |                      ""                      |          | Password for `services.mcp_server.redis_url` when the URL has none (`REDIS_PASSWORD`), stored in the MCP server Secret. Ignored when `external_secrets.redis.mcpPasswordKey` is set. With `external_secrets.mcp_server_env_existingSecret`, put `REDIS_PASSWORD` in that Secret instead: the render fails if both are set. |
| services.mcp_server.plane_oauth.client_id |                 ""                     | required if `services.mcp_server.enabled` is `true` | Plane OAuth client ID (`PLANE_OAUTH_PROVIDER_CLIENT_ID`); stored in the MCP server Secret                                                                     |
| services.mcp_server.plane_oauth.client_secret |               ""                   | required if `services.mcp_server.enabled` is `true` | Plane OAuth client secret (`PLANE_OAUTH_PROVIDER_CLIENT_SECRET`); stored in the MCP server Secret                                                             |
| services.mcp_server.plane_oauth.provider_base_url |             ""                 |          | Public URL the MCP server's OAuth endpoints are served on (`PLANE_OAUTH_PROVIDER_BASE_URL`); the server appends `<path_prefix>/http` itself. Leave empty to derive it from `license.licenseDomain` and the ingress TLS setting. |
| services.mcp_server.nodeSelector    |                      {}                      |          | Node selector for the MCP server deployment.                                                                                                                                                    |
| services.mcp_server.tolerations     |                      []                      |          | Tolerations for the MCP server deployment.                                                                                                                                                      |
| services.mcp_server.affinity        |                      {}                      |          | Affinity rules for the MCP server deployment.                                                                                                                                                   |
| services.mcp_server.labels          |                      {}                      |          | Custom labels to add to the MCP server deployment                                                                                                                                               |
| services.mcp_server.annotations     |                      {}                      |          | Custom annotations to add to the MCP server deployment                                                                                                                                          |

### Runner Deployment

Runs user-written automation scripts in a sandbox. Off by default.

| Setting | Default | Required | Description |
| ------- | :-----: | :------: | ----------- |
| services.runner.enabled | false | | Set to `true` to deploy the runner |
| services.runner.replicas | 1 | | Number of replicas for the runner deployment |
| services.runner.memoryLimit | 512Mi | | Memory limit for the runner deployment |
| services.runner.cpuLimit | 500m | | CPU limit for the runner deployment |
| services.runner.memoryRequest | 128Mi | | Memory request for the runner deployment |
| services.runner.cpuRequest | 100m | | CPU request for the runner deployment |
| services.runner.image | makeplane/node-runner-commercial | | Runner image; the tag is `planeVersion` |
| services.runner.pullPolicy | Always | | Image pull policy for the runner deployment |
| services.runner.assign_cluster_ip | false | | Set it to `true` if you want to assign `ClusterIP` to the service |
| services.runner.nodeSelector / tolerations / affinity | {} / [] / {} | | Scheduling rules for the runner pods |
| services.runner.labels / annotations | {} | | Custom labels and annotations to add to the runner deployment |
| env.runner_envs.hmac_secret_key | '' | Only for `helm template` and GitOps renders | Key the API and runner share to sign their calls. When empty, `helm install`/`helm upgrade` generates one per installation and keeps it in `<release>-runner-secrets` across upgrades. A render without cluster access (`helm template`, `--dry-run=client`, ArgoCD) cannot keep a key, so set one there (`openssl rand -hex 32`), or supply `RUNNER_HMAC_SECRET_KEY` through `external_secrets.app_keys_existingSecret` or `external_secrets.runner_env_existingSecret`. Runner images after v4.0.1 refuse to start without it |
| env.runner_envs.execution_timeout_ms | "10000" | | Maximum run time of one script, in milliseconds |
| env.runner_envs.init_timeout_ms | "5000" | | Maximum time for a script to initialize, in milliseconds |
| env.runner_envs.isolate_memory_mb | "128" | | Memory limit of each script's sandbox, in MB |
| env.runner_envs.control_service_base_url | '' | | Not read by current runner images; leave empty |

#### Runner signing key (chart 3.12.0 and later)

The API signs every call to the runner with `RUNNER_HMAC_SECRET_KEY`, and runner images after v4.0.1 exit at startup without it. Earlier charts rendered it empty. From 3.12.0, when you leave `env.runner_envs.hmac_secret_key` empty, the chart resolves the key in this order:

1. The value already in `<release>-runner-secrets`, so every later upgrade keeps it.
2. Otherwise, a new random key, when the render can read the release namespace (`helm install`, `helm upgrade`, `--dry-run=server`). `helm upgrade` prints a note when it creates one.
3. Otherwise empty, as before. This happens with `helm template`, `--dry-run=client`, GitOps renderers, and a namespace that `--create-namespace` is creating in the same command. With `env.requireExplicitSecrets: true` the render fails instead.

   The chart can't tell these cases apart. Generating a key in all of them would give ArgoCD a new key on every sync, and every sync would restart every chart workload. So for a first install, create the namespace beforehand (`kubectl create namespace <ns>`) instead of passing `--create-namespace`, and the chart generates the key on that install. Otherwise the key stays empty until the next `helm upgrade`, and runner images after v4.0.1 won't start until then.

For a plain `helm upgrade` there is nothing to do. The upgrade that creates the key rolls every chart workload once, because they all share one `checksum/config` annotation. On the first upgrade to 3.12.0 this adds nothing, since the new chart version rolls every workload anyway. An upgrade on the same chart version that creates a key, such as the extra `helm upgrade` after a `--create-namespace` install, also rolls the whole release. The key only signs calls between the API and the runner, and nothing stored is encrypted with it, so creating or rotating it loses no data.

If you render with `helm template` or a GitOps tool, set the key yourself so it does not change between renders:

```bash
openssl rand -hex 32
```

```yaml
env:
  runner_envs:
    hmac_secret_key: <generated value>
```

If you use `external_secrets.app_keys_existingSecret`, add `RUNNER_HMAC_SECRET_KEY` to that Secret instead; if you use `external_secrets.runner_env_existingSecret`, put it there. The chart cannot look inside those Secrets.

### Ingress and SSL Setup

| Setting                     |                          Default                          | Required | Description                                                                                                                                                                                                                                                                                                                                                                                                               |
| --------------------------- | :-------------------------------------------------------: | :------: | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| ingress.enabled             |                           true                            |          | Ingress setup in kubernetes is a common practice to expose application to the intended audience. Set it to `false` if you are using external ingress providers like `Cloudflare`                                                                                                                                                                                                                                          |
| ingress.minioHost           |                                                           |          | Based on above configuration, if you want to expose the `minio` web console to set of users, use this key to set the `host` mapping or leave it as `EMPTY` to not expose interface.                                                                                                                                                                                                                                       |
| ingress.rabbitmqHost        |                                                           |          | Based on above configuration, if you want to expose the `rabbitmq` web console to set of users, use this key to set the `host` mapping or leave it as `EMPTY` to not expose interface.                                                                                                                                                                                                                                    |
| ingress.docsHost            |                                                           |          | Host for the offline docs (`services.docs`). Required when `services.docs.enabled` is `true` and `ingress.enabled` is `true`. Point its DNS at the same ingress as the license domain. |
| ingress.controller          |                                                           |          | Selects the ingress resource kind. Supported: `traefik` renders a Traefik `IngressRoute`; `openshift` renders one `route.openshift.io/v1 Route` per path; `nginx` renders a standard `Ingress` using `ingressClass` verbatim. **Required when your class is not exactly `nginx`, `openshift` or `traefik*`** — left empty, any other class renders no ingress at all. |
| ingress.ingressClass        |                          traefik                          |   Yes    | Free-form class name written to the standard `Ingress` `spec.ingressClassName` (eg. nginx, traefik, nginx-new, etc). While `controller` is empty it also selects the template, and only `nginx`, `openshift` and `traefik*` are recognised. Unused by the Traefik `IngressRoute` and by OpenShift `Route`s. |
| ingress.ingress_annotations | `{ "nginx.ingress.kubernetes.io/proxy-body-size": "5m" }` |          | Ingress controllers comes with various configuration options which can be passed as annotations. Setting this value lets you change the default value to user required.                                                                                                                                                                                                                                                   |
| ingress.traefik.ingressClassName |                            `''`                           |          | The `IngressRoute`'s class, rendered as `spec.ingressClassName` (read by Traefik v3.7+) and the `kubernetes.io/ingress.class` annotation (read by older Traefik). Only for a cluster whose Traefik filters routes with `--providers.kubernetescrd.ingressClass` (e.g. separate public and internal Traefiks). Leave empty otherwise: a Traefik without that flag serves only routes with no class or class `traefik` and silently ignores any other value, which unpublishes Plane. Ignored unless the controller resolves to `traefik` |
| ingress.traefik.entryPoints |                           `[]`                            |          | Traefik entrypoints the `IngressRoute` binds to. Leave empty to derive them from your `ssl.*` settings (`websecure` when TLS is configured, otherwise `web`). Set explicitly only if your Traefik renamed the default entrypoints, e.g. `['websecure','web']`. Ignored unless the controller resolves to `traefik` |
| ingress.traefik.maxRequestBodyBytes |                    20971520                     |          | Max request body size in bytes for Traefik's buffering middleware (upload size limit). Ignored unless the controller resolves to `traefik`. Not applied to the streaming routes -- `/pi/` (except `/pi/api/v1/attachments/`), the agent-run activity stream, live's `/live/api/ai/write` and `/live/export/<jobId>/sse`, and the MCP server prefix -- because `buffering` holds the whole response and breaks SSE |
| ssl.createIssuer            |                           false                           |          | Kubernets cluster setup supports creating `issuer` type resource. After deployment, this is step towards creating secure access to the ingress url. Issuer is required for you generate SSL certifiate. Kubernetes can be configured to use any of the certificate authority to generate SSL (depending on CertManager configuration). Set it to `true` to create the issuer. Applicable only when `ingress.enabled=true` |
| ssl.issuer                  |                           http                            |          | CertManager configuration allows user to create issuers using `http` or any of the other DNS Providers like `cloudflare`, `digitalocean`, etc. As of now Plane supports `http`, `cloudflare`, `digitalocean`                                                                                                                                                                                                              |
| ssl.token                   |                                                           |          | To create issuers using DNS challenge, set the issuer api token of dns provider like cloudflare`or`digitalocean`(not required for http)                                                                                                                                                                                                                                                                                   |
| ssl.server                  |     <https://acme-v02.api.letsencrypt.org/directory>      |          | Issuer creation configuration need the certificate generation authority server url. Default URL is the `Let's Encrypt` server                                                                                                                                                                                                                                                                                             |
| ssl.email                   |                    <plane@example.com>                    |          | Certificate generation authority needs a valid email id before generating certificate. Required when `ssl.createIssuer=true`                                                                                                                                                                                                                                                                                              |
| ssl.generateCerts           |                           false                           |          | After creating the issuers, user can still not create the certificate untill sure of configuration. Setting this to `true` will try to generate SSL certificate and associate with ingress. Applicable only when `ingress.enabled=true` and `ssl.createIssuer=true`                                                                                                                                                       |
| ssl.tls_secret_name         |                                                           |          | If you have a custom TLS secret name, set this to the name of the secret. Applicable only when `ingress.enabled=true` and `ssl.createIssuer=false`                                                                                                                                                                                                                                                                        |
| ssl.externalTermination     |                           false                           |          | Set to `true` when TLS is terminated in front of Plane and this chart manages no certificate (cloud load balancer, Cloudflare, service mesh, or a Traefik entrypoint carrying its own cert). All app URLs are rendered `https://`; no `tls:` block is emitted and the Traefik entrypoint is unchanged (stays `web` unless you also set `ingress.traefik.entryPoints: ['websecure']` — see Option 4b). Leave `false` if you set `ssl.tls_secret_name` or `ssl.generateCerts`. See [TLS options](#tls-options-choosing-how-https-is-handled) |

### Common Environment Settings

| Setting          |                      Default                       | Required | Description                                                                                                                                                                      |
| ---------------- | :------------------------------------------------: | :------: | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| env.storageClass |         &lt;k8s-default-storage-class&gt;          |          | StorageClass for the volumes of the bundled PostgreSQL, Redis, RabbitMQ, MinIO and OpenSearch. Leave it empty to use the cluster's default StorageClass. Set it before the first install: Kubernetes doesn't allow changing it on an existing StatefulSet. Installs from charts before 4.1.0 with it empty have `storageClassName: ""`. `helm upgrade` keeps that on its own; renders without cluster access (`helm template`, Argo CD) need `-`, which renders the same claims as those charts (`storageClassName: ""`, none for RabbitMQ).                   |
| env.secret_key   | 60gp0byfz2dvffa45cxl20p1scy9xbpf6d8c5y0geejgkyp1b5 |   Yes    | This must a random string which is used for hashing/encrypting the sensitive data within the application. Once set, changing this might impact the already hashed/encrypted data |
| env.cors_allowed_origins | '' | | Extra origins allowed to call the API (CORS). |
| env.export_download_base_url | '' | | Base URL for PDF/DOCX export download links. Defaults to `license.licenseDomain` with the protocol from the SSL settings. |

### Extra Environment Variables

| Setting  | Default | Required | Description                                                                                                                                                                                                                                                                                                                       |
| -------- | :-----: | :------: | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| extraEnv |   []    |    No    | Global extra environment variables that will be applied to all workloads. This allows you to add custom environment variables to all deployments (web, api, worker, etc.). Useful for proxy settings, custom configurations, or any environment-specific variables. Some example variables are HTTP_PROXY, HTTPS_PROXY, NO_PROXY. Setting `REDIS_SENTINELS`, `REDIS_SENTINEL_MASTER`, `REDIS_SENTINEL_USERNAME`, `REDIS_SENTINEL_PASSWORD`, `REDIS_SENTINEL_SSL`, `REDIS_DB`, `REDIS_SSL_VERIFY` or `REDIS_USERNAME` here (and `REDIS_SSL` in Sentinel mode without `external_secrets.redis`) replaces the chart's entry instead of adding a second one. Other Redis variables, such as `REDIS_HOST`, `REDIS_PORT`, `REDIS_SSL` and `REDIS_PASSWORD` from `external_secrets.redis`, are added beside the chart's: set those through `external_secrets.redis` (`hostKey`, `portKey`, `passwordKey`) or `env.redis_*` instead. |

### Extra Kubernetes Objects

| Setting | Default | Required | Description |
| ------- | :-----: | :------: | ----------- |
| extraObjects | [] | No | Extra manifests rendered with the release, such as an `ExternalSecret` or `SecretStore`. Passed through as-is, so ESO `{{ }}` templates survive. |

## Keeping credentials out of values.yaml

Everything in this section is opt-in and additive. A `values.yaml` that worked before keeps working unchanged; adopt these one at a time.

The chart only ever consumes plain Kubernetes `Secret` resources. It does **not** render `ExternalSecret`, `SealedSecret`, or any provider-specific resource, which is what lets the same chart run against AWS Secrets Manager, GCP Secret Manager, Azure Key Vault, or Vault. You create the Secret (usually by pointing External Secrets Operator at your cloud secret) and tell the chart its name.

Three mechanisms, in the order you should reach for them:

| | What it covers | How |
| --- | --- | --- |
| **Cloud workload identity** | Object storage (S3/GCS/Azure Blob), OpenSearch, AWS Secrets Manager | No secret at all — annotate the ServiceAccount |
| **Infrastructure credentials** | Postgres, RabbitMQ, Redis username/password | `external_secrets.{database,rabbitmq,redis}` — mirror your cloud secret, chart maps its keys. RabbitMQ also covers the bundled broker. |
| **Whole-Secret replacement** | Signing keys, connector OAuth secrets, LLM keys | `external_secrets.*_existingSecret` — you own every key in the Secret |

### 1. Cloud workload identity (no credentials anywhere)

Plane already walks each cloud SDK's default credential chain when no static keys are present, so object storage needs no secret at all. Annotate the ServiceAccount and leave `env.aws_access_key` / `env.aws_secret_access_key` / `env.gcs_credentials_json` empty — the chart then **omits those environment variables entirely** rather than setting them to empty strings, which is what allows the SDK to fall through to the pod identity.

```yaml
serviceAccount:
  annotations:
    # AWS IRSA
    eks.amazonaws.com/role-arn: arn:aws:iam::123456789012:role/plane-s3
    # GCP Workload Identity
    # iam.gke.io/gcp-service-account: plane@my-project.iam.gserviceaccount.com
    # Azure Workload Identity
    # azure.workload.identity/client-id: 00000000-0000-0000-0000-000000000000
  # Azure Workload Identity also needs a pod label:
  # podLabels:
  #   azure.workload.identity/use: 'true'

env:
  aws_region: eu-west-1
  docstore_bucket: plane-uploads
  aws_access_key: ''          # leave empty — the pod's IAM role is used
  aws_secret_access_key: ''
```

**EKS Pod Identity** needs no annotation at all: create the association against the ServiceAccount's name (`<release>-srv-account`, or set `serviceAccount.name`). To reference a ServiceAccount you manage elsewhere (Terraform, Crossplane), set `serviceAccount.create: false` and `serviceAccount.name`.

OpenSearch behaves the same way — leave `env.opensearch_remote_username` / `_password` empty and the API uses SigV4 IAM auth.

### 2. Infrastructure credentials (database, RabbitMQ, Redis)

The problem this solves: when RDS or CloudSQL manages rotation for you, the secret it produces contains **only** `{"username": "...", "password": "..."}` — and you do not want to maintain a second, hand-composed `DATABASE_URL` secret alongside it that has to be rewritten on every rotation.

So the chart reads your cloud secret's keys directly. Mirror the cloud secret into the cluster **verbatim** (a plain ESO `dataFrom.extract`, no `rewrite`, no `template`), then tell the chart which keys inside it hold the username and password. The endpoint — host, port, database name — is not secret and stays in `values.yaml`.

```yaml
external_secrets:
  database:
    secretName: plane-rds        # the mirrored RDS secret
    usernameKey: username        # keys as they appear inside it
    passwordKey: password
  rabbitmq:
    secretName: plane-amazonmq
  redis:
    secretName: plane-elasticache
    passwordKey: password
  opensearch:
    secretName: plane-opensearch

env:
  pgdb_host: plane.abc123.eu-west-1.rds.amazonaws.com
  pgdb_port: '5432'
  pgdb_name: plane
  rabbitmq_host: b-1.plane.mq.eu-west-1.amazonaws.com
  rabbitmq_port: '5671'
  rabbitmq_ssl: true             # Amazon MQ refuses plaintext AMQP
  redis_host: plane.abc.cache.amazonaws.com
  redis_ssl: true                # ElastiCache with in-transit encryption
  opensearch_remote_url: https://search-plane.eu-west-1.es.amazonaws.com
```

The four services differ in what the credential looks like, so:

| Service | What the Secret holds | Endpoint values | Notes |
| --- | --- | --- | --- |
| **Postgres** (RDS, CloudSQL, Flexible Server) | `username`, `password` | `env.pgdb_host` / `pgdb_port` / `pgdb_name` | Works on every Plane release. |
| **RabbitMQ** (Amazon MQ) | `username`, `password` | `env.rabbitmq_host` / `rabbitmq_port` / `rabbitmq_vhost` | **Set `env.rabbitmq_ssl: true` and port `5671` for Amazon MQ** — it only accepts AMQPS. Works on every release; `rabbitmq_ssl` needs v3.2.0+. |
| **Redis** (ElastiCache, Memorystore, Azure Cache) | `password`; in Sentinel mode, an ACL username if you use one (`usernameKey`) | `env.redis_host` / `redis_port` / `redis_ssl` | Needs **planeVersion v3.2.0+**. For ElastiCache the AUTH token goes in the password key. For a Redis behind Sentinel see below. |
| **OpenSearch** | `username`, `password` | `env.opensearch_remote_url` | Remote domains only. On AWS, prefer leaving both unset so the pod's IAM role authenticates with SigV4. |

#### Bundled RabbitMQ with credentials from a Secret

`external_secrets.database` and `external_secrets.redis` describe a managed backend and fail the render next to `local_setup: true`. RabbitMQ does not: the bundled broker can read its user from the same Secret the applications read, so a cluster can keep the in-chart broker without a broker password in Helm values.

```yaml
services:
  rabbitmq:
    local_setup: true
external_secrets:
  rabbitmq:
    secretName: plane-rabbitmq   # {"username": "...", "password": "..."}, e.g. synced by ESO
```

- The RabbitMQ StatefulSet gets `RABBITMQ_DEFAULT_USER` / `RABBITMQ_DEFAULT_PASS` as `secretKeyRef`s to `usernameKey` / `passwordKey` of that Secret, and `RABBITMQ_DEFAULT_VHOST` from `vhostKey`, or `/` when that key isn't set, so the broker creates the vhost the clients use even if `rabbitmq_existingSecret` holds a different one. `<release>-rabbitmq-secrets` is not rendered, and `services.rabbitmq.default_user` / `default_password` are ignored.
- Every AMQP client (the Django family, silo, live, live-exporter) gets the usual `RABBITMQ_USER` / `RABBITMQ_PASSWORD` references and the in-cluster endpoint: `<release>-rabbitmq.<namespace>.svc.<cluster domain>`, port 5672 (`servicePort` when `assign_cluster_ip: true`), vhost `/`, no TLS. `env.rabbitmq_*` are ignored; `hostKey` / `portKey` / `vhostKey` still override. `AMQP_URL` is emptied as on the remote path. Plane AI gets the same `RABBITMQ_*` parts for its Celery broker (its `CELERY_BROKER_URL` stays empty) and no Redis settings.
- If `rabbitmq_existingSecret` is also set it stays mounted on the broker, but its `RABBITMQ_DEFAULT_USER` / `RABBITMQ_DEFAULT_PASS` are overridden; `helm upgrade` warns.

> **RabbitMQ applies `RABBITMQ_DEFAULT_USER` / `RABBITMQ_DEFAULT_PASS` / `RABBITMQ_DEFAULT_VHOST` only on first boot, when its data volume is empty.** After that users and vhosts live in the broker's database on the PVC, and changing the Secret changes nothing in the broker — the applications then authenticate with a credential the broker does not have. So:
>
> - **Switching an existing install** to `secretName`: store the credentials the broker already has (`plane` / `plane` unless `default_user` / `default_password` were changed, or whatever `rabbitmq_existingSecret` held), or create the new user in the broker first and then switch the Secret. Run inside the broker pod (`kubectl exec -it -n <namespace> <release>-rabbitmq-wl-0 -- sh`):
>
>   ```sh
>   rabbitmqctl add_user <user> <password>
>   rabbitmqctl set_user_tags <user> administrator
>   rabbitmqctl set_permissions -p / <user> ".*" ".*" ".*"
>   ```
>
>   With `vhostKey`, also create that vhost and use it in the permissions line: `rabbitmqctl add_vhost <vhost>`, then `rabbitmqctl set_permissions -p <vhost> <user> ".*" ".*" ".*"`.
> - **Rotating** the password: change it in the broker first (`rabbitmqctl change_password`), then in the secret store. The managed-backend rotation flow below does not apply to the bundled broker.

`rabbitmq_ssl` and `redis_ssl` exist because the discrete-parts path has no URL scheme to carry TLS — an `amqp://` URL says "plaintext" in the string itself, but a host and port do not. Without the flag, a mirrored Amazon MQ credential produces a plaintext connection that the broker rejects.

The chart then gives every Django workload `POSTGRES_USER` / `POSTGRES_PASSWORD` as `secretKeyRef` entries pointing straight at your mirrored Secret, with the endpoint as plain values. **The application composes its own connection URLs from those parts**, so a rotated password propagates without any URL being rewritten — in the chart, in the secret store, or anywhere else. Passwords are percent-encoded during composition, so generated passwords containing `@ : / #` are safe.

If your rotation secret happens to carry the endpoint too (RDS non-master rotation secrets include `host`, `port`, `dbname`), point the optional `hostKey` / `portKey` / `dbNameKey` at those keys and drop the `env.*` endpoint values.

Whenever one of these is set, the chart stops emitting the corresponding composed `DATABASE_URL` / `AMQP_URL` / `REDIS_URL` in its own Secrets — the application prefers a URL when one is present, so a stale URL would silently shadow the rotated credential. **If you also supply `app_env_existingSecret`, make sure it does not contain those URL keys.**

**Every service reads discrete parts from planeVersion v3.2.0 onward** — the Django family (api, external-api, worker, importer worker, beat-worker, webhook and automation consumers, outbox poller, migrator) plus silo, live and Plane AI. Below v3.2.0 only the Django family does; `helm upgrade` warns when your `planeVersion` predates the support you have configured.

Each workload receives only the credentials it uses. Live gets Redis and nothing else; silo gets Postgres, RabbitMQ and Redis but not OpenSearch; Plane AI gets its own `PLANE_PI_POSTGRES_*` and `FOLLOWER_POSTGRES_*` names plus RabbitMQ (its Celery broker) and OpenSearch, and no Redis.

Plane AI's two databases both come from the same `external_secrets.database` Secret, which is the shape this chart provisions (one managed instance, two databases). If yours have genuinely separate credentials, set `env.pi_envs.follower_postgres_uri` — it still takes precedence — or use `pi_api_env_existingSecret`.

For **planeVersion below v3.2.0**, supply silo/live/Plane AI DSNs through `silo_env_existingSecret` / `live_env_existingSecret` / `pi_api_env_existingSecret` and let ESO compose them with a `template` block (see `examples/external-secrets/`).

#### Redis Sentinel (bring your own)

Plane can connect to a Redis that sits behind Sentinel and is run by you. The chart does not deploy Sentinel, so `services.redis.local_setup` must be `false`, and `env.remote_redis_url` must be empty.

```yaml
services:
  redis:
    local_setup: false

external_secrets:
  redis:
    secretName: plane-redis           # optional; plain env.redis_password works too
    passwordKey: password             # data nodes
    sentinelPasswordKey: sentinel-password   # only if the sentinels need auth

env:
  redis_sentinels: "sentinel-0:26379,sentinel-1:26379,sentinel-2:26379"
  redis_sentinel_master: mymaster
  redis_ssl: false
```

Every Redis consumer except the MCP server (api, external-api, worker, importer worker, beat-worker, the consumers, outbox poller, migrator, search-index Job, live, live-exporter and silo) gets `REDIS_SENTINELS`, `REDIS_SENTINEL_MASTER`, `REDIS_DB`, `REDIS_SSL`, `REDIS_SSL_VERIFY`, and `REDIS_SENTINEL_SSL` / the usernames when set, as env entries. `REDIS_URL` is rendered empty. Passwords never go into a manifest or ConfigMap: with `external_secrets.redis` they are `secretKeyRef` entries, otherwise `env.redis_password` / `env.redis_sentinel_password` are written to each service's own Secret (`<release>-app-secrets`, `-live-secrets`, `-silo-secrets`). If you replace those Secrets with `*_env_existingSecret`, put `REDIS_PASSWORD` / `REDIS_SENTINEL_PASSWORD` in yours and leave `REDIS_URL` out or empty.

Before you switch:

- Sentinel mode needs `planeVersion` v5.0.0 or later. Older images ignore `REDIS_SENTINELS` and, with `REDIS_URL` empty, have no Redis; `helm install` warns about it.
- silo runs its delayed webhook tasks from Redis key-expiry events. It turns them on with `CONFIG SET` each time it connects, including after a failover. If Plane's Redis user can't run `CONFIG SET`, set `notify-keyspace-events` to include `E` and `x` in the config file of **every** data node; those tasks don't run on a node without it.
- The MCP server doesn't use Sentinel. With `services.mcp_server.enabled`, set `services.mcp_server.redis_url` to a Redis for its OAuth tokens (a database other than `env.redis_db`), with `services.mcp_server.redis_password` or `external_secrets.redis.mcpPasswordKey` if the URL has no password; the render fails without it. It gets none of the shared Redis or Sentinel settings. With `mcp_server_env_existingSecret`, put `REDIS_URL` (and `REDIS_PASSWORD`) in that Secret instead.
- Plane AI (pi) isn't part of Sentinel mode and gets no Redis settings: its Celery broker is RabbitMQ (the bundled one, `services.rabbitmq.external_rabbitmq_url` or `external_secrets.rabbitmq`), as for the rest of Plane.
- For TLS with verification against a private CA, set `env.redis_ssl_verify: true` and list the CA in `customCA`. The certificates on the data nodes and sentinels must match the addresses clients connect to: the hosts in `env.redis_sentinels`, and the address the sentinels report for the primary. Sentinels usually report an IP, so use IP SANs, or `sentinel announce-hostnames yes` with hostname certificates. This works on non-root installs too (see [Custom CA Certificates](#custom-ca-certificates)). A CA that can't be installed, such as a file that isn't a PEM certificate, logs a warning and the service still starts, so it shows up as TLS errors on Redis.

### 3. Shared signing keys in one Secret

`SECRET_KEY`, `AES_SECRET_KEY`, `LIVE_SERVER_SECRET_KEY`, `PI_INTERNAL_SECRET`, `SILO_HMAC_SECRET_KEY`, `CURSOR_WEBHOOK_SECRET` and `RUNNER_HMAC_SECRET_KEY` appear in up to four of the chart's Secrets, and several of them must match for the services to talk to each other. `external_secrets.app_keys_existingSecret` points all of them at a single Secret so they cannot drift:

```yaml
external_secrets:
  app_keys_existingSecret: plane-app-keys
```

The Secret should carry `SECRET_KEY`, `AES_SECRET_KEY`, `AES_SALT`, `LIVE_SERVER_SECRET_KEY`, `PI_INTERNAL_SECRET`, `SILO_HMAC_SECRET_KEY`, `CURSOR_WEBHOOK_SECRET`, and `RUNNER_HMAC_SECRET_KEY` when the runner is deployed. While it is set, the chart stops emitting those keys in its own Secrets. It is mounted last in `envFrom`, so it wins over a copy of the same key in one of the older `*_existingSecret` groups — don't define the same key in both.

The Secret must carry every key your deployment uses — a missing key is not a render error, just an absent env var. `SECRET_KEY` matters most: the API falls back to a per-pod random value when it is absent, so JWTs stop verifying across replicas and encrypted instance-configuration rows become unreadable, with no error. A missing `RUNNER_HMAC_SECRET_KEY` makes runner images after v4.0.1 exit at startup; the chart cannot see inside this Secret to catch it, so `helm upgrade` prints a reminder when the runner is enabled.

Do not also define any of these keys in one of the `*_existingSecret` groups. This Secret is mounted after them on every workload, so the duplicate is ignored — until `app_keys_existingSecret` is unset, when the stale copy silently becomes the live value. `helm upgrade` warns when it sees both set.

The trade-off: because it is one Secret, every service that mounts it sees all of its keys — the live server's pods get `SECRET_KEY` in their environment even though only the API uses it. These are all first-party Plane services in one namespace, so this is the same trust boundary the duplicated copies already shared. If you need the keys separated per service, keep using the per-group `*_existingSecret` mechanism and take on keeping the shared values in step yourself.

> **Never rotate `SECRET_KEY`, `AES_SECRET_KEY` or `AES_SALT` on a running instance.** `SECRET_KEY` derives the Fernet key that encrypts the instance-configuration rows (SMTP password, OAuth client secrets, LLM keys); the AES pair protects stored OAuth application secrets, MCP connections and desktop handoff tokens. Changing either makes existing ciphertext undecryptable, and the failure is silent — values come back empty. Keep them in a secret with no rotation schedule.

The chart ships **public example values** for all of these except `RUNNER_HMAC_SECRET_KEY`, which has none: the chart generates one per installation (see [Runner signing key](#runner-signing-key-chart-3120-and-later)). Set `env.requireExplicitSecrets: true` to make the render fail rather than fall back to the example values:

```yaml
env:
  requireExplicitSecrets: true
```

This will become the default in the next major version.

### 4. Picking up a rotated credential without downtime

A rotation only reaches a running pod if something restarts it. Install [Stakater Reloader](https://github.com/stakater/Reloader) and turn it on:

```yaml
services:
  api:
    annotations:
      reloader.stakater.com/auto: "true"
  worker:
    annotations:
      reloader.stakater.com/auto: "true"
```

Annotate the workloads that read the externally managed Secret. Reloader reads the annotation from the **workload** resource, and the chart emits `services.<name>.annotations` there, so it rolls that workload when any Secret or ConfigMap it references changes — including Secrets the chart does not render, which is exactly the External Secrets path. The chart does not set the annotation for you: which workloads should restart is a deployment decision, and the datastores generally should not.

The credential-consuming Deployments also get `maxUnavailable: 0` / `maxSurge: 1`, so the restart keeps full capacity.

The full chain: you rotate in the cloud → ESO syncs within its `refreshInterval` → Reloader rolls the pods.

**The gap to plan for.** Between the moment the credential changes on the server and the moment the new pods are up, connections opened with the old credential fail. Plane's Django services keep no persistent database connections, so that is every new request in the window. The window is roughly `refreshInterval + rollout time`.

To close it, rotate so that both the old and the new credential are valid at once:

- **Postgres** — keep two users (`plane_a`, `plane_b`) with identical grants. Rotate the password of the user that is *not* in use, point the cloud secret at that user, and let ESO + Reloader roll. The credential in use is never invalidated mid-flight. Existing sessions survive a password change in Postgres regardless.
- **RabbitMQ** — same shape: create the second user first, then switch the secret.
- **ElastiCache** — supports two simultaneously valid auth tokens natively; use that. For a plain Redis, set `refreshInterval: 30s` and accept a sub-minute window (the Django cache is configured with `IGNORE_EXCEPTIONS`, so cache reads degrade rather than error).
- **On AWS**, the alternative is the in-process path: `RDS_SECRET_ARN` / `AMAZONMQ_SECRET_ARN` / `ELASTICACHE_SECRET_ARN` (via `extraEnv`), where the app refreshes from Secrets Manager itself and no restart is needed at all.

Two things Reloader will not do: it ignores Jobs, so the migrator Job holds whatever credential it started with — don't rotate during an upgrade window, and re-run `helm upgrade` if a migration fails mid-rotation. And the bundled `local_setup` StatefulSets (postgres, rabbitmq, minio, opensearch) are outside all of this; rotation guidance assumes managed backends. A bundled RabbitMQ reading `external_secrets.rabbitmq` is no exception: it takes the Secret's user only on first boot, so change the password in the broker before the Secret (see [Bundled RabbitMQ with credentials from a Secret](#bundled-rabbitmq-with-credentials-from-a-secret)).

Separately, `helm upgrade` no longer restarts every workload unconditionally. Pods carry a `checksum/config` annotation instead of a timestamp, so an upgrade rolls only what actually changed. Argus follows the same rule since 3.13.1, with `checksum/argus-config` for its own settings; before that it restarted on every upgrade unless `global.deterministicRender` was set. Set `global.forceRedeploy: true` to get the old behaviour back.

**GitOps (ArgoCD, Flux, Fleet).** By default the migrator, Plane AI migrator, Argus migrator and MinIO bucket Jobs are named after the render time, so every render differs and the release never shows as in sync. Set `global.deterministicRender: true` to render identical manifests for identical values:

- Each of those Jobs is named after a hash of what it runs with, so it reruns only when that changes: the image, the rendered config (the MinIO bucket name included) or the chart version. Job specs are immutable, which is why a change produces a new name instead of an update.
- The chart cannot see values supplied through an `external_secrets.*_existingSecret`, so changing only those reruns no Job. Delete the Job to rerun it.
- A failed Job is not retried by rendering the same values again. Delete it (`kubectl delete job <name>`), or apply once with `global.forceRedeploy: true`, which still renames the Jobs on every render.

### 5. Switching an existing release over: delete the Secret Helm can no longer clean

When you set one of these hooks on a release that is already running, the chart stops
rendering the keys the hook replaces — and Helm does **not** remove them from the live
Secret. The chart's Secret templates write `stringData`, the API server stores `data`, and
the three-way merge patches a field the live object does not have. The old key survives.

For most groups that is untidy but harmless, because the replacement arrives as an explicit
`env` entry with a `secretKeyRef`, and an explicit `env` beats every `envFrom` source.

**Storage is the exception, and it fails in a way that looks like something else.** Turning
`services.minio.local_setup` off makes the chart omit `AWS_ACCESS_KEY_ID` so that boto3 walks
its credential chain and finds the pod's IAM identity. If the previous revision ran bundled
MinIO, its root credentials are still in `<release>-doc-store-secrets` — and a *present*
access key is found first in that chain, so every S3 call fails with
`InvalidClientTokenId` while `helm get manifest` shows a perfectly correct configuration.

Once, on the upgrade that switches storage over:

```sh
kubectl delete secret <release>-doc-store-secrets -n <namespace>
helm upgrade <release> plane/plane-enterprise -n <namespace> -f values.yaml
# then restart, because envFrom is read once at container start:
kubectl rollout restart deploy -n <namespace> -l app.kubernetes.io/instance=<release>
```

The rollout restart is not optional. A running pod keeps the environment it started with, so
the pods carry the old access key until they are replaced — which is why this can look like
it "did not work" after the Secret is already correct.

From chart 3.6.0 onward that Secret is rendered as base64 `data` rather than `stringData`, so
Helm can express the deletion and this stops recurring. The one-time cleanup above is still
needed for the upgrade that crosses into 3.6.0.

### 6. Settings managed in god-mode, not the environment

Instance settings — sign-in methods, Google/GitHub/GitLab/Gitea/OIDC/SAML/LDAP, SMTP (including its password), `LLM_API_KEY` and the other options on the god-mode admin pages — are managed in the god-mode admin UI by design and stored in the database. Environment variables do not configure them, so **rotating them through a Secret has no effect**: change them in god-mode.

Earlier chart versions documented `env.skip_env_var: '0'` for this. It never changed what the API reads, and it has been removed from `values.yaml`. If you set it, save those settings in god-mode first, then remove it: while it is set, worker, beat and the consumers read the environment instead of the database and can disagree with the API.

### AI providers, including Amazon Bedrock

`external_secrets.ai_providers_existingSecret` replaces the whole provider-key group —
`OPENAI_API_KEY`, `CLAUDE_API_KEY`, `GROQ_API_KEY`, `COHERE_API_KEY`, `CUSTOM_LLM_API_KEY` and
`AWS_BEARER_TOKEN_BEDROCK`. It is mounted with `envFrom`, so **any** key in that Secret reaches the
pi workloads and live: adding a provider is an edit in your secret store, not in this chart.

Which keys you actually need depends on what the model is, and the answer is less obvious than it
looks. `COHERE_API_KEY` and `BR_AWS_ACCESS_KEY_ID` are consumed only when pi *creates* an OpenSearch
ML connector (`python -m pi.manage init-embedding-model`), because the credential is stored inside
the connector. Point `services.pi.ai_providers.embedding_model.model_id` at a connector that already
exists and neither is read at all — the connector carries its own credential.

`services.pi.ai_providers.embedding_model.name` must name the model that `model_id` actually points
at. Getting this wrong is quiet: several registry entries share a dimension, so pi's dimension
consistency check passes, and the mismatch only shows up as failed embeddings at ingest — the
entries differ in `supports_batch` (Bedrock Titan accepts a single `inputText`, Cohere accepts
arrays) and in which credential they expect.

For Bedrock there are two shapes:

```yaml
# 1. Bedrock API key — a bearer token from the Bedrock console. botocore honours
#    AWS_BEARER_TOKEN_BEDROCK natively (>= 1.39), so no application support is needed.
services: { pi: { ai_providers: { bedrock: { enabled: true, api_key: 'ABSKQmVk...' } } } }

# 2. Keyless, preferred on AWS — no api_key at all, so boto3's chain reaches the pod's
#    IRSA / EKS Pod Identity credential and nothing is stored in the cluster.
services:
  pi:
    ai_providers:
      bedrock:
        enabled: true
        inference_profile_arn: 'arn:aws:bedrock:us-east-1:…:application-inference-profile/…'
```

The key is omitted rather than rendered empty when unset, for the reason that recurs throughout this
chart: an empty credential is *present*, and a present credential denies the chain its turn.

### Settings reference

| Setting | Default | Description |
| --- | :-: | --- |
| `serviceAccount.create` | true | Set `false` to reference a ServiceAccount managed outside the chart. |
| `serviceAccount.name` | | Defaults to `<release>-srv-account`. |
| `serviceAccount.annotations` | {} | Cloud workload-identity bindings (IRSA, GKE WI, Azure WI). |
| `serviceAccount.podLabels` | {} | Extra pod-template labels; Azure Workload Identity needs `azure.workload.identity/use: 'true'`. |
| `serviceAccount.cloudIdentity` | false | Declare that the ServiceAccount is bound to a cloud identity outside the chart (EKS Pod Identity, GKE Workload Identity). Renders nothing; lets `helm upgrade` warn about it. |
| `external_secrets.database.*` | | Postgres credentials from an existing Secret — see above. |
| `external_secrets.rabbitmq.*` | | RabbitMQ credentials from an existing Secret; remote broker or the bundled one (which then takes its first-boot user from it). |
| `external_secrets.redis.*` | | Redis password from an existing Secret (needs planeVersion v3.2.0+), plus optional `usernameKey`, `sentinelUsernameKey` and `sentinelPasswordKey` (Sentinel mode only). |
| `external_secrets.opensearch.*` | | OpenSearch username/password from an existing Secret; remote domains only. |
| `external_secrets.storage.*` | | S3-compatible, GCS or Azure Blob credentials from an existing Secret: `secretName`, `accessKeyIdKey`, `secretAccessKeyKey`, `gcsCredentialsJsonKey`, `azureConnectionStringKey` (AZURE on dev/Azurite only). Ignored with the bundled MinIO; on a cloud, prefer workload identity. |
| `external_secrets.silo_connectors_existingSecret` | | One Secret for every silo connector credential (Slack, GitHub, GitLab, Sentry, Bitbucket, HubSpot). The chart then renders none of the connector keys. |
| `env.rabbitmq_ssl` | false | Connect to RabbitMQ over TLS (`amqps`). Required by Amazon MQ. |
| `env.redis_ssl` | false | Connect to Redis over TLS (`rediss`). Required by ElastiCache with in-transit encryption and Azure Cache. |
| `env.redis_sentinels` | | Redis Sentinel mode (bring your own, needs planeVersion v5.0.0+); see [Redis Sentinel](#redis-sentinel-bring-your-own). |
| `external_secrets.app_keys_existingSecret` | | One Secret for the shared signing/encryption keys. |
| `external_secrets.ssl_token_existingSecret` | | DNS-01 API token for the cert-manager Issuer; must contain the key `api-token`. |
| `env.requireExplicitSecrets` | false | Fail the render instead of falling back to the chart's public example keys, or to the bundled MinIO's published root password (`services.minio.root_password`). Will default to `true` in the next major version. |
| `global.forceRedeploy` | false | Restart every workload on every `helm upgrade`, as versions before 3.1.0 did. Off means upgrades roll only what changed. |
| `global.deterministicRender` | false | Render identical manifests for identical values (for ArgoCD, Flux, Fleet): Job names come from a hash of the Job spec instead of the render time. |

### Provider examples

Ready-to-apply `ExternalSecret` manifests for AWS Secrets Manager, GCP Secret Manager and Azure Key Vault, plus a rotation runbook, are in [`examples/external-secrets/`](examples/external-secrets/).
### Observability (OpenTelemetry)

Opt-in OpenTelemetry (traces, logs and metrics) for the backend services. Nothing is
injected unless `observability.otel.enabled=true`.

When enabled, the chart renders a shared `<release>-otel-vars` ConfigMap and mounts it
via `envFrom` into `api`, `external-api`, `worker`, `worker-importers`, `beat-worker`,
`automation-consumer`, `agent-consumer`, `webhook-consumer`, `outbox-poller`, `silo`,
`live`, `live-exporter`, `space`, `pi-api`, `pi-beat` and `pi-worker`. Each workload also
gets an inline `OTEL_SERVICE_NAME` so it reports its own `service.name`. `web` and
`admin` are deliberately not wired — their only telemetry is browser tracing, which the
API serves to browsers from its instance config via the `frontend.*` keys below.

`observability.otel.headers` usually carries a collector ingestion credential, so it is
rendered into a `<release>-otel-secrets` Secret rather than the ConfigMap. Set
`external_secrets.otel_env_existingSecret` to supply `OTEL_EXPORTER_OTLP_HEADERS` from a
Secret you manage yourself (External Secrets Operator, Vault, sealed-secrets, ...).

| Setting                                |       Default        | Required | Description                                                                                                                                                                                                                                                     |
| -------------------------------------- | :------------------: | :------: | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| observability.otel.enabled             |        false         |          | Master switch. When `false` no OTel ConfigMap, Secret or env var is rendered at all.                                                                                                                                                                            |
| observability.otel.endpoint            |         `''`         |   Yes    | OTLP collector endpoint (required when enabled — the services skip OTel bootstrap without it). An `https://` endpoint uses secure gRPC.                                                                                                                          |
| observability.otel.protocol            |        `grpc`        |          | OTLP transport: `grpc` or `http/protobuf`.                                                                                                                                                                                                                      |
| observability.otel.headers             |         `''`         |          | Extra OTLP exporter headers as `k1=v1,k2=v2` (e.g. a collector ingestion key). Rendered into the `<release>-otel-secrets` Secret.                                                                                                                                |
| observability.otel.environment         |         `''`         |          | Deployment environment tag (e.g. `prod`, `staging`). Emitted by every service as the `deployment.environment.name` resource attribute, so cross-service environment filtering lines up.                                                                          |
| observability.otel.resourceAttributes  |         `''`         |          | Additional OTel resource attributes as `k1=v1,k2=v2`.                                                                                                                                                                                                           |
| observability.otel.debugConsole        |        false         |          | Also print spans to stdout. Debug only.                                                                                                                                                                                                                         |
| observability.otel.sampler             |     `always_on`      |          | Trace sampler. `always_on` exports every span the service sees and ignores an upstream `traceparent`'s sampling decision — use it for test/debug so browser-initiated POST traces aren't dropped. For production prefer `parentbased_traceidratio` with a ratio. |
| observability.otel.samplerArg          |       `'1.0'`        |          | Sampling ratio (0.0–1.0) for the ratio-based samplers. Ignored by `always_on`.                                                                                                                                                                                  |
| observability.otel.frontend.enabled    |        false         |          | Browser/client tracing for `web`, `admin` and `space`. Read only by the API, which serves it to browsers over its public instance endpoint. Takes effect only when `frontend.endpoint` is also set.                                                              |
| observability.otel.frontend.endpoint   |         `''`         |          | Public OTLP/HTTP endpoint the browser posts to. Must be internet-reachable and CORS-enabled for the Plane web origin; the client appends `/v1/traces`.                                                                                                           |
| observability.otel.frontend.headers    | `x-otlp-browser=1`   |          | Must be non-empty cross-origin: a header forces the browser exporter onto XHR instead of `navigator.sendBeacon`, which sends credentials and is rejected by CORS against a wildcard `Access-Control-Allow-Origin`. The value is arbitrary and public.            |

## External Secrets Config

The tables below document the whole-Secret replacement groups (`*_existingSecret`): when you set one, the chart skips rendering that Secret and every workload reads yours instead, so it must carry **all** the keys listed for that group.

> Prefer `external_secrets.database` / `rabbitmq` / `redis` for connection credentials (see above) — those need only the username and password your cloud secret already contains, and they rotate without recomposing a URL. `pgdb_existingSecret` and `rabbitmq_existingSecret` configure the **bundled** `local_setup` Postgres/RabbitMQ, not the application's connection to a managed one. For the bundled RabbitMQ, `external_secrets.rabbitmq.secretName` configures both sides from one Secret instead.
>
> `runner_env_existingSecret` (key: `RUNNER_HMAC_SECRET_KEY`) also exists and is honoured, alongside `ssl_token_existingSecret` (key: `api-token`, for the cert-manager DNS-01 issuer) and `dockerRegistry.existingSecret`.

To configure the external secrets for your application, you need to define specific environment variables for each secret category. Below is a list of the required secrets and their respective environment variables.

| Secret Name              | Env Var Name            | Required                                                        | Description                                 | Example Value                                                                                                                                                                                        |
| ------------------------ | :---------------------- | :-------------------------------------------------------------- | :------------------------------------------ | :--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| rabbitmq_existingSecret  | `RABBITMQ_DEFAULT_USER` | Required if `rabbitmq.local_setup=true`, unless `external_secrets.rabbitmq.secretName` is set | The default RabbitMQ user                   | `plane`                                                                                                                                                                                              |
|                          | `RABBITMQ_DEFAULT_PASS` | Required if `rabbitmq.local_setup=true`, unless `external_secrets.rabbitmq.secretName` is set | The default RabbitMQ password               | `plane`                                                                                                                                                                                              |
| pgdb_existingSecret      | `POSTGRES_PASSWORD`     | Required if `postgres.local_setup=true`                         | Password for PostgreSQL database            | `plane`                                                                                                                                                                                              |
|                          | `POSTGRES_DB`           | Required if `postgres.local_setup=true`                         | Name of the PostgreSQL database             | `plane`                                                                                                                                                                                              |
|                          | `POSTGRES_USER`         | Required if `postgres.local_setup=true`                         | PostgreSQL user                             | `plane`                                                                                                                                                                                              |
| opensearch_existingSecret | `OPENSEARCH_ENABLED`   | Yes                                                              | Flag to enable OpenSearch                    | `1` (enabled) or `0` (disabled)                                                                                                                                                                       |
|                          | `OPENSEARCH_URL`       | Required if OpenSearch is enabled                                | OpenSearch connection URL                    | **k8s service example**: `http://plane-opensearch.plane-ns.svc.cluster.local:9200` <br> <br> **external service example**: `https://your-opensearch-host:9200`                                        |
|                          | `OPENSEARCH_USERNAME`  | Required if OpenSearch is enabled                                | Username for OpenSearch                      | **local setup**: `plane` <br> <br> **remote setup**: `your_remote_username`                                                                                                                           |
|                          | `OPENSEARCH_PASSWORD`  | Required if OpenSearch is enabled                                | Password for OpenSearch                      | **local setup**: `Secure@Pass#123!%^&*` <br> <br> **remote setup**: `your_remote_password`                                                                                                            |
|                          | `OPENSEARCH_INITIAL_ADMIN_PASSWORD` | Required if `opensearch.local_setup=true` | Initial admin password for local OpenSearch  | `Secure@Pass#123!%^&*`                                                                                                                                                                                |
|                          | `OPENSEARCH_INDEX_PREFIX` | Optional                                                       | Prefix for OpenSearch indices                | `plane_`                                                                                                                                                                                              |
|                          | `OPENSEARCH_EMBEDDING_DIMENSION` | Optional                                                | Embedding vector dimension for OpenSearch    | `1536`                                                                                                                                                                                                |
| doc_store_existingSecret | `USE_MINIO`             | Yes                                                             | Flag to enable MinIO as the storage backend | `1`                                                                                                                                                                                                  |
|                          | `MINIO_ROOT_USER`       | Yes                                                             | MinIO root user                             | `admin`                                                                                                                                                                                              |
|                          | `MINIO_ROOT_PASSWORD`   | Yes                                                             | MinIO root password                         | `password`                                                                                                                                                                                           |
|                          | `AWS_ACCESS_KEY_ID`     | Yes                                                             | AWS Access Key ID                           | `your_aws_key`                                                                                                                                                                                       |
|                          | `AWS_SECRET_ACCESS_KEY` | Yes                                                             | AWS Secret Access Key                       | `your_aws_secret`                                                                                                                                                                                    |
|                          | `AWS_S3_BUCKET_NAME`    | Yes                                                             | AWS S3 Bucket Name                          | `your_bucket_name`                                                                                                                                                                                   |
|                          | `AWS_S3_ENDPOINT_URL`   | Yes                                                             | Endpoint URL for AWS S3 or MinIO            | `http://plane-minio.plane-ns.svc.cluster.local:9000`                                                                                                                                                 |
|                          | `AWS_REGION`            | Optional                                                        | AWS region where your S3 bucket is located  | `your_aws_region`                                                                                                                                                                                    |
|                          | `FILE_SIZE_LIMIT`       | Yes                                                             | Limit for file uploads in your system       | `5MB`                                                                                                                                                                                                |
| app_env_existingSecret   | `SECRET_KEY`            | Yes                                                             | Random secret key                           | `60gp0byfz2dvffa45cxl20p1scy9xbpf6d8c5y0geejgkyp1b5`                                                                                                                                                 |
|                          | `REDIS_URL`             | Yes, except in Sentinel mode (leave it out or empty there)      | Redis URL                                   | `redis://plane-redis.plane-ns.svc.cluster.local:6379/`                                                                                                                                               |
|                          | `REDIS_PASSWORD`        | Sentinel mode without `external_secrets.redis`, if the data nodes need auth | Password for the Redis data nodes | `your_redis_password` |
|                          | `REDIS_SENTINEL_PASSWORD` | Sentinel mode without `external_secrets.redis.sentinelPasswordKey`, if the sentinels need auth | Password for the sentinels | `your_sentinel_password` |
|                          | `DATABASE_URL`          | Yes                                                             | PostgreSQL connection URL                   | **k8s service example**: `postgresql://plane:plane@plane-pgdb.plane-ns.svc.cluster.local:5432/plane` <br> <br>**external service example**: `postgresql://username:password@your-db-host:5432/plane` |
|                          | `AMQP_URL`              | Yes                                                             | RabbitMQ connection URL                     | **k8s service example**: `amqp://plane:plane@plane-rabbitmq.plane-ns.svc.cluster.local:5672/` <br> <br> **external service example**: `amqp://username:password@your-rabbitmq-host:5672/`            |
| live_env_existingSecret  | `REDIS_URL`             | Yes, except in Sentinel mode (leave it out or empty there)      | Redis URL                                   | `redis://plane-redis.plane-ns.svc.cluster.local:6379/`                                                                                                                                               |
|                          | `REDIS_PASSWORD` / `REDIS_SENTINEL_PASSWORD` | Sentinel mode, as for `app_env_existingSecret` | Redis data-node / sentinel passwords | `your_redis_password` |
|                          | `AMQP_URL`              | Yes                                                             | RabbitMQ connection URL                     | **k8s service example**: `amqp://plane:plane@plane-rabbitmq.plane-ns.svc.cluster.local:5672/` <br> <br> **external service example**: `amqp://username:password@your-rabbitmq-host:5672/`            |
|                          | `LIVE_SERVER_SECRET_KEY` | Yes                                                            | Live server secret key                      | `htbqvBJAgpm9bzvf3r4urJer0ENReatceh`                                                                                                                                                                |
| silo_env_existingSecret  | `SILO_HMAC_SECRET_KEY`  | Yes                                                             | Silo HMAC secret Key                        | `<random-32-bit-string>`                                                                                                                                                                             |
|                          | `REDIS_URL`             | Yes, except in Sentinel mode (leave it out or empty there)      | Redis URL                                   | `redis://plane-redis.plane-ns.svc.cluster.local:6379/`                                                                                                                                               |
|                          | `REDIS_PASSWORD` / `REDIS_SENTINEL_PASSWORD` | Sentinel mode, as for `app_env_existingSecret` | Redis data-node / sentinel passwords | `your_redis_password` |
|                          | `DATABASE_URL`          | Yes                                                             | PostgreSQL connection URL                   | **k8s service example**: `postgresql://plane:plane@plane-pgdb.plane-ns.svc.cluster.local:5432/plane` <br> <br>**external service example**: `postgresql://username:password@your-db-host:5432/plane` |
|                          | `AMQP_URL`              | Yes                                                             | RabbitMQ connection URL                     | **k8s service example**: `amqp://plane:plane@plane-rabbitmq.plane-ns.svc.cluster.local:5672/` <br> <br> **external service example**: `amqp://username:password@your-rabbitmq-host:5672/`            |
|                          | `GITHUB_APP_NAME`       | required if `services.silo.connectors.github.enabled` is `true` | GitHub app name                             | `your_github_app_name`                                                                                                                                                                               |
|                          | `GITHUB_APP_ID`         | required if `services.silo.connectors.github.enabled` is `true` | GitHub app ID                               | `your_github_app_id`                                                                                                                                                                                 |
|                          | `GITHUB_CLIENT_ID`      | required if `services.silo.connectors.github.enabled` is `true` | GitHub client ID                            | `your_github_client_id`                                                                                                                                                                              |
|                          | `GITHUB_CLIENT_SECRET`  | required if `services.silo.connectors.github.enabled` is `true` | GitHub client secret key                    | `your_github_client_secret_key`                                                                                                                                                                      |
|                          | `GITHUB_PRIVATE_KEY`    | required if `services.silo.connectors.github.enabled` is `true` | GitHub private key                          | `your_github_private_key`                                                                                                                                                                            |
|                          | `SLACK_CLIENT_ID`       | required if `services.silo.connectors.slack.enabled` is `true`  | Slack client ID                             | `your_slack_client_id`                                                                                                                                                                               |
|                          | `SLACK_CLIENT_SECRET`   | required if `services.silo.connectors.slack.enabled` is `true`  | Slack client secret key                     | `your_slack_client_secret_key`                                                                                                                                                                       |
|                          | `SLACK_BASE_URL`        | required if `services.silo.connectors.slack.enabled` is `true`  | Base URL for the Slack API                  | `https://slack.com` (or your own value)                                                                                                                                                              |
|                          | `GITLAB_CLIENT_ID`      | required if `services.silo.connectors.gitlab.enabled` is `true` | GitLab client ID                            | `your_gitlab_client_id`                                                                                                                                                                              |
|                          | `GITLAB_CLIENT_SECRET`  | required if `services.silo.connectors.gitlab.enabled` is `true` | GitLab client secret key                    | `your_gitlab_client_secret_key`                                                                                                                                                                      |
|                          | `SENTRY_BASE_URL`       | required if `services.silo.connectors.sentry.enabled` is `true` | Sentry base URL                             | `your_sentry_base_url`                                                                                                                                                                               |
|                          | `SENTRY_CLIENT_ID`      | required if `services.silo.connectors.sentry.enabled` is `true` | Sentry client ID                            | `your_sentry_client_id`                                                                                                                                                                              |
|                          | `SENTRY_CLIENT_SECRET`  | required if `services.silo.connectors.sentry.enabled` is `true` | Sentry client secret key                    | `your_sentry_client_secret_key`                                                                                                                                                                      |
|                          | `SENTRY_INTEGRATION_SLUG` | required if `services.silo.connectors.sentry.enabled` is `true` | Sentry integration slug                   | `your_sentry_integration_slug`                                                                                                                                                                       |
|                          | `CURSOR_WEBHOOK_SECRET` | Yes                                                             | Webhook secret for the Cursor agent integration | `TTqazTcoBajYKzIAeIKFZeTX9czAoUsG` (or your own value)                                                                                                                                               |
| mcp_server_env_existingSecret | `REDIS_URL`         | Yes (if `services.mcp_server.enabled=true`, and Sentinel mode is on or `external_secrets.redis.secretName` is unset). In Sentinel mode it is the MCP server's own Redis | Redis URL for the MCP server's OAuth token store (`rediss://` for TLS) | `redis://plane-redis.plane-ns.svc.cluster.local:6379/`                                                                                                     |
|                          | `REDIS_PASSWORD`        | No (only for a `REDIS_URL` without a password) | Password for the MCP server's Redis | `your_redis_password` |
|                          | `PLANE_OAUTH_PROVIDER_CLIENT_ID` | Yes (if `services.mcp_server.enabled=true`)                | Plane OAuth application client ID                | `<client-id>`                                                                                                                                                                                        |
|                          | `PLANE_OAUTH_PROVIDER_CLIENT_SECRET` | Yes (if `services.mcp_server.enabled=true`)            | Plane OAuth application client secret          | `<client-secret>`                                                                                                                                                                                    |
|                          | `PLANE_OAUTH_PROVIDER_BASE_URL` | No (the chart derives it into the `<release>-mcp-server-vars` ConfigMap; set it here only to override) | Public URL the MCP server's OAuth endpoints are served on | `https://plane.example.com`                                                                                                                                                                          |
| argus_env_existingSecret | `ARGUS_DATABASE_URL`    | Yes (if `services.argus.enabled=true`)                          | Plane database DSN; Argus owns its own schema inside it | `postgresql://plane:plane@plane-pgdb.plane-ns.svc.cluster.local/plane`                                                                                                                       |
|                          | `ARGUS_CONTENT_DATABASE_URL` | Optional                                                   | Read replica for content scans; empty falls back to `ARGUS_DATABASE_URL` | `postgresql://plane:plane@your-read-replica:5432/plane`                                                                                                                      |
|                          | `ARGUS_FINGERPRINT_SECRET` | Yes (if `services.argus.enabled=true`)                       | HKDF master key for finding fingerprints, at least 32 characters and unique per deployment. Rotating it invalidates every stored fingerprint. | `<openssl rand -hex 32>`                                                                                                  |
|                          | `ARGUS_INTERNAL_SECRET` | Optional                                                        | Reserved for service-to-service routes (unused in v1) | `LgMZ9h1vNO4XMOCawFvy1Ux9OmItCQ0i`                                                                                                                                                                                                |
| pi_api_env_existingSecret   | `PLANE_PI_DATABASE_URL` | Yes (if `services.pi.enabled=true`)                             | PostgreSQL connection URL for Plane AI (PI) database   | **k8s service example**: `postgresql://plane:plane@plane-pgdb.plane-ns.svc.cluster.local/plane_pi` <br> <br>**external**: `postgresql://username:password@your-db-host:5432/plane_pi`                  |
|                          | `AMQP_URL`             | Yes (if `services.pi.enabled=true`)                             | RabbitMQ connection URL                     | **k8s service example**: `amqp://plane:plane@plane-rabbitmq.plane-ns.svc.cluster.local:5672/` <br> <br> **external**: `amqp://username:password@your-rabbitmq-host:5672/`                              |
|                          | `CELERY_BROKER_URL`    | No                                                              | Leave it out or empty: Plane AI (PI) reads it ahead of `AMQP_URL`, and its Celery broker is the RabbitMQ in `AMQP_URL`. A Redis URL here keeps Plane AI on Redis | (empty)                                                                                                                                               |
|                          | `AES_SECRET_KEY`       | Yes (if `services.pi.enabled=true`)                             | AES secret key for Plane AI (PI)                       | `dsOdt7YrvxsTIFJ37pOaEVvLxN8KGBCr` (or your own value)                                                                                                                                               |
|                          | `PI_INTERNAL_SECRET`   | Yes (if `services.pi.enabled=true`)                             | Internal secret used by Plane AI (PI) for OAuth and internal APIs     | `tyfvfqvBJAgpm9bzvf3r4urJer0Ehfdubk` (or your own value)                                                                                             |
|                          | `LIVE_SERVER_SECRET_KEY` | Yes (if `services.pi.enabled=true`)                           | Live server secret key. **Must match** the value used for the live service (`live_env_existingSecret` / `app_env_existingSecret`) | `htbqvBJAgpm9bzvf3r4urJer0ENReatceh` (or your own value)                                                                                             |
|                          | `OPENAI_API_KEY`       | required if `services.pi.ai_providers.openai.enabled` is `true` | OpenAI API key                              | `your_openai_api_key`                                                                                                                                                                                |
|                          | `CLAUDE_API_KEY`       | required if `services.pi.ai_providers.claude.enabled` is `true` | Claude API key                              | `your_claude_api_key`                                                                                                                                                                                |
|                          | `GROQ_API_KEY`         | required if `services.pi.ai_providers.groq.enabled` is `true`  | Groq API key                                 | `your_groq_api_key`                                                                                                                                                                                  |
|                          | `COHERE_API_KEY`       | Optional (empty if not using Cohere)                            | Cohere API key                              | `your_cohere_api_key`                                                                                                                                                                                |
|                          | `CUSTOM_LLM_API_KEY`   | required if `services.pi.ai_providers.custom_llm.enabled` is `true` | Custom LLM API key                       | `your_custom_llm_api_key`                                                                                                                                                                            |
|                          | `BR_AWS_SECRET_ACCESS_KEY` | required if `services.pi.ai_providers.embedding_model.enabled` is `true` | AWS secret for embedding model      | `your_aws_secret_access_key`                                                                                                                                                                         |
|                          | `BR_AWS_SESSION_TOKEN` | required if embedding model uses temporary credentials          | AWS session token for embedding model       | `your_aws_session_token`                                                                                                                                                                             |
| otel_env_existingSecret  | `OTEL_EXPORTER_OTLP_HEADERS` | Optional (only if `observability.otel.enabled=true`)      | OTLP exporter headers, e.g. a collector ingestion key. Leave `otel_env_existingSecret` blank to let the chart create this Secret from `observability.otel.headers`. | `x-api-key=your_collector_key`                                                                                                                                                                       |

## Custom Ingress Routes

If you are planning to use 3rd party ingress providers, here is the available route configuration

| Host                    |     Path     | Service                                 | Required                                                                    |
| ----------------------- | :----------: | --------------------------------------- | :-------------------------------------------------------------------------- |
| plane.example.com       |      /       | <http://plane-app-web.plane:3000>       | Yes                                                                         |
| plane.example.com       |  /spaces/\*  | <http://plane-app-space.plane:3000>     | Yes                                                                         |
| plane.example.com       | /god-mode/\* | <http://plane-app-admin.plane:3000>     | Yes                                                                         |
| plane.example.com       |   /live/\*   | <http://plane-app-live.plane:3000>      | Yes                                                                         |
| plane.example.com       |   /silo/\*   | <http://plane-app-silo.plane:3000>      | Yes (if `services.silo.enabled=true` )                                                                       |
| plane.example.com       |   /pi/\*     | <http://plane-app-pi-api.plane:8000>    | Yes (if `services.pi.enabled=true`)                                         |
| plane.example.com       |  /drawio/\*  | <http://plane-app-drawio.plane:8080>    | Yes (if `services.drawio.local_setup=true`; `/drawio` prefix stripped; exactly `/drawio` redirects to `/drawio/` on Traefik and nginx)      |
| plane.example.com       |  /argus/\*   | <http://plane-app-argus.plane:8100>     | Yes (if `services.argus.enabled=true`)                                      |
| plane.example.com       |   /mcp/\*    | <http://plane-app-mcp-server.plane:8211> | Yes (if `services.mcp_server.enabled=true`; `/mcp` is the default `services.mcp_server.path_prefix`, use your configured prefix) |
| plane.example.com       | /.well-known/oauth-protected-resource/mcp\* | <http://plane-app-mcp-server.plane:8211> | Yes (if `services.mcp_server.enabled=true`; OAuth discovery, path-inserted at the host root by MCP clients; `/mcp` follows `services.mcp_server.path_prefix`) |
| plane.example.com       | /.well-known/oauth-authorization-server/mcp\* | <http://plane-app-mcp-server.plane:8211> | Yes (if `services.mcp_server.enabled=true`; OAuth discovery, path-inserted at the host root by MCP clients; `/mcp` follows `services.mcp_server.path_prefix`) |
| plane.example.com       |   /api/\*    | <http://plane-app-api.plane:8000>       | Yes                                                                         |
| plane.example.com       |   /auth/\*   | <http://plane-app-api.plane:8000>       | Yes                                                                         |
| plane.example.com       |   /graphql/\*   | <http://plane-app-api.plane:8000>       | Yes                                                                         |
| plane.example.com       |   /marketplace/\*   | <http://plane-app-api.plane:8000>       | Yes                                                                         |
| plane.example.com       |   /dav/\*   | <http://plane-app-api.plane:8000>       | Yes (WebDAV for editing Microsoft Office attachments)                       |
| plane.example.com       | /uploads/\*  | <http://plane-app-minio.plane:9000>     | Yes (Only if using local setup)                                             |
| plane-minio.example.com |      /       | <http://plane-app-minio.plane:9090>     | (Optional) if using local setup, this will enable minio console access      |
| plane-mq.example.com    |      /       | <http://plane-app-rabbitmq.plane:15672> | (Optional) if using local setup, this will enable management console access |

## High Availability: PodDisruptionBudgets and pod spreading

Two settings decide whether losing a node is a blip or an outage: where the replicas are placed, and how
many of them Kubernetes may evict at once. Neither is on by default, and both need `replicas: 2` or more
to mean anything.

Full guide, including the verification steps: <https://developers.plane.so/self-hosting/govern/kubernetes-best-practices>

### PodDisruptionBudgets

A budget caps **voluntary** disruption — a node drain, a cluster upgrade, an autoscaler consolidation.
Without one, the eviction API can take every replica of a Deployment at once. It does not cover a node
crashing, an OOM kill, or a rolling update (those follow the Deployment's own `maxUnavailable`/`maxSurge`).

```yaml
# Chart-wide: a budget for every eligible workload that has 2+ replicas
podDisruptionBudget:
  enabled: true
  maxUnavailable: 1
  unhealthyPodEvictionPolicy: AlwaysAllow # k8s >= 1.27; keeps a crashlooping pod from blocking a drain

services:
  worker:
    replicas: 6
    podDisruptionBudget: # per-workload override, merged key by key
      maxUnavailable: 2
```

| Key                          | Default | Notes                                                                       |
| ---------------------------- | ------- | --------------------------------------------------------------------------- |
| `enabled`                    | `false` | Chart-wide switch; override per workload under `services.<svc>`              |
| `maxUnavailable`             | `1`     | Preferred. Degrades to a no-op if the workload is scaled back to 1 replica   |
| `minAvailable`               | unset   | Mutually exclusive with `maxUnavailable` — setting both fails the render     |
| `unhealthyPodEvictionPolicy` | unset   | `AlwaysAllow` lets a drain evict not-Ready pods while the budget is at limit |

Budgets are rendered only for the stateless, horizontally-scalable workloads. Single-replica workloads
(`beatworker`, `pi_beat_worker`, `argus`, the migration Jobs) and the in-chart stateful services
are excluded by design: with no second copy a budget cannot protect anything, it can only block the drain.
Requesting one for them **fails the render with an explanation**. An eligible workload still at `replicas: 1`
is skipped silently, so the chart-wide switch stays a safe one-line change.

### Spreading pods across zones and nodes

```yaml
services:
  api:
    replicas: 3
    topologySpreadConstraints:
      - topologyKey: kubernetes.io/hostname # never two replicas on one node
        whenUnsatisfiable: DoNotSchedule
      - topologyKey: topology.kubernetes.io/zone # prefer an even spread across AZs
        whenUnsatisfiable: ScheduleAnyway
```

Only `topologyKey` is required. `maxSkew` defaults to `1`, `whenUnsatisfiable` to `ScheduleAnyway`, and the
`labelSelector` is filled in with the workload's own `app.name` label — a constraint whose selector matches
nothing is satisfied by every placement, so having the chart write it removes the failure mode. `minDomains`,
`nodeAffinityPolicy`, `nodeTaintsPolicy` and `matchLabelKeys` are passed through if set.

`DoNotSchedule` guarantees the spread but needs at least as many schedulable nodes as replicas, or pods sit
`Pending`. On small or just-in-time-provisioned clusters, use `ScheduleAnyway` for the hostname rule too.
