{{- define "imagePullSecret" }}
{{- printf "{\"auths\":{\"%s\":{\"username\":\"%s\",\"password\":\"%s\"}}}" .Values.dockerRegistry.registry .Values.dockerRegistry.loginid .Values.dockerRegistry.password | b64enc }}
{{- end }}

{{- define "hashString" -}}
{{- printf "%s%s%s%s" .Values.license.licenseServer .Values.license.licenseDomain .Release.Namespace .Release.Name | sha256sum  -}}
{{- end -}}

{{/*
The stateless, horizontally-scalable workloads, as a map of
  <values key under .Values.services>: <the suffix of its app.name pod label>

Both halves are needed because neither can be derived from the other: `email_service` renders a
pod labelled `email-app`, `pi` renders `pi-api`, and the rest merely swap underscores for dashes.
Consumed by templates/pdb.yaml (which workloads may have a PodDisruptionBudget) and by
validations.yaml (which workloads may not). Keep it in sync when a workload is added or renamed.

Deliberately EXCLUDED, and not by oversight:
  beatworker, pi_beat_worker, argus           Tier-2 singletons -- one replica by design, so a
                                              budget has no second copy to protect and a spread
                                              constraint has nothing to spread
  postgres, redis, rabbitmq, opensearch,      Tier-3 in-chart stateful -- single replica on RWO
  minio                                       volumes; use managed services for HA instead
  migrator, pi-migrator, storage_migration    run-once Jobs
*/}}
{{- define "plane.pdbEligible" -}}
api: api
web: web
space: space
admin: admin
live: live
live_exporter: live-exporter
worker: worker
worker_importers: worker-importers
silo: silo
email_service: email-app
external_api: external-api
outbox_poller: outbox-poller
automation_consumer: automation-consumer
webhook_consumer: webhook-consumer
agent_consumer: agent-consumer
pi: pi-api
pi_worker: pi-worker
runner: runner
iframely: iframely
drawio: drawio
docs: docs
{{- end }}

{{/*
topologySpreadConstraints for one workload. Place inside spec.template.spec, beside
plane.podScheduling, and call with the service values, the workload's app.name suffix and the
root context:

  {{- include "plane.podSpread" (dict "svc" .Values.services.api "app" "api" "root" .) }}

WHY THIS EXISTS SEPARATELY from the `affinity` passthrough: podAntiAffinity can express "keep
these apart", but it is all-or-nothing per topology domain -- a hard rule needs one node per
replica or pods sit Pending, and a soft rule gives no control over how uneven the spread may
get. topologySpreadConstraints says the thing you actually mean: at most `maxSkew` difference
between domains, and what to do when that cannot be met.

The labelSelector is filled in for you with this workload's own `app.name`, because getting it
wrong is silent -- a constraint whose selector matches nothing is satisfied by every placement.
Pass an explicit `labelSelector` only to spread against something other than the workload
itself.

Anything the API supports may be set per constraint; only topologyKey is required. maxSkew
defaults to 1 and whenUnsatisfiable to ScheduleAnyway, the pair that spreads without ever
leaving a pod unschedulable.
*/}}
{{- define "plane.podSpread" -}}
{{- $app := printf "%s-%s-%s" .root.Release.Namespace .root.Release.Name .app -}}
{{- with (.svc | default dict).topologySpreadConstraints }}
      topologySpreadConstraints:
        {{- range . }}
        - topologyKey: {{ required "topologySpreadConstraints[] needs a topologyKey (e.g. topology.kubernetes.io/zone or kubernetes.io/hostname)" .topologyKey | quote }}
          maxSkew: {{ .maxSkew | default 1 }}
          whenUnsatisfiable: {{ .whenUnsatisfiable | default "ScheduleAnyway" }}
          {{- with .minDomains }}
          minDomains: {{ . }}
          {{- end }}
          {{- with .nodeAffinityPolicy }}
          nodeAffinityPolicy: {{ . }}
          {{- end }}
          {{- with .nodeTaintsPolicy }}
          nodeTaintsPolicy: {{ . }}
          {{- end }}
          {{- with .matchLabelKeys }}
          matchLabelKeys: {{- toYaml . | nindent 12 }}
          {{- end }}
          {{- if .labelSelector }}
          labelSelector: {{- toYaml .labelSelector | nindent 12 }}
          {{- else }}
          labelSelector:
            matchLabels:
              app.name: {{ $app }}
          {{- end }}
        {{- end }}
{{- end }}
{{- end }}

{{/*
nodeSelector/tolerations/affinity for one workload. When fips.enabled, it is
merged with the global fips.nodeSelector/fips.tolerations so a FIPS node pool
can be declared once instead of on every service; when fips.enabled is false
those two are ignored, so turning FIPS off also takes the pods off the FIPS
pool. The per-service value wins on a nodeSelector key conflict; tolerations
from both are concatenated. Call with a dict carrying
the workload's own svc values and the root context, e.g.:

  {{- include "plane.podScheduling" (dict "svc" .Values.services.api "root" $) }}
*/}}
{{- define "plane.podScheduling" -}}
{{- $svc := .svc | default dict -}}
{{- $fipsValues := .root.Values.fips | default dict -}}
{{- $fips := ternary $fipsValues (dict) ($fipsValues.enabled | default false) -}}
  {{- with (merge (dict) ($svc.nodeSelector | default dict) ($fips.nodeSelector | default dict)) }}
      nodeSelector: {{ toYaml . | nindent 8 }}
  {{- end }}
  {{- with (concat ($svc.tolerations | default list) ($fips.tolerations | default list)) }}
      tolerations: {{ toYaml . | nindent 8 }}
  {{- end }}
  {{- with $svc.affinity }}
      affinity: {{ toYaml . | nindent 8 }}
  {{- end }}
{{- end }}

{{/*
Pod-level securityContext. Rendered only when securityContext.enabled is true.
Mirrors the kustomize nonroot-security-context component (pod patch).
Place inside spec.template.spec — call with the root context, e.g.
  {{- include "plane.podSecurityContext" . }}
*/}}
{{- define "plane.podSecurityContext" -}}
{{- if .Values.securityContext.enabled }}
      securityContext: {{- toYaml .Values.securityContext.podSecurityContext | nindent 8 }}
{{- end }}
{{- end -}}

{{/*
plane.podSecurityContext, plus supplementalGroups [0] when a pinned UID is not ownerUid and runAsGroup is
not 0 (images that write only as their owner or group 0). Call with (dict "root" $ "ownerUid" 1000).
*/}}
{{- define "plane.podSecurityContextRootGroup" -}}
{{- $root := .root -}}
{{- $pod := $root.Values.securityContext.podSecurityContext | default dict -}}
{{- $ctr := $root.Values.securityContext.containerSecurityContext | default dict -}}
{{- $uid := $pod.runAsUser -}}
{{- if not (kindIs "invalid" $ctr.runAsUser) }}{{ $uid = $ctr.runAsUser }}{{ end -}}
{{- $gid := $pod.runAsGroup -}}
{{- if not (kindIs "invalid" $ctr.runAsGroup) }}{{ $gid = $ctr.runAsGroup }}{{ end -}}
{{- $add := and $root.Values.securityContext.enabled (not (hasKey $pod "supplementalGroups")) (not (kindIs "invalid" $uid)) (ne (toString $uid) (toString .ownerUid)) (ne (toString $gid) "0") -}}
{{- if $add }}
      securityContext: {{- toYaml (merge (dict "supplementalGroups" (list 0)) $pod) | nindent 8 }}
{{- else }}
{{- include "plane.podSecurityContext" $root }}
{{- end }}
{{- end -}}

{{/* Owner of the web/admin images' nginx paths: uid 998 on the UBI-based FIPS images, 1000 otherwise. */}}
{{- define "plane.nginxImageUid" -}}
{{- if (.Values.fips | default dict).enabled }}998{{ else }}1000{{ end -}}
{{- end -}}

{{/*
Container-level securityContext. Rendered only when securityContext.enabled is true.
Mirrors the kustomize nonroot-security-context component (container patch).
Place inside a container/initContainer entry — call with the root context, e.g.
  {{- include "plane.containerSecurityContext" . }}
*/}}
{{- define "plane.containerSecurityContext" -}}
{{- if .Values.securityContext.enabled }}
        securityContext: {{- toYaml .Values.securityContext.containerSecurityContext | nindent 10 }}
{{- end }}
{{- end -}}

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
  {{ include "plane.labelsAndAnnotations" (dict "context" $ "values" .Values.services.api) }}
