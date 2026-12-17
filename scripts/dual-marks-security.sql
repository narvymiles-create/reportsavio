CREATE OR REPLACE FUNCTION public.marks_entry_admin_for(_school uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
 SELECT public.is_super_admin() OR (_school = public.current_user_school_id() AND public.has_role(auth.uid(),'admin'::public.app_role))
$$;
REVOKE ALL ON FUNCTION public.marks_entry_admin_for(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.marks_entry_admin_for(uuid) TO authenticated,service_role;
DO $$ DECLARE p record; q text; w text; BEGIN
 FOR p IN SELECT * FROM pg_policies WHERE schemaname='public' AND (coalesce(qual,'') LIKE '%marks_entry_is_admin()%' OR coalesce(with_check,'') LIKE '%marks_entry_is_admin()%') LOOP
  q := replace(p.qual,'marks_entry_is_admin()','marks_entry_admin_for(school_id)');
  w := replace(p.with_check,'marks_entry_is_admin()','marks_entry_admin_for(school_id)');
  EXECUTE format('ALTER POLICY %I ON public.%I %s %s',p.policyname,p.tablename,CASE WHEN q IS NOT NULL THEN 'USING ('||q||')' ELSE '' END,CASE WHEN w IS NOT NULL THEN 'WITH CHECK ('||w||')' ELSE '' END);
 END LOOP;
END $$;
CREATE OR REPLACE FUNCTION public.marks_entry_validate_assignment() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE v_teacher public.teachers; v_term public.terms;
BEGIN
 SELECT * INTO v_teacher FROM public.teachers WHERE id=NEW.teacher_id;
 SELECT * INTO v_term FROM public.terms WHERE id=NEW.term_id;
 IF NEW.school_id IS DISTINCT FROM v_teacher.school_id OR NEW.school_id IS DISTINCT FROM v_term.school_id THEN RAISE EXCEPTION 'Teacher and term must belong to this school'; END IF;
 IF TG_OP='INSERT' AND NEW.academic_year IS DISTINCT FROM v_term.year THEN RAISE EXCEPTION 'Assignment year must match the selected term'; END IF;
 IF TG_OP='UPDATE' AND (NEW.teacher_id,NEW.term_id,NEW.academic_year,NEW.level,NEW.class_id,NEW.stream_id,NEW.subject_id,NEW.nursery_class_id,NEW.nursery_stream_id,NEW.learning_area_id) IS DISTINCT FROM (OLD.teacher_id,OLD.term_id,OLD.academic_year,OLD.level,OLD.class_id,OLD.stream_id,OLD.subject_id,OLD.nursery_class_id,OLD.nursery_stream_id,OLD.learning_area_id) THEN RAISE EXCEPTION 'Assignment scope is immutable; add a new assignment instead'; END IF;
 IF NEW.level='primary' THEN
  IF NOT EXISTS(SELECT 1 FROM public.classes WHERE id=NEW.class_id AND school_id=NEW.school_id) OR NOT EXISTS(SELECT 1 FROM public.subjects WHERE id=NEW.subject_id AND class_id=NEW.class_id AND school_id=NEW.school_id) THEN RAISE EXCEPTION 'Class and subject must belong to this school'; END IF;
  IF NEW.stream_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.streams WHERE id=NEW.stream_id AND class_id=NEW.class_id AND school_id=NEW.school_id) THEN RAISE EXCEPTION 'Stream must belong to this class'; END IF;
 ELSE
  IF NOT EXISTS(SELECT 1 FROM public.nursery_classes WHERE id=NEW.nursery_class_id AND school_id=NEW.school_id) OR NOT EXISTS(SELECT 1 FROM public.nursery_learning_areas WHERE id=NEW.learning_area_id AND school_id=NEW.school_id) THEN RAISE EXCEPTION 'Class and learning area must belong to this school'; END IF;
  IF NEW.nursery_stream_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.nursery_streams WHERE id=NEW.nursery_stream_id AND class_id=NEW.nursery_class_id AND school_id=NEW.school_id) THEN RAISE EXCEPTION 'Stream must belong to this class'; END IF;
 END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(NEW.school_id::text||NEW.term_id::text||coalesce(NEW.subject_id,NEW.learning_area_id)::text,0));
 IF EXISTS(SELECT 1 FROM public.marks_entry_assignments a WHERE a.id<>NEW.id AND a.school_id=NEW.school_id AND a.term_id=NEW.term_id AND a.level=NEW.level AND coalesce(a.class_id,a.nursery_class_id)=coalesce(NEW.class_id,NEW.nursery_class_id) AND coalesce(a.subject_id,a.learning_area_id)=coalesce(NEW.subject_id,NEW.learning_area_id) AND (coalesce(a.stream_id,a.nursery_stream_id) IS NULL OR coalesce(NEW.stream_id,NEW.nursery_stream_id) IS NULL OR coalesce(a.stream_id,a.nursery_stream_id)=coalesce(NEW.stream_id,NEW.nursery_stream_id))) THEN RAISE EXCEPTION 'This class, stream and subject already has an overlapping assignment'; END IF;
 IF TG_OP='INSERT' THEN NEW.created_by:=auth.uid(); ELSE NEW.created_by:=OLD.created_by; END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.marks_entry_validate_assignment() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER marks_entry_validate_assignment BEFORE INSERT OR UPDATE ON public.marks_entry_assignments FOR EACH ROW EXECUTE FUNCTION public.marks_entry_validate_assignment();
