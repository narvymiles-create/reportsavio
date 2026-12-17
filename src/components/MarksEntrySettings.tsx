import { Link } from "react-router-dom";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { useAuth } from "@/contexts/AuthContext";
import { useMarksEntry } from "@/hooks/useMarksEntry";
import { supabase } from "@/integrations/supabase/client";
import { Card, CardHeader, CardTitle, CardDescription, CardContent } from "@/components/ui/card";
import { Button } from "@/components/ui/button";
import { toast } from "@/hooks/use-toast";
import type { MarksEntryMode } from "@/lib/marksEntry";

export function MarksEntrySettings() {
  const { schoolId } = useAuth();
  const { mode, isLoading, error } = useMarksEntry();
  const qc = useQueryClient();
  const save = useMutation({
    mutationFn: async (next: MarksEntryMode) => {
      const { error } = await supabase.from("marks_entry_settings").upsert({ school_id: schoolId!, mode: next });
      if (error) throw error;
    },
    onSuccess: async () => { await qc.invalidateQueries({ queryKey: ["marks-entry-context"] }); toast({ title: "Marks-entry mode saved", description: "Existing marks and submission history are preserved." }); },
    onError: (e: Error) => toast({ title: "Could not change mode", description: e.message, variant: "destructive" }),
  });
  return <Card>
    <CardHeader><CardTitle>Marks Entry Settings</CardTitle><CardDescription>Choose how your school enters marks. Switching never deletes existing marks or submissions.</CardDescription></CardHeader>
    <CardContent className="space-y-4">
      {error && <p role="alert" className="text-destructive">{error.message}</p>}
      <div className="grid gap-3 sm:grid-cols-2">
        {([
          ["centralised", "Centralised Marks Entry", "Administrators manage marks. Teachers need explicit authorisation for an assignment."],
          ["teacher_based", "Teacher-Based Marks Entry", "Teachers save and submit only their assigned classes, streams, subjects and terms."],
        ] as const).map(([value, label, description]) => <button key={value} type="button" aria-pressed={mode === value} disabled={isLoading || save.isPending} onClick={() => save.mutate(value)} className={`rounded-lg border-2 p-4 text-left ${mode === value ? "border-primary bg-primary/5" : "border-border"}`}>
          <span className="block font-semibold">{label}</span><span className="mt-1 block text-sm text-muted-foreground">{description}</span>
        </button>)}
      </div>
      <Button variant="outline" asChild><Link to="/marks-management">Manage teacher accounts, assignments and submissions</Link></Button>
    </CardContent>
  </Card>;
}