*/}}
{{- define "plane.labelsAndAnnotations" }}
  labels:
    {{- include "plane.commonLabels" .context | nindent 4 }}
    {{- with .values.labels }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
  {{- /*
  Emitted on the WORKLOAD resource, not the pod template. That matters for anything
  keyed on the workload -- Stakater Reloader reads its annotation there -- so a
  deployment wanting a rotated Secret to trigger a restart sets
  services.<name>.annotations."reloader.stakater.com/auto": "true" here rather than the
  chart imposing it.
  */}}
  {{- with .values.annotations }}
  annotations: {{ toYaml . | nindent 4 }}
  {{- end }}
{{- end }}

{{/*
The object-storage backend, normalised: S3 (default; MinIO and S3-compatible), GCS or
AZURE. MINIO and AWS are aliases of S3; validations.yaml refuses any other value.
*/}}
{{- define "plane.storageProvider" -}}
{{- $p := .Values.env.storage_provider | default "S3" | toString | upper -}}
{{- has $p (list "MINIO" "AWS") | ternary "S3" $p -}}
{{- end -}}

{{/*
Returns "true" when the bundled MinIO should be deployed.
MinIO is deployed only when services.minio.local_setup is enabled AND the storage
provider is S3 — GCS and Azure Blob native modes never use the bundled MinIO, so
selecting either must disable the MinIO StatefulSet, bucket job, ingress routes and
certs regardless of the local_setup flag's value.
*/}}
{{- define "plane.minioEnabled" -}}
  {{- if and .Values.services.minio.local_setup (eq (include "plane.storageProvider" .) "S3") -}}
    true
  {{- end -}}
{{- end -}}

{{/*
A `makeplane/*-commercial` image, tagged planeVersion. fips.enabled adds fips.imageSuffix
only while the image is still the chart default; see plane.imageRef for the rest.
  {{ include "plane.image" (dict "image" .Values.services.api.image "default" "makeplane/backend-commercial" "root" $) }}
*/}}
{{- define "plane.image" -}}
{{- include "plane.imageRef" (dict "image" .image "default" .default "tag" (toString .root.Values.planeVersion) "fips" true "root" .root) -}}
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
{{- if not $repo -}}
{{- if not $def.repo -}}
{{- fail (printf "%s: an image block needs repository (and tag or digest)." $key) -}}
{{- end -}}
{{- $repo = $def.repo -}}
{{- end -}}
{{- if $reg -}}
{{- $repo = printf "%s/%s" $reg $repo -}}
{{- $pinned = true -}}
{{- end -}}
{{- if and (not $tag) (not $digest) (not .tag) -}}
{{- if not $def.tag -}}
{{- fail (printf "%s: an image block needs tag or digest." $key) -}}
{{- end -}}
{{- $tag = $def.tag -}}
{{- end -}}
{{- else -}}
{{- $p := fromJson (include "plane.imageParse" ($img | default .default | default "")) -}}
{{- $repo = $p.repo -}}{{- $tag = $p.tag -}}{{- $digest = $p.digest -}}
{{- end -}}
{{- $tag = $tag | default .tag | default "" -}}
{{- $fips := .root.Values.fips | default dict -}}
{{- if and .fips $fips.enabled (eq $repo (.default | default "")) -}}
{{- $repo = printf "%s%s" $repo ($fips.imageSuffix | default "-fips") -}}
{{- end -}}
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

{{/*
Directory Argus writes findings-export CSVs to (ARGUS_DATA_DIR / the emptyDir
mountPath). env.argus_envs.data_dir left empty resolves by fips.enabled, since
the FIPS image runs as a different uid with its own writable path; set it
explicitly to override either way.
*/}}
{{- define "plane.argusDataDir" -}}
{{- /* Nil-safe: --reuse-values from a chart without these keys passes nil, which ternary rejects. */ -}}
{{- $fipsOn := eq (toString (.Values.fips | default dict).enabled) "true" -}}
{{- $argusEnvs := .Values.env.argus_envs | default dict -}}
{{- $argusEnvs.data_dir | default (ternary "/app/data" "/home/nonroot/data" $fipsOn) -}}
{{- end -}}

{{/*
Selects which ingress template renders, decoupling the controller *type* (which
resource kind to emit) from the ingress *class name* (a free-form string).
Returns "traefik" (IngressRoute), "openshift" (Route per path), "ingress"
(networking.k8s.io/v1 Ingress, i.e. ingress-nginx) or "none" (render nothing).

ingress.controller decides when set: "traefik*" -> traefik, "openshift" ->
openshift, anything else -> a standard Ingress, whatever the class name is. That
last case exists so a non-"nginx" class name can still be served, e.g.
controller "nginx" with ingressClass "nginx-new".

When ingress.controller is EMPTY the selection is the pre-3.5.5 one, exactly:
only "traefik*", "openshift" and "nginx" are recognised and any other class
returns "none", rendering no ingress. That silent no-op is kept deliberately --
widening it would make an upgrade create a <release>-ingress for operators who
are on such a class today and already run an ingress of their own. Set
ingress.controller to opt into the standard Ingress for any class name.
*/}}
{{- define "plane.ingressController" -}}
  {{- $c := .Values.ingress.controller | default "" | trim | lower -}}
  {{- if $c -}}
    {{- if hasPrefix "traefik" $c -}}traefik
    {{- else if eq $c "openshift" -}}openshift
    {{- else -}}ingress
    {{- end -}}
  {{- else -}}
    {{- $k := .Values.ingress.ingressClass | default "" -}}
    {{- if hasPrefix "traefik" $k -}}traefik
    {{- else if eq $k "openshift" -}}openshift
    {{- else if eq $k "nginx" -}}ingress
    {{- else -}}none
    {{- end -}}
  {{- end -}}
{{- end -}}

{{/*
Returns "true" when a custom CA secret is configured in `customCA` or the legacy
`airgapped` keys, regardless of airgapped.enabled.
*/}}
{{- define "plane.s3CAEnabled" -}}
  {{- if or (gt (len .Values.customCA.s3Secrets) 0) (and .Values.customCA.s3SecretName .Values.customCA.s3SecretKey) (gt (len .Values.airgapped.s3Secrets) 0) (and .Values.airgapped.s3SecretName .Values.airgapped.s3SecretKey) -}}
    true
  {{- end -}}
{{- end -}}

{{/*
Projected-volume sources for the CA secrets. Precedence: customCA.s3Secrets >
customCA single secret > airgapped.s3Secrets > airgapped single secret.
*/}}
{{- define "plane.s3CAProjectedSources" -}}
{{- $secrets := list -}}
{{- if gt (len .Values.customCA.s3Secrets) 0 -}}
  {{- $secrets = .Values.customCA.s3Secrets -}}
{{- else if and .Values.customCA.s3SecretName .Values.customCA.s3SecretKey -}}
  {{- $secrets = list (dict "name" .Values.customCA.s3SecretName "key" .Values.customCA.s3SecretKey) -}}
{{- else if gt (len .Values.airgapped.s3Secrets) 0 -}}
  {{- $secrets = .Values.airgapped.s3Secrets -}}
{{- else if and .Values.airgapped.s3SecretName .Values.airgapped.s3SecretKey -}}
  {{- $secrets = list (dict "name" .Values.airgapped.s3SecretName "key" .Values.airgapped.s3SecretKey) -}}
{{- end -}}
{{- range $secrets }}
- secret:
    name: {{ .name }}
    items:
      - key: {{ .key }}
        path: {{ .key }}
{{- end }}
{{- end -}}

{{/*
Custom CA trust: an init container (the workload's own image, any UID) writes system bundle + custom CAs
to /plane-ca and env points TLS there. Bad cert files are skipped with a warning.
*/}}

{{/* Custom CA pod volumes, as list items under a caller-owned `volumes:`. Call with the root context. */}}
{{- define "plane.s3CAVolumeItems" -}}
{{- if include "plane.s3CAEnabled" . -}}
{{ include "plane.s3CASecretVolumeItem" . }}
- name: plane-ca-bundle
  emptyDir: {}
{{- end }}
{{- end -}}

{{/* Just the CA secrets volume, as one list item. Call with the root context. */}}
{{- define "plane.s3CASecretVolumeItem" -}}
{{- if include "plane.s3CAEnabled" . -}}
- name: s3-custom-ca
  projected:
    sources:
      {{- include "plane.s3CAProjectedSources" . | trim | nindent 6 }}
{{- end }}
{{- end -}}

{{/*
The CA-bundle init container, as a list item. Call with (dict "root" $ "image" .. "pullPolicy" ..), plus
"securityContext" only for a workload that pins its own (email).
*/}}
{{- define "plane.s3CAInitContainerItem" -}}
{{- $root := .root -}}
{{- if include "plane.s3CAEnabled" $root -}}
- name: plane-ca-bundle
  image: {{ .image }}
  imagePullPolicy: {{ .pullPolicy | default "Always" }}
  {{- if hasKey . "securityContext" }}
  {{- with .securityContext }}
  securityContext: {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- else if $root.Values.securityContext.enabled }}
  securityContext: {{- toYaml $root.Values.securityContext.containerSecurityContext | nindent 4 }}
  {{- end }}
  command:
    - /bin/sh
    - -c
    - |
      {{- include "plane.s3CABundleScript" $root | nindent 6 }}
  resources:
    requests:
      cpu: 10m
      memory: 32Mi
    limits:
      cpu: 200m
      memory: 128Mi
  volumeMounts:
    - name: s3-custom-ca
      mountPath: /s3-custom-ca
      readOnly: true
    - name: plane-ca-bundle
      mountPath: /plane-ca
{{- end }}
{{- end -}}

{{/* `volumes:` plus `initContainers:` for a workload with neither; same dict as plane.s3CAInitContainerItem. */}}
{{- define "plane.s3CAPodSpec" -}}
{{- if include "plane.s3CAEnabled" .root -}}
volumes:
  {{- include "plane.s3CAVolumeItems" .root | nindent 2 }}
initContainers:
  {{- include "plane.s3CAInitContainerItem" . | nindent 2 }}
{{- end }}
{{- end -}}

{{/* Main-container custom CA mounts, as list items. Call with the root context. */}}
{{- define "plane.s3CAVolumeMountItems" -}}
{{- if include "plane.s3CAEnabled" . -}}
{{ include "plane.s3CASecretMountItem" . }}
- name: plane-ca-bundle
  mountPath: /plane-ca
  readOnly: true
{{- end }}
{{- end -}}

{{/* Just the CA secrets mount, as one list item. Call with the root context. */}}
{{- define "plane.s3CASecretMountItem" -}}
{{- if include "plane.s3CAEnabled" . -}}
- name: s3-custom-ca
  mountPath: /s3-custom-ca
  readOnly: true
{{- end }}
{{- end -}}

{{/* `volumeMounts:` for a main container with no other mounts; caller indents it. */}}
{{- define "plane.s3CAVolumeMounts" -}}
{{- if include "plane.s3CAEnabled" . -}}
volumeMounts:
  {{- include "plane.s3CAVolumeMountItems" . | nindent 2 }}
{{- end }}
{{- end -}}

{{/*
The init script (POSIX sh, any image, any UID). Files are parsed with python3/node/openssl: DER is
converted, and malformed PEM is dropped so it cannot make OpenSSL reject the whole bundle.
*/}}
{{- define "plane.s3CABundleScript" -}}
umask 022
out=/plane-ca/ca-bundle.crt
custom=/plane-ca/custom-ca.crt
if ! : > "$custom"; then
  echo "plane: ERROR cannot write to /plane-ca" >&2
  exit 1
