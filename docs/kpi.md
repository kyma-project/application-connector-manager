# Application Connector Module - KPI Framework

> **Version:** 1.0  
> **Date:** 2026-11-11  
> **Stakeholders:** Team, Varban, Artur  
> **Review cadence:** Quarterly

## Purpose

This document defines the Key Performance Indicators (KPIs) for the Application Connector Module (ACM). It covers the following:

- What each KPI measures and how it is collected
- Why it was chosen and what business value it reflects
- Thresholds (warning and critical) and the action plan for each breach

The KPIs are designed to surface technical performance, reliability, scalability, and product health in a form that is meaningful both to the engineering team and to management stakeholders.

## KPI Overview

| # | KPI | Category | Target | Warning | Critical |
|---|-----|----------|--------|---------|----------|
| [1](#module-availability) | Module Availability | Reliability | ≥ 99.9 % | < 99.9 % | < 99.5 % |
| [2](#application-gateway-latency-p99) | Gateway Latency p99 | Performance | ≤ 500 ms | > 500 ms | > 1 000 ms |
| [3](#application-gateway-error-rate) | Gateway Error Rate | Performance | ≤ 0.5 % | > 0.5 % | > 2 % |
| [4](#application-connectivity-validator-error-rate) | Validator Error Rate | Performance | ≤ 0.1 % | > 0.1 % | > 1 % |
| [5](#operator-reconciliation-success-rate) | Reconciliation Success Rate | Product Health | ≥ 99 % | < 99 % | < 95 % |
| [6](#module-installation-and-upgrade-success-rate) | Install and Upgrade Success Rate | Product Health | ≥ 99 % | < 99 % | < 95 % |
| [7](#test-coverage) | Test Coverage | Quality | reconciler ≥ 60 %, components ≥ 75 % | reconciler < 60 % or any component < 75 % | reconciler < 40 % or any component < 60 % |

## Reliability KPIs

### Module Availability

**Definition:** Percentage of time all three core ACM components, Application Gateway (CAG), Application Connectivity Validator (CACV), and Compass Runtime Agent (CRA), have their target replica count available.

**How it is measured:**

```promql
avg_over_time(
  min(
    kube_deployment_status_replicas_available{namespace="kyma-system",deployment=~"central-application-gateway|central-application-connectivity-validator|compass-runtime-agent"}
    /
    kube_deployment_spec_replicas{namespace="kyma-system",deployment=~"central-application-gateway|central-application-connectivity-validator|compass-runtime-agent"}
  ) [30d:]
) * 100
```

Yields the percentage of time all three deployments had full replica count. Alert fires when the value drops below 99.9 %.

**Why it was chosen:**
ACM sits on the critical path for every inbound event from external systems and every outbound API call from Kyma workloads. Any period of partial or full unavailability directly blocks customer extensions. This KPI is the single most visible indicator of whether the module is serving its purpose.

**Thresholds and action plan:**

**Warning** — < 99.9 % in a 30-day window:
1. Identify the affected component and the time window.
2. Check pod events and logs for OOMKills, CrashLoops, or evictions.
3. Review recent deployments or config changes.
4. Adjust resource limits or HPA settings if needed.
5. Notify the team at the next standup.

**Critical** — < 99.5 % in a 30-day window, or any 5-minute outage of all replicas of a component:
1. Declare incident.
2. Page on-call engineer.
3. Roll back the last deployment or config change if applicable.
4. Scale up replicas manually if autoscaler is stuck.
5. Post incident summary.
6. Create follow-up task to prevent recurrence.

## Performance KPIs

### Application Gateway Latency (P99)

**Definition:** The 99th-percentile end-to-end proxied request latency observed by Application Gateway, measured from request receipt at the gateway until the response is forwarded back to the Kyma workload. This includes network and external target-system latency.

**How it is measured:**

```promql
histogram_quantile(0.99,
  rate(http_request_duration_seconds_bucket{namespace="kyma-system",app="central-application-gateway"}[5m])
)
```

Reported as daily p99 on the dashboard; the alert fires when the value exceeds 500 ms for a sustained 5-minute window. Break down by `app_name` label to isolate slow external targets from gateway-internal issues.

**Why it was chosen:**
Application Gateway sits on every outbound call from a Kyma workload to an external API. High proxied latency degrades the responsiveness of every customer extension that calls external systems (S/4HANA, BTP services, third-party APIs). The p99 is chosen over average because tail latency directly affects the worst-case user experience. When the p99 spikes, filtering by `app_name` label will reveal whether the cause is a slow external target or a gateway-internal issue (for example, token-cache miss, connection pool exhaustion).

**Thresholds and action plan:**

**Warning** — p99 > 500 ms sustained for 5 min:
1. Check if a specific application or target system is causing the tail latency (filter by `app_name` label).
2. Inspect OAuth token cache hit rate — a miss forces an extra round-trip.
3. Review HPA state: is the gateway under CPU/memory pressure?

**Critical** — p99 > 1 000 ms sustained for 5 min:
1. Declare incident.
2. Immediately check if a single slow target is dragging up the p99 — if so, consider rate-limiting or isolating it.
3. Scale up gateway replicas.
4. If a recent deployment is correlated, roll back.
5. Post incident summary.

### Application Gateway Error Rate

**Definition:** Percentage of proxied requests that result in a 5xx response code returned to the Kyma workload, excluding cases where the external target system itself responded with 5xx (which are rewritten to 502 with a `Target-System-Status` header).

**How it is measured:**

```promql
sum(rate(http_requests_total{namespace="kyma-system",app="central-application-gateway",code=~"5..",origin="acm"}[5m]))
/
sum(rate(http_requests_total{namespace="kyma-system",app="central-application-gateway"}[5m]))
* 100
```

The `origin="acm"` label distinguishes ACM-generated 5xx responses from target-system errors forwarded as 502 with a `Target-System-Status` header. The alert fires when the ratio exceeds 0.5 % over a 5-minute window.

**Why it was chosen:**
Errors from Application Gateway break outbound API calls from Kyma workloads. Unlike latency, errors have immediate functional impact - a failed call means the customer's extension logic did not execute. Distinguishing ACM-origin errors from target errors is critical so the team knows whether to act or to communicate to the customer that the issue is on the external system side.

**Thresholds and action plan:**

**Warning** — ACM-origin error rate > 0.5 % over 5 min:
1. Check gateway logs for auth failures (OAuth, mTLS), DNS resolution errors, or connection timeouts.
2. Verify the Application CR for the affected app has correct credentials.
3. Alert team.

**Critical** — ACM-origin error rate > 2 % over 5 min:
1. Declare incident.
2. Determine if errors are global (all apps) or isolated (one app/target).
3. If global: check gateway pod health, restart if in bad state.
4. If isolated: investigate the specific Application CR and its credentials secret.

### Application Connectivity Validator Error Rate

**Definition:** Percentage of inbound requests from external systems rejected by the Application Connectivity Validator due to certificate validation failure.

**How it is measured:**

```promql
sum(rate(http_requests_total{namespace="kyma-system",app="central-application-connectivity-validator",code=~"4.."}[5m]))
/
sum(rate(http_requests_total{namespace="kyma-system",app="central-application-connectivity-validator"}[5m]))
* 100
```

4xx responses from the validator represent certificate rejections. The alert fires when the ratio exceeds 0.1 % over a 5-minute window. Expected baseline is near zero under normal operation.

**Why it was chosen:**
The validator is the security gatekeeper for all inbound event traffic. A high rejection rate indicates either a security attack (spoofed requests), a misconfiguration, or a certificate expiry/mismatch on the external system side. Because false rejections block legitimate event delivery, even a small unexpected increase warrants investigation.

**Thresholds and action plan:**

**Warning** — rejection rate > 0.1 % over 5 min:
1. Check validator logs for the certificate subject being rejected.
2. Correlate with the CompassConnection CR sync status — a sync failure may have caused a stale certificate.

**Critical** — rejection rate > 1 % over 5 min, or a known-good external system is consistently rejected:
1. Declare incident.
2. Inspect the Certificate Secret in the cluster — has the certificate been updated or corrupted?
3. If the certificate looks correct, check Istio Gateway configuration for mTLS policy changes.

## Product Health KPIs

### Operator Reconciliation Success Rate

**Definition:** Percentage of ApplicationConnector CR reconciliation cycles that complete without error, as recorded in the CR status.

**How it is measured:**

```promql
sum(rate(acm_reconcile_total{namespace="kyma-system",controller="applicationconnector",result="success"}[24h]))
/
sum(rate(acm_reconcile_total{namespace="kyma-system",controller="applicationconnector"}[24h]))
* 100
```

The operator must export a `acm_reconcile_total` counter labelled by `result` (`success` or `error`). The `ApplicationConnector` CR `.status.state` field alone is not sufficient — it is overwritten on each reconcile and cannot distinguish individual cycle outcomes.

**Why it was chosen:**
The ACM Kubernetes operator is responsible for the full lifecycle of all module components. A failed reconciliation means the cluster may be running a misconfigured or partially deployed module, which can cause subtle, hard-to-diagnose issues for customers. Since the operator is the control plane of ACM, its health directly determines the reliability of everything else.

**Thresholds and action plan:**

**Warning** — success rate < 99 % over 24 h:
1. Inspect ApplicationConnector CR status conditions and events.
2. Check operator logs for the reconcile error.
3. Common causes: missing Istio CRDs (dependency check), apply conflicts, transient API server errors.
4. Verify all dependency components (Istio) are healthy.

**Critical** — success rate < 95 % over 24 h, or a CR is stuck in `Error` state for > 30 min:
1. Declare incident.
2. Collect operator logs and CR status snapshot.
3. If caused by a bad deployment: roll back.
4. If caused by a broken CR state: delete and recreate the ApplicationConnector CR (last resort, document impact first).
5. Post root-cause analysis.

### Module Installation and Upgrade Success Rate

**Definition:** Percentage of ACM module installations and upgrades (triggered using Kyma dashboard or lifecycle manager) that complete successfully, reaching `Ready` state, within 15 minutes.

**How it is measured:**

After each module enable or upgrade operation, poll the `ApplicationConnector` CR status until it reaches `Ready` or the 15-minute timeout expires:

```bash
kubectl wait applicationconnector/default \
  --for=condition=Ready \
  --timeout=15m \
  -n kyma-system
```

Track the exit code per release version in CI. A non-zero exit code (timeout or error condition) counts as a failed installation. Success rate is reported as the fraction of passing runs across all installations of a given release.

**Why it was chosen:**
Installation and upgrade success is the first experience a customer has with ACM. A failed installation blocks any value delivery and creates immediate support burden. Tracking this across releases enables early detection of regressions introduced in the packaging, operator startup, or CRD migration path before they reach a large number of customers.

**Thresholds and action plan:**

**Warning** — < 99 % success rate across installations of a given release:
1. Analyse which step fails (dependency check, apply, verify).
2. Check if a specific cluster configuration (Kubernetes version, Istio version) is causing failures.
3. Consider patching the release before broader rollout.

**Critical** — < 95 % success rate, or installation/upgrade failure confirmed on a production customer cluster:
1. Halt further rollout of the affected release.
2. Provide a hotfix or rollback path.
3. Post-mortem required.

## Code Quality and Maintenance KPIs

### Test Coverage

**Definition:** Percentage of business-critical Go code covered by unit and integration tests. Business-critical code is defined as hand-written logic in the packages that directly implement ACM's core value — excluding generated files (`zz_generated.*`, `pkg/client/**`), test mocks (`**/mocks/**`), and test helpers. This represents approximately 64 % of the total Go source files in the repository (183 of 286 non-test files).

The following table lists the business-critical packages and their current coverage baseline (as of 2026-11-18):

| Component | Package(s) | Current coverage |
|-----------|-----------|-----------------|
| Operator | `pkg/reconciler` (FSM, apply, verify, delete, dependencies) | 18 % |
| Application Gateway | `internal/proxy`, `internal/csrf`, `internal/metadata`, `internal/authorization` | ~83 % |
| Compass Runtime Agent | `internal/compass`, `internal/kyma`, `internal/certificates`, `internal/secrets` | ~88 % |
| Connectivity Validator | `internal/validationproxy`, `internal/controller` | ~73 % |

The operator reconciler (`pkg/reconciler`) is the highest-risk gap: it is the control plane of the entire module, yet its current coverage is 18 %. The remaining three components are reasonably well covered at 73-88 %.

**How it is measured:**

Run per component root in CI on every pull request, excluding generated and mock packages:

```bash
go test ./... \
  -coverpkg=$(go list ./... | grep -Ev 'zz_generated|pkg/client|/mocks' | tr '\n' ',') \
  -coverprofile cover.out

go tool cover -func cover.out
```

Coverage is reported per business-critical package. The operator reconciler (`pkg/reconciler`) is tracked separately because of its disproportionate risk.

**Why it was chosen:**
The test coverage gap in `pkg/reconciler` means that reconciliation failures, deletion errors, and dependency check regressions can ship silently — these are the exact paths most likely to cause customer-visible outages. The KPI targets are set relative to what is achievable and meaningful for each component, not as a single aggregate that would allow the critical operator gap to hide behind healthy component scores.

**Thresholds and action plan:**

**Warning — operator reconciler** (`pkg/reconciler`) coverage drops below 60 %:
1. Review recent PRs that removed or skipped tests in the reconciler.
2. Prioritise coverage of: error recovery (deploy fails / patch fails), deletion / finalizer cleanup, `sFnCheckDependencies`, the update path after CR is already `Ready`, and Compass runtime agent scale-down when its secret is deleted.

**Warning — components** (Gateway, CRA, Validator) coverage drops below 75 % in any business-critical package:
1. Identify which package regressed and which PR caused it.
2. Add missing tests before merging the next feature touching that package.

**Critical — operator reconciler** coverage drops below 40 %:
1. Freeze new feature work in the operator until coverage is restored to at least 60 %.
2. Treat as a quality incident — add recovery tasks to the team's sprint with explicit owners.

**Critical — any component** coverage drops below 60 %:
1. Identify and resolve the largest uncovered blocks before the next release.
2. Escalate to team lead if the regression cannot be addressed within one sprint.

## Measurement Infrastructure

### Data Sources

| Source | Provides |
|--------|---------|
| Prometheus + custom ACM metrics | Gateway latency, error rates, throughput, reconcile counters |
| Kubernetes API (CR status fields) | ApplicationConnector CR state |
| CI/CD pipeline results | Install/upgrade success rate, test coverage |

### Dashboard

A shared Grafana dashboard must be maintained with the following:

- One panel per KPI from the overview table (see [KPI Overview](#kpi-overview)).
- Traffic-light colour coding matching the warning/critical thresholds.
- A 30-day historical trend view for reliability KPIs.
- An incident log panel showing open incidents and their age.

### Alerting

Prometheus alerting rules must be defined for all KPIs that can be measured in real time (Reliability, Performance, Scalability, and Product Health KPIs). Alert severity must map to the warning/critical levels defined per KPI. Alerts must fire to the team's primary notification channel and page the on-call engineer for critical alerts.

## Review Process and Stakeholder Alignment

### Quarterly KPI Review

The team conducts a quarterly KPI review meeting covering:

1. **Status review** — traffic-light status for all KPIs against their targets.
2. **Trend analysis** — which KPIs are improving, stable, or degrading over time?
3. **Action item follow-up** — were action items from the previous quarter completed?
4. **Stakeholder session** — Varban and Artur are invited to the quarterly review to:
   - Validate that the KPIs still reflect business objectives.
   - Raise new requirements or adjust thresholds based on customer feedback.
   - Review open incidents and their resolution quality.

### Feedback Loop

Changes to KPI definitions, thresholds, or action plans must be the following:

- Proposed as a pull request to this file.
- Reviewed by at least one team member and one stakeholder (Varban or Artur) before merging.
- Announced to the team in the next standup after merging.

### Continuous Improvement Commitment

The KPIs defined here support continuous improvement by:

- **Proactive issue identification:** Real-time alerting on warning thresholds catches degradation before it becomes critical.
- **Transparency across teams:** The shared dashboard and quarterly review ensure that reliability and quality are visible to all stakeholders, not just engineers.
- **Learning from incidents:** MTTR tracking and post-mortems feed directly into improvements to runbooks, alerting, and architecture.
- **Shared understanding:** KPI definitions, measurement methods, and action plans are documented here so any team member can interpret a metric consistently and act without ambiguity.
