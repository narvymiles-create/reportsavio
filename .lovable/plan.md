# Dual Marks Entry System

## What you will get

### Online edition
- **Settings → Marks Entry Settings:** choose Centralised or Teacher-Based entry. Existing schools remain Centralised by default.
- **Teacher accounts:** administrators invite teachers using their existing teacher profile and email; teachers sign in with their own accounts.
- **Assignments:** assign each teacher to a year, term, class, optional stream, and Primary subject or Nursery learning area.
- **Teacher marks entry:** reuse the existing Primary and Nursery registers for drafts, editing, submission and status. Teachers see only their current assignments.
- **Administrator review:** progress and missing-mark counts, submitted-work review, approve/reject/return, authorised editing and unlocking.
- **History:** submission events and before/after mark audit records identify the teacher or administrator responsible.

### Safety and compatibility
- Existing administrator marks entry stays unchanged in Centralised mode.
- Teacher writes go through validated database functions; row-level security isolates schools and assignments.
- Switching modes changes permissions only. It never deletes, resets or recalculates stored marks.
- Existing marks tables, assessment calculations, grading, templates, branding and report-card output remain authoritative. No parallel report database.
- Existing marks retain their IDs and values; new attribution fields start empty for historical records.

### Offline desktop edition
The current checkout contains no Tauri, Rust or SQLite source. Desktop implementation is held until the existing desktop source is supplied. It will then mirror the same modes, assignments, review states and audit rules using local authentication and SQLite, including backup/restoration and separate teacher logins.

### Multi-computer preparation
- Add stable record IDs, revision and actor/device metadata suitable for later synchronisation.
- Document idempotent change queues, duplicate detection and conflict handling that never silently replaces approved marks.
- Do not enable automatic synchronisation in this phase.

## Implementation steps

1. Document the current online auth, assignment, marks and report paths, and the exact database policies/triggers.
2. Add an additive migration for school settings, teacher-account links, assignments, deadlines, submissions, submission events and mark audits.
3. Add secure database functions for assignment validation, draft saves, submission, review and unlocks; preserve administrator policies and centralised defaults.
4. Add the teacher invitation edge function with server-side administrator verification and normal email confirmation.
5. Extend authentication and navigation so teacher accounts reach only marks entry and their own submission status.
6. Reuse the existing Primary and Nursery marks registers for teacher drafts and submissions; add the administrator assignment/review screens.
7. Keep all report renderers unchanged and confirm they read the same approved marks data.
8. Add focused tests for every permission, deadline, submission, approval, mode-switch and data-preservation rule; run existing report and assessment tests.
9. Exercise the online flow with disposable school/teacher records, verify rejection of unauthorised writes and cross-school access, then remove test data.
10. Apply the equivalent desktop phases only after receiving the desktop source, then test offline operation and migrations independently.

## Technical design

- Reuse `marks`, `assessment_marks` and `nursery_assessments`; add only actor/revision/device metadata and audit triggers.
- Add school-scoped settings and assignment/submission tables rather than duplicating learner, class or report data.
- Teachers use validated RPC writes because their current direct table policies are administrator-only; tighten residual member-wide update policies before teacher memberships are admitted.
- Replace whole-register overwrites with atomic changed-cell saves and revision checks, including clearing a mark and saving legacy plus extra assessments together.
- Submitted and approved work is locked to teachers; administrators can return or unlock it with a recorded reason.
- Existing administrator writes remain available in both modes and are audited.
- Teacher navigation preferences stay on the teacher's own session/device and never write the school's shared settings.
- Approval is a review state, not a second copy of marks; reports continue reading the existing records.