CREATE OR REPLACE FUNCTION public.marks_entry_audit() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE v jsonb;
BEGIN
 v:=CASE WHEN TG_OP='DELETE' THEN to_jsonb(OLD) ELSE to_jsonb(NEW) END;
 INSERT INTO public.marks_entry_audit_log(school_id,table_name,record_id,term_id,learner_id,subject_id,learning_area_id,actor_id,action,old_values,new_values,device_id)
 VALUES((v->>'school_id')::uuid,TG_TABLE_NAME,(v->>'id')::uuid,(v->>'term_id')::uuid,(v->>'learner_id')::uuid,(v->>'subject_id')::uuid,(v->>'learning_area_id')::uuid,auth.uid(),lower(TG_OP),CASE WHEN TG_OP IN ('UPDATE','DELETE') THEN to_jsonb(OLD) END,CASE WHEN TG_OP IN ('UPDATE','INSERT') THEN to_jsonb(NEW) END,v->>'updated_device_id');
 IF TG_OP='DELETE' THEN RETURN OLD; END IF; RETURN NEW;
END $$;
CREATE INDEX marks_entry_assignments_class_idx ON public.marks_entry_assignments(class_id);
CREATE INDEX marks_entry_assignments_stream_idx ON public.marks_entry_assignments(stream_id);
CREATE INDEX marks_entry_assignments_nursery_class_idx ON public.marks_entry_assignments(nursery_class_id);
CREATE INDEX marks_entry_assignments_nursery_stream_idx ON public.marks_entry_assignments(nursery_stream_id);
CREATE INDEX marks_entry_assignments_term_idx ON public.marks_entry_assignments(term_id);
CREATE INDEX marks_entry_events_school_idx ON public.marks_entry_submission_events(school_id);
CREATE INDEX marks_entry_events_actor_idx ON public.marks_entry_submission_events(actor_id);
CREATE INDEX marks_entry_audit_actor_idx ON public.marks_entry_audit_log(actor_id,created_at DESC);

