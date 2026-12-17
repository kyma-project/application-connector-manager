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

The table below gives a concise overview of all KPIs. The ID in each row links to the full definition, thresholds, and action plans in the sections below.

- **What is measured** — the technical signal being tracked.
- **What it represents** — the operational or product-level meaning of that signal.
- **Business value** — why this matters from a customer and business perspective.

| ID | KPI Name | Category | What is measured | What it represents | Business value |
|----|----------|----------|------------------|--------------------|----------------|
| [1](#module-availability) | Module Availability | Reliability | Percentage of time all three ACM deployments (CAG, CACV, CRA) have their full replica count available | Whether the module's core components are up and serving traffic | ACM sits on the critical path for every inbound event and outbound API call. Any unavailability directly blocks customer extensions. |
| [2](#application-gateway-latency-p99) | Gateway Latency p99 | Performance | p99 end-to-end proxied request latency at Application Gateway over a 5-minute window | How fast ACM forwards outbound calls from Kyma workloads to external APIs | Tail latency directly affects the worst-case user experience for every customer extension that calls external systems. |
| [3](#application-gateway-error-rate) | Gateway Error Rate | Performance | Percentage of proxied requests returning ACM-origin 5xx responses over a 5-minute window | How reliably ACM forwards outbound calls without internal errors | Errors have immediate functional impact — a failed call means the customer's extension logic did not execute. |
| [4](#application-connectivity-validator-error-rate) | Validator Error Rate | Performance | Percentage of inbound requests rejected by the Connectivity Validator due to certificate failure over a 5-minute window | How reliably ACM accepts legitimate inbound events from external systems | False rejections block event delivery silently; even a small unexpected rate warrants immediate investigation. |
| [5](#operator-reconciliation-success-rate) | Reconciliation Success Rate | Product Health | Percentage of ApplicationConnector CR reconciliation cycles completing without error over a 24-hour window | Whether the operator is reliably managing the full ACM component lifecycle | A failed reconciliation can leave the cluster running a misconfigured module, causing subtle customer-visible issues. |
| [6](#module-installation-and-upgrade-success-rate) | Install and Upgrade Success Rate | Product Health | Percentage of ACM module installations and upgrades reaching `Ready` state within 15 minutes, tracked per release | Whether new ACM versions install and upgrade reliably | Installation failure is the customer's first experience with ACM — it blocks all value delivery and creates immediate support burden. |
| [7](#test-coverage) | Test Coverage | Quality | Percentage of business-critical Go code covered by unit and integration tests, measured per component in CI | The team's ability to detect regressions before they reach production | Low coverage in the operator reconciler means bugs in provisioning, deletion, and error-recovery paths can ship silently. |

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

**Thresholds:**

| Level | Value | Meaning |
|-------|-------|---------|
| Target | ≥ 99.9 % | All components fully available |
| Warning | 99.5 – 99.9 % | Degraded availability; investigate before it widens |
| Critical | < 99.5 %, or any 5-minute full outage of one component | Active availability incident |

**Actions — Warning:** Identify the affected component and time window. Check pod events and logs for OOMKills, CrashLoops, or evictions. Review recent deployments or config changes and adjust resource limits or HPA settings if needed.

**Actions — Critical:** Declare incident and page on-call engineer. Roll back the last deployment or config change if correlated. Scale up replicas manually if autoscaler is stuck. Post incident summary and create a follow-up task to prevent recurrence.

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

**Thresholds:**

| Level | Value | Meaning |
|-------|-------|---------|
| Target | ≤ 500 ms | Acceptable tail latency |
| Warning | 500 ms – 1 000 ms | Elevated latency; investigate before customer impact widens |
| Critical | > 1 000 ms | Tail latency incident; immediate action required |

**Actions — Warning:** Check if a specific application or target system is causing tail latency by filtering on the `app_name` label. Inspect OAuth token cache hit rate and review HPA state for CPU/memory pressure.

**Actions — Critical:** Declare incident. Isolate or rate-limit any single slow target dragging up the p99. Scale up gateway replicas and roll back any correlated recent deployment. Post incident summary.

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

**Thresholds:**

| Level | Value | Meaning |
|-------|-------|---------|
| Target | ≤ 0.5 % | Gateway functioning correctly |
| Warning | 0.5 – 2 % | Elevated ACM-origin errors; investigate root cause |
| Critical | > 2 % | Systemic gateway failure; incident |

**Actions — Warning:** Check gateway logs for auth failures (OAuth, mTLS), DNS resolution errors, or connection timeouts. Verify the Application CR for the affected app has correct credentials.

**Actions — Critical:** Declare incident. Determine whether errors are global (all apps) or isolated (one app/target). If global, check gateway pod health and restart if in bad state. If isolated, investigate the specific Application CR and its credentials secret.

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

**Thresholds:**

| Level | Value | Meaning |
|-------|-------|---------|
| Target | ≤ 0.1 % | Only invalid certificates rejected |
| Warning | 0.1 – 1 % | Unexpected rejections; investigate certificate or config issue |
| Critical | > 1 %, or a known-good external system consistently rejected | Active inbound traffic incident |

**Actions — Warning:** Check validator logs for the certificate subject being rejected. Correlate with the CompassConnection CR sync status to determine whether a sync failure caused a stale certificate.

**Actions — Critical:** Declare incident. Inspect the Certificate Secret in the cluster for corruption or unexpected updates. If the certificate looks correct, check Istio Gateway configuration for mTLS policy changes.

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

**Thresholds:**

| Level | Value | Meaning |
|-------|-------|---------|
| Target | ≥ 99 % | Operator reliably managing all components |
| Warning | 95 – 99 % | Elevated reconcile failures; investigate before they compound |
| Critical | < 95 %, or any CR stuck in `Error` state for > 30 min | Operator incident |

**Actions — Warning:** Inspect ApplicationConnector CR status conditions and events. Check operator logs for the reconcile error — common causes are missing Istio CRDs, apply conflicts, or transient API server errors.

**Actions — Critical:** Declare incident. Collect operator logs and CR status snapshot. Roll back if caused by a bad deployment. As a last resort, delete and recreate the ApplicationConnector CR (document impact first). Post root-cause analysis.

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

**Thresholds:**

| Level | Value | Meaning |
|-------|-------|---------|
| Target | ≥ 99 % | Module installs and upgrades reliably |
| Warning | 95 – 99 % | Elevated failure rate; investigate before broader rollout |
| Critical | < 95 %, or any failure on a production customer cluster | Release incident |

**Actions — Warning:** Analyse which step fails (dependency check, apply, verify) and check whether a specific cluster configuration (Kubernetes version, Istio version) is the cause. Consider patching the release before broader rollout.

**Actions — Critical:** Halt further rollout of the affected release, provide a hotfix or rollback path, and conduct a post-mortem.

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

**Thresholds:**

| Level | Operator reconciler (`pkg/reconciler`) | Components (Gateway, CRA, Validator) |
|-------|----------------------------------------|--------------------------------------|
| Target | ≥ 60 % | ≥ 75 % per business-critical package |
| Warning | 40 – 60 % | 60 – 75 % in any package |
| Critical | < 40 % | < 60 % in any package |

**Actions — Warning (operator reconciler):** Review recent PRs that removed or skipped tests. Focus new tests on error recovery, deletion/finalizer cleanup, `sFnCheckDependencies`, the update path after CR is `Ready`, and CRA scale-down when its secret is deleted.

**Actions — Warning (components):** Identify which package regressed and add missing tests before merging the next feature touching that package.

**Actions — Critical (operator reconciler):** Freeze new feature work in the operator until coverage is restored to at least 60 %. Treat as a quality incident with explicit sprint owners.

**Actions — Critical (any component):** Identify and resolve the largest uncovered blocks before the next release. Escalate to team lead if not addressable within one sprint.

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