fi
# Prints the certificates in file $1 as PEM, or fails when it holds none that parse.
plane_cert_pem() {
  if command -v python3 >/dev/null 2>&1; then
    python3 -c '
import re, ssl, sys
d = open(sys.argv[1], "rb").read()
b = re.findall(rb"-----BEGIN CERTIFICATE-----.+?-----END CERTIFICATE-----", d, re.S)
if b:
    pem = b"\n".join(b).decode("ascii")
    ssl.create_default_context(cadata=pem)
else:
    ssl.create_default_context(cadata=d)
    pem = ssl.DER_cert_to_PEM_cert(d)
print(pem.strip())
' "$1"
  elif command -v node >/dev/null 2>&1; then
    node -e '
const { X509Certificate } = require("crypto");
const d = require("fs").readFileSync(process.argv[1]);
const b = d.toString("latin1").match(/-----BEGIN CERTIFICATE-----[\s\S]+?-----END CERTIFICATE-----/g);
console.log((b || [d]).map((c) => new X509Certificate(c).toString().trim()).join("\n"));
' "$1"
  elif command -v openssl >/dev/null 2>&1; then
    if grep -q -e "-----BEGIN CERTIFICATE-----" "$1"; then
      openssl x509 -in "$1" -noout && sed -n "/-----BEGIN CERTIFICATE-----/,/-----END CERTIFICATE-----/p" "$1"
    else
      openssl x509 -inform DER -in "$1"
    fi
  else
    grep -q -e "-----BEGIN CERTIFICATE-----" "$1" && sed -n "/-----BEGIN CERTIFICATE-----/,/-----END CERTIFICATE-----/p" "$1"
  fi
}
n=0
for f in /s3-custom-ca/*; do
  [ -f "$f" ] || continue
  if pem=$(plane_cert_pem "$f" 2>/dev/null) && [ -n "$pem" ]; then
    printf '%s\n' "$pem" >> "$custom" || exit 1
    n=$((n + 1))
  else
    echo "plane: WARNING ${f##*/} is not a certificate (PEM or DER); skipped" >&2
  fi
done
if [ "$n" -eq 0 ]; then
  echo "plane: WARNING no usable custom CA certificate was supplied; this service trusts only its image's own CAs" >&2
fi
sys=
for c in /etc/ssl/certs/ca-certificates.crt /etc/pki/tls/certs/ca-bundle.crt /etc/ssl/cert.pem; do
  if [ -s "$c" ]; then
    sys=$c
    break
  fi
done
if [ -z "$sys" ]; then
  echo "plane: WARNING no system CA bundle in this image; trusting only the supplied CA certificates" >&2
fi
if ! { if [ -n "$sys" ]; then cat "$sys" && echo; fi; cat "$custom"; } > "$out.tmp" || ! mv "$out.tmp" "$out"; then
  echo "plane: ERROR cannot write $out" >&2
  exit 1
fi
echo "plane: CA bundle ready at $out (${sys:-no system bundle} + $n custom certificate file(s))"
{{- end -}}

{{/*
Env pointing OpenSSL/Go, requests, curl, boto3, grpcio and Node (custom CAs only) at /plane-ca.
Caller nindents it to the env list.
*/}}
{{- define "plane.s3CAEnvVars" -}}
{{- if include "plane.s3CAEnabled" . -}}
- name: SSL_CERT_FILE
  value: "/plane-ca/ca-bundle.crt"
- name: REQUESTS_CA_BUNDLE
  value: "/plane-ca/ca-bundle.crt"
- name: CURL_CA_BUNDLE
  value: "/plane-ca/ca-bundle.crt"
- name: AWS_CA_BUNDLE
  value: "/plane-ca/ca-bundle.crt"
- name: GRPC_DEFAULT_SSL_ROOTS_FILE_PATH
  value: "/plane-ca/ca-bundle.crt"
- name: NODE_EXTRA_CA_CERTS
  value: "/plane-ca/custom-ca.crt"
{{- end }}
{{- end -}}

{{/* argus is distroless (no init container); Go adds every PEM file in SSL_CERT_DIR to its roots. */}}
{{- define "plane.s3CAGoEnvVars" -}}
{{- if include "plane.s3CAEnabled" . -}}
- name: SSL_CERT_DIR
  value: "/s3-custom-ca"
{{- end }}
{{- end -}}


{{/*
Render the volumes block for Node.js services that use the init container CA pattern.
Includes both the projected CA secret volume and a shared emptyDir for the bundled output.
Caller must nindent to the correct depth.
*/}}
{{- define "plane.s3CANodeVolumes" -}}
{{- if include "plane.s3CAEnabled" . -}}
volumes:
  - name: s3-custom-ca
    projected:
      sources:
        {{- include "plane.s3CAProjectedSources" . | trim | nindent 6 }}
  - name: ca-bundle
    emptyDir: {}
{{- end }}
{{- end -}}

{{/*
Render the volumeMount for the shared CA bundle emptyDir on the main container.
Caller must nindent to the correct depth.
*/}}
{{- define "plane.s3CANodeBundleMount" -}}
{{- if include "plane.s3CAEnabled" . -}}
volumeMounts:
  - name: ca-bundle
    mountPath: /ca-bundle
    readOnly: true
{{- end }}
{{- end -}}

{{/*
Render env vars for Node.js containers when custom CA certs are installed.
NODE_EXTRA_CA_CERTS tells Node.js to trust additional CAs on top of its built-in bundle.
Caller must nindent to the correct depth.
*/}}
{{- define "plane.s3CANodeEnvVars" -}}
{{- if include "plane.s3CAEnabled" . -}}
- name: NODE_EXTRA_CA_CERTS
  value: "/ca-bundle/custom-ca-bundle.crt"
{{- end }}
{{- end -}}

{{/*
OpenTelemetry — returns "true" when observability.otel.enabled is set, else "".
*/}}
{{- define "plane.otel.enabled" -}}
{{- if and .Values.observability .Values.observability.otel .Values.observability.otel.enabled -}}true{{- end -}}
{{- end -}}

{{/*
Returns "true" when the OTLP exporter headers are sourced from a Secret — either
because observability.otel.headers is set (chart-managed Secret) or because an
existing Secret was supplied. Empty otherwise, so no secretRef is emitted for a
deployment that needs no ingestion credentials.
*/}}
{{- define "plane.otel.secretEnabled" -}}
{{- if eq (include "plane.otel.enabled" .) "true" -}}
{{- if or .Values.observability.otel.headers .Values.external_secrets.otel_env_existingSecret -}}true{{- end -}}
{{- end -}}
{{- end -}}

{{/*
envFrom entries for the shared OTEL ConfigMap (+ the OTLP headers Secret, when
one is in play). Call with the root context and nindent to the envFrom list
depth, e.g.
  {{- include "plane.otel.envFrom" $ | nindent 10 }}
*/}}
{{- define "plane.otel.envFrom" -}}
{{- if eq (include "plane.otel.enabled" .) "true" -}}
- configMapRef:
    name: {{ .Release.Name }}-otel-vars
    optional: false
{{- if eq (include "plane.otel.secretEnabled" .) "true" }}
- secretRef:
    name: {{ if not (empty .Values.external_secrets.otel_env_existingSecret) }}{{ .Values.external_secrets.otel_env_existingSecret }}{{ else }}{{ .Release.Name }}-otel-secrets{{ end }}
    optional: false
{{- end }}
{{- end -}}
{{- end -}}

{{/*
Per-workload OTEL_SERVICE_NAME (overrides the shared ConfigMap so each workload
reports its own service.name). Call with a dict and nindent, e.g.
  {{- include "plane.otel.serviceEnv" (dict "ctx" $ "service" "api") | nindent 10 }}
*/}}
{{- define "plane.otel.serviceEnv" -}}
{{- if eq (include "plane.otel.enabled" .ctx) "true" -}}
- name: OTEL_SERVICE_NAME
  value: {{ .service | quote }}
{{- end -}}
{{- end -}}

{{/*
Name of the ServiceAccount every workload runs as. Defaults to the release-scoped
account the chart creates; override with serviceAccount.name to run as a
ServiceAccount you manage yourself (e.g. one created by Crossplane/Terraform and
already bound to a cloud IAM role, or an EKS Pod Identity association target).
*/}}
{{- define "plane.serviceAccountName" -}}
{{- .Values.serviceAccount.name | default (printf "%s-srv-account" .Release.Name) -}}
{{- end -}}

{{/*
Returns "true" when the chart should render the ServiceAccount itself.
Skipped when serviceAccount.create is false — i.e. the account is managed outside
the chart (GitOps, Terraform) and only referenced here.
*/}}
{{- define "plane.createServiceAccount" -}}
{{- if .Values.serviceAccount.create -}}
true
{{- end -}}
{{- end -}}

{{/*
Pod-template labels required by some workload-identity implementations
(notably Azure Workload Identity, which needs azure.workload.identity/use: "true"
on the pod). Indentation is baked in for the pod-template label position, so call it
bare: {{- include "plane.serviceAccountPodLabels" . }}
*/}}
{{- define "plane.serviceAccountPodLabels" -}}
{{- with .Values.serviceAccount.podLabels }}
{{- toYaml . | nindent 8 }}
{{- end }}
{{- end -}}

{{/*
Aggregate sha256 over every Secret/ConfigMap the chart renders from values.
Used as a pod-template annotation so `helm upgrade` rolls workloads when — and
only when — chart-rendered configuration actually changed. Secrets that live
outside the chart (External Secrets Operator, sealed secrets, manual) are not
visible here by design: rotation of those is Reloader's job, driven by a
reloader.stakater.com/auto annotation set through services.<name>.annotations.

The hash intentionally covers all config-secret templates rather than a per-workload
subset: several keys (AES_SECRET_KEY, LIVE_SERVER_SECRET_KEY, PI_INTERNAL_SECRET)
must stay in lockstep across services, so a shared trigger is the safe default.

The list is every config-secret template a workload mounts via envFrom. docker-registry
and cert-issuers are excluded on purpose: neither is pod env, so hashing them would roll
every workload for a change no running container can observe.
*/}}
{{- define "plane.configChecksum" -}}
{{- $ctx := . -}}
{{- $acc := "" -}}
{{- range $f := list "app-env" "pgdb" "rabbitmqdb" "doc-store" "opensearchdb" "live-env" "silo" "pi-api-env" "runner-env" "email-env" "outbox-poller" "webhook-consumer" "automations-consumer" "agent-consumer" "otel" -}}
{{- $acc = print $acc (include (print $ctx.Template.BasePath "/config-secrets/" $f ".yaml") $ctx) -}}
{{- end -}}
{{- $acc | sha256sum -}}
{{- end -}}

