# End-to-end test plan — ist-triage-soc2 staging

Target: `https://ist-triage-soc2-gv6v4zyvuq-ww.a.run.app` (SOC2-STAGING, synthetic data only, no PHI)
Current deployed revision: `ist-triage-soc2-00098-nog` (commit `8abfec6` — zod v3→v4 migration + dependency-audit license-allowlist fix)
Status: drafted, not yet executed live (blocked on working MFA access during this engineering session). Tester (Rishma) should use her own real login + MFA.
Companion spreadsheet: `IST_Health_E2E_Staging_Test_Plan.xlsx` (same 64 scenarios, with Pass/Fail tracking columns) — hand that one to the tester.

## A. Auth & session

1. Login with valid credentials → lands in the correct role-based view (nurse → Nurse Cockpit, manager → Service Manager Board, admin → Control Center).
2. Invalid password → rejected with a clear error, no session created.
3. MFA challenge (if the account is enrolled) completes correctly.
4. Logout clears the session; back button / refresh doesn't restore access.

## B. Core triage workflow (nurse role)

5. Start a new triage intake, enter chief complaint + vitals, confirm the rules-first disposition/severity floor behaves correctly — this is the safety-critical path.
6. Trigger a RED-flag scenario (e.g. abnormal vitals) and confirm it can't be silently downgraded without an override reason + rationale. This exercises `src/routes/approvalRouter.ts`, touched during the zod v4 migration.
7. Complete a triage → item appears correctly in the queue/Kanban board, in the correct lane.
8. SBAR drafting step produces a reasonable note.
9. Fit-to-fly preview for aviation/crew staff can be requested before the full triage is completed.
10. Out-of-range vital entry (e.g. implausible heart rate) is rejected with a clear validation message.

## C. Voice assessment

11. Submit a voice response during an assessment turn; the transcript is captured and displayed correctly.
12. Validate / correct / reject a completed voice turn, with corrected-answer and rejection-comment fields enforced as required.

## D. Call center gateway

13. An outbound call record's free-form metadata round-trips correctly on save/reload.
14. The call center gateway panel clearly shows dry-run/test-provider status; no real calls are placed.

## E. CCP (Continuous Communication Pipeline)

15. Draft an outbound CCP communication; if an approval step exists, it routes for approval rather than sending immediately.
16. Employee lookup within CCP returns the correct record, or a clear "not found" message.

## F. Queue & service manager views

17. Queue/Kanban board loads and reflects real-time state.
18. Service Manager Board (if the account can access it) shows the aggregate view correctly.

## G. Help Center & protocol search

19. Protocol search returns relevant results for a known clinical term; an empty/garbage query is handled gracefully.
20. Each Help Center library area loads without error.

## H. EMR / FHIR writeback

21. EMR/FHIR writeback for a completed encounter (dry-run mode) is accepted; a missing patient/practitioner ID is rejected with a clear validation message.

## I. Feedback

22. User feedback submission is accepted and confirmed; an empty submission is rejected.

## J. HRMS / staff validation

23. A known valid IST staff ID resolves to the correct profile; a clearly invalid ID is rejected with a clear "not found" message, not a silent failure.

## K. Admin / Control Center (admin role)

24. Role/permission management screen loads; a grant/revoke round-trips correctly. Directly exercises code touched by the dependency-audit/zod work.
25. Pagination/filtering on an admin list screen works — exercises the `z.coerce.number()` schemas reviewed during the zod migration.
26. MFA reset for a user clears enrollment and requires re-enrollment; the action is audit-logged.
27. Anomaly/alert threshold update saves and reflects back correctly.

## L. Security & access governance

28. Self-lockout prevention: an admin cannot revoke their own active role's management permission.
29. Privileged access elevation (PAM) request/approval routes correctly and grants/denies access consistently.
30. Session limits: terminating one of two active sessions for the same account immediately logs that session out; the other remains active.
31. Multi-tenant role boundary: a user scoped to one organization cannot view/act on another tenant's queue item.

## M. Qatar Airways aviation rules (`src/services/aviationRules.ts`)

32. Fit-to-fly gate fires for safety-sensitive crew (flight deck/cabin crew) reporting an operational symptom (dizzy, syncope, chest pain, shortness of breath): `fitToFlyStatus` → `medical-review-required` (or `restricted` if on duty), `fit-to-fly-review` tag added, `AVIATION_FIT_TO_FLY_SYMPTOM_GATE` matched in the trace.
33. Fit-to-fly gate does NOT fire for non-crew staff or non-operational symptoms — status stays `cleared`.
34. On-duty crew with a medical-review trigger is auto-escalated to `restricted` with a `duty-restriction` tag.
35. Outstation escalation: `outstation = true` with a station code adds `outstation-validation`, sets `outstationEscalationRequired`, and routes toward `OUTSTATION_TELECONSULT_ESCALATION`.
36. Sickness-leave validation affects fit-to-fly status only for safety-sensitive crew (on-duty → `restricted`, off-duty → `medical-review-required`), not for non-crew staff.
37. Recent-vaccination reaction flag (`recentVaccinationHours` ≤ 72 plus a reaction symptom) sets `vaccinationReactionFlag` and adds the `vaccination-reaction` tag.
38. Duty-status tagging: a non-active duty status (e.g. leave/suspended) adds a `duty-status-<value>` tag.

## N. Clinical scoring — NEWS2 (`src/services/news2Scoring.ts`)

