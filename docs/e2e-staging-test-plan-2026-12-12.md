# End-to-end test plan — ist-triage-soc2 staging

Target: `https://ist-triage-soc2-gv6v4zyvuq-ww.a.run.app` (SOC2-STAGING, synthetic data only, no PHI)
Current deployed revision: `ist-triage-soc2-00098-nog` (commit `8abfec6` — zod v3→v4 migration + dependency-audit license-allowlist fix)
Status: drafted, not yet executed. Requires working login credentials for at least one role (ideally nurse, manager, and admin) before any scenario below can run.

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

## C. Queue & service manager views

9. Queue/Kanban board loads and reflects real-time state.
10. Service Manager Board (if the account can access it) shows the aggregate view correctly.

## D. Admin / Control Center (admin role)

11. Role/permission management screen loads; a grant/revoke round-trips correctly. Directly exercises code touched by the dependency-audit/zod work.
12. Pagination/filtering on an admin list screen works — exercises the `z.coerce.number()` schemas reviewed during the zod migration.

## E. Regression checks tied to the zod v3→v4 migration and dependency-audit fixes

13. A request with a `metadata`/record-typed field (e.g. a call center gateway payload, if reachable from the UI) round-trips correctly — exercises the `z.record(z.string(), ...)` signature fix in `src/types/callCenter.ts`, `src/types/clinicalContent.ts`, and `src/types/queue.ts`.
14. General smoke: no unexpected console errors; environment banner correctly shows `SOC2-STAGING`.

## Known accounts (passwords/MFA secrets not in this repo)

- Admin: `rishma@irisstar.tech`
- Manager: `khalid@irisstar.tech`
- Nurse: `layla@irisstar.tech`

These are the accounts referenced by `src/scripts/pr014LiveUat.ts` for prior UAT runs against this same service. Credentials must be supplied out-of-band before this plan can be executed.