CREATE OR REPLACE FUNCTION public.marks_entry_save_primary(_term_id uuid, _rows jsonb, _device_id text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_school uuid := public.current_user_school_id();
  r jsonb; v_changes jsonb; v_extra_changes jsonb; v_values jsonb;
  v_assignment public.marks_entry_assignments%rowtype;
  v_learner public.learners%rowtype; v_subject public.subjects%rowtype;
  v_mark public.marks%rowtype; v_extra public.assessment_marks%rowtype;
  v_key text; v_raw numeric; v_expected bigint; v_extra_expected bigint;
  v_bot numeric; v_mid numeric; v_eot numeric; v_total numeric;
  v_grade text; v_points integer; v_remark text; v_teacher_initials text;
  v_device text := NULLIF(left(btrim(COALESCE(_device_id,'')),100),'');
  v_saved integer := 0;
BEGIN
  IF v_school IS NULL OR NOT (public.marks_entry_is_admin() OR public.marks_entry_current_teacher() IS NOT NULL) THEN RAISE EXCEPTION 'Not authorised to enter marks'; END IF;
  IF jsonb_typeof(_rows) <> 'array' OR jsonb_array_length(_rows) = 0 OR jsonb_array_length(_rows) > 5000 THEN RAISE EXCEPTION 'Marks payload must contain between 1 and 5000 rows'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.terms WHERE id = _term_id AND school_id = v_school) THEN RAISE EXCEPTION 'Term not found'; END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(_rows) LOOP
    v_assignment := NULL; v_learner := NULL; v_subject := NULL; v_mark := NULL;
    SELECT * INTO v_learner FROM public.learners WHERE id = (r->>'learner_id')::uuid AND school_id = v_school;
    SELECT * INTO v_subject FROM public.subjects WHERE id = (r->>'subject_id')::uuid AND school_id = v_school;
    IF v_learner.id IS NULL OR v_subject.id IS NULL OR v_learner.class_id IS DISTINCT FROM v_subject.class_id THEN RAISE EXCEPTION 'Learner and subject must belong to the same class'; END IF;
    IF NOT public.marks_entry_is_admin() THEN
      SELECT * INTO v_assignment FROM public.marks_entry_assignments WHERE id = (r->>'assignment_id')::uuid FOR UPDATE;
      IF v_assignment.id IS NULL OR NOT public.marks_entry_assignment_writable(v_assignment.id,_term_id) THEN RAISE EXCEPTION 'This assignment is locked, past its deadline, or not authorised'; END IF;
      IF v_assignment.level <> 'primary' OR v_assignment.subject_id <> v_subject.id OR v_assignment.class_id <> v_learner.class_id
        OR (v_assignment.stream_id IS NOT NULL AND v_assignment.stream_id IS DISTINCT FROM v_learner.stream_id) THEN RAISE EXCEPTION 'Learner or subject is outside this teacher assignment'; END IF;
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended(_term_id::text||v_learner.id::text||v_subject.id::text,0));
    SELECT * INTO v_mark FROM public.marks WHERE term_id = _term_id AND learner_id = v_learner.id AND subject_id = v_subject.id FOR UPDATE;
    v_expected := COALESCE((r->>'expected_revision')::bigint,0);
    IF (v_mark.id IS NULL AND v_expected <> 0) OR (v_mark.id IS NOT NULL AND v_expected IS DISTINCT FROM v_mark.revision) THEN
      RAISE EXCEPTION 'Marks changed on another device. Refresh before saving.';
    END IF;
    v_changes := COALESCE(r->'changes','{}'::jsonb);
    v_extra_changes := COALESCE(r->'extra_changes','{}'::jsonb);
    IF jsonb_typeof(v_changes) <> 'object' OR jsonb_typeof(v_extra_changes) <> 'object' THEN RAISE EXCEPTION 'Invalid changes payload'; END IF;
    v_bot := CASE WHEN v_changes ? 'bot' THEN NULLIF(v_changes->>'bot','')::numeric WHEN v_mark.id IS NOT NULL THEN v_mark.bot ELSE NULL END;
    v_mid := CASE WHEN v_changes ? 'mid' THEN NULLIF(v_changes->>'mid','')::numeric WHEN v_mark.id IS NOT NULL THEN v_mark.mid ELSE NULL END;
    v_eot := CASE WHEN v_changes ? 'eot' THEN NULLIF(v_changes->>'eot','')::numeric WHEN v_mark.id IS NOT NULL THEN v_mark.eot ELSE NULL END;
    FOR v_key IN SELECT jsonb_object_keys(v_changes) LOOP
      IF v_key NOT IN ('bot','mid','eot') OR NOT public.marks_entry_assessment_active(v_school,v_key) THEN RAISE EXCEPTION 'Assessment % is not active',v_key; END IF;
      PERFORM public.marks_entry_validate_mark(v_school,v_key,NULLIF(v_changes->>v_key,'')::numeric,v_subject.max_marks);
    END LOOP;
    PERFORM public.marks_entry_validate_mark(v_school,'bot',v_bot,v_subject.max_marks);
    PERFORM public.marks_entry_validate_mark(v_school,'mid',v_mid,v_subject.max_marks);
    PERFORM public.marks_entry_validate_mark(v_school,'eot',v_eot,v_subject.max_marks);
    v_values := jsonb_build_object('bot',v_bot,'mid',v_mid,'eot',v_eot);
    SELECT v_values || COALESCE(jsonb_object_agg(assessment_key,mark),'{}'::jsonb) INTO v_values
      FROM public.assessment_marks WHERE term_id = _term_id AND learner_id = v_learner.id AND subject_id = v_subject.id;
    FOR v_key IN SELECT jsonb_object_keys(v_extra_changes) LOOP
      IF v_key IN ('bot','mid','eot') OR NOT public.marks_entry_assessment_active(v_school,v_key) THEN RAISE EXCEPTION 'Assessment % is not active',v_key; END IF;
      v_extra := NULL;
      SELECT * INTO v_extra FROM public.assessment_marks WHERE term_id = _term_id AND learner_id = v_learner.id AND subject_id = v_subject.id AND assessment_key = v_key FOR UPDATE;
      v_extra_expected := COALESCE((v_extra_changes->v_key->>'expected_revision')::bigint,0);
      IF (v_extra.id IS NULL AND v_extra_expected <> 0) OR (v_extra.id IS NOT NULL AND v_extra_expected IS DISTINCT FROM v_extra.revision) THEN RAISE EXCEPTION 'Assessment marks changed on another device. Refresh before saving.'; END IF;
      v_raw := NULLIF(v_extra_changes->v_key->>'mark','')::numeric;
      PERFORM public.marks_entry_validate_mark(v_school,v_key,v_raw,v_subject.max_marks);
      v_values := jsonb_set(v_values,ARRAY[v_key],COALESCE(to_jsonb(v_raw),'null'::jsonb),true);
    END LOOP;
    v_total := public.marks_entry_final_mark(v_school,v_values);
    SELECT grade,points,remark INTO v_grade,v_points,v_remark FROM public.grading_scales
      WHERE school_id = v_school AND v_total IS NOT NULL AND v_total >= min_mark AND v_total <= max_mark ORDER BY sort_order LIMIT 1;
    v_grade := CASE WHEN v_total IS NULL THEN NULL ELSE v_grade END;
    v_points := CASE WHEN v_total IS NULL THEN NULL ELSE v_points END;
    v_remark := CASE WHEN v_total IS NULL THEN NULL ELSE v_remark END;
    v_teacher_initials := NULLIF(left(btrim(COALESCE(r->>'teacher_initials','')),20),'');
    INSERT INTO public.marks (school_id,term_id,learner_id,subject_id,bot,mid,eot,total,grade,points,remark,teacher_initials,created_device_id,updated_device_id)
    VALUES (v_school,_term_id,v_learner.id,v_subject.id,v_bot,v_mid,v_eot,v_total,v_grade,v_points,v_remark,v_teacher_initials,v_device,v_device)
    ON CONFLICT (term_id,learner_id,subject_id) DO UPDATE SET
      bot=EXCLUDED.bot,mid=EXCLUDED.mid,eot=EXCLUDED.eot,total=EXCLUDED.total,grade=EXCLUDED.grade,points=EXCLUDED.points,remark=EXCLUDED.remark,
      teacher_initials=EXCLUDED.teacher_initials,updated_device_id=EXCLUDED.updated_device_id;
    FOR v_key IN SELECT jsonb_object_keys(v_extra_changes) LOOP
      v_raw := NULLIF(v_extra_changes->v_key->>'mark','')::numeric;
      INSERT INTO public.assessment_marks (school_id,term_id,learner_id,subject_id,assessment_key,mark,created_device_id,updated_device_id)
      VALUES (v_school,_term_id,v_learner.id,v_subject.id,v_key,v_raw,v_device,v_device)
      ON CONFLICT (term_id,learner_id,subject_id,assessment_key) DO UPDATE SET mark=EXCLUDED.mark,updated_device_id=EXCLUDED.updated_device_id;
    END LOOP;
    v_saved := v_saved + 1;
  END LOOP;
  IF NOT public.marks_entry_is_admin() THEN
    WITH created AS (
      INSERT INTO public.marks_entry_submissions (school_id,assignment_id,teacher_id)
      SELECT DISTINCT v_school,(r->>'assignment_id')::uuid,public.marks_entry_current_teacher() FROM jsonb_array_elements(_rows) r
      ON CONFLICT (assignment_id) DO NOTHING RETURNING id
    ) INSERT INTO public.marks_entry_submission_events (school_id,submission_id,actor_id,action)
      SELECT v_school,id,auth.uid(),'draft' FROM created;
  END IF;
  RETURN jsonb_build_object('saved',v_saved);
