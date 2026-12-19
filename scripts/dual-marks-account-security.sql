REVOKE EXECUTE ON FUNCTION public.marks_entry_config(uuid),public.marks_entry_assessment_active(uuid,text),public.marks_entry_assessment_max(uuid,text,numeric),public.marks_entry_validate_mark(uuid,text,numeric,numeric),public.marks_entry_percent(uuid,text,numeric),public.marks_entry_final_mark(uuid,jsonb) FROM authenticated;
DROP POLICY IF EXISTS "Admins can manage roles" ON public.user_roles;
DROP POLICY IF EXISTS "Admins can view all roles" ON public.user_roles;
DROP POLICY IF EXISTS "Users can view their own roles" ON public.user_roles;
CREATE POLICY user_roles_read ON public.user_roles FOR SELECT TO authenticated USING (user_id=(select auth.uid()) OR (select public.is_super_admin()) OR ((select public.marks_entry_is_admin()) AND user_id IN(SELECT user_id FROM public.school_members WHERE school_id=(select public.current_user_school_id()))));
CREATE POLICY user_roles_insert ON public.user_roles FOR INSERT TO authenticated WITH CHECK ((select public.is_super_admin()) AND role<>'super_admin');
CREATE POLICY user_roles_update ON public.user_roles FOR UPDATE TO authenticated USING ((select public.is_super_admin()) AND role<>'super_admin') WITH CHECK ((select public.is_super_admin()) AND role<>'super_admin');
CREATE POLICY user_roles_delete ON public.user_roles FOR DELETE TO authenticated USING ((select public.is_super_admin()) AND role<>'super_admin');
DROP POLICY IF EXISTS "Admins can view all profiles" ON public.profiles;
DROP POLICY IF EXISTS "Users can view their own profile" ON public.profiles;
CREATE POLICY profiles_read ON public.profiles FOR SELECT TO authenticated USING(id=(select auth.uid()) OR (select public.is_super_admin()) OR ((select public.marks_entry_is_admin()) AND id IN(SELECT user_id FROM public.school_members WHERE school_id=(select public.current_user_school_id()))));
CREATE OR REPLACE FUNCTION public.marks_entry_link_teacher(_teacher uuid,_user uuid,_actor uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE t public.teachers; actor_school uuid; current_school uuid;
BEGIN
 IF auth.role()<>'service_role' THEN RAISE EXCEPTION 'Account linking requires the trusted account service'; END IF;
 SELECT * INTO t FROM public.teachers WHERE id=_teacher FOR UPDATE;
 SELECT school_id INTO actor_school FROM public.school_members WHERE user_id=_actor AND is_primary;
 IF t.id IS NULL OR t.school_id IS DISTINCT FROM actor_school OR NOT EXISTS(SELECT 1 FROM public.user_roles WHERE user_id=_actor AND role IN ('admin','super_admin')) THEN RAISE EXCEPTION 'Not authorised to link teacher accounts'; END IF;
 IF t.user_id IS NOT NULL AND t.user_id<>_user THEN RAISE EXCEPTION 'This teacher is already linked'; END IF;
 SELECT school_id INTO current_school FROM public.school_members WHERE user_id=_user AND is_primary;
 IF current_school IS NOT NULL AND current_school<>t.school_id THEN RAISE EXCEPTION 'This account belongs to a different school'; END IF;
 INSERT INTO public.school_members(school_id,user_id,role,is_primary) VALUES(t.school_id,_user,'member',true) ON CONFLICT(user_id,school_id) DO NOTHING;
 INSERT INTO public.user_roles(user_id,role) VALUES(_user,'teacher') ON CONFLICT(user_id,role) DO NOTHING;
 UPDATE public.teachers SET user_id=_user,account_disabled_at=NULL WHERE id=t.id;
END $$;
REVOKE ALL ON FUNCTION public.marks_entry_link_teacher(uuid,uuid,uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.marks_entry_link_teacher(uuid,uuid,uuid) TO service_role;

CREATE OR REPLACE FUNCTION public.marks_entry_assignment_progress(_assignment_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  a public.marks_entry_assignments%rowtype; l record; m public.marks%rowtype; n public.nursery_assessments%rowtype;
  v_keys text[]; v_key text; v_values jsonb; v_total integer := 0; v_complete integer := 0; v_missing integer := 0; v_cell_missing integer;
BEGIN
  SELECT * INTO a FROM public.marks_entry_assignments WHERE id=_assignment_id;
  IF a.id IS NULL OR NOT (public.marks_entry_admin_for(a.school_id) OR a.teacher_id=public.marks_entry_current_teacher()) THEN RAISE EXCEPTION 'Assignment not found'; END IF;
  IF a.level='primary' THEN
    SELECT ARRAY_AGG(x->>'id' ORDER BY ord) INTO v_keys FROM jsonb_array_elements(public.marks_entry_config(a.school_id)->'assessments') WITH ORDINALITY q(x,ord)
      WHERE COALESCE(x->>'active','true') <> 'false';
    v_keys := COALESCE(v_keys,ARRAY['bot','mid','eot']);
    FOR l IN SELECT id FROM public.learners WHERE school_id=a.school_id AND class_id=a.class_id AND status='active' AND (a.stream_id IS NULL OR stream_id=a.stream_id) LOOP
      v_total := v_total+1; v_cell_missing := 0; m := NULL;
      SELECT * INTO m FROM public.marks WHERE term_id=a.term_id AND learner_id=l.id AND subject_id=a.subject_id;
      SELECT COALESCE(jsonb_object_agg(assessment_key,mark),'{}'::jsonb) INTO v_values FROM public.assessment_marks WHERE term_id=a.term_id AND learner_id=l.id AND subject_id=a.subject_id;
      v_values := jsonb_build_object('bot',m.bot,'mid',m.mid,'eot',m.eot) || v_values || CASE WHEN m.draft_assignment_id=a.id THEN COALESCE(m.draft_values,'{}'::jsonb) ELSE '{}'::jsonb END;
      FOREACH v_key IN ARRAY v_keys LOOP
        IF v_values->>v_key IS NULL THEN v_cell_missing := v_cell_missing+1; END IF;
      END LOOP;
      v_missing := v_missing+v_cell_missing;
      IF v_cell_missing=0 THEN v_complete := v_complete+1; END IF;
    END LOOP;
  ELSE
    FOR l IN SELECT id FROM public.nursery_learners WHERE school_id=a.school_id AND class_id=a.nursery_class_id AND status='active' AND (a.nursery_stream_id IS NULL OR stream_id=a.nursery_stream_id) LOOP
      v_total := v_total+1; n := NULL;
      SELECT * INTO n FROM public.nursery_assessments WHERE term_id=a.term_id AND learner_id=l.id AND learning_area_id=a.learning_area_id;
      IF n.id IS NULL OR (CASE WHEN n.draft_assignment_id=a.id THEN n.draft_values->>'grade' ELSE n.grade END) IS NULL THEN v_missing := v_missing+1; ELSE v_complete := v_complete+1; END IF;
    END LOOP;
  END IF;
  RETURN jsonb_build_object('total_learners',v_total,'complete_learners',v_complete,'missing_cells',v_missing);
END $$;