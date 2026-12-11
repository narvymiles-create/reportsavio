import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { Link } from "react-router-dom";
import { supabase } from "@/integrations/supabase/client";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Label } from "@/components/ui/label";
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from "@/components/ui/select";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table";
import { Badge } from "@/components/ui/badge";
import { Tooltip, TooltipContent, TooltipTrigger } from "@/components/ui/tooltip";
import { toast } from "@/hooks/use-toast";
import {
  Eye, FileText, Loader2, Printer, Sparkles, Trash2, UserCheck, Package, Download, FileDown,
} from "lucide-react";
import type { LucideIcon } from "lucide-react";
import { generateClassReports } from "@/lib/reportCards";
import { billingErrorMessage, pricingUrl } from "@/lib/billing/api";
import { useReportAccess, useReportOutput, type OutputRequest } from "@/hooks/useReportOutput";
import { Alert, AlertDescription, AlertTitle } from "@/components/ui/alert";
import { Lock } from "lucide-react";
import { calculateDivision } from "@/lib/grading";
import { PrimaryPdfViewer } from "@/components/PrimaryPdfViewer";
import { downloadReportCardPDF, downloadReportCardsZip, type BulkProgress } from "@/lib/pdfGenerator";

type Term = { id: string; name: string; year: number; is_current: boolean };
type Cls = { id: string; name: string };
type Stream = { id: string; class_id: string; name: string };
type Learner = { id: string; full_name: string; class_id: string | null; stream_id: string | null; index_no: string | null };
type Report = {
  learner_id: string; total_marks: number | null; average: number | null;
  aggregate: number | null; division: string | null; position: number | null;
  class_size: number | null; generated_at: string;
};
type ReportJob = { id: number; learners: Learner[]; label: string };

const errorMessage = (error: unknown) => error instanceof Error ? error.message : String(error || "Unknown error");

// Persist Report Cards filter selections across accidental remounts (e.g. an
// auth token refresh when the browser tab regains focus). sessionStorage is
// per-tab and clears when the tab closes.
const FILTERS_KEY = "reportCards.filters.v1";
type SavedFilters = { termId: string; classId: string; streamId: string; sortBy: "name" | "position"; singleLearnerId: string };

function loadSavedFilters(): Partial<SavedFilters> {
  try {
    const raw = sessionStorage.getItem(FILTERS_KEY);
    return raw ? (JSON.parse(raw) as Partial<SavedFilters>) : {};
  } catch {
    return {};
  }
}

function saveFilters(f: SavedFilters) {
  try {
    sessionStorage.setItem(FILTERS_KEY, JSON.stringify(f));
  } catch {
    // storage unavailable (private mode quota) — persistence is best-effort
  }
}

function IconAction({ icon: Icon, label, onClick, asChild, href, target, variant = "ghost", danger }: {
  icon: LucideIcon; label: string; onClick?: () => void; asChild?: boolean; href?: string; target?: string;
  variant?: "ghost" | "outline"; danger?: boolean;
}) {
  const btn = (
    <Button
      size="icon"
      variant={variant}
      className={`h-8 w-8 ${danger ? "text-destructive hover:text-destructive" : ""} hidden sm:inline-flex`}
      onClick={onClick}
      title={label}
      aria-label={label}
    >
      <Icon className="h-4 w-4" />
    </Button>
  );

  // On large screens (lg+), show text label instead
  const lgBtn = (
    <Button
      size="sm"
      variant={variant}
      className={`hidden lg:inline-flex ${danger ? "text-destructive" : ""}`}
      onClick={onClick}
    >
      <Icon className="mr-1 h-4 w-4" /> {label}
    </Button>
  );

  if (asChild && href) {
    return (
      <>
        <Tooltip>
          <TooltipTrigger asChild>
            <Button asChild size="icon" variant={variant} className={`h-8 w-8 inline-flex lg:hidden ${danger ? "text-destructive" : ""}`} aria-label={label}>
              <Link to={href} target={target}><Icon className="h-4 w-4" /></Link>
            </Button>
          </TooltipTrigger>
          <TooltipContent>{label}</TooltipContent>
        </Tooltip>
        <Button asChild size="sm" variant={variant} className="hidden lg:inline-flex">
          <Link to={href} target={target}><Icon className="mr-1 h-4 w-4" /> {label}</Link>
        </Button>
      </>
    );
  }

  return (
    <>
      <Tooltip>
        <TooltipTrigger asChild><span className="inline-flex lg:hidden">{btn}</span></TooltipTrigger>
        <TooltipContent>{label}</TooltipContent>
      </Tooltip>
      {lgBtn}
    </>
  );
}

