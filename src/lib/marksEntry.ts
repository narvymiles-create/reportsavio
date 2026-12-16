export type MarksEntryMode = "centralised" | "teacher_based";
export type SubmissionStatus = "not_started" | "draft" | "submitted" | "approved" | "rejected" | "returned";

export type MarksEntryAssignment = {
  id: string;
  school_id: string;
  teacher_id: string;
  level: "primary" | "nursery";
  academic_year: number;
  term_id: string;
  class_id: string | null;
  stream_id: string | null;
  subject_id: string | null;
  nursery_class_id: string | null;
  nursery_stream_id: string | null;
  learning_area_id: string | null;
  centralised_entry_allowed: boolean;
  allow_edit: boolean;
  deadline_at: string | null;
};

export type MarksEntryOverview = {
  assignment_id: string;
  teacher_id: string;
  teacher_name: string;
  level: "primary" | "nursery";
  class_id: string;
  class_name: string;
  stream_id: string | null;
  stream_name: string | null;
  subject_id: string;
  subject_name: string;
  academic_year: number;
  term_id: string;
  deadline_at: string | null;
  allow_edit: boolean;
  centralised_entry_allowed: boolean;
  submission_id: string | null;
  status: SubmissionStatus;
  submitted_at: string | null;
  reviewed_at: string | null;
  review_note: string | null;
  unlocked_at: string | null;
  total_learners: number;
  complete_learners: number;
  missing_cells: number;
};

export function marksEntryDeviceId(): string {
  const key = "skavio-marks-device-id";
  try {
    const existing = localStorage.getItem(key);
    if (existing) return existing;
    const created = crypto.randomUUID();
    localStorage.setItem(key, created);
    return created;
  } catch {
    return "browser-session";
  }
}

export function assignmentForPrimary(
  assignments: MarksEntryAssignment[],
  termId: string,
  subjectId: string,
  learner: { class_id: string | null; stream_id: string | null },
): MarksEntryAssignment | undefined {
  const matches = assignments.filter((a) => a.level === "primary" && a.term_id === termId && a.subject_id === subjectId && a.class_id === learner.class_id);
  return matches.find((a) => a.stream_id === learner.stream_id) ?? matches.find((a) => a.stream_id === null);
}

export function assignmentForNursery(
  assignments: MarksEntryAssignment[],
  termId: string,
  learningAreaId: string,
  learner: { class_id: string | null; stream_id?: string | null },
): MarksEntryAssignment | undefined {
  const matches = assignments.filter((a) => a.level === "nursery" && a.term_id === termId && a.learning_area_id === learningAreaId && a.nursery_class_id === learner.class_id);
  return matches.find((a) => a.nursery_stream_id === (learner.stream_id ?? null)) ?? matches.find((a) => a.nursery_stream_id === null);
}

export function assignmentWritable(
  assignment: MarksEntryAssignment | undefined,
  mode: MarksEntryMode,
  status: SubmissionStatus | undefined,
  now = new Date(),
): { allowed: boolean; reason: string } {
  if (!assignment) return { allowed: false, reason: "No matching teacher assignment" };
  if (mode !== "teacher_based" && !assignment.centralised_entry_allowed) return { allowed: false, reason: "Centralised entry is managed by an administrator" };
  if (!assignment.allow_edit) return { allowed: false, reason: "Editing is turned off for this assignment" };
  if (assignment.deadline_at && new Date(assignment.deadline_at) < now) return { allowed: false, reason: "The marks-entry deadline has passed" };
  if (status === "submitted" || status === "approved") return { allowed: false, reason: `This work is ${status}; ask an administrator to return or unlock it` };
  return { allowed: true, reason: "" };
}

export const submissionLabel: Record<SubmissionStatus, string> = {
  not_started: "Not started",
  draft: "Draft",
  submitted: "Submitted",
  approved: "Approved",
  rejected: "Rejected — editable",
  returned: "Returned — editable",
};
