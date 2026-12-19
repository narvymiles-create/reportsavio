import { useEffect, useMemo, useRef, useState } from "react";
import { supabase } from "@/integrations/supabase/client";
import { Button } from "@/components/ui/button";
import { Label } from "@/components/ui/label";
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from "@/components/ui/select";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { useFeatures } from "@/contexts/FeaturesContext";
import { DropdownMenu, DropdownMenuContent, DropdownMenuItem, DropdownMenuTrigger } from "@/components/ui/dropdown-menu";
import { toast } from "@/hooks/use-toast";
import { Checkbox } from "@/components/ui/checkbox";
import { Link } from "react-router-dom";
import { ArrowLeft, Download, FileSpreadsheet, FileText, Loader2, Save, Printer, Upload } from "lucide-react";
import { calculateDivision, computeTotal, gradeFor, applyF9Override, isCriticalCoreSubject, type GradeBand } from "@/lib/grading";
import { safeFilename, triggerBlobDownload } from "@/lib/pdf/core";
import Papa from "papaparse";
import html2canvas from "html2canvas";
import { jsPDF } from "jspdf";
import { createMarksheetOutput } from "@/lib/marksheetOutput";
import skavioLogoUrl from "@/assets/skavio-logo.png.asset.json";
import "./MarksFormPage.css";
import { useTemplateExams } from "@/hooks/useTemplateExams";
import { useAssessmentConfig } from "@/hooks/useAssessmentConfig";
import { assessmentPercent, finalMark, isLegacy } from "@/lib/assessmentConfig";
import { useAuth } from "@/contexts/AuthContext";
import { MarksSubmissionPanel } from "@/components/MarksSubmissionPanel";
import { useMarksEntry, useMarksEntryOverview } from "@/hooks/useMarksEntry";
import { assignmentWritable, marksEntryDeviceId, type MarksEntryAssignment } from "@/lib/marksEntry";


export type ExamColumn = string;

type Term = { id: string; name: string; year: number; is_current: boolean };
type Cls = { id: string; name: string };
type Stream = { id: string; class_id: string; name: string };
type Subject = { id: string; name: string; code: string; code_label: string | null; class_id: string; max_marks: number; sort_order: number; subject_teacher_id: string | null; is_core: boolean };
type Learner = { id: string; full_name: string; class_id: string | null; stream_id: string | null; index_no: string | null };
type Teacher = { id: string; initials: string | null };

// marks indexed by `${learner_id}|${subject_id}` -> row
type MarkRow = { id?: string; learner_id: string; subject_id: string; bot: number | null; mid: number | null; eot: number | null; [assessment: string]: any };

const LEGACY_TITLES: Record<string, string> = {
  bot: "BEGINNING OF TERM EXAMS FORM",
  mid: "MID OF TERM EXAMS FORM",
  eot: "END OF TERM EXAMS FORM",
};