function ReportJobRunner({ job, termId, onDone, beforeDownload }: { job: ReportJob; termId: string; onDone: () => void; beforeDownload: () => Promise<boolean> }) {
  return (
    <div role="dialog" aria-label={job.label} className="fixed inset-0 z-50 overflow-auto bg-background">
      <div className="flex items-center justify-between gap-3 border-b p-3">
        <h2 className="font-semibold">{job.label}</h2>
        <Button variant="outline" onClick={onDone}>Close</Button>
      </div>
      {/* Printing was unlocked before this opened; Download still checks its own switch/payment. */}
      <PrimaryPdfViewer key={job.id} learnerIds={job.learners.map(learner => learner.id)} termId={termId} autoPrint filename={job.label} watermark={false}
        beforeOutput={(action) => action === "print" ? Promise.resolve(true) : beforeDownload()} />
    </div>
  );
}

export default function ReportCardsPage() {
  const [loading, setLoading] = useState(true);
  const [generating, setGenerating] = useState(false);
  const [generatingOne, setGeneratingOne] = useState<string | null>(null);
  const [reportJob, setReportJob] = useState<ReportJob | null>(null);

  const [terms, setTerms] = useState<Term[]>([]);
  const [classes, setClasses] = useState<Cls[]>([]);
  const [streams, setStreams] = useState<Stream[]>([]);
  const [learners, setLearners] = useState<Learner[]>([]);
  const [reports, setReports] = useState<Record<string, Report>>({});

  const [termId, setTermId] = useState(() => loadSavedFilters().termId ?? "");
  const [classId, setClassId] = useState(() => loadSavedFilters().classId ?? "");
  const [streamId, setStreamId] = useState(() => loadSavedFilters().streamId ?? "all");
  const [sortBy, setSortBy] = useState<"name" | "position">(() => loadSavedFilters().sortBy ?? "name");
  const [singleLearnerId, setSingleLearnerId] = useState(() => loadSavedFilters().singleLearnerId ?? "");

  // Keep the saved filters in sync so a remount restores the exact selection.
  useEffect(() => {
    saveFilters({ termId, classId, streamId, sortBy, singleLearnerId });
  }, [termId, classId, streamId, sortBy, singleLearnerId]);
  const [downloadingId, setDownloadingId] = useState<string | null>(null);
  const [bulkDownload, setBulkDownload] = useState<BulkProgress | null>(null);
  const jobCounterRef = useRef(0);

  useEffect(() => {
    (async () => {
      const [t, c, s] = await Promise.all([
        supabase.from("terms").select("id,name,year,is_current").order("year", { ascending: false }).order("name"),
        supabase.from("classes").select("id,name").order("sort_order").order("name"),
        supabase.from("streams").select("id,class_id,name").order("name"),
      ]);
      const termsData = (t.data ?? []) as Term[];
      setTerms(termsData);
      setClasses((c.data ?? []) as Cls[]);
      setStreams((s.data ?? []) as Stream[]);
      const cur = termsData.find((x) => x.is_current);
      // Only default to the current term when nothing is selected yet, so a
      // restored (persisted) term selection is never overwritten on remount.
      if (cur) setTermId((prev) => prev || cur.id);
      setLoading(false);
    })();
  }, []);

  useEffect(() => {
    if (!classId) { setLearners([]); return; }
    supabase.from("learners").select("id,full_name,class_id,stream_id,index_no")
      .eq("class_id", classId).order("full_name")
      .then(({ data }) => setLearners((data ?? []) as Learner[]));
  }, [classId]);

  const loadReports = useCallback(async () => {
    if (!termId || !classId) { setReports({}); return; }
    const { data } = await supabase.from("report_cards")
      .select("learner_id,total_marks,average,aggregate,division,position,class_size,generated_at")
      .eq("term_id", termId).eq("class_id", classId);
    const map: Record<string, Report> = {};
    ((data ?? []) as Report[]).forEach((r) => { map[r.learner_id] = r; });
    setReports(map);
  }, [termId, classId]);
  useEffect(() => { loadReports(); }, [loadReports]);

  const filtered = useMemo(() => {
    const base = streamId === "all"
      ? learners
      : streamId === "none"
        ? learners.filter(l => !l.stream_id)
        : learners.filter(l => l.stream_id === streamId);
    const byName = [...base].sort((a, b) => a.full_name.localeCompare(b.full_name));
    if (sortBy === "name") return byName;
    return byName.sort((a, b) => {
      const pa = reports[a.id]?.position ?? 0;
      const pb = reports[b.id]?.position ?? 0;
      const ra = pa > 0 ? pa : Number.MAX_SAFE_INTEGER;
      const rb = pb > 0 ? pb : Number.MAX_SAFE_INTEGER;
      if (ra !== rb) return ra - rb;
      return a.full_name.localeCompare(b.full_name);
    });
  }, [learners, streamId, sortBy, reports]);

  const { ensure, run } = useReportOutput();
  const outputRequest = (ids: string[], action: OutputRequest["action"]): OutputRequest => ({
    level: "primary", termId, learnerIds: ids, action, classId, streamId: streamId === "all" ? undefined : streamId, from: "/report-cards",
  });
  const generatedIds = useMemo(() => filtered.filter(l => reports[l.id]).map(l => l.id), [filtered, reports]);
  const access = useReportAccess("primary", termId, generatedIds);

  const generate = async () => {
    if (!termId || !classId) return toast({ title: "Pick a term and class", variant: "destructive" });
    setGenerating(true);
    try {
      // Generating and previewing is always free; Learners are only used when a card is first downloaded or printed.
      const rows = await generateClassReports(termId, classId);
      toast({ title: `Generated ${rows.length} report card(s)` });
      loadReports();
    } catch (e: unknown) {
      toast({ title: "Failed", description: billingErrorMessage(e), variant: "destructive" });
    } finally {
      setGenerating(false);
    }
  };

  const generateSingle = async () => {
    if (!termId || !classId || !singleLearnerId) {
      return toast({ title: "Select term, class and learner", variant: "destructive" });
    }
    setGeneratingOne(singleLearnerId);
    try {
      // Generation runs class-wide (positions need the whole class), then we open the chosen learner
      await generateClassReports(termId, classId);
      await loadReports();
      toast({ title: "Report card ready" });
    } catch (e: unknown) {
      toast({ title: "Failed", description: billingErrorMessage(e), variant: "destructive" });
    } finally {
      setGeneratingOne(null);
    }
  };

  const deleteReport = async (learnerId: string) => {
    if (!confirm("Delete this report card? It can be regenerated later.")) return;
    const { error } = await supabase.from("report_cards").delete().eq("term_id", termId).eq("learner_id", learnerId);
    if (error) return toast({ title: "Delete failed", description: error.message, variant: "destructive" });
    toast({ title: "Deleted" });
    loadReports();
  };

  const startReportJob = async (selectedLearners?: Learner[], label?: string) => {
    if (!termId || !classId) return toast({ title: "Pick a term and class", variant: "destructive" });
    const pool = selectedLearners ?? filtered;
    const readyLearners = pool.filter(l => reports[l.id]);
    console.log("[PrimaryBulk] pool:", pool.length, "withReports:", readyLearners.length,
      "missing:", pool.filter(l => !reports[l.id]).map(l => l.full_name));
    if (readyLearners.length === 0) return toast({ title: "No report cards generated yet", variant: "destructive" });
    if (readyLearners.length < pool.length) {
      toast({
        title: `Printing ${readyLearners.length} of ${pool.length}`,
        description: `${pool.length - readyLearners.length} learner(s) have no generated report card. Click "Generate / Refresh All" first.`,
      });
    }
    const single = !!selectedLearners && selectedLearners.length === 1;
    if (!(await ensure(outputRequest(readyLearners.map(l => l.id), single ? "print" : "bulk_print")))) return;
    setReportJob({ id: ++jobCounterRef.current, learners: readyLearners, label: label ?? "Bulk print" });
  };

  const downloadOne = async (learner: Learner) => {
    if (!termId) return;
    if (!reports[learner.id]) return toast({ title: "Generate the report card first", variant: "destructive" });
    setDownloadingId(learner.id);
    try {
      const done = await run(outputRequest([learner.id], "download"), () => downloadReportCardPDF(learner.id, termId, learner.full_name).then(() => true));
      if (done) toast({ title: "Downloaded", description: `${learner.full_name}.pdf` });
    } catch (e: unknown) {
      toast({ title: "Download failed", description: errorMessage(e), variant: "destructive" });
    } finally {
      setDownloadingId(null);
    }
  };

  const downloadAllZip = async () => {
    if (!termId || !classId) return toast({ title: "Pick a term and class", variant: "destructive" });
    const ready = filtered.filter(l => reports[l.id]);
    if (ready.length === 0) return toast({ title: "No report cards generated yet", variant: "destructive" });
    const cls = classes.find(c => c.id === classId)?.name ?? "class";
    const term = terms.find(t => t.id === termId);
    const zipName = `report-cards_${cls}_${term?.name ?? ""}_${term?.year ?? ""}`;
    try {
      const result = await run(outputRequest(ready.map(l => l.id), "bulk_download"), () => {
        setBulkDownload({ done: 0, total: ready.length, current: "", failed: [] });
        return downloadReportCardsZip(ready.map(l => ({ id: l.id, full_name: l.full_name })), termId, zipName, (p) => setBulkDownload(p));
      }, (r) => ready.filter(l => r.failed.some(f => f.name === l.full_name)).map(l => l.id));
      if (!result) return;
      const { failed } = result;
      if (failed.length === 0) {
        toast({ title: `Downloaded ${ready.length} report card(s)` });
      } else {
        toast({
          title: `Downloaded with ${failed.length} failure(s)`,
          description: failed.slice(0, 3).map(f => f.name).join(", "),
          variant: "destructive",
        });
      }
    } catch (e: unknown) {
      toast({ title: "Bulk download failed", description: errorMessage(e), variant: "destructive" });
    } finally {
      setBulkDownload(null);
    }
  };

  if (loading) return <div className="flex items-center justify-center p-12"><Loader2 className="h-6 w-6 animate-spin" /></div>;

  const generatedCount = filtered.filter(l => reports[l.id]).length;
  // Visible lock until the database says these cards are covered; clicks still ask the database (and go to packages when locked).
  const outputLocked = access.watermark !== false;

  return (
    <div className="space-y-6">
      {reportJob && <ReportJobRunner job={reportJob} termId={termId} onDone={() => setReportJob(null)}
        beforeDownload={() => ensure(outputRequest(reportJob.learners.map(l => l.id), reportJob.learners.length === 1 ? "download" : "bulk_download")).then(Boolean)} />}

      {bulkDownload && (
        <div className="fixed inset-0 z-50 bg-background/95 backdrop-blur-sm p-6 flex items-center justify-center">
          <Card className="max-w-xl w-full">
            <CardHeader><CardTitle>Generating PDFs…</CardTitle></CardHeader>
            <CardContent className="space-y-3">
              <p className="text-sm">
                <strong>{bulkDownload.done}</strong> / {bulkDownload.total} processed
                {bulkDownload.current && <> — {bulkDownload.current}</>}
              </p>
              <div className="h-2 rounded bg-muted overflow-hidden">
                <div className="h-full bg-primary transition-all"
                  style={{ width: `${bulkDownload.total ? Math.round((bulkDownload.done / bulkDownload.total) * 100) : 0}%` }} />
              </div>
              {bulkDownload.failed.length > 0 && (
                <p className="text-xs text-destructive">{bulkDownload.failed.length} failed so far</p>
              )}
              <p className="text-xs text-muted-foreground">Please keep this tab open until the download starts.</p>
            </CardContent>
          </Card>
        </div>
      )}


      <div>
        <h1 className="text-3xl font-bold">Report Cards</h1>
        <p className="text-muted-foreground">Generate, preview, print and bulk-export report cards.</p>
      </div>

      {access.watermark && (
        <Alert>
          <Lock className="h-4 w-4" />
          <AlertTitle>Unpaid preview</AlertTitle>
          <AlertDescription className="flex flex-wrap items-center justify-between gap-2">
            <span>Generating and previewing is free. Previews show “SKAVIO EDUREPORTS – UNPAID PREVIEW”. Download and printing unlock once a package is paid.</span>
            <Button asChild size="sm"><Link to={pricingUrl({ level: "primary", termId, count: generatedIds.length, classId, streamId: streamId === "all" ? undefined : streamId, from: "/report-cards" })}>See packages</Link></Button>
          </AlertDescription>
        </Alert>
      )}

      <Card>
        <CardHeader><CardTitle>Selection</CardTitle></CardHeader>
        <CardContent>
          <div className="grid grid-cols-2 md:grid-cols-3 gap-3 md:gap-4">
            <div className="col-span-2 md:col-span-1">
              <Label>Term</Label>
              <Select value={termId} onValueChange={setTermId}>
                <SelectTrigger><SelectValue placeholder="Select term" /></SelectTrigger>
                <SelectContent>
                  {terms.map(t => <SelectItem key={t.id} value={t.id}>{t.name} {t.year}{t.is_current ? " (current)" : ""}</SelectItem>)}
                </SelectContent>
              </Select>
            </div>
            <div>
              <Label>Class</Label>
              <Select value={classId} onValueChange={(v) => { setClassId(v); setStreamId("all"); setSingleLearnerId(""); }}>
                <SelectTrigger><SelectValue placeholder="Select class" /></SelectTrigger>
                <SelectContent>{classes.map(c => <SelectItem key={c.id} value={c.id}>{c.name}</SelectItem>)}</SelectContent>
              </Select>
            </div>
            <div>
              <Label>Stream (filter only)</Label>
              <Select value={streamId} onValueChange={setStreamId} disabled={!classId}>
                <SelectTrigger><SelectValue /></SelectTrigger>
                <SelectContent>
                  <SelectItem value="all">All streams</SelectItem>
                  <SelectItem value="none">No stream</SelectItem>
                  {streams.filter(s => s.class_id === classId).map(s => <SelectItem key={s.id} value={s.id}>{s.name}</SelectItem>)}
                </SelectContent>
              </Select>
            </div>
          </div>
        </CardContent>
      </Card>

      {/* Individual report */}
      <Card>
        <CardHeader><CardTitle>Generate Single Report Card</CardTitle></CardHeader>
        <CardContent>
          <div className="grid grid-cols-1 md:grid-cols-[1fr_auto] gap-3 items-end">
            <div>
              <Label>Learner</Label>
              <Select value={singleLearnerId} onValueChange={setSingleLearnerId} disabled={!classId || learners.length === 0}>
                <SelectTrigger><SelectValue placeholder={classId ? "Select a learner" : "Pick a class first"} /></SelectTrigger>
                <SelectContent>
                  {learners.map(l => <SelectItem key={l.id} value={l.id}>{l.full_name}</SelectItem>)}
                </SelectContent>
              </Select>
            </div>
            <Button onClick={generateSingle} disabled={!singleLearnerId || generatingOne !== null}>
              {generatingOne ? <Loader2 className="mr-2 h-4 w-4 animate-spin" /> : <UserCheck className="mr-2 h-4 w-4" />}
              Generate Report Card
            </Button>
          </div>
        </CardContent>
      </Card>

      <Card>
        <CardHeader className="flex flex-row items-center justify-between flex-wrap gap-2">
          <CardTitle>Learners ({filtered.length}) — Generated: {generatedCount}</CardTitle>
          <div className="flex gap-2 flex-wrap">
            <Button onClick={generate} disabled={generating || !termId || !classId}>
              {generating ? <Loader2 className="mr-2 h-4 w-4 animate-spin" /> : <Sparkles className="mr-2 h-4 w-4" />}
              Generate / Refresh All
            </Button>
            <Select value={sortBy} onValueChange={(v) => setSortBy(v as "name" | "position")}>
              <SelectTrigger className="w-[230px]" aria-label="Sort learners">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="name">Alphabetical (A–Z)</SelectItem>
                <SelectItem value="position">Position, then alphabetical</SelectItem>
              </SelectContent>
            </Select>
            <Button variant="outline" onClick={() => startReportJob()} disabled={!termId || !classId || generatedCount === 0 || !!reportJob}>
              {outputLocked ? <Lock className="mr-2 h-4 w-4" /> : <Package className="mr-2 h-4 w-4" />} Bulk Print
            </Button>
            <Button variant="outline" onClick={downloadAllZip} disabled={!termId || !classId || generatedCount === 0 || !!bulkDownload}>
              {outputLocked ? <Lock className="mr-2 h-4 w-4" /> : <FileDown className="mr-2 h-4 w-4" />} Bulk Download (ZIP)
            </Button>
          </div>
        </CardHeader>
        <CardContent>
          {!termId || !classId ? (
            <p className="text-sm text-muted-foreground py-6 text-center">Select a term and class to begin.</p>
          ) : filtered.length === 0 ? (
            <p className="text-sm text-muted-foreground py-6 text-center">No learners.</p>
          ) : (
            <Table>
              <TableHeader>
                <TableRow>
                  <TableHead className="w-12">#</TableHead>
                  <TableHead>Learner</TableHead>
                  <TableHead>Total</TableHead>
                  <TableHead>Avg</TableHead>
                  <TableHead>Agg</TableHead>
                  <TableHead>Division</TableHead>
                  <TableHead>Position</TableHead>
                  <TableHead className="text-right">Actions</TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                {filtered.map((l, i) => {
                  const r = reports[l.id];
                  const printUrl = `/print/report-card/${l.id}/${termId}`;
                  return (
                    <TableRow key={l.id}>
                      <TableCell>{i + 1}</TableCell>
                      <TableCell className="font-medium">{l.full_name}</TableCell>
                      <TableCell>{r?.total_marks != null ? Number(Number(r.total_marks).toFixed(1)) : "—"}</TableCell>
                      <TableCell>{r?.average != null ? Number(Number(r.average).toFixed(1)) : "—"}</TableCell>
                      <TableCell>{r?.aggregate ?? "—"}</TableCell>
                      <TableCell>{r?.aggregate != null ? <Badge>{calculateDivision(r.aggregate)}</Badge> : "—"}</TableCell>
                      <TableCell>{r?.position ? `${r.position} / ${r.class_size}` : "—"}</TableCell>
                      <TableCell className="text-right">
                        {r ? (
                          <div className="inline-flex items-center gap-1 justify-end">
                            <IconAction icon={Eye} label="View" asChild href={printUrl} target="_blank" />
                            <IconAction icon={outputLocked ? Lock : Printer} label={outputLocked ? "Print (locked)" : "Print"} onClick={() => startReportJob([l], `Print ${l.full_name}`)} />
                            <Tooltip>
                              <TooltipTrigger asChild>
                                <Button size="icon" variant="ghost" className="h-8 w-8 inline-flex lg:hidden" onClick={() => downloadOne(l)} disabled={downloadingId === l.id} title="Download PDF" aria-label="Download PDF">
                                  {downloadingId === l.id ? <Loader2 className="h-4 w-4 animate-spin" /> : outputLocked ? <Lock className="h-4 w-4" /> : <Download className="h-4 w-4" />}
                                </Button>
                              </TooltipTrigger>
                              <TooltipContent>Download PDF</TooltipContent>
                            </Tooltip>
                            <Button size="sm" variant="ghost" className="hidden lg:inline-flex" onClick={() => downloadOne(l)} disabled={downloadingId === l.id}>
                              {downloadingId === l.id ? <Loader2 className="mr-1 h-4 w-4 animate-spin" /> : outputLocked ? <Lock className="mr-1 h-4 w-4" /> : <Download className="mr-1 h-4 w-4" />} Download
                            </Button>
                            <Tooltip>
                              <TooltipTrigger asChild>
                                <Button size="icon" variant="ghost" className="h-8 w-8 inline-flex lg:hidden" onClick={() => { setSingleLearnerId(l.id); generateSingle(); }} title="Re-generate" aria-label="Edit / Regenerate">
                                  {generatingOne === l.id ? <Loader2 className="h-4 w-4 animate-spin" /> : <Sparkles className="h-4 w-4" />}
                                </Button>
                              </TooltipTrigger>
                              <TooltipContent>Re-generate</TooltipContent>
                            </Tooltip>
                            <Tooltip>
                              <TooltipTrigger asChild>
                                <Button size="icon" variant="ghost" className="h-8 w-8 text-destructive hover:text-destructive inline-flex lg:hidden" onClick={() => deleteReport(l.id)} title="Delete" aria-label="Delete">
                                  <Trash2 className="h-4 w-4" />
                                </Button>
                              </TooltipTrigger>
                              <TooltipContent>Delete</TooltipContent>
                            </Tooltip>
                            <Button size="sm" variant="ghost" className="hidden lg:inline-flex" onClick={() => { setSingleLearnerId(l.id); generateSingle(); }}>
                              {generatingOne === l.id ? <Loader2 className="mr-1 h-4 w-4 animate-spin" /> : <Sparkles className="mr-1 h-4 w-4" />} Edit
                            </Button>
                            <Button size="sm" variant="ghost" className="hidden lg:inline-flex text-destructive" onClick={() => deleteReport(l.id)}>
                              <Trash2 className="mr-1 h-4 w-4" /> Delete
                            </Button>
                          </div>
                        ) : (
                          <span className="text-xs text-muted-foreground inline-flex items-center"><FileText className="mr-1 h-3 w-3" /> Not generated</span>
                        )}
                      </TableCell>
                    </TableRow>
                  );
                })}
              </TableBody>
            </Table>
          )}
        </CardContent>
      </Card>
    </div>
  );
}
