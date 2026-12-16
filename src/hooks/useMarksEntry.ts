import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { useAuth } from "@/contexts/AuthContext";
import type { MarksEntryAssignment, MarksEntryMode, MarksEntryOverview } from "@/lib/marksEntry";

export function useMarksEntry() {
  const { schoolId, user } = useAuth();
  const query = useQuery({
    queryKey: ["marks-entry-context", schoolId, user?.id],
    enabled: !!schoolId && !!user,
    queryFn: async () => {
      const [settings, assignments] = await Promise.all([
        supabase.from("marks_entry_settings").select("mode").eq("school_id", schoolId!).maybeSingle(),
        supabase.from("marks_entry_assignments").select("*").order("created_at", { ascending: false }),
      ]);
      if (settings.error) throw settings.error;
      if (assignments.error) throw assignments.error;
      return {
        mode: (settings.data?.mode ?? "centralised") as MarksEntryMode,
        assignments: (assignments.data ?? []) as MarksEntryAssignment[],
      };
    },
  });
  return {
    ...query,
    mode: query.data?.mode ?? "centralised" as MarksEntryMode,
    assignments: query.data?.assignments ?? [],
  };
}

export function useMarksEntryOverview(termId: string) {
  const { schoolId, user } = useAuth();
  return useQuery({
    queryKey: ["marks-entry-overview", schoolId, user?.id, termId],
    enabled: !!schoolId && !!user && !!termId,
    refetchInterval: 30_000,
    queryFn: async () => {
      const { data, error } = await supabase.rpc("marks_entry_overview", { _term_id: termId });
      if (error) throw error;
      return (data ?? []) as unknown as MarksEntryOverview[];
    },
  });
}
