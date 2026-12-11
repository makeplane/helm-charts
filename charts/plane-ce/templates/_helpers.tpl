{{- define "imagePullSecret" }}
{{- printf "{\"auths\":{\"%s\":{\"username\":\"%s\",\"password\":\"%s\"}}}" .Values.dockerRegistry.host .Values.dockerRegistry.loginid .Values.dockerRegistry.password | b64enc }}
{{- end }}

{{- define "plane.podScheduling" -}}
  {{- with .nodeSelector }} 
      nodeSelector: {{ toYaml . | nindent 8 }}
  {{- end }}
  {{- with .tolerations }}
      tolerations: {{ toYaml . | nindent 8 }}
  {{- end }}
  {{- with .affinity }}
      affinity: {{ toYaml . | nindent 8 }}
  {{- end }}
{{- end }}

{{/*
Chart name and version, sanitized for use as the `helm.sh/chart` label value.
*/}}
{{- define "plane.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Standard Kubernetes recommended labels shared by every resource the chart renders.
These are additive metadata labels only; they are intentionally kept out of
spec.selector/matchLabels (which stay on the immutable `app.name` label) so that
upgrading an existing release never tries to mutate an immutable selector.
Call with the root context, e.g. {{ include "plane.commonLabels" $ }}
*/}}
{{- define "plane.commonLabels" -}}
helm.sh/chart: {{ include "plane.chart" . }}
app.kubernetes.io/name: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- with .Chart.AppVersion }}
app.kubernetes.io/version: {{ . | quote }}
{{- end }}
{{- end -}}

