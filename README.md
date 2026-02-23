# Field Usage Telemetry (FUT) — Salesforce Managed Package

**"Do your reps actually use this field, or is it just clutter?"**

FUT answers the question that native Salesforce tools cannot: **do humans actually consume a field on record pages?**

---

## What it does

| Capability | How |
|------------|-----|
| **Field Discovery** | Enumerates every field on a target object (e.g. Opportunity), describing type, label, and whether it's custom |
| **Population Scoring** | Samples the most recent 1,000 records to compute what % have a non-null value |
| **Dependency Checking** | Calls the Tooling API to find report, flow, validation rule, formula, and layout references |
| **Hide Confidence Score** | Composite 0–100 score (high = safe to hide): weighted blend of population, dependency, and interaction signals |
| **Pilot Reveal Telemetry** | Custom Record Detail LWC masks candidate fields; each Reveal click is timestamped, user-attributed, and duration-tracked |
| **Admin Dashboard** | Per-field KPIs: total reveals, unique revealers, last revealed, recommendation badge |

---

## Architecture

```
force-app/main/default/
│
├── objects/
│   ├── FUT_Field_Config__c/          # One record per object-field being tracked
│   ├── FUT_Field_Interaction__c/     # One record per reveal/view/copy event
│   └── FUT_Pilot_Config__c/          # Pilot scope: which users/profiles, date range
│
├── classes/
│   ├── FieldDiscoveryService.cls     # Describe fields; Tooling API dependency checks; population SOQL
│   ├── FieldScoringService.cls       # Composite score algorithm; Batchable for bulk scoring
│   ├── TelemetryService.cls          # Write + read path for interaction events
│   ├── RecordDetailController.cls    # LWC controller: pilot check + field value bundle
│   ├── FieldConfigController.cls     # LWC controller: field discovery CRUD + score triggers
│   ├── TelemetryController.cls       # LWC controller: interaction logging + dashboard read
│   ├── DependencyRefreshJob.cls      # Queueable with callout: refresh deps + rescore
│   ├── FieldScoringServiceTest.cls   # Unit tests for scoring logic
│   └── TelemetryServiceTest.cls      # Unit tests for telemetry write/read
│
├── lwc/
│   ├── futRecordDetail/              # Drop-in replacement for the standard Record Detail
│   ├── futFieldTile/                 # Single field tile: masking, Reveal, Copy, telemetry
│   ├── futAdminDashboard/            # Admin analytics: KPI tiles + sortable field table
│   └── futFieldScoring/             # Admin discovery: browse all fields, toggle tracking
│
├── permissionsets/
│   ├── FUT_Admin.permissionset       # Full access for Salesforce admins
│   └── FUT_Pilot_User.permissionset  # Minimal pilot-user access (read configs, write events)
│
├── applications/
│   └── FUT_Admin_App.app             # Lightning App with Dashboard + Field Scoring tabs
│
└── tabs/
    ├── FUT_Dashboard.tab             # Admin dashboard tab (futAdminDashboard LWC)
    ├── FUT_Field_Scoring.tab         # Field scoring tab (futFieldScoring LWC)
    ├── FUT_Field_Config__c.tab       # Object tab for FUT_Field_Config__c
    ├── FUT_Pilot_Config__c.tab       # Object tab for FUT_Pilot_Config__c
    └── FUT_Field_Interaction__c.tab  # Object tab for raw interaction records
```

---

## How the scoring works

```
Hide Confidence Score (0–100) =
  (40% × population_sub_score)     // low population → safe to hide
+ (35% × dependency_sub_score)     // few deps → safe to hide
+ (25% × interaction_sub_score)    // few reveals → safe to hide

population_sub_score  = 100 − population_%
dependency_sub_score  = max(0, 100 − deps × 20)
interaction_sub_score = max(0, 100 − reveals × 10)

Recommendation:
  ≥ 70  → Safe to Hide
  40–69 → Review Needed
  < 40  → Keep
```

---

## Admin setup guide

### Step 1 — Assign permission sets
- Assign **FUT Admin** to your Salesforce admin(s).
- Assign **FUT Pilot User** to the pilot group (or rely on Profile-based pilot config).

### Step 2 — Discover and configure fields
1. Open the **Field Usage Telemetry** Lightning App.
2. Navigate to the **Field Scoring** tab.
3. Select your target object (default: Opportunity).
4. Toggle **Track?** for each field you want to monitor.
5. Toggle **Candidate Hide?** for fields you suspect can be removed.
6. Click **Score All Tracked** to compute population % and dependency counts.
7. Review the **Recommendation** column.

### Step 3 — Create a pilot
1. Navigate to the **FUT Pilot Configs** tab.
2. Create a new record:
   - **Pilot Name**: e.g. `Opp Fields Q2 2025`
   - **Object API Name**: `Opportunity`
   - **Is Active**: ✓
   - **Start Date / End Date**: your pilot window
   - **Profile Names** and/or **User IDs**: scope the pilot
3. Save.

### Step 4 — Swap the Record Detail component
1. Open Lightning App Builder for the Opportunity record page.
2. **Remove** (or leave hidden) the standard Record Detail component.
3. **Drag** the **FUT Record Detail** component into the Details section.
4. Assign the modified page to the pilot app/profile combination.
5. Save & Activate.

> Pilot users will now see standard fields normally and candidate-hide fields masked with a **Reveal** button.

### Step 5 — Monitor telemetry
- Open the **FUT Dashboard** tab.
- Filter by date range (7 / 30 / 90 days / all time).
- Fields with 0 reveals over the pilot period → **Safe to Hide**.

---

## Key design decisions

| Decision | Rationale |
|----------|-----------|
| Custom Record Detail LWC | The only supported path for true field-level "viewed" telemetry; standard Record Detail has no hook for field-level events |
| Read-only MVP + Edit modal | Avoids replicating complex inline-edit behavior (validation rules, automation side effects, field-type nuances); deferred to v2 |
| Tooling API for dependencies | Only API that exposes report/flow/validation rule field references without expensive package metadata parsing |
| Batchable scoring | Keeps scoring decoupled from LWC rendering; can run nightly via Scheduled Apex |
| `with sharing` everywhere | Ensures row-level security; admins get mod-all via permission set, not class elevation |

---

## MVP boundaries (v1)

- **Objects supported**: any SObject (default UI targets Opportunity)
- **Edit**: read-only Details tab; native Edit modal for mutations
- **Inline edit**: v2 roadmap
- **Field types tracked**: all accessible field types
- **Dependency check**: requires `ViewSetup` permission; gracefully degrades if callout fails
- **Scaling**: population query samples ≤ 1,000 records; scoring batch handles large field counts

---

## Development

```bash
# Authenticate to a scratch org
sf org login scratch --alias fut-dev --set-default

# Push source
sf project deploy start

# Run tests
sf apex run test --code-coverage --result-format human

# Open the org
sf org open --path /lightning/app/FUT_Admin_App
```

---

## Roadmap

| Phase | Feature |
|-------|---------|
| v1 (current) | Field discovery, dependency scoring, reveal telemetry, admin dashboard |
| v2 | Inline edit for text/number/date/currency fields (generic, no per-customer build) |
| v2 | Scheduled nightly scoring job |
| v2 | Slack / email digest: "5 fields safe to hide on Opportunity" |
| v3 | Multi-object support (Account, Contact, Lead) via unified dashboard |
| v3 | Managed package namespace + AppExchange listing |
