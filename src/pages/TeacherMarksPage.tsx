import { useSearchParams } from "react-router-dom";
import { useQuery } from "@tanstack/react-query";
import { LogOut } from "lucide-react";
import { useAuth } from "@/contexts/AuthContext";
import { useMarksEntry } from "@/hooks/useMarksEntry";
import { useAssessmentConfig } from "@/hooks/useAssessmentConfig";
import { supabase } from "@/integrations/supabase/client";
import MarksFormPage from "@/pages/MarksFormPage";
import NurseryAssessmentPage from "@/pages/nursery/NurseryAssessmentPage";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Button } from "@/components/ui/button";
import { Label } from "@/components/ui/label";
import { PoweredByFooter } from "@/components/PoweredByFooter";
import logo from "@/assets/skavio-logo.png.asset.json";

export default function TeacherMarksPage() {
  const { schoolId, user, signOut } = useAuth();
  const context = useMarksEntry();
  const { config } = useAssessmentConfig();
  const [params, setParams] = useSearchParams();
  const selected = context.assignments.find(a => a.id === params.get("assignment"));
  const exam = params.get("exam") ?? config.assessments.find(a => a.active)?.id ?? "eot";
  const names = useQuery({ queryKey: ["teacher-assignment-names", schoolId, user?.id], enabled: !!schoolId, queryFn: async () => {
    const results = await Promise.all([
      supabase.from("schools").select("name").eq("id", schoolId!).maybeSingle(),
      supabase.from("classes").select("id,name"), supabase.from("subjects").select("id,name"),
      supabase.from("nursery_classes").select("id,name"), supabase.from("nursery_learning_areas").select("id,name"),
      supabase.from("terms").select("id,name,year"),
    ]);
    for (const r of results) if (r.error) throw r.error;
    return { school: results[0].data?.name, classes: [...results[1].data!, ...results[3].data!], subjects: [...results[2].data!, ...results[4].data!], terms: results[5].data! };
  }});
  return <div className="min-h-screen flex flex-col bg-background">
    <header className="sticky top-0 z-10 flex items-center justify-between gap-3 border-b bg-card px-4 py-3">
      <div className="flex min-w-0 items-center gap-3"><img src={logo.url} className="h-9 w-9 object-contain" alt="Skavio EduReports" /><div className="min-w-0"><p className="font-semibold truncate">{names.data?.school ?? "My School"}</p><p className="text-xs text-muted-foreground">Teacher Marks Entry · {user?.email}</p></div></div>
      <Button variant="ghost" size="sm" onClick={() => void signOut()} aria-label="Sign out"><LogOut className="h-4 w-4 mr-1" /><span className="hidden sm:inline">Sign out</span></Button>
    </header>
    <main className="flex-1 p-3 sm:p-6 space-y-4">
      <Card><CardHeader><CardTitle>My assigned marks entry</CardTitle><p className="text-sm text-muted-foreground">Only your assigned classes, streams, subjects and terms are available. Save drafts, then submit for review.</p></CardHeader><CardContent className="space-y-3">
        {context.isLoading && <p>Loading assignments…</p>}{(context.error || names.error) && <p role="alert" className="text-destructive">{context.error?.message ?? names.error?.message}</p>}
        <div className="grid gap-3 sm:grid-cols-2"><div><Label htmlFor="teacher-assignment">Assignment</Label><select id="teacher-assignment" className="h-10 w-full rounded-md border bg-background px-3 text-sm" value={selected?.id ?? ""} onChange={e => setParams(p => { p.set("assignment", e.target.value); return p; })}><option value="">Choose assignment</option>{context.assignments.map(a => <option key={a.id} value={a.id}>{a.level === "primary" ? "Primary" : "Nursery"} · {names.data?.classes.find(c => c.id === (a.class_id ?? a.nursery_class_id))?.name ?? "Class"} · {names.data?.subjects.find(s => s.id === (a.subject_id ?? a.learning_area_id))?.name ?? "Subject"} · {names.data?.terms.find(t => t.id === a.term_id)?.name ?? "Term"} {a.academic_year}</option>)}</select></div>
        {selected?.level === "primary" && <div><Label htmlFor="teacher-exam">Assessment</Label><select id="teacher-exam" className="h-10 w-full rounded-md border bg-background px-3 text-sm" value={exam} onChange={e => setParams(p => { p.set("exam", e.target.value); return p; })}>{config.assessments.filter(a => a.active).map(a => <option key={a.id} value={a.id}>{a.name}</option>)}</select></div>}</div>
        {!context.isLoading && !context.assignments.length && <p className="text-sm text-muted-foreground">No assignments yet. Ask your school administrator to assign your class and subject.</p>}
      </CardContent></Card>
      {selected?.level === "primary" && <MarksFormPage key={`${selected.id}:${exam}`} assignment={selected} exam={exam} />}
      {selected?.level === "nursery" && <NurseryAssessmentPage key={selected.id} assignment={selected} />}
    </main><PoweredByFooter className="border-t bg-card" />
  </div>;
}