{{/*
Render a resource's `labels` and `annotations` metadata.
Always emits the standard recommended labels (see plane.commonLabels) and merges
any per-component labels supplied under the component's `labels` value. Per-component
annotations are emitted when present.
Call with a dict carrying the root context and the component values:
  {{ include "plane.labelsAndAnnotations" (dict "context" $ "values" .Values.api) }}
*/}}
{{- define "plane.labelsAndAnnotations" }}
  labels:
    {{- include "plane.commonLabels" .context | nindent 4 }}
    {{- with .values.labels }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
  {{- with .values.annotations }}
  annotations: {{ toYaml . | nindent 4 }}
  {{- end }}
{{- end }}
{{/*
Returns "true" when THIS CHART has a TLS Secret to point an ingress at: either
the user supplied one via ssl.tls_secret_name, or cert-manager is set up to mint
one (ssl.generateCerts + ssl.createIssuer, which is what gates
templates/certs/certs.yaml).

Gates the `tls:` blocks and the Traefik entrypoint. Never widen this to cover
externally-terminated TLS -- referencing a Secret that nothing creates is the
bug this helper exists to stop: Traefik answers such a handshake with its
built-in self-signed certificate and logs nothing.
*/}}
{{- define "plane.chartManagedCert" -}}
  {{- if or .Values.ssl.tls_secret_name (and .Values.ssl.generateCerts .Values.ssl.createIssuer) -}}
    true
  {{- end -}}
{{- end -}}

{{/*
Returns "true" when users reach Plane over https://, whoever terminates it.

That is either a chart-managed certificate, or ssl.externalTermination for TLS
handled in front of Plane -- a cloud load balancer, Cloudflare, a service mesh,
or a Traefik entrypoint with its own certificate (`websecure.http.tls=true`).
The chart owns no Secret in that second case, so this must NOT be used to emit a
`tls:` block; use plane.chartManagedCert for that.

Drives ONLY the scheme of the self-referential URLs handed to the app (WEB_URL).

Deliberately NOT the Traefik entrypoint. "Users are on https" says nothing about
which entrypoint traffic arrives on: an upstream terminator (ALB, NLB TLS
listener, Cloudflare) forwards cleartext, which lands on `web`, while a Traefik
entrypoint carrying its own certificate lands on `websecure`. Those need
opposite entrypoints from the same value, so the entrypoint derives from
plane.chartManagedCert instead and ingress.traefik.entryPoints overrides it.
*/}}
{{- define "plane.tlsEnabled" -}}
  {{- if or (eq (include "plane.chartManagedCert" .) "true") .Values.ssl.externalTermination -}}
    true
  {{- end -}}
{{- end -}}

{{/*
Traefik entrypoint names for the IngressRoutes.

Honours an explicit ingress.traefik.entryPoints override (some clusters rename
the defaults, and it is the way to select `websecure` when Traefik's own
entrypoint terminates TLS); otherwise derives them from whether THIS CHART
terminates TLS, so an install with SSL left off is reachable over plain HTTP
instead of serving Traefik's fallback self-signed certificate.

Keyed on plane.chartManagedCert, NOT plane.tlsEnabled: with TLS terminated
upstream the chart must still bind `web`, because the terminator forwards
cleartext and a route attached only to `websecure` would never match it.

An empty value is the "derive it" sentinel, never a literal empty list -- the
CRD requires at least one entrypoint. A bare string is accepted and wrapped into
a single-item list, since `--set ingress.traefik.entryPoints=websecure` yields a
scalar and would otherwise render a list-less mapping the CRD rejects.
Caller must nindent to the correct depth.
*/}}
{{- define "plane.traefikEntryPoints" -}}
  {{- with .Values.ingress.traefik.entryPoints -}}
    {{- if kindIs "string" . -}}
      {{- toYaml (list .) -}}
    {{- else -}}
      {{- toYaml . -}}
    {{- end -}}
  {{- else -}}
    {{- if eq (include "plane.chartManagedCert" $) "true" -}}
- websecure
    {{- else -}}
- web
    {{- end -}}
  {{- end -}}
{{- end -}}

{{/*
================================================================================
ServiceAccount and cloud identity
================================================================================
*/}}

{{/*
Name of the ServiceAccount every workload runs as. Defaults to the release-scoped
account the chart creates; override to run as one you manage yourself (created by
Terraform or Crossplane, already bound to a cloud IAM role, or the target of an EKS Pod
Identity association).
*/}}
{{- define "plane.serviceAccountName" -}}
{{- .Values.serviceAccount.name | default (printf "%s-srv-account" .Release.Name) -}}
{{- end -}}

{{/*
Returns "true" when the chart should render the ServiceAccount itself. Skipped when it
is managed outside the chart and only referenced here.
*/}}
{{- define "plane.createServiceAccount" -}}
{{- if .Values.serviceAccount.create -}}
true
{{- end -}}
{{- end -}}

{{/*
Pod-template labels some workload-identity implementations require — Azure Workload
Identity needs azure.workload.identity/use on the pod. Indentation is baked in for the
pod-template label position, so call it bare.
*/}}
{{- define "plane.serviceAccountPodLabels" -}}
{{- with .Values.serviceAccount.podLabels }}
{{- toYaml . | nindent 8 }}
{{- end }}
{{- end -}}

{{/*
================================================================================
Externalized secrets
================================================================================
*/}}

{{/*
Resolve a secret value with an optional insecure fallback.

Returns .value when set; otherwise fails the render when env.requireExplicitSecrets is
true, and falls back when it is false (the historical behaviour, kept so existing
installs keep working). The fallbacks this chart ships are PUBLIC CONSTANTS — any real
install must supply its own.

Call with: (dict "context" $ "name" "env.secret_key" "value" .Values.env.secret_key "fallback" "...")
*/}}
{{- define "plane.secretValue" -}}
{{- if .value -}}
{{- .value -}}
{{- else if .context.Values.env.requireExplicitSecrets -}}
{{- required (printf "%s has no value. Set it in values.yaml, supply it through external_secrets.app_keys_existingSecret, or set env.requireExplicitSecrets=false to fall back to the chart's insecure default." .name) nil -}}
{{- else -}}
{{- .fallback -}}
{{- end -}}
{{- end -}}

{{/*
Root password of the bundled MinIO, rendered into <release>-doc-store-secrets as
MINIO_ROOT_PASSWORD and as the app's AWS_SECRET_ACCESS_KEY. Resolved once per render:
the Secret and the checksums of the MinIO pod and the api-family pods include
doc-store.yaml, and they must all see the same value.

Charts before 1.9.3 rendered the published value "password" when none was set, and the
ingress exposes MinIO's S3 API under /<docstore_bucket>, so that login works from
outside the cluster. Every published version keeps the login in this same Secret.

An upgrade never changes a login the release already has. Anything outside the chart
may use it (backup jobs, scripts, the console under ingress.minioHost), so only the
operator rotates it, by setting minio.root_password. NOTES.txt warns while it is "password".

In order:
  1. minio.root_password, when set.
  2. The value already in <release>-doc-store-secrets.
  3. A new random password, which the Secret then keeps for the next upgrade:
     - on an upgrade whose Secret exists without one. Every published chart writes the
       key whenever MinIO is bundled, so the release had no bundled MinIO (it is
       switching from external S3 or GCS) and nothing can be using a login yet;
     - on a first install (.Release.IsInstall), when this render reaches the cluster.
       Probes, in order: the kube-root-ca.crt ConfigMap Kubernetes publishes into every
       namespace (needs only `get configmaps` in the release namespace, which the
       chart's installer has); then, only if that finds nothing, the kube-system
       Namespace. The second covers `helm install --create-namespace`, which renders
       before it creates the namespace. Helm does not catch lookup errors, so an
       installer that may create namespaces but not get the kube-system Namespace
       fails the install here and must set minio.root_password. Without cluster access both probes
       return nothing, so helm template and GitOps renders stay deterministic.
  4. Otherwise fail under env.requireExplicitSecrets, as plane.runnerHmacResolve does,
     and else render the old "password", as earlier charts did: renders without
     cluster access (helm template, --dry-run=client, GitOps), where a random value
     would change on every render, and an upgrade whose Secret is missing (moving off
     doc_store_existingSecret).

Result: .Values._planeMinioPassword = dict "value" <password> "source" values|existing|generated|default
Call with the root context.
*/}}
{{- define "plane.minioPasswordResolve" -}}
{{- if not (hasKey .Values "_planeMinioPassword") -}}
{{- $value := toString (.Values.minio.root_password | default "") -}}
{{- $source := "values" -}}
{{- if not $value -}}
{{- $existing := lookup "v1" "Secret" .Release.Namespace (printf "%s-doc-store-secrets" .Release.Name) -}}
{{- $value = get (get $existing "data" | default dict) "MINIO_ROOT_PASSWORD" | default "" | b64dec -}}
{{- $source = "existing" -}}
{{- if not $value -}}
{{- /* Cluster reachable? Nested ifs, not `or`: Go templates before 1.18 evaluate every
       argument of `or`, and a lookup the installer may not make fails the render. */ -}}
{{- $reachable := $existing -}}
{{- if and .Release.IsInstall (not $reachable) -}}
{{- $reachable = lookup "v1" "ConfigMap" .Release.Namespace "kube-root-ca.crt" -}}
{{- end -}}
{{- if and .Release.IsInstall (not $reachable) -}}
{{- $reachable = lookup "v1" "Namespace" "" "kube-system" -}}
{{- end -}}
{{- if or $existing (and .Release.IsInstall $reachable) -}}
{{- $value = randAlphaNum 40 -}}
{{- $source = "generated" -}}
{{- else if .Values.env.requireExplicitSecrets -}}
{{- fail (printf `
env.requireExplicitSecrets is on and the bundled MinIO has no root password.

This render found none to keep and cannot generate one: it has no cluster access
(helm template, --dry-run=client and GitOps renderers), or %[1]s-doc-store-secrets
is missing on an upgrade. Without the flag it would render the published default
"password", which works from outside the cluster through the ingress.

Set %[2]s (at most 40 characters), for example:

  openssl rand -hex 20

To keep the login a running release already has, set it to MINIO_ROOT_PASSWORD from
Secret %[1]s-doc-store-secrets instead. Changing it on a running install is safe:
MinIO restarts with the new value and keeps every file.
` .Release.Name "minio.root_password") -}}
{{- else -}}
{{- $value = "password" -}}
{{- $source = "default" -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $_ := set .Values "_planeMinioPassword" (dict "value" $value "source" $source) -}}
{{- end -}}
{{- end -}}

{{/*
"true" when the bundled MinIO serves files to anonymous clients by path
(minio.anonymous_object_read, default true). hasKey, not `default`: `default` treats an
explicit false as unset.
*/}}
{{- define "plane.minioAnonymousObjectRead" -}}
{{- if or (not (hasKey .Values.minio "anonymous_object_read")) .Values.minio.anonymous_object_read -}}
true
{{- end -}}
{{- end -}}

{{/*
envFrom entry for the Secret carrying the shared signing keys (SECRET_KEY,
LIVE_SERVER_SECRET_KEY). Renders nothing unless
external_secrets.app_keys_existingSecret is set.

These keys are duplicated across the app and live Secrets and must agree for the two to
talk to each other, so pointing both at one Secret makes that agreement structural.
While it is set the chart emits neither key itself.

SECRET_KEY additionally derives the key that encrypts the instance-configuration rows,
so it must never be rotated on a running instance.

Indentation is baked in for the container envFrom position, so call it bare.
*/}}
{{- define "plane.appKeysSecretRef" -}}
{{- with .Values.external_secrets.app_keys_existingSecret }}
          - secretRef:
              name: {{ . }}
              optional: false
{{- end }}
{{- end -}}

{{/*
Returns "true" when object-storage credentials come from an externally managed Secret.
Never true while the bundled MinIO is deployed, which supplies its own.
*/}}
{{- define "plane.externalStorage" -}}
{{- if and .Values.external_secrets.storage.secretName (not .Values.minio.local_setup) -}}
true
{{- end -}}
{{- end -}}

{{/*
Emit one env entry sourced from a key inside an externally managed Secret.
Emits a leading newline so call sites can use a left-trim marker without swallowing the
separator from the previous entry.
*/}}
{{- define "plane.secretKeyEnv" }}
- name: {{ .name }}
  valueFrom:
    secretKeyRef:
      name: {{ .secret }}
      key: {{ .key }}
{{- end -}}

{{/*
Object-storage credentials as explicit env entries, which win over envFrom.

On a cloud, prefer a pod identity and leave this unset: with env.aws_access_key empty
the chart omits those variables entirely, which is what lets the SDK credential chain
reach the pod's role. Use this for an S3-compatible backend with no workload identity.

Caller must indent to the correct depth (env list items).
*/}}
{{- define "plane.storageCredsEnv" -}}
{{- $st := .Values.external_secrets.storage -}}
{{- if include "plane.externalStorage" . }}
{{- with $st.accessKeyIdKey }}
{{- include "plane.secretKeyEnv" (dict "name" "AWS_ACCESS_KEY_ID" "secret" $st.secretName "key" .) }}
{{- end }}
{{- with $st.secretAccessKeyKey }}
{{- include "plane.secretKeyEnv" (dict "name" "AWS_SECRET_ACCESS_KEY" "secret" $st.secretName "key" .) }}
{{- end }}
{{- end }}
{{- end -}}

{{/*
Pod-template annotations that decide when `helm upgrade` restarts a workload.

  checksum/config  sha256 of the rendered config templates this workload reads, so a change to
                   them restarts it and an upgrade that changes nothing it reads does not.
  timestamp        a new value on every render, restarting the workload on every upgrade.
                   Rendered when rolloutOnUpgrade is "always", or "auto" with an unpinned image
                   whose tag is not a release version -- see rolloutOnUpgrade in values.yaml.

The call site owns the `annotations:` key, so a workload with nothing to annotate renders none:

  {{- with include "plane-ce.rolloutAnnotations" (dict "ctx" $ "image" $image "configs" (list "config-secrets/<file>.yaml")) }}
      annotations:
        {{- . | nindent 8 }}
      {{- end }}
*/}}
{{- define "plane-ce.rolloutAnnotations" -}}
{{- $ctx := .ctx -}}
{{- $mode := toString ($ctx.Values.rolloutOnUpgrade | default "auto") -}}
{{- if not (has $mode (list "auto" "always" "never")) -}}
{{- fail (printf "rolloutOnUpgrade is %q; it must be auto, always or never." $mode) -}}
{{- end -}}
{{- $sums := list -}}
{{- range .configs -}}
{{- $sums = append $sums (include (print $ctx.Template.BasePath "/" .) $ctx | sha256sum) -}}
{{- end -}}
{{- $out := list -}}
{{- if $sums -}}
{{- $out = append $out (printf "checksum/config: %s" (join "," $sums | sha256sum | quote)) -}}
{{- end -}}
{{- $tag := .tag | default "" | toString -}}
{{- $digest := "" -}}
{{- if .image -}}
{{- $parsed := fromJson (include "plane.imageParse" .image) -}}
{{- $tag = $parsed.tag -}}
{{- $digest = $parsed.digest -}}
{{- end -}}
{{- if or (eq $mode "always") (and (eq $mode "auto") (not $digest) (not (regexMatch "^v?[0-9]+\\.[0-9]+" $tag))) -}}
{{- $out = append $out (printf "timestamp: %s" (now | quote)) -}}
{{- end -}}
{{- join "\n" $out -}}
{{- end -}}

{{/*
A Plane app image, tagged planeVersion; see plane.imageRef for the rest.
  {{ include "plane.image" (dict "image" .Values.api.image "default" "artifacts.plane.so/makeplane/plane-backend" "root" $) }}
*/}}
{{- define "plane.image" -}}
{{- include "plane.imageRef" (dict "image" .image "default" .default "tag" (toString .root.Values.planeVersion) "root" .root) -}}
{{- end -}}

{{/*
Split "[registry/]repo[:tag][@digest]" into JSON {repo, tag, digest}; repo keeps any registry.
*/}}
{{- define "plane.imageParse" -}}
{{- $s := toString . -}}
{{- $digest := "" -}}
{{- if contains "@" $s -}}
{{- $digest = splitList "@" $s | rest | join "@" -}}
{{- $s = splitList "@" $s | first -}}
{{- end -}}
{{- $segs := splitList "/" $s -}}
{{- $last := last $segs -}}
{{- $tag := "" -}}
{{- if contains ":" $last -}}
{{- $tag = splitList ":" $last | rest | join ":" -}}
{{- $s = append (initial $segs) (splitList ":" $last | first) | join "/" -}}
{{- end -}}
{{- dict "repo" $s "tag" $tag "digest" $digest | toJson -}}
{{- end -}}

{{/*
Image reference from a string or a {registry, repository, tag, digest} block (.image), falling
back to .default and .tag. global.imageRegistry replaces Docker Hub unless the block sets a registry.
*/}}
{{- define "plane.imageRef" -}}
{{- $img := .image -}}
{{- $key := .key | default "image" -}}
{{- $def := fromJson (include "plane.imageParse" (.default | default "")) -}}
{{- $repo := "" -}}{{- $tag := "" -}}{{- $digest := "" -}}{{- $pinned := false -}}
{{- if kindIs "map" $img -}}
{{- $reg := $img.registry | default "" | toString | trimSuffix "/" -}}
{{- $repo = $img.repository | default "" | toString -}}
{{- $tag = $img.tag | default "" | toString -}}
{{- $digest = $img.digest | default "" | toString -}}
{{- $fromDefault := false -}}
{{- if not $repo -}}
{{- if not $def.repo -}}
{{- fail (printf "%s: an image block needs repository (and tag or digest)." $key) -}}
{{- end -}}
{{- $repo = $def.repo -}}
{{- $fromDefault = true -}}
{{- end -}}
{{- if $reg -}}
{{- if $fromDefault -}}
{{- $dsegs := splitList "/" $repo -}}
{{- $dfirst := first $dsegs -}}
{{- if and (gt (len $dsegs) 1) (or (contains "." $dfirst) (contains ":" $dfirst) (eq $dfirst "localhost")) -}}
{{- $repo = rest $dsegs | join "/" -}}
{{- end -}}
{{- end -}}
{{- $repo = printf "%s/%s" $reg $repo -}}
{{- $pinned = true -}}
{{- end -}}
{{- if and (not $tag) (not $digest) (not .tag) -}}
{{- if $def.tag -}}
{{- $tag = $def.tag -}}
{{- else if not $fromDefault -}}
{{- fail (printf "%s: an image block needs tag or digest." $key) -}}
{{- end -}}
{{- end -}}
{{- else -}}
{{- $p := fromJson (include "plane.imageParse" ($img | default .default | default "")) -}}
{{- $repo = $p.repo -}}{{- $tag = $p.tag -}}{{- $digest = $p.digest -}}
{{- end -}}
{{- $tag = $tag | default .tag | default "" -}}
{{- $mirror := (.root.Values.global | default dict).imageRegistry | default "" | toString | trimSuffix "/" -}}
{{- if and $mirror (not $pinned) $repo -}}
{{- $segs := splitList "/" $repo -}}
{{- $first := first $segs -}}
{{- $hasReg := and (gt (len $segs) 1) (or (contains "." $first) (contains ":" $first) (eq $first "localhost")) -}}
{{- if or (not $hasReg) (has $first (list "docker.io" "index.docker.io" "registry-1.docker.io")) -}}
{{- $path := ternary (rest $segs) $segs $hasReg -}}
{{- if eq (len $path) 1 -}}
{{- $path = prepend $path "library" -}}
{{- end -}}
{{- $repo = printf "%s/%s" $mirror (join "/" $path) -}}
{{- end -}}
{{- end -}}
{{- $repo -}}{{- if $tag -}}:{{ $tag }}{{- end -}}{{- if $digest -}}@{{ $digest }}{{- end -}}
{{- end -}}
