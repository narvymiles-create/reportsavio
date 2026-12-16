import { useState } from "react";
import { Loader2, Send } from "lucide-react";
import { supabase } from "@/integrations/supabase/client";
import { useAuth } from "@/contexts/AuthContext";
import { useMarksEntry, useMarksEntryOverview } from "@/hooks/useMarksEntry";
import { assignmentWritable, submissionLabel, type MarksEntryOverview } from "@/lib/marksEntry";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Card, CardContent } from "@/components/ui/card";
import { toast } from "@/hooks/use-toast";

export function MarksSubmissionPanel({ termId, filter }: { termId: string; filter?: (row: MarksEntryOverview) => boolean }) {
  const { isAdmin, isSuperAdmin } = useAuth();
  const { mode } = useMarksEntry();
  const overview = useMarksEntryOverview(termId);
  const [submitting, setSubmitting] = useState<string | null>(null);
  const admin = isAdmin || isSuperAdmin;
  const rows = (overview.data ?? []).filter((row) => !filter || filter(row));
  if (!termId || rows.length === 0) return null;

  const submit = async (assignmentId: string) => {
    setSubmitting(assignmentId);
    const { error } = await supabase.rpc("marks_entry_submit", { _assignment_id: assignmentId });
    setSubmitting(null);
    if (error) return toast({ title: "Could not submit marks", description: error.message, variant: "destructive" });
    toast({ title: "Marks submitted", description: "An administrator can now review this work." });
    await overview.refetch();
  };

  return (
    <Card className="no-print border-primary/20">
      <CardContent className="space-y-3 p-4">
        <div className="flex flex-wrap items-center justify-between gap-2">
          <div>
            <h2 className="font-semibold">Submission status</h2>
            <p className="text-xs text-muted-foreground">Save drafts as you work. Submit complete marks for administrator review.</p>
          </div>
          <Badge variant="outline">{mode === "teacher_based" ? "Teacher-based entry" : "Centralised entry"}</Badge>
        </div>
        <div className="grid gap-2 md:grid-cols-2">
          {rows.map((row) => {
            const writable = assignmentWritable({
              id: row.assignment_id, school_id: "", teacher_id: row.teacher_id, level: row.level,
              academic_year: row.academic_year, term_id: row.term_id, class_id: row.level === "primary" ? row.class_id : null,
              stream_id: row.level === "primary" ? row.stream_id : null, subject_id: row.level === "primary" ? row.subject_id : null,
              nursery_class_id: row.level === "nursery" ? row.class_id : null, nursery_stream_id: row.level === "nursery" ? row.stream_id : null,
              learning_area_id: row.level === "nursery" ? row.subject_id : null, centralised_entry_allowed: row.centralised_entry_allowed,
              allow_edit: row.allow_edit, deadline_at: row.deadline_at,
            }, mode, row.status);
            return (
              <div key={row.assignment_id} className="rounded-md border p-3 text-sm space-y-2">
                <div className="flex items-start justify-between gap-2">
                  <div className="min-w-0">
                    <p className="font-medium break-words">{admin ? `${row.teacher_name} · ` : ""}{row.class_name} · {row.subject_name}</p>
                    <p className="text-xs text-muted-foreground">{row.stream_name ?? "All streams"} · {row.complete_learners}/{row.total_learners} complete · {row.missing_cells} missing</p>
                  </div>
                  <Badge variant={row.status === "approved" ? "default" : row.status === "submitted" ? "secondary" : "outline"}>{submissionLabel[row.status]}</Badge>
                </div>
                {row.review_note && <p className="text-xs text-muted-foreground">Reviewer note: {row.review_note}</p>}
                {row.deadline_at && <p className="text-xs text-muted-foreground">Deadline: {new Date(row.deadline_at).toLocaleString()}</p>}
                {!admin && (
                  <Button size="sm" className="w-full sm:w-auto" onClick={() => void submit(row.assignment_id)}
                    disabled={submitting === row.assignment_id || !writable.allowed || row.missing_cells > 0}
                    title={row.missing_cells > 0 ? `Complete ${row.missing_cells} missing cells` : writable.reason}>
                    {submitting === row.assignment_id ? <Loader2 className="mr-2 h-4 w-4 animate-spin" /> : <Send className="mr-2 h-4 w-4" />}
                    Submit for review
                  </Button>
                )}
              </div>
            );
          })}
        </div>
      </CardContent>
    </Card>
  );
}