39. Severe vitals produce `riskBand: RED_ALERT`, `severity: EMERGENCY`, `redAlertTriggered: true`, and route to a real emergency facility (e.g. Hamad Medical Corporation Adult ED), with a full NEWS2 sub-score trace.
40. Entirely normal vitals produce `riskBand: HOMECARE` and route to `SELF_CARE_WITH_CALLBACK_PRECAUTIONS`.
41. Mid-range abnormal vitals produce `URGENT`/`CLINIC_REVIEW`, routing to an intermediate facility (e.g. PHCC urgent care/teleconsult or HMC urgent review), not an ED and not homecare.
42. A pediatric dependent with severe vitals routes specifically to `SIDRA_MEDICINE_PEDIATRIC_ED`, not the adult ED.

## O. Dual-control privacy & audit

43. A privacy reveal request cannot be approved by the same account that requested it (segregation of duties); a distinct approver account succeeds, and both identities appear in the audit trail.
44. Audit events are visible to authorized roles with no edit/delete affordance anywhere in the UI (append-only/chained ledger).

## P. Help Center restricted content

45. Role-gated technical/restricted help content is hidden from a non-admin (nurse) account, including direct access attempts, and visible to an admin account.

## Q. Multi-protocol clinical content (five licensed protocols)

46. Each of the five licensed protocols returns its own exact-question care advice — no protocol's advice leaks into another via a shared disposition code.
47. An ambiguous/unmatched chief complaint does not auto-select a protocol; the nurse is prompted to disambiguate rather than the system guessing.

## R. Regression checks tied to the zod v3→v4 migration and dependency-audit fixes

48. A request with a `metadata`/record-typed field (e.g. a call center gateway payload, if reachable from the UI) round-trips correctly — exercises the `z.record(z.string(), ...)` signature fix in `src/types/callCenter.ts`, `src/types/clinicalContent.ts`, and `src/types/queue.ts`.
49. Aviation context defaults correctly (e.g. crew role defaults to `other`) when a non-crew staff member's triage submission omits all aviation-context fields.
50. General smoke: no unexpected console errors; environment banner correctly shows `SOC2-STAGING`.

## S. Insurance eligibility

51. Eligible insurance status displays with a correct note (coverage verified from the mock IST eligibility cache); the clinical disposition path is unaffected.
52. Ineligible / no-cache-entry insurance status never downgrades the clinical disposition — eligibility is informational only (`src/services/insurance.ts`).

## T. Dependent & age resolution

53. Triage for a staff member's dependent uses the dependent's own age/sex/date-of-birth, not the staff member's own profile (`src/services/hrms.ts`).
54. A pediatric dependent's calculated age correctly drives routing to `SIDRA_MEDICINE_PEDIATRIC_ED` (ties to scenario 42), confirming age resolution and facility routing are correctly linked.

## U. Global search (`src/services/globalSearch.ts`)

55. Global search returns relevant queue case results, ranked by match score, for a known term.
56. An empty or no-match query is handled gracefully — a clear "no results" state, no crash.

## V. AI/RAG shadow safety floor (`src/services/ragShadow.ts`)

57. Any visible AI/RAG shadow suggestion is clearly marked as suggestion-only and never causes the enforced disposition to fall below the deterministic rules-first safety floor — the explicit "No downgrade below deterministic safety floor" rule in the code.

## W. Bilingual clinical documentation (`src/services/triageNoteCompiler.ts`, `sbarCompiler.ts`)

58. A completed triage generates a bilingual (English/Arabic) SOAP-SBAR note reflecting symptoms, vitals, and disposition in both languages.
59. The SBAR note's "copy to clipboard" action produces a correctly structured SBAR payload (not raw JSON/malformed text) suitable for pasting into an external EMR/HCM system.

## X. Scheduled jobs admin (`src/services/scheduledJobsAdmin.ts`)

60. Admin can manually trigger a scheduled job ("run now") and see a clear success/failure result, not an indefinite pending state.
61. The job's run history/log reflects the manual run accurately after a refresh.

## Y. Reason-for-call voice capture (`src/services/reasonForCallVoiceCapture.ts`)

62. Reason-for-call audio capture at intake produces a transcription correctly linked to the resulting queue item.

## Z. Synthetic call simulation — ops/testing tool (`src/services/queueCallGenerator.ts`, `/queue/simulate`)

63. The `/queue/simulate` endpoint generates a complete, well-formed queue item (valid staff candidate, chief complaint, metadata) with no errors.
64. A supplied `simulatedTranscriptText` value flows correctly into the generated queue item's reason-for-call field.

## Explicitly out of scope for this UI test plan

- **Retention / legal-hold / privacy-erasure execution** (`src/services/retentionGovernance.ts`) — no admin UI route found; this runs via CLI/scheduled job only, and the weekly job is intentionally kept in dry-run mode pending Privacy/Legal approval (see the production-readiness remediation register). Not testable by clicking through the app.
- **Privacy incident notification workflow** (`src/services/privacyIncidentWorkflow.ts`) — no admin UI route found; same reasoning.

## Known accounts

- Admin + nurse (dual role): `rishma@irisstar.tech` — her own real credentials/MFA, not supplied here.
- Manager: `khalid@irisstar.tech`
- Nurse: `layla@irisstar.tech`

These are the accounts referenced by `src/scripts/pr014LiveUat.ts` for prior UAT runs against this same service. Credentials and MFA must be supplied by the account holder — not stored in this repo.