export default function MarksFormPage({ exam, assignment }: { exam: ExamColumn; assignment?: MarksEntryAssignment }) {
  const { enabled: featureOn } = useFeatures();
  const marksheetOutput = featureOn("marksheet_output");
  const marksEntry = featureOn("marks_entry");
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);

  const [terms, setTerms] = useState<Term[]>([]);
  const [classes, setClasses] = useState<Cls[]>([]);
  const [streams, setStreams] = useState<Stream[]>([]);
  const [subjects, setSubjects] = useState<Subject[]>([]);
  const [learners, setLearners] = useState<Learner[]>([]);
  const [teachers, setTeachers] = useState<Teacher[]>([]);
  const [bands, setBands] = useState<GradeBand[]>([]);
  const [school, setSchool] = useState<{ name: string } | null>(null);

  const [termId, setTermId] = useState(assignment?.term_id ?? "");
  const [classId, setClassId] = useState(assignment?.class_id ?? "");
  const [streamId, setStreamId] = useState<string>(assignment?.stream_id ?? "all");
  const [sortBy, setSortBy] = useState<"name" | "position">("name");
  // Print/download options are shared by every marks-entry form and persisted per admin + school.
  const { user, schoolId, isAdmin, isSuperAdmin } = useAuth();
  const teacherView = !!assignment && !isAdmin && !isSuperAdmin;
  const { mode } = useMarksEntry();
  const overview = useMarksEntryOverview(termId);
  const status = overview.data?.find(r => r.assignment_id === assignment?.id)?.status;
  const writable = !teacherView || assignmentWritable(assignment, mode, status).allowed;
  const [reload, setReload] = useState(0);
  const optsKey = `marks-print-options:${user?.id ?? "anon"}:${schoolId ?? "none"}`;
  const readOpts = (key: string) => {
    try { const o = JSON.parse(localStorage.getItem(key) || "{}"); return { hidePosition: o.hidePosition === true, hideEmptyOptional: o.hideEmptyOptional === true, hideRemarks: o.hideRemarks === true }; }
    catch { return { hidePosition: false, hideEmptyOptional: false, hideRemarks: false }; }
  };
  const [opts, setOpts] = useState(() => readOpts(optsKey));
  useEffect(() => { setOpts(readOpts(optsKey)); }, [optsKey]);
  const updateOpt = (k: "hidePosition" | "hideEmptyOptional" | "hideRemarks", v: boolean) => {
    setOpts((prev) => { const next = { ...prev, [k]: v }; try { localStorage.setItem(optsKey, JSON.stringify(next)); } catch { /* ignore */ } return next; });
  };
  const { hidePosition, hideEmptyOptional, hideRemarks } = opts;
  const setHidePosition = (v: boolean) => updateOpt("hidePosition", v);
  const setHideEmptyOptional = (v: boolean) => updateOpt("hideEmptyOptional", v);
  const setHideRemarks = (v: boolean) => updateOpt("hideRemarks", v);
  const [exporting, setExporting] = useState(false);
  const examAccess = useTemplateExams();
  const { loading: cfgLoading, config: assessCfg } = useAssessmentConfig();
  const assessment = assessCfg.assessments.find(a => a.id === exam);
  const examName = assessment?.name ?? exam;
  const defaultNames: Record<string, string> = { bot: "Beginning of Term", mid: "Mid-Term", eot: "End of Term" };
  const formTitle = LEGACY_TITLES[exam] && assessment?.name === defaultNames[exam] ? LEGACY_TITLES[exam] : `${examName.toUpperCase()} FORM`;
  const extraIds = assessCfg.assessments.filter(a => !isLegacy(a.id)).map(a => a.id);

  // marks keyed by learner|subject
  const [marks, setMarks] = useState<Record<string, MarkRow>>({});
  // baseline snapshot used to detect dirty state
  const [baseline, setBaseline] = useState<Record<string, MarkRow>>({});
  // CSV import dialog
  const [importOpen, setImportOpen] = useState(false);
  const fileInputRef = useRef<HTMLInputElement | null>(null);
  const marksheetRef = useRef<HTMLDivElement | null>(null);

  useEffect(() => {
    let output: HTMLDivElement | undefined;
    const clean = () => { output?.remove(); output = undefined; };
    const prepare = () => {
      clean();
      if (!marksheetRef.current?.querySelector(".marks-form__table")) return;
      try { output = createMarksheetOutput(marksheetRef.current); }
      catch (error) {
        toast({ title: "Print could not be prepared", description: error instanceof Error ? error.message : String(error), variant: "destructive" });
      }
    };
    window.addEventListener("beforeprint", prepare);
    window.addEventListener("afterprint", clean);
    return () => {
      window.removeEventListener("beforeprint", prepare);
      window.removeEventListener("afterprint", clean);
      clean();
    };
  }, []);

  useEffect(() => {
    (async () => {
      const [t, c, s, te, gb, si] = await Promise.all([
        supabase.from("terms").select("id,name,year,is_current").order("year", { ascending: false }).order("name"),
        supabase.from("classes").select("id,name").order("sort_order").order("name"),
        supabase.from("streams").select("id,class_id,name").order("name"),
        supabase.from("teachers").select("id,initials"),
        supabase.from("grading_scales").select("grade,points,min_mark,max_mark,remark").order("sort_order"),
        supabase.from("school_info").select("name").eq("is_active", true).maybeSingle(),
      ]);
      setTerms((t.data ?? []) as Term[]);
      setClasses((c.data ?? []) as Cls[]);
      setStreams((s.data ?? []) as Stream[]);
      setTeachers((te.data ?? []) as Teacher[]);
      setBands((gb.data ?? []) as GradeBand[]);
      setSchool((si.data as any) ?? null);
      const current = (t.data ?? []).find((x: any) => x.is_current);
      if (current && !assignment) setTermId(current.id);
      setLoading(false);
    })();
  }, []);

  // Subjects + learners when class changes
  useEffect(() => {
    if (!classId) { setSubjects([]); setLearners([]); return; }
    (async () => {
      const [sub, ln] = await Promise.all([
        supabase.from("subjects").select("*").eq("class_id", classId).order("sort_order"),
        supabase.from("learners").select("id,full_name,class_id,stream_id,index_no").eq("class_id", classId).order("full_name"),
      ]);
      setSubjects(((sub.data ?? []) as Subject[]).filter(s => !assignment || s.id === assignment.subject_id));
      setLearners((ln.data ?? []) as Learner[]);
    })();
  }, [classId]);

  // Existing marks for term + class subjects
  useEffect(() => {
    if (!termId || subjects.length === 0) { setMarks({}); return; }
    const ids = subjects.map(s => s.id);
    (async () => {
      const { data } = await supabase
        .from("marks")
        .select("*")
        .eq("term_id", termId)
        .in("subject_id", ids);
      const map: Record<string, MarkRow> = {};
      (data ?? []).forEach((m: any) => { map[`${m.learner_id}|${m.subject_id}`] = m; });
      // Marks for school-configured extra assessments live in assessment_marks.
      const { data: extra } = await supabase.from("assessment_marks").select("*").eq("term_id", termId).in("subject_id", ids);
      (extra ?? []).forEach((e) => {
        const k = `${e.learner_id}|${e.subject_id}`;
        map[k] = { ...(map[k] ?? { learner_id: e.learner_id, subject_id: e.subject_id, bot: null, mid: null, eot: null }), [e.assessment_key]: e.mark == null ? null : Number(e.mark), extraRevisions: { ...(map[k]?.extraRevisions ?? {}), [e.assessment_key]: e.revision } };
      });
      if (teacherView) Object.keys(map).forEach(k => { if (map[k].draft_assignment_id === assignment?.id) map[k] = { ...map[k], ...(map[k].draft_values ?? {}) }; });
      setMarks(map);
      setBaseline(JSON.parse(JSON.stringify(map)));
    })();
  }, [termId, subjects, reload]);

  const filteredLearners = useMemo(() => {
    if (streamId === "all") return learners;
    if (streamId === "none") return learners.filter(l => !l.stream_id);
    return learners.filter(l => l.stream_id === streamId);
  }, [learners, streamId]);

  const setMark = (learnerId: string, subjectId: string, v: string) => {
    const key = `${learnerId}|${subjectId}`;
    const num = v.trim() === "" ? null : Number(v);
    setMarks(prev => ({
      ...prev,
      [key]: {
        ...(prev[key] ?? { learner_id: learnerId, subject_id: subjectId, bot: null, mid: null, eot: null }),
        [exam]: num,
      } as MarkRow,
    }));
  };

  // Core subjects drive AGG and DIV exclusively
  const coreSubjects = useMemo(() => subjects.filter(s => s.is_core), [subjects]);
  const coreSubjectIds = useMemo(() => new Set(coreSubjects.map(s => s.id)), [coreSubjects]);
  const coreCountValid = coreSubjects.length === 4;

  // Per-row computed values (live)
  type RowCalc = { total: number; ave: number; agg: number; div: string; coreMissing: number; subjectGrades: Record<string, string | null> };
  const rowCalcs = useMemo(() => {
    const out = new Map<string, RowCalc>();
    for (const l of filteredLearners) {
      const subjectGrades: Record<string, string | null> = {};
      let total = 0; let count = 0; let agg = 0; let coreEntered = 0; let coreMissing = 0;
      let hasF9InEngOrMath = false;
      for (const s of subjects) {
        const m = marks[`${l.id}|${s.id}`];
        const v = m?.[exam] ?? null;
        if (v != null && !isNaN(v)) {
          total += v; count += 1;
          const band = gradeFor(assessmentPercent(assessCfg, exam, v), bands);
          if (s.is_core) {
            subjectGrades[s.id] = band?.grade ?? null;
            if (band?.points != null) agg += band.points;
            coreEntered += 1;
          } else {
            subjectGrades[s.id] = null;
          }
          // F9-in-ENG/MTC override detection
          if (band?.grade === "F9" && isCriticalCoreSubject(s.name)) {
            hasF9InEngOrMath = true;
          }
        } else {
          if (s.is_core) coreMissing += 1;
          subjectGrades[s.id] = null;
        }
      }
      const ave = count ? Math.round((total / count) * 100) / 100 : 0;
      // Division logic mirrors report card:
      // - If config invalid (≠4 core subjects) → blank
      // - If at least one core has marks but some core is missing → "X"
      // - If all 4 core subjects have marks → calculateDivision(agg)
      // - F9 in ENG or MTC → push division ONE level worse (skipped for X/U)
      let div = "";
      if (coreCountValid) {
        if (coreEntered === 4) div = calculateDivision(agg);
        else if (coreEntered > 0 && coreMissing > 0) div = "X";
        div = applyF9Override(div, hasF9InEngOrMath);
      }
      out.set(l.id, {
        total, ave,
        agg: coreEntered > 0 ? agg : 0,
        div,
        coreMissing,
        subjectGrades,
      });
    }
    return out;
  }, [filteredLearners, subjects, marks, bands, exam, assessCfg, coreCountValid]);

  // Position ranking by total desc (ties share)
  const positions = useMemo(() => {
    const arr = filteredLearners.map(l => ({ id: l.id, total: rowCalcs.get(l.id)?.total ?? 0 }));
    arr.sort((a, b) => b.total - a.total);
    const map = new Map<string, number>();
    let lastTotal: number | null = null; let lastPos = 0;
    arr.forEach((r, i) => {
      if (r.total !== lastTotal) { lastPos = i + 1; lastTotal = r.total; }
      map.set(r.id, r.total > 0 ? lastPos : 0);
    });
    return map;
  }, [filteredLearners, rowCalcs]);

  /** Rows as displayed: alphabetical, or by position (best first) then alphabetical. */
  const displayLearners = useMemo(() => {
    const byName = [...filteredLearners].sort((a, b) => a.full_name.localeCompare(b.full_name));
    if (sortBy === "name") return byName;
    return byName.sort((a, b) => {
      const pa = positions.get(a.id) ?? 0;
      const pb = positions.get(b.id) ?? 0;
      const ra = pa > 0 ? pa : Number.MAX_SAFE_INTEGER;
      const rb = pb > 0 ? pb : Number.MAX_SAFE_INTEGER;
      if (ra !== rb) return ra - rb;
      return a.full_name.localeCompare(b.full_name);
    });
  }, [filteredLearners, positions, sortBy]);

  /** Optional (non-grading) subjects with no marks entered can be dropped from the sheet. */
  const visibleSubjects = useMemo(() => {
    if (!hideEmptyOptional) return subjects;
    return subjects.filter(s => {
      if (s.is_core) return true;
      return filteredLearners.some(l => {
        const v = marks[`${l.id}|${s.id}`]?.[exam];
        return v != null && !isNaN(v as number);
      });
    });
  }, [subjects, filteredLearners, marks, exam, hideEmptyOptional]);

  // Division summary counts
  const divSummary = useMemo(() => {
    const counts: Record<"1" | "2" | "3" | "4" | "X" | "U", number> = { "1": 0, "2": 0, "3": 0, "4": 0, X: 0, U: 0 };
    for (const l of filteredLearners) {
      const c = rowCalcs.get(l.id);
      if (!c || !c.div) continue;
      if (c.div === "1" || c.div === "2" || c.div === "3" || c.div === "4" || c.div === "X" || c.div === "U") {
        counts[c.div] = (counts[c.div] ?? 0) + 1;
      }
    }
    return counts;
  }, [filteredLearners, rowCalcs]);

  // Subject performance summary: per-subject grade distribution + first-grade contribution
  const GRADE_COLS = ["D1", "D2", "C3", "C4", "C5", "C6", "P7", "P8"] as const;
  const subjectPerformance = useMemo(() => {
    const rows = visibleSubjects.map(s => {
      const counts: Record<string, number> = { D1: 0, D2: 0, C3: 0, C4: 0, C5: 0, C6: 0, P7: 0, P8: 0 };
      for (const l of filteredLearners) {
        const v = marks[`${l.id}|${s.id}`]?.[exam] ?? null;
        if (v == null || isNaN(v)) continue;
        const band = gradeFor(assessmentPercent(assessCfg, exam, v), bands);
        const g = band?.grade?.toUpperCase();
        if (g && counts[g] != null) counts[g] += 1;
      }
      // Only grading (core) subjects contribute to the aggregate, so only they
      // carry a first-grade contribution figure.
      const firstGrade = s.is_core ? counts.D1 + counts.D2 + counts.C3 : null;
      return {
        subjectId: s.id,
        label: (s.code === "OTHER" && s.code_label) ? s.code_label : s.code,
        isCore: s.is_core,
        counts,
        firstGrade,
      };
    });
    // Ranked list = grading subjects only; optional subjects listed after, unranked.
    const core = rows.filter(r => r.isCore).sort((a, b) => {
      if (b.firstGrade! !== a.firstGrade!) return b.firstGrade! - a.firstGrade!;
      if (b.counts.D1 !== a.counts.D1) return b.counts.D1 - a.counts.D1;
      return b.counts.D2 - a.counts.D2;
    });
    let lastKey = ""; let lastRank = 0;
    const ranked = core.map((r, i) => {
      const key = `${r.firstGrade}|${r.counts.D1}|${r.counts.D2}`;
      if (key !== lastKey) { lastRank = i + 1; lastKey = key; }
      return { ...r, rank: lastRank as number | null };
    });
    const optional = rows.filter(r => !r.isCore).map(r => ({ ...r, rank: null as number | null }));
    return [...ranked, ...optional];
  }, [visibleSubjects, filteredLearners, marks, bands, exam, assessCfg]);

  // Dirty detection: compare current marks vs baseline for the active exam column only
  const isDirty = useMemo(() => {
    const keys = new Set([...Object.keys(marks), ...Object.keys(baseline)]);
    for (const k of keys) {
      const a = marks[k]?.[exam] ?? null;
      const b = baseline[k]?.[exam] ?? null;
      if ((a ?? null) !== (b ?? null)) return true;
    }
    return false;
  }, [marks, baseline, exam]);

  const saveAll = async () => {
    if (!termId || !classId) return;
    if (!isDirty) {
      return toast({ title: "No new changes made" });
    }
    if (bands.length === 0) {
      return toast({ title: "Set up grading first", description: "Add grade bands in Grading System.", variant: "destructive" });
    }
    if (!writable) return toast({ title: "Assignment is locked", variant: "destructive" });
    setSaving(true);
    const payload: any[] = [];
    for (const l of filteredLearners) {
      for (const s of subjects) {
        const key = `${l.id}|${s.id}`;
        const m = marks[key];
        const old = baseline[key];
        if (!m || (m[exam] ?? null) === (old?.[exam] ?? null)) continue;
        payload.push({
          learner_id: l.id, subject_id: s.id, expected_revision: old?.revision ?? 0,
          assignment_id: assignment?.id,
          changes: isLegacy(exam) ? { [exam]: m[exam] ?? null } : {},
          extra_changes: !isLegacy(exam) ? { [exam]: { mark: m[exam] ?? null, expected_revision: old?.extraRevisions?.[exam] ?? 0 } } : {},
          teacher_initials: teachers.find(t => t.id === s.subject_teacher_id)?.initials ?? null,
        });
      }
    }
    if (!payload.length) { setSaving(false); return; }
    const { error } = await supabase.rpc("marks_entry_save_primary", { _term_id: termId, _rows: payload, _device_id: marksEntryDeviceId() });
    setSaving(false);
    if (error) return toast({ title: "Save failed", description: error.message, variant: "destructive" });
    setReload(r => r + 1);
    await overview.refetch();
    toast({ title: teacherView ? "Draft saved" : `Saved ${payload.length} record(s)` });
  };

  const handlePrint = () => { if (!teacherView && marksheetOutput) window.print(); };

  const exportFilename = () => {
    const examName = exam.toUpperCase();
    const className = cls?.name ?? "class";
    const streamName = streamId === "all" ? "all-streams" : streamId === "none" ? "no-stream" : (stream?.name ?? "stream");
    const termName = term ? `${term.name}-${term.year}` : "term";
    return safeFilename(`${examName}-marksheet_${className}_${streamName}_${termName}`);
  };

  const downloadCsv = () => {
    if (!classId || displayLearners.length === 0) return;
    try {
      const rows = displayLearners.map((learner) => {
        const calc = rowCalcs.get(learner.id);
        const row: Record<string, string | number> = { NAMES: learner.full_name };
        for (const subject of visibleSubjects) {
          const label = subject.code === "OTHER" && subject.code_label ? subject.code_label : subject.code;
          row[label] = marks[`${learner.id}|${subject.id}`]?.[exam] ?? "";
        }
        row.TOTAL = calc && calc.total > 0 ? calc.total : "";
        row.AVERAGE = calc && calc.total > 0 ? calc.ave : "";
        if (!hidePosition) row.POSITION = positions.get(learner.id) || "";
        row.AGGREGATE = calc && calc.agg > 0 ? calc.agg : "";
        row.DIVISION = calc?.div ?? "";
        return row;
      });
      const csv = `\uFEFF${Papa.unparse(rows.map((r: Record<string, unknown>) => Object.fromEntries(Object.entries(r).map(([k, v]) => [k, typeof v === "string" && /^[=+\-@\t\r]/.test(v) ? `'${v}` : v]))))}`;
      triggerBlobDownload(new Blob([csv], { type: "text/csv;charset=utf-8" }), `${exportFilename()}.csv`);
      toast({ title: "Excel CSV downloaded" });
    } catch (error: unknown) {
      toast({ title: "CSV download failed", description: error instanceof Error ? error.message : String(error), variant: "destructive" });
    }
  };

  const downloadPdf = async () => {
    if (!classId || displayLearners.length === 0 || !marksheetRef.current || exporting) return;
    setExporting(true);
    let output: HTMLDivElement | undefined;
    try {
      await document.fonts.ready;
      output = createMarksheetOutput(marksheetRef.current);
      const pdf = new jsPDF({ unit: "mm", format: "a4", orientation: "landscape" });
      const pages = output.querySelectorAll<HTMLElement>(".marksheet-page");
      for (const [index, page] of Array.from(pages).entries()) {
        await Promise.all(Array.from(page.querySelectorAll("img")).map(image => image.decode().catch(() => undefined)));
        const canvas = await html2canvas(page, { scale: 2, useCORS: true });
        if (index > 0) pdf.addPage();
        pdf.addImage(canvas.toDataURL("image/png"), "PNG", 8, 8, 281, 193);
      }
      pdf.save(`${exportFilename()}.pdf`);
      toast({ title: "PDF downloaded" });
    } catch (error: unknown) {
      toast({ title: "PDF download failed", description: error instanceof Error ? error.message : String(error), variant: "destructive" });
    } finally {
      output?.remove();
      setExporting(false);
    }
  };

  const handleImportFile = (file: File) => {
    Papa.parse<Record<string, string>>(file, {
      header: true, skipEmptyLines: true,
      complete: (res) => {
        const rows = res.data;
        if (!rows.length) { toast({ title: "Empty file", variant: "destructive" }); return; }
        const headerKeys = Object.keys(rows[0]).map(k => k.trim());
        const nameKey = headerKeys.find(k => k.toUpperCase() === "NAMES" || k.toUpperCase() === "NAME");
        if (!nameKey) { toast({ title: "Invalid format or unknown student/subject", description: "Missing NAMES column", variant: "destructive" }); return; }
        const subByCode: Record<string, Subject> = {};
        for (const s of subjects) {
          const code = (s.code === "OTHER" && s.code_label) ? s.code_label : s.code;
          subByCode[String(code).toUpperCase()] = s;
        }
        const learnerByName: Record<string, Learner> = {};
        for (const l of filteredLearners) learnerByName[l.full_name.toUpperCase().trim()] = l;
        const updates: Record<string, MarkRow> = { ...marks };
        let updated = 0; const unknown: string[] = [];
        for (const r of rows) {
          const name = String(r[nameKey] ?? "").trim().toUpperCase();
          const learner = learnerByName[name];
          if (!learner) { unknown.push(name); continue; }
          for (const h of headerKeys) {
            if (h === nameKey) continue;
            const subj = subByCode[h.toUpperCase()];
            if (!subj) { unknown.push(h); continue; }
            const raw = String(r[h] ?? "").trim();
            if (raw === "") continue;
            const num = Number(raw);
            if (isNaN(num)) continue;
            const key = `${learner.id}|${subj.id}`;
            updates[key] = {
              ...(updates[key] ?? { learner_id: learner.id, subject_id: subj.id, bot: null, mid: null, eot: null }),
              [exam]: num,
            } as MarkRow;
            updated += 1;
          }
        }
        if (updated === 0) {
          toast({ title: "Invalid format or unknown student/subject", description: unknown.slice(0, 5).join(", "), variant: "destructive" });
          return;
        }
        setMarks(updates);
        setImportOpen(false);
        toast({ title: `Imported ${updated} mark(s)`, description: unknown.length ? `Skipped: ${unknown.slice(0, 5).join(", ")}` : undefined });
      },
      error: (err) => toast({ title: "Import failed", description: err.message, variant: "destructive" }),
    });
  };


  if (loading) return <div className="flex items-center justify-center p-12"><Loader2 className="h-6 w-6 animate-spin" /></div>;

  const term = terms.find(t => t.id === termId);
  const cls = classes.find(c => c.id === classId);
  const stream = streams.find(s => s.id === streamId);

  if (!cfgLoading && !examAccess.loading && (!assessment?.active || (isLegacy(exam) && !examAccess.available.includes(exam)))) return (
    <div className="space-y-4">
      <Button variant="outline" size="sm" asChild>
        <Link to="/marks"><ArrowLeft className="mr-2 h-4 w-4" /> Back to Marks Entry</Link>
      </Button>
      <div className="rounded-md border bg-card p-6 space-y-2" role="alert">
        <h1 className="text-2xl font-bold">{examName} marks entry is unavailable</h1>
        <p className="text-muted-foreground">{examName} Marks Entry is unavailable because {!assessment?.active ? "this assessment is turned off in Settings" : <>this examination section is not included in your uploaded report-card template{examAccess.templateName ? ` ("${examAccess.templateName}")` : ""}</>}. Marks saved earlier are kept safely.</p>
      </div>
    </div>
  );

  return (
    <div className="space-y-4">
      {/* Controls (hidden in print) */}
      <div className="no-print space-y-4">
        <Button variant="outline" size="sm" asChild>
          <Link to="/marks"><ArrowLeft className="mr-2 h-4 w-4" /> Back to Marks Entry</Link>
        </Button>
        <div>
          <h1 className="text-3xl font-bold">{formTitle}</h1>
          <p className="text-muted-foreground">Enter marks; grade, totals, position and division compute live.</p>
        </div>
        <div className="grid grid-cols-2 gap-2 rounded-md border bg-card p-3 sm:grid-cols-3 sm:gap-3 sm:p-4">
          <div className="col-span-2 sm:col-span-1">
            <Label>Term</Label>
            <Select value={termId} onValueChange={setTermId} disabled={teacherView}>
              <SelectTrigger><SelectValue placeholder="Select term" /></SelectTrigger>
              <SelectContent>
                {terms.map(t => <SelectItem key={t.id} value={t.id}>{t.name} {t.year}{t.is_current ? " (current)" : ""}</SelectItem>)}
              </SelectContent>
            </Select>
          </div>
          <div>
            <Label>Class</Label>
            <Select value={classId} onValueChange={(v) => { setClassId(v); setStreamId("all"); }} disabled={teacherView}>
              <SelectTrigger><SelectValue placeholder="Select class" /></SelectTrigger>
              <SelectContent>
                {classes.map(c => <SelectItem key={c.id} value={c.id}>{c.name}</SelectItem>)}
              </SelectContent>
            </Select>
          </div>
          <div>
            <Label>Stream</Label>
            <Select value={streamId} onValueChange={setStreamId} disabled={!classId || teacherView}>
              <SelectTrigger><SelectValue /></SelectTrigger>
              <SelectContent>
                <SelectItem value="all">All streams</SelectItem>
                <SelectItem value="none">No stream</SelectItem>
                {streams.filter(s => s.class_id === classId).map(s => (
                  <SelectItem key={s.id} value={s.id}>{s.name}</SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>
        </div>

        {/* Action toolbar */}
        <div className="grid grid-cols-2 gap-2 sm:flex sm:flex-wrap">
          <Button className="w-full px-3 sm:w-auto" variant="outline" onClick={handlePrint} disabled={teacherView || !classId || filteredLearners.length === 0 || !marksheetOutput} title={marksheetOutput ? undefined : "Turned off by Skavio"}>
            <Printer className="mr-2 h-4 w-4" /> Print
          </Button>
          <Button className="w-full px-3 sm:w-auto" variant="outline" onClick={() => setImportOpen(true)} disabled={!classId || subjects.length === 0 || !marksEntry}>
            <Upload className="mr-2 h-4 w-4" /> Import Marks (CSV)
          </Button>
          <DropdownMenu>
            <DropdownMenuTrigger asChild>
              <Button className="col-span-2 w-full sm:col-span-1 sm:w-auto" variant="outline" disabled={teacherView || !classId || displayLearners.length === 0 || exporting || !marksheetOutput}>
                {exporting ? <Loader2 className="mr-2 h-4 w-4 animate-spin" /> : <Download className="mr-2 h-4 w-4" />} Download
              </Button>
            </DropdownMenuTrigger>
            <DropdownMenuContent align="start">
              <DropdownMenuItem onSelect={() => void downloadPdf()}>
                <FileText className="mr-2 h-4 w-4" /> PDF
              </DropdownMenuItem>
              <DropdownMenuItem onSelect={downloadCsv}>
                <FileSpreadsheet className="mr-2 h-4 w-4" /> Excel CSV
              </DropdownMenuItem>
            </DropdownMenuContent>
          </DropdownMenu>
        </div>

        {/* Print / download options */}
        <div className="grid grid-cols-1 items-center gap-3 rounded-md border bg-card p-3 text-sm sm:flex sm:flex-wrap sm:gap-4">
          <span className="font-medium">Print / download options:</span>
          <div className="grid grid-cols-2 gap-2 sm:contents">
            <label className="flex items-center gap-2 cursor-pointer">
              <Checkbox checked={hidePosition} onCheckedChange={(v) => setHidePosition(v === true)} />
              Hide position column
            </label>
            <label className="flex items-center gap-2 cursor-pointer">
              <Checkbox checked={hideRemarks} onCheckedChange={(v) => setHideRemarks(v === true)} />
              Hide remarks
            </label>
          </div>
          <label className="flex items-center gap-2 cursor-pointer">
            <Checkbox checked={hideEmptyOptional} onCheckedChange={(v) => setHideEmptyOptional(v === true)} />
            Hide optional subjects with no marks
          </label>
          <div className="flex flex-col items-stretch gap-2 sm:flex-row sm:items-center">
            <Label className="sm:whitespace-nowrap">Sort learners</Label>
            <Select value={sortBy} onValueChange={(v) => setSortBy(v as "name" | "position")}>
              <SelectTrigger className="w-full sm:w-[230px]" aria-label="Sort learners"><SelectValue /></SelectTrigger>
              <SelectContent>
                <SelectItem value="name">Alphabetical (A–Z)</SelectItem>
                <SelectItem value="position">Position, then alphabetical</SelectItem>
              </SelectContent>
            </Select>
          </div>
        </div>

        {classId && !coreCountValid && (
          <div className="rounded-md border border-destructive bg-destructive/10 text-destructive text-sm p-3">
            Exactly 4 core subjects are required to calculate aggregates. This class currently has {coreSubjects.length}. Mark exactly 4 subjects as <strong>Core</strong> in the Subjects page — AGG and DIV are disabled until then.
          </div>
        )}
        {classId && coreCountValid && (
          <div className="text-xs text-muted-foreground">
            Aggregates calculated using: {coreSubjects.map(s => (s.code === "OTHER" && s.code_label) ? s.code_label : s.code).join(", ")}
          </div>
        )}
      </div>

      {/* Import CSV dialog (no-print) */}
      <Dialog open={importOpen} onOpenChange={setImportOpen}>
        <DialogContent className="no-print">
          <DialogHeader>
            <DialogTitle>Import Marks (CSV)</DialogTitle>
            <DialogDescription>
              Upload a CSV file with the columns: <strong>NAMES</strong>, then one column per subject code.
              Student names must match system records and subject headers must match subject codes.
            </DialogDescription>
          </DialogHeader>
          <div className="space-y-3">
            <div className="rounded-md border bg-muted/40 p-3 text-xs font-mono">
              NAMES,{subjects.map(s => (s.code === "OTHER" && s.code_label) ? s.code_label : s.code).join(",")}<br />
              Nalule,{subjects.map(() => "").join(",")}
            </div>
            <div className="flex flex-wrap gap-2">
              <input
                ref={fileInputRef}
                type="file"
                accept=".csv,text/csv"
                className="hidden"
                onChange={(e) => { const f = e.target.files?.[0]; if (f) handleImportFile(f); e.currentTarget.value = ""; }}
              />
              <Button onClick={() => fileInputRef.current?.click()}>
                <Upload className="mr-2 h-4 w-4" /> Choose CSV File
              </Button>
            </div>
          </div>
          <DialogFooter>
            <Button variant="ghost" onClick={() => setImportOpen(false)}>Close</Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      {classId && <p className="no-print text-xs text-muted-foreground sm:hidden">Swipe the register sideways to see every subject and total.</p>}

      {/* Printable area */}
      <div ref={marksheetRef} className="marks-form">
        <style media="print">{"@page { size: A4 landscape; margin: 8mm; }"}</style>
        <div className="marks-form__header">
          <div className="marks-form__school">{school?.name ?? ""}</div>
          <h2 className="marks-form__title">{formTitle}</h2>
          <div className="marks-form__meta">
            <span><strong>CLASS:</strong> {cls?.name ?? "—"}</span>
            <span><strong>STREAM:</strong> {streamId === "all" ? "All" : streamId === "none" ? "—" : (stream?.name ?? "—")}</span>
            <span><strong>TERM:</strong> {term ? `${term.name} ${term.year}` : "—"}</span>
          </div>
        </div>

        {!classId ? (
          <p className="no-print text-sm text-muted-foreground py-6 text-center">Select a class to begin.</p>
        ) : (
          <>
            <table className="marks-form__table">
              <thead>
                <tr>
                  <th className="col-name">
                    <div className="diag-cell">
                      <span className="diag-sub">SUB</span>
                      <span className="diag-name">NAMES</span>
                    </div>
                  </th>
                  {visibleSubjects.map(s => (
                    <th key={s.id} className="col-sub">{s.code === "OTHER" && s.code_label ? s.code_label : s.code}</th>
                  ))}
                  <th>TOTAL</th>
                  <th>AVE</th>
                  {!hidePosition && <th>POSITION</th>}
                  <th>AGG</th>
                  <th>DIV</th>
                </tr>
              </thead>
              <tbody>
                {displayLearners.map((l) => {
                  const calc = rowCalcs.get(l.id);
                  const pos = positions.get(l.id) ?? 0;
                  return (
                    <tr key={l.id}>
                      <td className="col-name">{l.full_name}</td>
                      {visibleSubjects.map(s => {
                        const v = marks[`${l.id}|${s.id}`]?.[exam];
                        const grade = calc?.subjectGrades[s.id];
                        return (
                          <td key={s.id} className="col-sub">
                            <div className="mark-cell">
                              <input
                                type="number"
                                inputMode="decimal"
                                min={0}
                                max={assessment && assessment.maxMarks !== 100 ? assessment.maxMarks : s.max_marks}
                                value={v ?? ""}
                                onChange={(e) => setMark(l.id, s.id, e.target.value)}
                                disabled={!writable || !marksEntry}
                              />
                              <span className="mark-grade">{v != null && grade ? `(${grade})` : ""}</span>
                            </div>
                          </td>
                        );
                      })}
                      <td>{calc && calc.total > 0 ? calc.total : ""}</td>
                      <td>{calc && calc.total > 0 ? calc.ave : ""}</td>
                      {!hidePosition && <td>{pos > 0 ? pos : ""}</td>}
                      <td>{calc && calc.agg > 0 ? calc.agg : ""}</td>
                      <td>{calc?.div || ""}</td>
                    </tr>
                  );
                })}
                {/* pad with empty rows so the table feels register-like */}
                {Array.from({ length: Math.max(0, 5 - displayLearners.length) }).map((_, i) => (
                  <tr key={`pad-${i}`} className="pad-row">
                    <td className="col-name">&nbsp;</td>
                    {visibleSubjects.map(s => <td key={s.id} className="col-sub">&nbsp;</td>)}
                    <td></td><td></td>{!hidePosition && <td></td>}<td></td><td></td>
                  </tr>
                ))}
              </tbody>
            </table>

            <div className="marks-form__analysis">
              <table className="marks-form__analysis-table marks-form__grading-scale" aria-label="Grading Scale">
                <thead>
                  <tr><th colSpan={bands.length + 1} className="marks-form__analysis-title">GRADING SCALE</th></tr>
                  <tr>
                    <th scope="row">GRADE</th>
                    {bands.map(band => <th scope="col" key={band.grade}>{band.grade}</th>)}
                  </tr>
                </thead>
                <tbody>
                  <tr>
                    <th scope="row">MARKS</th>
                    {bands.map(band => <td key={band.grade}>{band.min_mark}–{band.max_mark}</td>)}
                  </tr>
                  {!hideRemarks && <tr>
                    <th scope="row">REMARKS</th>
                    {bands.map(band => <td key={band.grade}>{band.remark ?? "—"}</td>)}
                  </tr>}
                </tbody>
              </table>

              <div className="marks-form__summary-grid">
              {/* Subject Performance Summary (auto-generated, real-time) */}
              <table className="marks-form__analysis-table marks-form__performance" aria-label="Subject Performance Summary">
                <colgroup>
                  <col className="marks-form__rank-col" />
                  <col className="marks-form__subject-col" />
                  {GRADE_COLS.map(g => <col key={g} />)}
                  <col className="marks-form__contribution-col" />
                </colgroup>
                <thead>
                  <tr><th colSpan={11} className="marks-form__analysis-title">SUBJECT PERFORMANCE SUMMARY (AUTO GENERATED){cls?.name ? ` — ${cls.name}` : ""}</th></tr>
                  <tr>
                    <th>RANK</th>
                    <th>GRADE SUBJECT</th>
                    {GRADE_COLS.map(g => <th key={g}>{g}</th>)}
                    <th>FIRST GRADE CONTRIBUTION</th>
                  </tr>
                </thead>
                <tbody>
                  {subjectPerformance.length === 0 ? (
                    <tr><td colSpan={11}>No subjects.</td></tr>
                  ) : subjectPerformance.map(r => (
                    <tr key={r.subjectId}>
                      <td>{r.rank ?? "—"}</td>
                      <td>{r.label}{r.isCore ? "" : " *"}</td>
                      {GRADE_COLS.map(g => <td key={g}>{r.counts[g] || 0}</td>)}
                      <td><strong>{r.firstGrade ?? "—"}</strong></td>
                    </tr>
                  ))}
                </tbody>
                <tfoot>
                  <tr>
                    <td colSpan={11} className="marks-form__learner-total">
                      TOTAL NUMBER OF LEARNERS = {filteredLearners.length}
                      {subjectPerformance.some(r => !r.isCore) && (
                        <span className="marks-form__optional-note"> &nbsp;| * optional subject — not used for grading</span>
                      )}
                    </td>
                  </tr>
                </tfoot>
              </table>
              <table className="marks-form__analysis-table marks-form__division" aria-label="Division Summary">
                <thead>
                  <tr><th colSpan={2} className="marks-form__analysis-title">SUMMARY</th></tr>
                  <tr><th scope="col">DN</th><th scope="col">No.</th></tr>
                </thead>
                <tbody>
                  {(["1", "2", "3", "4", "X", "U"] as const).map(division => (
                    <tr key={division}>
                      <th scope="row">{division === "U" ? "U" : division === "X" ? "DIV X" : `DIV${division}`}</th>
                      <td>{divSummary[division]}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
              </div>
            </div>

            {/* Skavio footer — visible on screen, print and save-as-PDF */}
            <div className="marks-form__footer">
              <img
                src={skavioLogoUrl.url}
                alt="Skavio Technologies"
                className="marks-form__footer-logo"
              />
              <span className="marks-form__footer-text">
                Generated by Skavio Primary — Powered by Skavio Technologies | 0705466283
              </span>
            </div>
          </>
        )}
      </div>
      <MarksSubmissionPanel termId={termId} filter={r => r.level === "primary" && r.class_id === classId && (!assignment || r.assignment_id === assignment.id)} />
      <div className="no-print flex justify-end">
        <Button
          onClick={saveAll}
          disabled={saving || !writable || !marksEntry || !termId || !classId || filteredLearners.length === 0 || !isDirty}
          className="w-full sm:w-auto sm:min-w-40"
          title={!isDirty ? "No new changes made" : "Save changes"}
        >
          {saving ? <Loader2 className="mr-2 h-4 w-4 animate-spin" /> : <Save className="mr-2 h-4 w-4" />}
          {teacherView ? "Save draft" : "Save"}{isDirty ? " *" : ""}
        </Button>
      </div>
    </div>
  );
}