END $$;
CREATE OR REPLACE FUNCTION public.marks_entry_save_nursery(_term_id uuid, _rows jsonb, _device_id text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_school uuid := public.current_user_school_id(); r jsonb;
  v_assignment public.marks_entry_assignments%rowtype; v_learner public.nursery_learners%rowtype;
  v_existing public.nursery_assessments%rowtype; v_expected bigint; v_grade text; v_comment text;
  v_device text := NULLIF(left(btrim(COALESCE(_device_id,'')),100),''); v_saved integer := 0;
BEGIN
  IF v_school IS NULL OR NOT (public.marks_entry_is_admin() OR public.marks_entry_current_teacher() IS NOT NULL) THEN RAISE EXCEPTION 'Not authorised to enter assessments'; END IF;
  IF jsonb_typeof(_rows) <> 'array' OR jsonb_array_length(_rows) = 0 OR jsonb_array_length(_rows) > 5000 THEN RAISE EXCEPTION 'Assessment payload must contain between 1 and 5000 rows'; END IF;
  IF NOT EXISTS(SELECT 1 FROM public.terms WHERE id=_term_id AND school_id=v_school) THEN RAISE EXCEPTION 'Term not found'; END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(_rows) LOOP
    v_learner := NULL; v_assignment := NULL;
    SELECT * INTO v_learner FROM public.nursery_learners WHERE id=(r->>'learner_id')::uuid AND school_id=v_school;
    IF v_learner.id IS NULL OR NOT EXISTS (SELECT 1 FROM public.nursery_learning_areas a WHERE a.id=(r->>'learning_area_id')::uuid AND a.school_id=v_school) THEN RAISE EXCEPTION 'Learner or learning area not found'; END IF;
    IF NOT public.marks_entry_is_admin() THEN
      SELECT * INTO v_assignment FROM public.marks_entry_assignments WHERE id=(r->>'assignment_id')::uuid FOR UPDATE;
      IF v_assignment.id IS NULL OR NOT public.marks_entry_assignment_writable(v_assignment.id,_term_id) THEN RAISE EXCEPTION 'This assignment is locked, past its deadline, or not authorised'; END IF;
      IF v_assignment.level <> 'nursery' OR v_assignment.learning_area_id::text <> r->>'learning_area_id' OR v_assignment.nursery_class_id <> v_learner.class_id
        OR (v_assignment.nursery_stream_id IS NOT NULL AND v_assignment.nursery_stream_id IS DISTINCT FROM v_learner.stream_id) THEN RAISE EXCEPTION 'Learner or learning area is outside this teacher assignment'; END IF;
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended(_term_id::text||v_learner.id::text||(r->>'learning_area_id'),0));
    v_existing := NULL;
    SELECT * INTO v_existing FROM public.nursery_assessments WHERE term_id=_term_id AND learner_id=v_learner.id AND learning_area_id=(r->>'learning_area_id')::uuid FOR UPDATE;
    v_expected := COALESCE((r->>'expected_revision')::bigint,0);
    IF (v_existing.id IS NULL AND v_expected <> 0) OR (v_existing.id IS NOT NULL AND v_expected IS DISTINCT FROM v_existing.revision) THEN RAISE EXCEPTION 'Assessment changed on another device. Refresh before saving.'; END IF;
    v_grade := NULLIF(left(btrim(COALESCE(r->>'grade','')),30),'');
    v_comment := NULLIF(left(btrim(COALESCE(r->>'comment','')),2000),'');
    IF v_grade IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.nursery_grade_colors g WHERE g.school_id=v_school AND g.grade=v_grade) THEN RAISE EXCEPTION 'Choose a configured Nursery grade'; END IF;
    INSERT INTO public.nursery_assessments (school_id,term_id,learner_id,learning_area_id,grade,comment,created_device_id,updated_device_id)
    VALUES (v_school,_term_id,v_learner.id,(r->>'learning_area_id')::uuid,v_grade,v_comment,v_device,v_device)
    ON CONFLICT (learner_id,term_id,learning_area_id) DO UPDATE SET grade=EXCLUDED.grade,comment=EXCLUDED.comment,updated_device_id=EXCLUDED.updated_device_id;
    v_saved := v_saved+1;
  END LOOP;
  IF NOT public.marks_entry_is_admin() THEN
    WITH created AS (
      INSERT INTO public.marks_entry_submissions (school_id,assignment_id,teacher_id)
      SELECT DISTINCT v_school,(r->>'assignment_id')::uuid,public.marks_entry_current_teacher() FROM jsonb_array_elements(_rows) r
      ON CONFLICT (assignment_id) DO NOTHING RETURNING id
    ) INSERT INTO public.marks_entry_submission_events (school_id,submission_id,actor_id,action)
      SELECT v_school,id,auth.uid(),'draft' FROM created;
  END IF;
  RETURN jsonb_build_object('saved',v_saved);
END $$;