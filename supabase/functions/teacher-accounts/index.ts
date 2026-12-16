import { z } from "npm:zod@4.6.7";
import { createClient } from "npm:@supabase/supabase-js@2";
import { corsHeaders } from "npm:@supabase/supabase-js@2/cors";

const Body = z.discriminatedUnion("action", [
  z.object({ action: z.literal("invite"), teacher_id: z.string().uuid(), redirect_origin: z.string().max(200) }),
  z.object({ action: z.enum(["resend", "reset"]), teacher_id: z.string().uuid(), redirect_origin: z.string().max(200) }),
  z.object({ action: z.enum(["disable", "enable"]), teacher_id: z.string().uuid() }),
]);
const AllowedOrigin = /^https:\/\/((www\.)?skavioedureports\.dev|[a-z0-9-]+\.lovable\.app|[a-z0-9-]+\.lovableproject\.com)$|^http:\/\/localhost(:\d+)?$/;
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), {
  status,
  headers: { ...corsHeaders, "Content-Type": "application/json" },
});

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);
  try {
    const parsed = Body.safeParse(await req.json());
    if (!parsed.success) return json({ error: "Invalid teacher account request" }, 400);
    const body = parsed.data;
    if ("redirect_origin" in body && !AllowedOrigin.test(body.redirect_origin)) return json({ error: "Invalid return address" }, 400);

    const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
    if (!token) return json({ error: "Sign in required" }, 401);
    const { data: userData, error: userError } = await admin.auth.getUser(token);
    if (userError || !userData.user) return json({ error: "Sign in required" }, 401);
    const uid = userData.user.id;
    const [{ data: roles }, { data: membership }] = await Promise.all([
      admin.from("user_roles").select("role").eq("user_id", uid),
      admin.from("school_members").select("school_id, role").eq("user_id", uid).eq("is_primary", true).maybeSingle(),
    ]);
    const roleList = (roles ?? []).map((r) => r.role);
    const isAdmin = roleList.includes("super_admin") || (roleList.includes("admin") && membership?.role === "school_admin");
    if (!isAdmin || !membership?.school_id) return json({ error: "Only school administrators can manage teacher accounts" }, 403);
    const schoolId = membership.school_id;

    const { data: teacher, error: teacherError } = await admin.from("teachers")
      .select("id, school_id, full_name, email, user_id, account_disabled_at")
      .eq("id", body.teacher_id).eq("school_id", schoolId).maybeSingle();
    if (teacherError) throw teacherError;
    if (!teacher) return json({ error: "Teacher not found" }, 404);
    const email = teacher.email?.trim().toLowerCase();
    if (!email) return json({ error: "Add an email address to this teacher profile first" }, 400);

    if (body.action === "disable" || body.action === "enable") {
      if (!teacher.user_id) return json({ error: "This teacher has no linked account" }, 400);
      const disabledAt = body.action === "disable" ? new Date().toISOString() : null;
      const { error } = await admin.from("teachers").update({ account_disabled_at: disabledAt }).eq("id", teacher.id).eq("school_id", schoolId);
      if (error) throw error;
      if (body.action === "disable") await admin.auth.admin.signOut(teacher.user_id);
      return json({ status: body.action === "disable" ? "disabled" : "enabled" });
    }

    const redirectTo = `${body.redirect_origin}/reset-password`;
    if (body.action === "resend" || body.action === "reset") {
      if (!teacher.user_id) return json({ error: "Invite this teacher first" }, 400);
      const { error } = await admin.auth.resetPasswordForEmail(email, { redirectTo });
      if (error) throw error;
      return json({ status: "sent" });
    }

    if (teacher.user_id) return json({ error: "This teacher already has an account" }, 409);
    const { data: invited, error: inviteError } = await admin.auth.admin.inviteUserByEmail(email, {
      redirectTo,
      data: { full_name: teacher.full_name },
    });
    if (inviteError) {
      if (/already.*registered|already.*exists/i.test(inviteError.message)) {
        return json({ error: "This email already has an account. Ask Skavio to link it safely without moving another school's data." }, 409);
      }
      throw inviteError;
    }
    const userId = invited.user?.id;
    if (!userId) throw new Error("The invitation did not return an account");

    try {
      const { error: memberError } = await admin.from("school_members").insert({
        school_id: schoolId,
        user_id: userId,
        role: "member",
        is_primary: true,
      });
      if (memberError) throw memberError;
      const { error: roleError } = await admin.from("user_roles").insert({ user_id: userId, role: "teacher" });
      if (roleError) throw roleError;
      const { error: linkError } = await admin.from("teachers").update({ user_id: userId, account_disabled_at: null })
        .eq("id", teacher.id).eq("school_id", schoolId).is("user_id", null);
      if (linkError) throw linkError;
      const { data: linked } = await admin.from("teachers").select("id").eq("id", teacher.id).eq("user_id", userId).maybeSingle();
      if (!linked) throw new Error("The teacher was linked by another administrator; retry with the updated profile");
    } catch (error) {
      await admin.from("user_roles").delete().eq("user_id", userId).eq("role", "teacher");
      await admin.from("school_members").delete().eq("user_id", userId).eq("school_id", schoolId);
      await admin.from("teachers").update({ user_id: null }).eq("id", teacher.id).eq("user_id", userId);
      await admin.auth.admin.deleteUser(userId);
      throw error;
    }
    return json({ status: "invited", user_id: userId });
  } catch (error) {
    console.error("teacher-accounts", error instanceof Error ? error.message : "unknown error");
    return json({ error: error instanceof Error ? error.message : "Teacher account request failed" }, 400);
  }
});
