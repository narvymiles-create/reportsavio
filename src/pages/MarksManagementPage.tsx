import { useState } from "react";
import { Link, useSearchParams } from "react-router-dom";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { useAuth } from "@/contexts/AuthContext";
import { useMarksEntryOverview } from "@/hooks/useMarksEntry";
import { submissionLabel, type MarksEntryOverview } from "@/lib/marksEntry";
import { MarksEntrySettings } from "@/components/MarksEntrySettings";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Badge } from "@/components/ui/badge";
import { Card, CardHeader, CardTitle, CardContent } from "@/components/ui/card";
import { Tabs, TabsList, TabsTrigger, TabsContent } from "@/components/ui/tabs";
import { Dialog, DialogContent, DialogHeader, DialogTitle, DialogDescription } from "@/components/ui/dialog";
import { toast } from "@/hooks/use-toast";

export default function MarksManagementPage() {
  const { schoolId } = useAuth();
  const qc = useQueryClient();
  const [params, setParams] = useSearchParams();
  const termId = params.get("term") ?? "";
  const tab = params.get("tab") ?? "submissions";
  const [level, setLevel] = useState<"primary" | "nursery">("primary");
  const [classId, setClassId] = useState("");
  const [selected, setSelected] = useState<MarksEntryOverview | null>(null);
  const [note, setNote] = useState("");
  const resources = useQuery({ queryKey: ["marks-management-resources", schoolId], enabled: !!schoolId, queryFn: async () => {
    const results = await Promise.all([
      supabase.from("teachers").select("id,full_name,email,section,user_id,account_disabled_at").order("full_name").order("id"),
      supabase.from("terms").select("id,name,year,is_current").order("name").order("id"),
      supabase.from("classes").select("id,name").order("sort_order").order("id"),
      supabase.from("streams").select("id,name,class_id").order("name").order("id"),
      supabase.from("subjects").select("id,name,class_id").order("sort_order").order("id"),
      supabase.from("nursery_classes").select("id,name").order("sort_order").order("id"),
      supabase.from("nursery_streams").select("id,name,class_id").order("name").order("id"),
      supabase.from("nursery_learning_areas").select("id,name").order("sort_order").order("id"),
    ]);
    for (const r of results) if (r.error) throw r.error;
    return { teachers: results[0].data!, terms: results[1].data!, classes: results[2].data!, streams: results[3].data!, subjects: results[4].data!, nurseryClasses: results[5].data!, nurseryStreams: results[6].data!, areas: results[7].data! };
  }});
  const overview = useMarksEntryOverview(termId);
  const history = useQuery({ queryKey: ["marks-submission-history", selected?.submission_id], enabled: !!selected?.submission_id, queryFn: async () => {
    const { data, error } = await supabase.from("marks_entry_submission_events").select("*").eq("submission_id", selected!.submission_id!).order("created_at", { ascending: false }).order("id").limit(100);
    if (error) throw error; return data ?? [];
  }});
  const reviewMarks = useQuery({ queryKey: ["marks-review-records", selected?.assignment_id], enabled: !!selected, queryFn: async () => {
    const row = selected!;
    let learners = row.level === "primary" ? supabase.from("learners").select("id,full_name,stream_id").eq("class_id", row.class_id) : supabase.from("nursery_learners").select("id,full_name,stream_id").eq("class_id", row.class_id);
    if (row.stream_id) learners = learners.eq("stream_id", row.stream_id);
    const { data: names, error: namesError } = await learners.order("full_name").order("id");
    if (namesError) throw namesError;
    const query = row.level === "primary" ? supabase.from("marks").select("*").eq("term_id", row.term_id).eq("subject_id", row.subject_id) : supabase.from("nursery_assessments").select("*").eq("term_id", row.term_id).eq("learning_area_id", row.subject_id);
    const { data: marks, error } = await query;
    if (error) throw error;
    const extra = row.level === "primary" ? await supabase.from("assessment_marks").select("*").eq("term_id", row.term_id).eq("subject_id", row.subject_id) : { data: [], error: null };
    if (extra.error) throw extra.error;
    return (names ?? []).map(l => ({ ...l, mark: (marks ?? []).find(m => m.learner_id === l.id), extra: (extra.data ?? []).filter(m => m.learner_id === l.id) }));
  }});
  const audit = useQuery({ queryKey: ["marks-audit", schoolId], enabled: tab === "audit" && !!schoolId, queryFn: async () => {
    const { data, error } = await supabase.from("marks_entry_audit_log").select("*").eq("school_id", schoolId!).order("created_at", { ascending: false }).order("id").limit(100);
    if (error) throw error; return data ?? [];
  }});
  const account = useMutation({ mutationFn: async ({ action, teacherId }: { action: string; teacherId: string }) => {
    const { data, error } = await supabase.functions.invoke("teacher-accounts", { body: { action, teacher_id: teacherId, ...(["invite", "resend", "reset"].includes(action) ? { redirect_origin: window.location.origin } : {}) } });
    if (error) { const detail = await error.context?.json?.().catch(() => null); throw new Error(detail?.error ?? error.message); }
    if (data?.error) throw new Error(data.error);
  }, onSuccess: async () => { toast({ title: "Teacher account updated" }); await qc.invalidateQueries({ queryKey: ["marks-management-resources"] }); }, onError: (e: Error) => toast({ title: "Account update failed", description: e.message, variant: "destructive" }) });
  const assign = useMutation({ mutationFn: async (form: HTMLFormElement) => {
    const fd = new FormData(form); const term = resources.data?.terms.find(t => t.id === termId);
    if (!term) throw new Error("Choose a term first");
    const streamId = String(fd.get("stream") ?? "") || null;
    const subjectId = String(fd.get("subject") ?? "");
    const deadline = String(fd.get("deadline") ?? "");
    const { error } = await supabase.from("marks_entry_assignments").insert({ school_id: schoolId!, teacher_id: String(fd.get("teacher")), level, academic_year: term.year, term_id: termId,
      class_id: level === "primary" ? classId : null, stream_id: level === "primary" ? streamId : null, subject_id: level === "primary" ? subjectId : null,
      nursery_class_id: level === "nursery" ? classId : null, nursery_stream_id: level === "nursery" ? streamId : null, learning_area_id: level === "nursery" ? subjectId : null,
      allow_edit: fd.has("allow_edit"), centralised_entry_allowed: fd.has("centralised"), deadline_at: deadline ? new Date(deadline).toISOString() : null,
    });
    if (error) throw error;
  }, onSuccess: async () => { toast({ title: "Teacher assignment added" }); await qc.invalidateQueries({ queryKey: ["marks-entry-context"] }); await overview.refetch(); }, onError: (e: Error) => toast({ title: "Assignment failed", description: e.message, variant: "destructive" }) });
  const updateAssignment = useMutation({ mutationFn: async (form: HTMLFormElement) => {
    const fd = new FormData(form); const deadline = String(fd.get("deadline") ?? "");
    const { error } = await supabase.from("marks_entry_assignments").update({ allow_edit: fd.has("allow_edit"), centralised_entry_allowed: fd.has("centralised"), deadline_at: deadline ? new Date(deadline).toISOString() : null }).eq("id", selected!.assignment_id);
    if (error) throw error;
  }, onSuccess: async () => { toast({ title: "Assignment permissions updated" }); setSelected(null); await qc.invalidateQueries({ queryKey: ["marks-entry-context"] }); await overview.refetch(); }, onError: (e: Error) => toast({ title: "Update failed", description: e.message, variant: "destructive" }) });
  const review = useMutation({ mutationFn: async (action: string) => {
    const { error } = await supabase.rpc("marks_entry_review", { _submission_id: selected!.submission_id!, _action: action, _note: note || null });
    if (error) throw error;
  }, onSuccess: async () => { toast({ title: "Review recorded" }); setSelected(null); setNote(""); await overview.refetch(); await qc.invalidateQueries({ queryKey: ["marks-audit"] }); }, onError: (e: Error) => toast({ title: "Review failed", description: e.message, variant: "destructive" }) });
  const data = resources.data;
  const selectClass = level === "primary" ? data?.classes : data?.nurseryClasses;
  const selectStreams = (level === "primary" ? data?.streams : data?.nurseryStreams)?.filter(s => s.class_id === classId);
  const selectSubjects = level === "primary" ? data?.subjects.filter(s => s.class_id === classId) : data?.areas;
  const sel = "h-10 w-full rounded-md border bg-background px-3 text-sm";
  const rows = overview.data ?? [];
  return <div className="space-y-5">
    <div><h1 className="text-3xl font-bold">Marks Entry Management</h1><p className="text-muted-foreground">Teacher accounts, assignments, deadlines and review — using your existing marks and report cards.</p></div>
    <MarksEntrySettings />
    {resources.isLoading && <p>Loading school details…</p>}{resources.error && <p role="alert" className="text-destructive">{resources.error.message}</p>}
    <div className="max-w-sm space-y-1"><Label htmlFor="management-term">Term / Year</Label><select id="management-term" className={sel} value={termId} onChange={e => setParams(p => { p.set("term", e.target.value); return p; })}><option value="">Choose term</option>{data?.terms.map(t => <option key={t.id} value={t.id}>{t.name} {t.year}</option>)}</select></div>
    <Tabs value={tab} onValueChange={v => setParams(p => { p.set("tab", v); return p; })}>
      <TabsList><TabsTrigger value="submissions">Progress & review</TabsTrigger><TabsTrigger value="assignments">Assignments</TabsTrigger><TabsTrigger value="accounts">Teacher accounts</TabsTrigger><TabsTrigger value="audit">Audit log</TabsTrigger></TabsList>
      <TabsContent value="accounts"><Card><CardHeader><CardTitle>Teacher accounts</CardTitle><p className="text-sm text-muted-foreground">Invitations use each existing teacher profile email. Teachers choose their own password. <Link className="text-primary underline" to="/teachers">Manage teacher profiles</Link></p></CardHeader><CardContent className="space-y-3">{data?.teachers.map(t => <div key={t.id} className="flex flex-wrap items-center justify-between gap-3 rounded-md border p-3"><div><p className="font-semibold">{t.full_name}</p><p className="text-sm text-muted-foreground">{t.email ?? "Add email in Teachers first"} · {t.section}</p><Badge variant="outline">{t.user_id ? t.account_disabled_at ? "Disabled" : "Account linked" : "Not invited"}</Badge></div><div className="flex flex-wrap gap-2">{!t.user_id ? <Button size="sm" disabled={!t.email || account.isPending} onClick={() => account.mutate({ action: "invite", teacherId: t.id })}>Invite teacher</Button> : <><Button size="sm" variant="outline" disabled={account.isPending} onClick={() => account.mutate({ action: "reset", teacherId: t.id })}>Send password link</Button><Button size="sm" variant="outline" disabled={account.isPending} onClick={() => account.mutate({ action: t.account_disabled_at ? "enable" : "disable", teacherId: t.id })}>{t.account_disabled_at ? "Enable" : "Disable"} account</Button></>}</div></div>)}</CardContent></Card></TabsContent>
      <TabsContent value="assignments"><Card><CardHeader><CardTitle>Add marks-entry assignment</CardTitle></CardHeader><CardContent><form className="grid gap-3 sm:grid-cols-2" onSubmit={e => { e.preventDefault(); assign.mutate(e.currentTarget); }}>
        <div><Label htmlFor="assignment-teacher">Teacher</Label><select id="assignment-teacher" name="teacher" required className={sel}><option value="">Choose teacher</option>{data?.teachers.filter(t => !!t.user_id && !t.account_disabled_at).map(t => <option key={t.id} value={t.id}>{t.full_name}</option>)}</select></div>
        <div><Label htmlFor="assignment-level">Level</Label><select id="assignment-level" className={sel} value={level} onChange={e => { setLevel(e.target.value as typeof level); setClassId(""); }}><option value="primary">Primary</option><option value="nursery">Nursery</option></select></div>
        <div><Label htmlFor="assignment-class">Class</Label><select id="assignment-class" required className={sel} value={classId} onChange={e => setClassId(e.target.value)}><option value="">Choose class</option>{selectClass?.map(c => <option key={c.id} value={c.id}>{c.name}</option>)}</select></div>
        <div key={`stream-${classId}`}><Label htmlFor="assignment-stream">Stream</Label><select id="assignment-stream" name="stream" className={sel}><option value="">All streams</option>{selectStreams?.map(s => <option key={s.id} value={s.id}>{s.name}</option>)}</select></div>
        <div key={`subject-${level}-${classId}`}><Label htmlFor="assignment-subject">{level === "primary" ? "Subject" : "Learning area"}</Label><select id="assignment-subject" name="subject" required className={sel}><option value="">Choose {level === "primary" ? "subject" : "learning area"}</option>{selectSubjects?.map(s => <option key={s.id} value={s.id}>{s.name}</option>)}</select></div>
        <div><Label htmlFor="assignment-deadline">Deadline (optional)</Label><Input id="assignment-deadline" name="deadline" type="datetime-local" /></div>
        <label className="flex items-center gap-2"><input type="checkbox" name="allow_edit" defaultChecked />Allow teacher editing</label><label className="flex items-center gap-2"><input type="checkbox" name="centralised" />Authorise in Centralised mode too</label>
        <Button type="submit" disabled={!termId || assign.isPending}>Add assignment</Button>
      </form></CardContent></Card></TabsContent>
      <TabsContent value="submissions"><div className="grid gap-3 sm:grid-cols-3 mb-4">{[["Assignments", rows.length], ["Awaiting review", rows.filter(r => r.status === "submitted").length], ["Missing assessment cells", rows.reduce((n, r) => n + r.missing_cells, 0)]].map(([label, value]) => <Card key={label}><CardContent className="p-4"><p className="text-sm text-muted-foreground">{label}</p><p className="text-2xl font-bold">{value}</p></CardContent></Card>)}</div>
        {overview.isLoading && <p>Loading progress…</p>}{overview.error && <p role="alert" className="text-destructive">{overview.error.message}</p>}{!termId && <p>Choose a term to monitor marks entry.</p>}
        <div className="grid gap-3 lg:grid-cols-2">{rows.map(r => <Card key={r.assignment_id}><CardContent className="p-4 space-y-3"><div className="flex justify-between gap-2"><div><p className="font-semibold">{r.teacher_name}</p><p className="text-sm">{r.class_name} · {r.stream_name ?? "All streams"} · {r.subject_name}</p></div><Badge variant={r.status === "approved" ? "default" : "outline"}>{submissionLabel[r.status]}</Badge></div><p className="text-sm text-muted-foreground">{r.complete_learners}/{r.total_learners} learners complete · {r.missing_cells} missing cells</p>{r.deadline_at && <p className="text-xs text-muted-foreground">Deadline: {new Date(r.deadline_at).toLocaleString()}</p>}<Button size="sm" variant="outline" onClick={() => { setSelected(r); setNote(""); }}>Review / permissions / history</Button></CardContent></Card>)}</div>{termId && !overview.isLoading && !rows.length && <p className="py-8 text-center text-muted-foreground">No teacher assignments for this term yet.</p>}
      </TabsContent>
      <TabsContent value="audit"><Card><CardHeader><CardTitle>Recent marks audit (latest 100)</CardTitle></CardHeader><CardContent className="space-y-3">{audit.error && <p role="alert">{audit.error.message}</p>}{audit.data?.map(a => <details key={a.id} className="rounded-md border p-3 text-sm"><summary>{new Date(a.created_at).toLocaleString()} · {a.action} · {a.table_name} · {data?.teachers.find(t => t.user_id === a.actor_id)?.full_name ?? a.actor_id ?? "System"}</summary><pre className="mt-2 overflow-auto text-xs">{JSON.stringify({ old: a.old_values, new: a.new_values, device: a.device_id }, null, 2)}</pre></details>)}</CardContent></Card></TabsContent>
    </Tabs>
    <Dialog open={!!selected} onOpenChange={o => { if (!o) setSelected(null); }}><DialogContent className="max-w-3xl max-h-[90vh] overflow-y-auto"><DialogHeader><DialogTitle>{selected?.teacher_name} — {selected?.subject_name}</DialogTitle><DialogDescription>{selected?.class_name} · {selected?.stream_name ?? "All streams"} · {selected && submissionLabel[selected.status]}</DialogDescription></DialogHeader>
      {reviewMarks.error && <p role="alert">{reviewMarks.error.message}</p>}<div className="max-h-64 overflow-auto rounded border">{reviewMarks.data?.map(l => <div key={l.id} className="border-b p-2 text-sm"><strong>{l.full_name}</strong><span className="block text-xs">{l.mark ? JSON.stringify(selected?.level === "primary" ? { bot: (l.mark as any).draft_values?.bot ?? (l.mark as any).bot, mid: (l.mark as any).draft_values?.mid ?? (l.mark as any).mid, eot: (l.mark as any).draft_values?.eot ?? (l.mark as any).eot, teacherDraft: (l.mark as any).draft_values, total: (l.mark as any).total, extra: l.extra.map(m => `${m.assessment_key}: ${m.mark ?? "—"}`) } : { grade: (l.mark as any).draft_values?.grade ?? (l.mark as any).grade, comment: (l.mark as any).draft_values?.comment ?? (l.mark as any).comment }) : "No marks yet"}</span></div>)}</div>
      {selected?.submission_id && <><Label htmlFor="review-note">Review note / reason</Label><Input id="review-note" value={note} onChange={e => setNote(e.target.value)} maxLength={2000} /><div className="flex flex-wrap gap-2">{selected.status === "submitted" && <><Button disabled={review.isPending} onClick={() => review.mutate("approve")}>Approve marks</Button><Button variant="destructive" disabled={review.isPending || !note.trim()} onClick={() => review.mutate("reject")}>Reject</Button></>}{["submitted", "approved"].includes(selected.status) && <><Button variant="outline" disabled={review.isPending || !note.trim()} onClick={() => review.mutate("return")}>Return to teacher</Button><Button variant="outline" disabled={review.isPending || !note.trim()} onClick={() => review.mutate("unlock")}>Unlock</Button></>}</div></>}
      <form className="rounded-md border p-3 space-y-3" onSubmit={e => { e.preventDefault(); updateAssignment.mutate(e.currentTarget); }} key={selected?.assignment_id}><h3 className="font-semibold">Assignment permissions</h3><Label htmlFor="edit-deadline">Deadline</Label><Input id="edit-deadline" name="deadline" type="datetime-local" defaultValue={selected?.deadline_at ? new Date(new Date(selected.deadline_at).getTime() - new Date(selected.deadline_at).getTimezoneOffset() * 60000).toISOString().slice(0,16) : ""} /><label className="flex gap-2"><input name="allow_edit" type="checkbox" defaultChecked={selected?.allow_edit} />Allow teacher editing</label><label className="flex gap-2"><input name="centralised" type="checkbox" defaultChecked={selected?.centralised_entry_allowed} />Authorise Centralised entry</label><Button size="sm" disabled={updateAssignment.isPending}>Save permissions</Button></form>
      <div><h3 className="font-semibold">Submission history</h3>{history.data?.map(h => <p key={h.id} className="text-xs py-1">{new Date(h.created_at).toLocaleString()} · {h.action} · {h.note ?? ""}</p>)}</div>
    </DialogContent></Dialog>
  </div>;
}