{{/*
Pod-template annotations shared by every workload.

  checksum/config   always — rolls the pod when chart-rendered config changes
  timestamp         only when global.forceRedeploy — restores the pre-3.1 behaviour
                    of rolling every workload on every upgrade

The Reloader annotation is NOT here: Reloader watches the workload resource's own
annotations, so it is merged into plane.labelsAndAnnotations instead.

Call with the root context. Caller must nindent to the correct depth.
*/}}
{{- define "plane.podAnnotations" -}}
checksum/config: {{ include "plane.configChecksum" . | quote }}
{{- if .Values.global.forceRedeploy }}
timestamp: {{ now | quote }}
{{- end }}
{{- end -}}

{{/*
Run suffix for a Job's name. Job specs are immutable, so every Job that may
change between upgrades gets a fresh name. By default that is the render time,
so the name changes on every render. With global.deterministicRender it is a
hash of the Job's own rendered spec: identical values render an identical name
(no GitOps drift), and any change to the spec still yields a new Job.
Call with (dict "context" $ "spec" <rendered spec>).
*/}}
{{- define "plane.jobRunSuffix" -}}
{{- if .context.Values.global.deterministicRender -}}
{{- .spec | sha256sum | trunc 10 -}}
{{- else -}}
{{- now | date "20060102-150405" -}}
{{- end -}}
{{- end -}}

{{/*
Argus pod annotations: the shared plane.podAnnotations (checksum/config, plus timestamp
under global.forceRedeploy) and checksum/argus-config. argus-env is not in
plane.configChecksum (adding it would roll every workload), so checksum/argus-config is
what rolls Argus when its own config changes. Before 3.13.1 Argus instead stamped a
per-render timestamp, restarting on every upgrade, unless global.deterministicRender.
Call with the root context. Caller must nindent to the correct depth.
*/}}
{{- define "plane.argusPodAnnotations" -}}
{{- include "plane.podAnnotations" . }}
checksum/argus-config: {{ include (print .Template.BasePath "/config-secrets/argus-env.yaml") . | sha256sum | quote }}
{{- end -}}

{{/*
Rolling-update strategy that keeps full capacity during a rollout, so a
Reloader-triggered restart after a credential rotation never drops requests.
Rendered only for replicated Deployments (surge needs room to schedule).
Caller must nindent to the correct depth.
*/}}
{{- define "plane.rollingUpdateStrategy" -}}
strategy:
  type: RollingUpdate
  rollingUpdate:
    maxUnavailable: 0
    maxSurge: 1
{{- end -}}

{{/*
Resolve a secret value with an optional insecure fallback.

Returns .value when set. Otherwise fails the render when env.requireExplicitSecrets
is true, and falls back to .fallback when it is false (the pre-3.1 behaviour, kept
so existing installs keep working). The fallback values shipped by this chart are
PUBLIC CONSTANTS — any production install must supply its own.

Call with a dict: (dict "context" $ "name" "SECRET_KEY" "value" .Values.env.secret_key "fallback" "...")
*/}}
{{- define "plane.secretValue" -}}
{{- if .value -}}
{{- .value -}}
{{- else if .context.Values.env.requireExplicitSecrets -}}
{{- required (printf "%s has no value. Set it in values.yaml, or supply it through external_secrets.app_keys_existingSecret, or set env.requireExplicitSecrets=false to fall back to the chart's insecure default." .name) nil -}}
{{- else -}}
{{- .fallback -}}
{{- end -}}
{{- end -}}

{{/*
RUNNER_HMAC_SECRET_KEY for <release>-runner-secrets. Resolved once per render: the
Secret and every workload's checksum/config include runner-env.yaml, and they must
all see the same value.

The API signs its calls to the runner with this key. Runner images after v4.0.1
exit at startup without it (this chart always sets NODE_ENV=production); v4.0.1 and
earlier read it on neither side. The chart has never shipped a value for it, and
nothing stored is encrypted with it, so creating one on an existing install loses
nothing. The key is part of the checksum/config that every chart workload shares
(plane.configChecksum), so a new or changed key rolls every chart workload once,
and the api-family and runner pods pick it up together.

In order:
  1. env.runner_envs.hmac_secret_key, when set.
  2. The value already in <release>-runner-secrets, so every upgrade keeps the key.
  3. A new random key, when this render can read the release namespace and so
     will find that key again next time (helm install/upgrade, --dry-run=server).
     The probe is the kube-root-ca.crt ConfigMap that Kubernetes publishes into
     every namespace. Reading it needs only `get configmaps` in the release
     namespace, which every installer of this chart already has because the chart
     always renders ConfigMaps. A lookup the installer is not allowed to make fails
     the whole render, so the probe must not need any other permission: not
     ServiceAccounts (the chart creates one only optionally) and nothing
     cluster-scoped.
  4. Otherwise nothing can be kept: helm template, --dry-run=client, GitOps
     renderers, or a namespace --create-namespace has not created yet. Those look
     identical from inside a template. A random value here would change on every
     render, and under ArgoCD every sync would rotate the key and, through the
     shared checksum/config, roll every chart workload. So fail under
     env.requireExplicitSecrets, and otherwise render it empty, as charts before
     3.12.0 always did. NOTES.txt reports it.

Result: .Values._planeRunnerHmac = dict "value" <key> "source" values|existing|generated|none
Call with the root context.
*/}}
{{- define "plane.runnerHmacResolve" -}}
{{- if not (hasKey .Values "_planeRunnerHmac") -}}
{{- $value := toString (.Values.env.runner_envs.hmac_secret_key | default "") -}}
{{- $source := "values" -}}
{{- if not $value -}}
{{- $existing := lookup "v1" "Secret" .Release.Namespace (printf "%s-runner-secrets" .Release.Name) -}}
{{- $value = get (get $existing "data" | default dict) "RUNNER_HMAC_SECRET_KEY" | default "" | b64dec -}}
{{- $source = "existing" -}}
{{- if not $value -}}
{{- if or $existing (lookup "v1" "ConfigMap" .Release.Namespace "kube-root-ca.crt") -}}
{{- $value = randAlphaNum 64 -}}
{{- $source = "generated" -}}
{{- else if .Values.env.requireExplicitSecrets -}}
{{- fail `
env.requireExplicitSecrets is on and RUNNER_HMAC_SECRET_KEY has no value.

The chart generates this key, and keeps it across upgrades, only when the render can
read the release namespace (helm install/upgrade, or --dry-run=server). This render
cannot: helm template, --dry-run=client and GitOps renderers have no cluster access.
Generate a key once:

  openssl rand -hex 32

and supply it in ONE of these ways:

  env.runner_envs.hmac_secret_key: <value>
  external_secrets.app_keys_existingSecret: a Secret that carries RUNNER_HMAC_SECRET_KEY
                                            (with the other shared keys)
  external_secrets.runner_env_existingSecret: a Secret that carries RUNNER_HMAC_SECRET_KEY
` -}}
{{- else -}}
{{- $source = "none" -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $_ := set .Values "_planeRunnerHmac" (dict "value" $value "source" $source) -}}
{{- end -}}
{{- end -}}

{{/*
storageClassName line for a bundled StatefulSet's volume claims. Empty env.storageClass omits it: the cluster default applies.
"-" repeats what charts before 4.1.0 rendered for an empty class ("", or unset where "unset" is true), for renders
without cluster access. An upgrade keeps an existing "" on its own. Call with (dict "root" $ "name" <StatefulSet> ["unset" true]).
*/}}
{{- define "plane.storageClassName" -}}
{{- $class := .root.Values.env.storageClass -}}
{{- if eq (toString $class) "-" -}}
{{- if not .unset -}}
storageClassName: ""
{{- end -}}
{{- else if $class -}}
storageClassName: {{ $class | quote }}
{{- else if .root.Release.IsUpgrade -}}
{{- $sts := lookup "apps/v1" "StatefulSet" .root.Release.Namespace .name | default dict -}}
{{- range (get (get $sts "spec" | default dict) "volumeClaimTemplates" | default list) -}}
{{- if and (hasKey .spec "storageClassName") (not .spec.storageClassName) -}}
storageClassName: ""
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Root password of the bundled MinIO, rendered into <release>-doc-store-secrets as
MINIO_ROOT_PASSWORD and as the app's AWS_SECRET_ACCESS_KEY. Resolved once per render:
the Secret, the MinIO pod's checksum/doc-store and every workload's checksum/config
include doc-store.yaml, and they must all see the same value.

Charts before 3.13.12 rendered the published value "password" when none was set, and
the ingress exposes MinIO's S3 API under /<docstore_bucket>, so that login works from
outside the cluster. Every published version keeps the login in this same Secret.

An upgrade never changes a login the release already has. Anything outside the chart
may use it (backup jobs, scripts, the console under ingress.minioHost), so only the
operator rotates it, by setting services.minio.root_password. NOTES.txt warns while it
is "password".

In order:
  1. services.minio.root_password, when set.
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
       fails the install here and must set services.minio.root_password. Without cluster access both probes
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
{{- $value := toString (.Values.services.minio.root_password | default "") -}}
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
` .Release.Name "services.minio.root_password") -}}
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
(services.minio.anonymous_object_read, default true). hasKey, not `default`: `default`
treats an explicit false as unset.
*/}}
{{- define "plane.minioAnonymousObjectRead" -}}
{{- if or (not (hasKey .Values.services.minio "anonymous_object_read")) .Values.services.minio.anonymous_object_read -}}
true
{{- end -}}
{{- end -}}

{{/*
envFrom entry for the Secret carrying the shared signing/encryption keys
(SECRET_KEY, AES_SECRET_KEY, AES_SALT, LIVE_SERVER_SECRET_KEY, PI_INTERNAL_SECRET,
SILO_HMAC_SECRET_KEY, CURSOR_WEBHOOK_SECRET, RUNNER_HMAC_SECRET_KEY). Renders nothing unless
external_secrets.app_keys_existingSecret is set.

These keys are duplicated across the api, live, silo and pi Secrets, and several of
them must agree for those services to talk to each other. Pointing all of them at
one Secret makes that agreement structural instead of something an operator has to
remember to update in four places. When it is in use the chart stops emitting those
keys in its own Secrets, so this is their only source.

Callers place it LAST in envFrom (later source wins), so it beats a stale copy of a
key in app_env/silo_env/live_env/pi_api_env/runner_env on every workload that mounts
it. Every workload that mounts one of those groups must also mount this.

Indentation is baked in for the container envFrom position, so call it bare:
{{- include "plane.appKeysSecretRef" . }}
*/}}
{{- define "plane.appKeysSecretRef" -}}
{{- with .Values.external_secrets.app_keys_existingSecret }}
          - secretRef:
              name: {{ . }}
              optional: false
{{- end }}
{{- end -}}

{{/*
envFrom entry for the Secret carrying the AI/LLM provider keys. Renders nothing
unless external_secrets.ai_providers_existingSecret is set.

Separate from the Plane AI Secret because provider accounts are shared across
environments while everything else in that Secret is per-environment. Mounted on the
Plane AI workloads and on live (whose AI_OPENAI_API_KEY has no values key at all).

Placed before the chart's own Secret so an operator who has already externalized
pi_api_env keeps that precedence. While this is set the chart emits none of these
keys itself — including the empty-string branches, which would otherwise overwrite
this Secret's values, since envFrom resolves later-source-wins.

Indentation is baked in for the container envFrom position, so call it bare.
*/}}
{{- define "plane.aiProvidersSecretRef" -}}
{{- with .Values.external_secrets.ai_providers_existingSecret }}
          - secretRef:
              name: {{ . }}
              optional: false
{{- end }}
{{- end -}}

{{/*
envFrom entry for the Secret carrying the silo connector credentials. Renders nothing
unless external_secrets.silo_connectors_existingSecret is set.

Mounted on every workload that mounts silo-secrets today, not just silo: the Django
auth adapter reads GITHUB_CLIENT_ID/GITHUB_CLIENT_SECRET from that Secret on the api
family, so mounting this only on silo would drop those variables there.

Indentation is baked in for the container envFrom position, so call it bare.
*/}}
{{- define "plane.siloConnectorsSecretRef" -}}
{{- with .Values.external_secrets.silo_connectors_existingSecret }}
          - secretRef:
              name: {{ . }}
              optional: false
{{- end }}
{{- end -}}

{{/*
Returns "true" when an externally managed Secret supplies the Postgres credentials,
in which case the chart must not render a composed DATABASE_URL that would take
precedence over the discrete POSTGRES_* parts.
*/}}
{{- define "plane.externalDatabase" -}}
{{- if .Values.external_secrets.database.secretName -}}
true
{{- end -}}
{{- end -}}

{{/* Also true with the bundled broker, which reads the same Secret (plane.bundledRabbitmqFromSecret). */}}
{{- define "plane.externalRabbitmq" -}}
{{- if .Values.external_secrets.rabbitmq.secretName -}}
true
{{- end -}}
{{- end -}}

{{/* "true" when the bundled broker takes its first-boot user from external_secrets.rabbitmq. */}}
{{- define "plane.bundledRabbitmqFromSecret" -}}
{{- if and .Values.services.rabbitmq.local_setup .Values.external_secrets.rabbitmq.secretName -}}
true
{{- end -}}
{{- end -}}

{{- define "plane.externalRedis" -}}
{{- if .Values.external_secrets.redis.secretName -}}
true
{{- end -}}
{{- end -}}

{{/*
Only meaningful for a remote OpenSearch: when the chart runs the bundled cluster it
owns those credentials on both sides, so externalizing just the application's half
would leave the two disagreeing. Use opensearch_existingSecret for that case.
*/}}
{{- define "plane.externalOpensearch" -}}
{{- if and .Values.external_secrets.opensearch.secretName (not .Values.services.opensearch.local_setup) -}}
true
{{- end -}}
{{- end -}}

{{/*
Postgres host/port/database the app should connect to in externalized-credential
mode. Endpoint details are not secret, so they come from values (or from the
mirrored cloud secret when it happens to carry them — see hostKey/portKey/dbNameKey).
*/}}
{{- define "plane.postgresHost" -}}
{{- if .Values.services.postgres.local_setup -}}
{{- printf "%s-pgdb.%s.svc.%s" .Release.Name .Release.Namespace (.Values.env.default_cluster_domain | default "cluster.local") -}}
{{- else -}}
{{- .Values.env.pgdb_host -}}
{{- end -}}
{{- end -}}

{{- define "plane.rabbitmqHost" -}}
{{- if .Values.services.rabbitmq.local_setup -}}
{{- printf "%s-rabbitmq.%s.svc.%s" .Release.Name .Release.Namespace (.Values.env.default_cluster_domain | default "cluster.local") -}}
{{- else -}}
{{- .Values.env.rabbitmq_host -}}
{{- end -}}
{{- end -}}

{{/* Bundled broker port: 5672 while the Service is headless, servicePort with a ClusterIP. */}}
{{- define "plane.bundledRabbitmqPort" -}}
{{- ternary (.Values.services.rabbitmq.servicePort | default 5672) 5672 (.Values.services.rabbitmq.assign_cluster_ip | default false) | toString -}}
{{- end -}}

{{- define "plane.redisHost" -}}
{{- if .Values.services.redis.local_setup -}}
{{- printf "%s-redis.%s.svc.%s" .Release.Name .Release.Namespace (.Values.env.default_cluster_domain | default "cluster.local") -}}
{{- else -}}
{{- .Values.env.redis_host -}}
{{- end -}}
{{- end -}}

{{/*
Emit one env entry sourced from a key inside an externally managed Secret.
Call with a dict: (dict "name" "POSTGRES_USER" "secret" $name "key" $key)

Emits a leading newline so that call sites can use a left-trim marker
({{- include ... }}) without swallowing the separator from the previous entry.
*/}}
{{- define "plane.secretKeyEnv" }}
- name: {{ .name }}
  valueFrom:
    secretKeyRef:
      name: {{ .secret }}
      key: {{ .key }}
{{- end -}}

{{/*
Discrete infrastructure credentials for the Django services (api, workers,
consumers, poller, migrator). Renders nothing unless at least one of
external_secrets.{database,redis,rabbitmq}.secretName is set.

Design: the cluster Secret is a verbatim mirror of the cloud secret — an RDS or
CloudSQL managed-rotation secret holds only {"username","password"} — so the chart
maps whatever keys that secret happens to use onto the env var names the app reads,
and takes the non-secret endpoint (host/port/database) from values. Nothing needs
templating or recomposing on rotation, and there is exactly one secret to watch.

The app composes its own connection URLs from these parts, so a rotated password
propagates with no URL rewriting anywhere in the chain.

Caller must indent to the correct depth (env list items).
*/}}
{{- define "plane.infraCredsEnv" -}}
{{- include "plane.postgresCredsEnv" . }}
{{- include "plane.rabbitmqCredsEnv" . }}
{{- include "plane.redisCredsEnv" . }}
{{- include "plane.redisClientEnv" . }}
{{- include "plane.opensearchCredsEnv" . }}
{{- include "plane.storageCredsEnv" . }}
{{- end -}}

{{/*
Postgres credentials from an externally managed Secret. Split out of
plane.infraCredsEnv so a workload can take only the backends it actually uses —
the live server needs Redis and nothing else.
*/}}
{{- define "plane.postgresCredsEnv" -}}
{{- $db := .Values.external_secrets.database -}}
{{- if $db.secretName }}
- name: POSTGRES_HOST
  value: {{ include "plane.postgresHost" . | quote }}
- name: POSTGRES_PORT
  value: {{ .Values.env.pgdb_port | default "5432" | quote }}
- name: POSTGRES_DB
  value: {{ .Values.env.pgdb_name | default "plane" | quote }}
{{- include "plane.secretKeyEnv" (dict "name" "POSTGRES_USER" "secret" $db.secretName "key" ($db.usernameKey | default "username")) }}
{{- include "plane.secretKeyEnv" (dict "name" "POSTGRES_PASSWORD" "secret" $db.secretName "key" ($db.passwordKey | default "password")) }}
{{- with $db.hostKey }}
{{- include "plane.secretKeyEnv" (dict "name" "POSTGRES_HOST" "secret" $db.secretName "key" .) }}
{{- end }}
{{- with $db.portKey }}
{{- include "plane.secretKeyEnv" (dict "name" "POSTGRES_PORT" "secret" $db.secretName "key" .) }}
{{- end }}
{{- with $db.dbNameKey }}
{{- include "plane.secretKeyEnv" (dict "name" "POSTGRES_DB" "secret" $db.secretName "key" .) }}
{{- end }}
{{- end }}
{{- include "plane.postgresReadReplicaCredsEnv" . }}
{{- end -}}

{{/*
Returns "true" when object-storage credentials come from an externally managed Secret.
Never true while the bundled MinIO is deployed — that supplies its own credentials, and
overriding them would break the in-cluster client.
*/}}
{{- define "plane.externalStorage" -}}
{{- if and .Values.external_secrets.storage.secretName (not (include "plane.minioEnabled" .)) -}}
true
{{- end -}}
{{- end -}}

{{/*
Object-storage credentials as explicit env entries, so they win over the doc-store
Secret mounted via envFrom.

Only the keys the operator names are emitted: an S3 deployment sets the two access-key
keys, a GCS deployment sets gcsCredentialsJsonKey, and a deployment using a pod identity
sets none of them and relies on the SDK credential chain. AZURE takes only
azureConnectionStringKey (dev/Azurite; on AKS use Workload Identity) and never the
AWS_* or GCS_* keys.

Caller must indent to the correct depth (env list items).
*/}}
{{- define "plane.storageCredsEnv" -}}
{{- $st := .Values.external_secrets.storage -}}
{{- if include "plane.externalStorage" . }}
{{- if eq (include "plane.storageProvider" .) "AZURE" }}
{{- with $st.azureConnectionStringKey }}
{{- include "plane.secretKeyEnv" (dict "name" "AZURE_STORAGE_CONNECTION_STRING" "secret" $st.secretName "key" .) }}
{{- end }}
{{- else }}
{{- with $st.accessKeyIdKey }}
{{- include "plane.secretKeyEnv" (dict "name" "AWS_ACCESS_KEY_ID" "secret" $st.secretName "key" .) }}
{{- end }}
{{- with $st.secretAccessKeyKey }}
{{- include "plane.secretKeyEnv" (dict "name" "AWS_SECRET_ACCESS_KEY" "secret" $st.secretName "key" .) }}
{{- end }}
{{- with $st.gcsCredentialsJsonKey }}
{{- include "plane.secretKeyEnv" (dict "name" "GCS_CREDENTIALS_JSON" "secret" $st.secretName "key" .) }}
{{- end }}
{{- end }}
{{- end }}
{{- end -}}

{{/*
Returns "true" when the read replica's credentials come from an externally managed
Secret. Falls back to the primary's Secret, since a replica normally accepts the same
credential — set readReplica.secretName only when it has its own user.
*/}}
{{- define "plane.externalReadReplica" -}}
{{- if .Values.services.postgres.read_replica.enabled -}}
{{- if or .Values.external_secrets.database.readReplica.secretName .Values.external_secrets.database.secretName -}}
true
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Read-replica credentials as discrete parts.

services.postgres.read_replica.remote_url is a DSN carrying the password, so a managed
rotation can never update it. The API reads POSTGRES_READ_REPLICA_* natively — Django
takes the parts straight into a config dict, so nothing composes a URL — which makes
this a chart-only change.

Caller must indent to the correct depth (env list items).
*/}}
{{- define "plane.postgresReadReplicaCredsEnv" -}}
{{- $db := .Values.external_secrets.database -}}
{{- $rr := $db.readReplica -}}
{{- $secret := $rr.secretName | default $db.secretName -}}
{{/* The newline after this `if` is deliberate: call sites use a left-trim marker, so
     the output has to open with one to keep this entry off the previous line. */}}
{{- if include "plane.externalReadReplica" . }}
- name: POSTGRES_READ_REPLICA_HOST
  value: {{ .Values.env.pgdb_read_replica_host | quote }}
- name: POSTGRES_READ_REPLICA_PORT
  value: {{ .Values.env.pgdb_read_replica_port | default "5432" | quote }}
- name: POSTGRES_READ_REPLICA_DB
  value: {{ .Values.env.pgdb_read_replica_name | default .Values.env.pgdb_name | default "plane" | quote }}
{{- include "plane.secretKeyEnv" (dict "name" "POSTGRES_READ_REPLICA_USER" "secret" $secret "key" ($rr.usernameKey | default $db.usernameKey | default "username")) }}
{{- include "plane.secretKeyEnv" (dict "name" "POSTGRES_READ_REPLICA_PASSWORD" "secret" $secret "key" ($rr.passwordKey | default $db.passwordKey | default "password")) }}
{{- with $rr.hostKey }}
{{- include "plane.secretKeyEnv" (dict "name" "POSTGRES_READ_REPLICA_HOST" "secret" $secret "key" .) }}
{{- end }}
{{- with $rr.portKey }}
{{- include "plane.secretKeyEnv" (dict "name" "POSTGRES_READ_REPLICA_PORT" "secret" $secret "key" .) }}
{{- end }}
{{- with $rr.dbNameKey }}
{{- include "plane.secretKeyEnv" (dict "name" "POSTGRES_READ_REPLICA_DB" "secret" $secret "key" .) }}
{{- end }}
{{- end }}
{{- end -}}

{{/*
RabbitMQ credentials from an externally managed Secret. With the bundled broker,
env.rabbitmq_* are ignored and the chart's own Service is used.
*/}}
{{- define "plane.rabbitmqCredsEnv" -}}
{{- $mq := .Values.external_secrets.rabbitmq -}}
{{- if $mq.secretName }}
- name: RABBITMQ_HOST
  value: {{ include "plane.rabbitmqHost" . | quote }}
{{- if .Values.services.rabbitmq.local_setup }}
- name: RABBITMQ_PORT
  value: {{ include "plane.bundledRabbitmqPort" . | quote }}
- name: RABBITMQ_VHOST
  value: "/"
- name: RABBITMQ_SSL
  value: "0"
{{- else }}
- name: RABBITMQ_PORT
  value: {{ .Values.env.rabbitmq_port | default "5672" | quote }}
- name: RABBITMQ_VHOST
  value: {{ .Values.env.rabbitmq_vhost | default "/" | quote }}
- name: RABBITMQ_SSL
  {{/* The parts path has no URL scheme to carry TLS, so it needs an explicit flag.
       Amazon MQ for RabbitMQ listens on 5671 and refuses plaintext. */}}
  value: {{ .Values.env.rabbitmq_ssl | default false | ternary "1" "0" | quote }}
{{- end }}
{{- include "plane.secretKeyEnv" (dict "name" "RABBITMQ_USER" "secret" $mq.secretName "key" ($mq.usernameKey | default "username")) }}
{{- include "plane.secretKeyEnv" (dict "name" "RABBITMQ_PASSWORD" "secret" $mq.secretName "key" ($mq.passwordKey | default "password")) }}
{{- with $mq.hostKey }}
{{- include "plane.secretKeyEnv" (dict "name" "RABBITMQ_HOST" "secret" $mq.secretName "key" .) }}
{{- end }}
{{- with $mq.portKey }}
{{- include "plane.secretKeyEnv" (dict "name" "RABBITMQ_PORT" "secret" $mq.secretName "key" .) }}
{{- end }}
{{- with $mq.vhostKey }}
{{- include "plane.secretKeyEnv" (dict "name" "RABBITMQ_VHOST" "secret" $mq.secretName "key" .) }}
{{- end }}
{{- end }}
{{- end -}}

{{/* Bundled broker's first-boot user from the apps' Secret; explicit env wins over envFrom. */}}
{{- define "plane.rabbitmqServerCredsEnv" -}}
{{- $mq := .Values.external_secrets.rabbitmq -}}
{{- if include "plane.bundledRabbitmqFromSecret" . }}
{{- include "plane.secretKeyEnv" (dict "name" "RABBITMQ_DEFAULT_USER" "secret" $mq.secretName "key" ($mq.usernameKey | default "username")) }}
{{- include "plane.secretKeyEnv" (dict "name" "RABBITMQ_DEFAULT_PASS" "secret" $mq.secretName "key" ($mq.passwordKey | default "password")) }}
{{- /* The broker's first-boot vhost must be the one clients use: vhostKey, else "/". Set either way,
       so a RABBITMQ_DEFAULT_VHOST in rabbitmq_existingSecret (envFrom) can't override it. */}}
{{- if $mq.vhostKey }}
{{- include "plane.secretKeyEnv" (dict "name" "RABBITMQ_DEFAULT_VHOST" "secret" $mq.secretName "key" $mq.vhostKey) }}
{{- else }}
- name: RABBITMQ_DEFAULT_VHOST
  value: "/"
{{- end }}
{{- end }}
{{- end -}}

{{/*
Redis credentials from an externally managed Secret. Consumed on its own by the
live server. Plane AI doesn't get them: its Celery broker is RabbitMQ.
*/}}
{{- define "plane.redisCredsEnv" -}}
{{- $redis := .Values.external_secrets.redis -}}
{{- if $redis.secretName }}
- name: REDIS_HOST
  value: {{ include "plane.redisHost" . | quote }}
- name: REDIS_PORT
  value: {{ .Values.env.redis_port | default "6379" | quote }}
- name: REDIS_SSL
  value: {{ include "plane.truthyFlag" (.Values.env.redis_ssl | default false) | quote }}
{{- include "plane.secretKeyEnv" (dict "name" "REDIS_PASSWORD" "secret" $redis.secretName "key" ($redis.passwordKey | default "password")) }}
{{- with $redis.hostKey }}
{{- include "plane.secretKeyEnv" (dict "name" "REDIS_HOST" "secret" $redis.secretName "key" .) }}
{{- end }}
{{- with $redis.portKey }}
{{- include "plane.secretKeyEnv" (dict "name" "REDIS_PORT" "secret" $redis.secretName "key" .) }}
{{- end }}
{{- end }}
{{- end -}}

{{/*
Returns "true" in Redis Sentinel mode, i.e. when env.redis_sentinels is set. The
sentinels are run by the operator; the chart never deploys one.
*/}}
{{- define "plane.redisSentinel" -}}
{{- if trim (.Values.env.redis_sentinels | default "" | toString) -}}
true
{{- end -}}
{{- end -}}

{{/*
Returns "true" when the MCP server uses its own Redis (services.mcp_server.redis_url) and
none of the shared Redis settings: always in Sentinel mode, which the MCP server doesn't use.
*/}}
{{- define "plane.mcpOwnRedis" -}}
{{- if or (include "plane.redisSentinel" .) (trim (.Values.services.mcp_server.redis_url | default "" | toString)) -}}
true
{{- end -}}
{{- end -}}

{{/*
Normalizes a truthy value to "1" / "0" with the app's rule: 1/true/yes/on, any case.
Values can be booleans or strings (questions.yml and --set-string pass strings).
*/}}
{{- define "plane.truthyFlag" -}}
{{- has (lower (toString .)) (list "1" "true" "yes" "on") | ternary "1" "0" -}}
{{- end -}}

{{/*
Redis settings beyond plane.redisCredsEnv, in Sentinel mode only: the Sentinel
connection, the ACL usernames for the data nodes and the sentinels, and
REDIS_SSL_VERIFY. Plane's services read these only in Sentinel mode, so other
releases render as before.

Kept out of plane.redisCredsEnv on purpose: Plane AI includes that helper and isn't
part of Sentinel mode, so its env doesn't change.

Passwords given as plain values are not here: they go into each service's own
Secret (plane.redisSentinelSecretData), never into a manifest. With
external_secrets.redis they are secretKeyRef entries, like the rest of the mirror.
REDIS_SSL is emitted only when plane.redisCredsEnv does not already emit it.

Caller must indent to the correct depth (env list items).
*/}}
{{- define "plane.redisClientEnv" -}}
{{- /* Leaves out any entry extraEnv also sets: every workload appends extraEnv after these,
       and two entries with one name upset helm upgrade patches and GitOps diffs. The value
       in extraEnv is the one that applies. */}}
{{- $entries := include "plane.redisClientEnvEntries" . }}
{{- if and $entries .Values.extraEnv }}
{{- $taken := dict }}
{{- range .Values.extraEnv }}{{- if .name }}{{- $_ := set $taken (toString .name) true }}{{- end }}{{- end }}
{{- $kept := list }}
{{- range (fromYamlArray $entries) }}{{- if not (hasKey $taken .name) }}{{- $kept = append $kept . }}{{- end }}{{- end }}
{{- with $kept }}
{{ toYaml . }}
{{- end }}
{{- else }}
{{- $entries }}
{{- end }}
{{- end -}}

{{- define "plane.redisClientEnvEntries" -}}
{{- $redis := .Values.external_secrets.redis -}}
{{- $env := .Values.env -}}
{{- if include "plane.redisSentinel" . }}
- name: REDIS_SENTINELS
  value: {{ trim (toString $env.redis_sentinels) | quote }}
- name: REDIS_SENTINEL_MASTER
  value: {{ trim (toString $env.redis_sentinel_master) | quote }}
- name: REDIS_DB
  value: {{ $env.redis_db | default "0" | toString | quote }}
{{- if not $redis.secretName }}
- name: REDIS_SSL
  value: {{ include "plane.truthyFlag" ($env.redis_ssl | default false) | quote }}
{{- end }}
{{- /* '' leaves it unset so the app falls back to REDIS_SSL; an explicit false must
       still render, hence the kind check rather than a truthiness test. */}}
{{- if or (kindIs "bool" $env.redis_sentinel_ssl) (ne (toString ($env.redis_sentinel_ssl | default "")) "") }}
- name: REDIS_SENTINEL_SSL
  value: {{ include "plane.truthyFlag" $env.redis_sentinel_ssl | quote }}
{{- end }}
- name: REDIS_SSL_VERIFY
  value: {{ include "plane.truthyFlag" ($env.redis_ssl_verify | default false) | quote }}
{{- if and $redis.secretName $redis.sentinelUsernameKey }}
{{- include "plane.secretKeyEnv" (dict "name" "REDIS_SENTINEL_USERNAME" "secret" $redis.secretName "key" $redis.sentinelUsernameKey) }}
{{- else if $env.redis_sentinel_username }}
- name: REDIS_SENTINEL_USERNAME
  value: {{ $env.redis_sentinel_username | quote }}
{{- end }}
{{- if and $redis.secretName $redis.sentinelPasswordKey }}
{{- include "plane.secretKeyEnv" (dict "name" "REDIS_SENTINEL_PASSWORD" "secret" $redis.secretName "key" $redis.sentinelPasswordKey) }}
{{- end }}
{{- if and $redis.secretName $redis.usernameKey }}
{{- include "plane.secretKeyEnv" (dict "name" "REDIS_USERNAME" "secret" $redis.secretName "key" $redis.usernameKey) }}
{{- else if $env.redis_username }}
- name: REDIS_USERNAME
  value: {{ $env.redis_username | quote }}
{{- end }}
{{- end }}
{{- end -}}

{{/*
Sentinel-mode passwords given as plain values, as stringData entries for a
service's own Secret (app, live, silo, mcp-server). REDIS_PASSWORD only without
external_secrets.redis, whose passwordKey supplies it; REDIS_SENTINEL_PASSWORD
unless external_secrets.redis.sentinelPasswordKey supplies it. Operators using a
*_env_existingSecret put these keys in that Secret instead.

Caller must indent to the correct depth (stringData entries).
*/}}
{{- define "plane.redisSentinelSecretData" -}}
{{- $redis := .Values.external_secrets.redis -}}
{{- if include "plane.redisSentinel" . }}
{{- if and (not $redis.secretName) .Values.env.redis_password }}
REDIS_PASSWORD: {{ .Values.env.redis_password | quote }}
{{- end }}
{{- if and (not (and $redis.secretName $redis.sentinelPasswordKey)) .Values.env.redis_sentinel_password }}
REDIS_SENTINEL_PASSWORD: {{ .Values.env.redis_sentinel_password | quote }}
{{- end }}
{{- end }}
{{- end -}}

{{/*
OpenSearch credentials from an externally managed Secret. Kept separate from
plane.infraCredsEnv (which includes it) because Plane AI's workloads need these
without the database/broker/cache parts.

The application reads OPENSEARCH_USERNAME and OPENSEARCH_PASSWORD directly, so there
is no URL to recompose here either. Leaving both unset on AWS makes the API use SigV4
IAM auth instead, which is the better option when the domain supports it.

Caller must indent to the correct depth (env list items).
*/}}
{{- define "plane.opensearchCredsEnv" -}}
{{- $os := .Values.external_secrets.opensearch -}}
{{- if include "plane.externalOpensearch" . }}
{{- include "plane.secretKeyEnv" (dict "name" "OPENSEARCH_USERNAME" "secret" $os.secretName "key" ($os.usernameKey | default "username")) }}
{{- include "plane.secretKeyEnv" (dict "name" "OPENSEARCH_PASSWORD" "secret" $os.secretName "key" ($os.passwordKey | default "password")) }}
{{- end }}
{{- end -}}

{{/*
Infrastructure credentials for silo: Postgres, RabbitMQ and Redis, using the same
env var names as the Django services. Not OpenSearch — silo never queries it.

Caller must indent to the correct depth (env list items).
*/}}
{{- define "plane.siloInfraCredsEnv" -}}
{{- include "plane.postgresCredsEnv" . }}
{{- include "plane.rabbitmqCredsEnv" . }}
{{- include "plane.redisCredsEnv" . }}
{{- include "plane.redisClientEnv" . }}
{{- include "plane.storageCredsEnv" . }}
{{- end -}}

{{/*
Database credentials for Plane AI, which reads its own env var names rather than
the POSTGRES_* set: PLANE_PI_POSTGRES_* for its own database and
FOLLOWER_POSTGRES_* for its read path into the main Plane database. Both come from
the same external_secrets.database Secret — one managed instance hosting two
databases is the shape the chart provisions. A deployment with genuinely separate
credentials per database should use pi_api_env_existingSecret instead.

RabbitMQ is included because it is Plane AI's Celery broker: with
external_secrets.rabbitmq, pi builds its broker URL from these RABBITMQ_* parts, as
the api and silo do. Redis deliberately is NOT: pi doesn't use Redis, and
REDIS_* parts here would be a broker pi falls back to when it finds no RabbitMQ.

Caller must indent to the correct depth (env list items).
*/}}
{{- define "plane.piInfraCredsEnv" -}}
{{- $db := .Values.external_secrets.database -}}
{{- if $db.secretName }}
- name: PLANE_PI_POSTGRES_HOST
  value: {{ include "plane.postgresHost" . | quote }}
- name: PLANE_PI_POSTGRES_PORT
  value: {{ .Values.env.pgdb_port | default "5432" | quote }}
- name: PLANE_PI_POSTGRES_DB
  value: {{ .Values.env.pg_pi_db_name | default "plane_pi" | quote }}
{{- include "plane.secretKeyEnv" (dict "name" "PLANE_PI_POSTGRES_USER" "secret" $db.secretName "key" ($db.usernameKey | default "username")) }}
{{- include "plane.secretKeyEnv" (dict "name" "PLANE_PI_POSTGRES_PASSWORD" "secret" $db.secretName "key" ($db.passwordKey | default "password")) }}
- name: FOLLOWER_POSTGRES_HOST
  value: {{ include "plane.postgresHost" . | quote }}
- name: FOLLOWER_POSTGRES_PORT
  value: {{ .Values.env.pgdb_port | default "5432" | quote }}
- name: FOLLOWER_POSTGRES_DB
  value: {{ .Values.env.pgdb_name | default "plane" | quote }}
{{- include "plane.secretKeyEnv" (dict "name" "FOLLOWER_POSTGRES_USER" "secret" $db.secretName "key" ($db.usernameKey | default "username")) }}
{{- include "plane.secretKeyEnv" (dict "name" "FOLLOWER_POSTGRES_PASSWORD" "secret" $db.secretName "key" ($db.passwordKey | default "password")) }}
{{- with $db.hostKey }}
{{- include "plane.secretKeyEnv" (dict "name" "PLANE_PI_POSTGRES_HOST" "secret" $db.secretName "key" .) }}
{{- include "plane.secretKeyEnv" (dict "name" "FOLLOWER_POSTGRES_HOST" "secret" $db.secretName "key" .) }}
{{- end }}
{{- with $db.portKey }}
{{- include "plane.secretKeyEnv" (dict "name" "PLANE_PI_POSTGRES_PORT" "secret" $db.secretName "key" .) }}
{{- include "plane.secretKeyEnv" (dict "name" "FOLLOWER_POSTGRES_PORT" "secret" $db.secretName "key" .) }}
{{- end }}
{{- end }}
{{- include "plane.rabbitmqCredsEnv" . }}
{{- include "plane.opensearchCredsEnv" . }}
{{- include "plane.storageCredsEnv" . }}
{{- end -}}

{{/*
Returns "true" when THIS CHART has a TLS Secret to point an ingress at: either
the user supplied one via ssl.tls_secret_name, or cert-manager is set up to mint
one (ssl.generateCerts + ssl.createIssuer, which is what gates
templates/certs/certs.yaml).

Gates the `tls:` blocks. Never widen this to cover externally-terminated TLS --
referencing a Secret that nothing creates is the bug this helper exists to stop.
*/}}
{{- define "plane.chartManagedCert" -}}
  {{- if or .Values.ssl.tls_secret_name (and .Values.ssl.generateCerts .Values.ssl.createIssuer) -}}
    true
  {{- end -}}
{{- end -}}

{{/* "true" when the chart renders OpenShift Routes (same guard as templates/ingress-openshift.yaml). */}}
{{- define "plane.openshiftRoutes" -}}
  {{- if and .Values.ingress.enabled (eq (include "plane.ingressController" .) "openshift") .Values.license.licenseDomain -}}
    true
  {{- end -}}
{{- end -}}

{{/*
Returns "true" when users reach Plane over https://, whoever terminates it.

That is either a chart-managed certificate, the chart's OpenShift Routes (always
TLS), or ssl.externalTermination for TLS handled in front of Plane -- a cloud load balancer, Cloudflare, a service mesh,
or a Traefik entrypoint with its own certificate (`websecure.http.tls=true`).
The chart owns no Secret in that second case, so this must NOT be used to emit a
`tls:` block; use plane.chartManagedCert for that.

Drives ONLY the scheme of every self-referential URL handed to the app
(APP_BASE_URL, PLANE_FRONTEND_URL, PLANE_OAUTH_REDIRECT_URI,
EXPORT_DOWNLOAD_BASE_URL, ...).

Deliberately NOT the Traefik entrypoint. "Users are on https" says nothing about
which entrypoint traffic arrives on: an upstream terminator (ALB, NLB TLS
listener, Cloudflare) forwards cleartext, which lands on `web`, while a Traefik
entrypoint carrying its own certificate lands on `websecure`. Those need
opposite entrypoints from the same value, so the entrypoint derives from
plane.chartManagedCert instead and ingress.traefik.entryPoints overrides it.
*/}}
{{- define "plane.tlsEnabled" -}}
  {{- if or (eq (include "plane.chartManagedCert" .) "true") .Values.ssl.externalTermination (eq (include "plane.openshiftRoutes" .) "true") -}}
    true
  {{- end -}}
{{- end -}}

{{/*
The instance's own origins for CORS_ALLOWED_ORIGINS. With TLS on, only https: an http:// entry
lets the API accept that origin with credentials and drop the Secure flag on its cookies.
An https env.web_url counts as TLS on, because WEB_URL takes it over the ssl settings.
*/}}
{{- define "plane.ownOrigins" -}}
{{- if or (eq (include "plane.tlsEnabled" .) "true") (hasPrefix "https://" (lower (trim (.Values.env.web_url | default "")))) -}}
https://{{ .Values.license.licenseDomain }}
{{- else -}}
http://{{ .Values.license.licenseDomain }},https://{{ .Values.license.licenseDomain }}
{{- end -}}
{{- end -}}

{{/*
Traefik entrypoint names for the IngressRoute.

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
Email service TLS.

The email app (plane-ee apps/email, pkg/utils/certs.go GenerateCerts, called from
main.go) writes a self-signed keys/cert.pem + keys/key.pem under /opt/email at
startup unless both files already exist. So the keys volume only needs a Secret
when a real certificate is wanted; otherwise an emptyDir lets the app self-sign.

"plane.emailCertEnabled" -> "true" when the chart renders the cert-manager
Certificate for env.email_service_envs.smtp_domain: as before, unless
services.email_service.tls_secret_name names an existing Secret or
services.email_service.generateCert is false. Missing keys (an upgrade with
--reuse-values from an older chart) keep today's behaviour.
*/}}
{{- define "plane.emailCertEnabled" -}}
  {{- $es := .Values.services.email_service -}}
  {{- $generate := true -}}
  {{- if hasKey $es "generateCert" -}}
    {{- $generate = $es.generateCert -}}
  {{- end -}}
  {{- if and $es.enabled .Values.env.email_service_envs.smtp_domain (empty $es.tls_secret_name) $generate -}}
    true
  {{- end -}}
{{- end -}}

{{/*
Name of the Secret mounted at /opt/email/keys, or "" for an emptyDir (the app
self-signs). An existing Secret named by services.email_service.tls_secret_name
wins; otherwise the Secret the chart's Certificate writes, when it renders one.
*/}}
{{- define "plane.emailTlsSecretName" -}}
  {{- if .Values.services.email_service.tls_secret_name -}}
    {{- .Values.services.email_service.tls_secret_name -}}
  {{- else if eq (include "plane.emailCertEnabled" .) "true" -}}
    {{- printf "%s-mail-tls-secret" .Release.Name -}}
  {{- end -}}
{{- end -}}

{{/*
"true" when the email Certificate uses the release's namespaced <release>-cert-issuer.
Kept true for every email-enabled install that sets none of the new email TLS
values, so templates/certs/cert-issuers.yaml renders exactly as before; it turns
false only when the email Certificate points at another issuer
(services.email_service.certIssuerRef.name), uses an existing Secret
(tls_secret_name), or is switched off (generateCert: false).
*/}}
{{- define "plane.emailCertIssuerEnabled" -}}
  {{- $es := .Values.services.email_service -}}
  {{- $ref := $es.certIssuerRef | default dict -}}
  {{- $generate := true -}}
  {{- if hasKey $es "generateCert" -}}
    {{- $generate = $es.generateCert -}}
  {{- end -}}
  {{- if and $es.enabled (empty $ref.name) (empty $es.tls_secret_name) $generate -}}
    true
  {{- end -}}
{{- end -}}

{{/*
"true" when the global extraEnv may switch OpenSearch on: an entry named
OPENSEARCH_ENABLED whose value is "1" or "true" (any case), or one that takes its
value from valueFrom, which the chart cannot read at render time. extraEnv is
rendered in every api-family container's `env`, which wins over the
opensearch Secret in `envFrom`. Used only to decide whether the search-index
Job renders; a false positive is harmless, because the Job exits 0 at runtime
unless OPENSEARCH_ENABLED is exactly "1" (the only value the api treats as on).
*/}}
{{- define "plane.extraEnvOpensearchEnabled" -}}
  {{- $on := false -}}
  {{- range (.Values.extraEnv | default list) -}}
    {{- if and (kindIs "map" .) (eq (toString .name) "OPENSEARCH_ENABLED") -}}
      {{- if .valueFrom -}}
        {{- $on = true -}}
      {{- else if has (lower (toString (.value | default ""))) (list "1" "true") -}}
        {{- $on = true -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
  {{- if $on -}}true{{- end -}}
{{- end -}}

{{/*
Refuse to deploy a 4.x broker under an application build whose amqplib cannot
reach it. RabbitMQ >= 4.1 rejects any connection negotiating a frame_max below
8192 and amqplib defaulted to 4096 until 0.10.6, so an older Plane build loses
its silo/live consumers the moment the broker moves -- while every pod still
reports Ready. Measured on 4.2.9 and 4.3.5.

Only fires when this chart manages the broker, the pinned tag is 4.1 or newer
(a bare major tag like "4" counts: it tracks the newest 4.x), and
planeVersion is an exact release. Branch, preview and prerelease tags are
allowed through: they are unresolvable here and blocking them would be wrong
more often than right. Set the floor to "" to bypass.
*/}}
{{- define "plane.validateBrokerClientCompat" -}}
{{- $rmq := .rabbitmq -}}
{{- $floor := $rmq.minPlaneVersion | default "" -}}
{{- if $floor -}}
  {{- if not (regexMatch "^v?[0-9]+(\\.[0-9]+){0,2}$" $floor) -}}
    {{- fail (printf "\n\nrabbitmq.minPlaneVersion must be a version like \"3.2.0\", or \"\" to disable\nthe check. Got %q, which cannot be compared and would break every render.\n" $floor) -}}
  {{- end -}}
  {{- /* The tag from either image form, without a digest; a digest-only image is not compared. */ -}}
  {{- $img := $rmq.image | default "" -}}
  {{- $tag := "" -}}
  {{- if kindIs "map" $img -}}
    {{- $tag = $img.tag | default "" | toString -}}
  {{- else -}}
    {{- $tag = (fromJson (include "plane.imageParse" $img)).tag -}}
  {{- end -}}
  {{- $ver := regexFind "^[0-9]+(\\.[0-9]+)*" $tag -}}
  {{- $enforcesFrameMax := false -}}
  {{- if $ver -}}
    {{- $parts := splitList "." $ver -}}
    {{- if eq (len $parts) 1 -}}
      {{- $enforcesFrameMax = ge (atoi $ver) 4 -}}
    {{- else -}}
      {{- $p := concat $parts (list "0" "0") -}}
      {{- $enforcesFrameMax = semverCompare ">= 4.1.0" (printf "%s.%s.%s" (index $p 0) (index $p 1) (index $p 2)) -}}
    {{- end -}}
  {{- end -}}
  {{- if $enforcesFrameMax -}}
    {{- $pv := trimPrefix "v" (.planeVersion | default "") -}}
    {{- if regexMatch "^[0-9]+\\.[0-9]+\\.[0-9]+$" $pv -}}
      {{- if not (semverCompare (printf ">= %s" $floor) $pv) -}}
        {{- $msg := list
            (printf "RabbitMQ %s requires Plane >= %s, but planeVersion is %s." $tag $floor $pv)
            ""
            "RabbitMQ 4.1+ rejects connections negotiating frame_max below 8192, and the"
            "amqplib client in that Plane build still negotiates 4096. Moving the broker"
            "without moving the application drops the plane-exports, silo-api and"
            "silo-integrations consumers to zero -- integrations, imports and exports"
            "stop, while every pod continues to report Ready."
            ""
            "Pick one:"
            (printf "  1. Set planeVersion to %s or newer (upgrade both together)." $floor)
            "  2. Keep the broker on 3.13 for now: pin the rabbitmq image to"
            "     rabbitmq:3.13.6-management-alpine, upgrade planeVersion later,"
            "     then remove the pin."
            "  3. Bypass this check: set rabbitmq.minPlaneVersion to an empty string."
            | join "\n" -}}
        {{- fail (printf "\n\n%s\n" $msg) -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- end -}}
