CREATE OR REPLACE FUNCTION public.marks_entry_config(_school uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT COALESCE((
    SELECT value FROM public.system_settings WHERE school_id = _school AND key = 'primary_assessments'
  ), '{
    "assessments":[
      {"id":"bot","name":"Beginning of Term","maxMarks":100,"active":true},
      {"id":"mid","name":"Mid-Term","maxMarks":100,"active":true},
      {"id":"eot","name":"End of Term","maxMarks":100,"active":true}
    ],
    "method":"current","finalIds":["bot","mid","eot"]
  }'::jsonb)
$$;
REVOKE ALL ON FUNCTION public.marks_entry_config(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.marks_entry_config(uuid) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.marks_entry_assessment_active(_school uuid, _key text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT EXISTS (
    SELECT 1 FROM jsonb_array_elements(public.marks_entry_config(_school)->'assessments') a
    WHERE a->>'id' = _key AND COALESCE(a->>'active','true') <> 'false'
  )
$$;
REVOKE ALL ON FUNCTION public.marks_entry_assessment_active(uuid,text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.marks_entry_assessment_active(uuid,text) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.marks_entry_assessment_max(_school uuid, _key text, _fallback numeric)
RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT COALESCE((
    SELECT (a->>'maxMarks')::numeric FROM jsonb_array_elements(public.marks_entry_config(_school)->'assessments') a
    WHERE a->>'id' = _key LIMIT 1
  ), _fallback, 100)
$$;
REVOKE ALL ON FUNCTION public.marks_entry_assessment_max(uuid,text,numeric) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.marks_entry_assessment_max(uuid,text,numeric) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.marks_entry_validate_mark(_school uuid, _key text, _mark numeric, _fallback numeric)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE v_max numeric := public.marks_entry_assessment_max(_school, _key, _fallback);
BEGIN
  IF _mark IS NOT NULL AND (_mark < 0 OR _mark > v_max) THEN
    RAISE EXCEPTION 'Mark for % must be between 0 and %', _key, v_max;
  END IF;
END $$;
REVOKE ALL ON FUNCTION public.marks_entry_validate_mark(uuid,text,numeric,numeric) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.marks_entry_validate_mark(uuid,text,numeric,numeric) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.marks_entry_percent(_school uuid, _key text, _raw numeric)
RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT CASE WHEN _raw IS NULL THEN NULL ELSE round((_raw / public.marks_entry_assessment_max(_school, _key, 100) * 100)::numeric, 4) END
$$;
REVOKE ALL ON FUNCTION public.marks_entry_percent(uuid,text,numeric) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.marks_entry_percent(uuid,text,numeric) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.marks_entry_final_mark(_school uuid, _values jsonb)
RETURNS numeric LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_cfg jsonb := public.marks_entry_config(_school);
  v_method text := COALESCE(v_cfg->>'method','current');
  v_bot numeric; v_mid numeric; v_eot numeric; v_parts numeric[] := '{}';
  v_id text; a jsonb; v_raw numeric; v_pct numeric; v_sum numeric := 0; v_count integer := 0; v_weight numeric;
BEGIN
  IF v_method IN ('current','eot_only') THEN
    v_bot := public.marks_entry_percent(_school,'bot',NULLIF(_values->>'bot','')::numeric);
    v_mid := public.marks_entry_percent(_school,'mid',NULLIF(_values->>'mid','')::numeric);
    v_eot := public.marks_entry_percent(_school,'eot',NULLIF(_values->>'eot','')::numeric);
    IF v_eot IS NULL THEN RETURN NULL; END IF;
    IF v_method = 'eot_only' THEN RETURN round(v_eot,2); END IF;
    IF v_bot IS NOT NULL THEN v_parts := v_parts || v_bot; END IF;
    IF v_mid IS NOT NULL THEN v_parts := v_parts || v_mid; END IF;
    v_parts := v_parts || v_eot;
    SELECT round(avg(x),2) INTO v_pct FROM unnest(v_parts) x;
    RETURN v_pct;
  END IF;
  FOR v_id IN SELECT jsonb_array_elements_text(COALESCE(v_cfg->'finalIds','[]'::jsonb)) LOOP
    SELECT x INTO a FROM jsonb_array_elements(v_cfg->'assessments') x
      WHERE x->>'id' = v_id AND COALESCE(x->>'active','true') <> 'false' LIMIT 1;
    IF a IS NULL THEN CONTINUE; END IF;
    v_raw := NULLIF(_values->>v_id,'')::numeric;
    v_pct := public.marks_entry_percent(_school,v_id,v_raw);
    IF v_method = 'average' THEN
      IF v_pct IS NOT NULL THEN v_sum := v_sum + v_pct; v_count := v_count + 1; END IF;
    ELSIF v_method = 'weighted' THEN
      IF v_pct IS NULL THEN RETURN NULL; END IF;
      v_weight := (a->>'weight')::numeric;
      v_sum := v_sum + v_pct * v_weight / 100;
      v_count := v_count + 1;
    END IF;
  END LOOP;
  IF v_count = 0 THEN RETURN NULL; END IF;
  IF v_method = 'average' THEN RETURN round(v_sum / v_count,2); END IF;
  RETURN round(v_sum,2);
END $$;
REVOKE ALL ON FUNCTION public.marks_entry_final_mark(uuid,jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.marks_entry_final_mark(uuid,jsonb) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.marks_entry_assignment_writable(_assignment_id uuid, _term_id uuid)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE a public.marks_entry_assignments%rowtype; v_mode text;
BEGIN
  IF public.marks_entry_is_admin() THEN RETURN true; END IF;
  IF _assignment_id IS NULL THEN RETURN false; END IF;
  SELECT * INTO a FROM public.marks_entry_assignments WHERE id = _assignment_id AND teacher_id = public.marks_entry_current_teacher();
  IF a.id IS NULL OR a.term_id <> _term_id THEN RETURN false; END IF;
  SELECT mode INTO v_mode FROM public.marks_entry_settings WHERE school_id = a.school_id;
  IF COALESCE(v_mode,'centralised') <> 'teacher_based' AND NOT a.centralised_entry_allowed THEN RETURN false; END IF;
  IF NOT a.allow_edit OR (a.deadline_at IS NOT NULL AND a.deadline_at < now()) THEN RETURN false; END IF;
  IF EXISTS (SELECT 1 FROM public.marks_entry_submissions s WHERE s.assignment_id = a.id AND s.status IN ('submitted','approved')) THEN RETURN false; END IF;
  RETURN true;
END $$;
REVOKE ALL ON FUNCTION public.marks_entry_assignment_writable(uuid,uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.marks_entry_assignment_writable(uuid,uuid) TO authenticated, service_role;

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
      v_values := jsonb_set(v_values,ARRAY[v_key],to_jsonb(v_raw),true);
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
REVOKE ALL ON FUNCTION public.marks_entry_save_primary(uuid,jsonb,text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.marks_entry_save_primary(uuid,jsonb,text) TO authenticated, service_role;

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
REVOKE ALL ON FUNCTION public.marks_entry_save_nursery(uuid,jsonb,text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.marks_entry_save_nursery(uuid,jsonb,text) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.marks_entry_assignment_progress(_assignment_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  a public.marks_entry_assignments%rowtype; l record; m public.marks%rowtype; n public.nursery_assessments%rowtype;
  v_keys text[]; v_key text; v_values jsonb; v_total integer := 0; v_complete integer := 0; v_missing integer := 0; v_cell_missing integer;
BEGIN
  SELECT * INTO a FROM public.marks_entry_assignments WHERE id=_assignment_id;
  IF a.id IS NULL OR NOT (public.marks_entry_is_admin() OR a.teacher_id=public.marks_entry_current_teacher()) THEN RAISE EXCEPTION 'Assignment not found'; END IF;
  IF a.level='primary' THEN
    SELECT ARRAY_AGG(x->>'id' ORDER BY ord) INTO v_keys FROM jsonb_array_elements(public.marks_entry_config(a.school_id)->'assessments') WITH ORDINALITY q(x,ord)
      WHERE COALESCE(x->>'active','true') <> 'false';
    v_keys := COALESCE(v_keys,ARRAY['bot','mid','eot']);
    FOR l IN SELECT id FROM public.learners WHERE school_id=a.school_id AND class_id=a.class_id AND status='active' AND (a.stream_id IS NULL OR stream_id=a.stream_id) LOOP
      v_total := v_total+1; v_cell_missing := 0; m := NULL;
      SELECT * INTO m FROM public.marks WHERE term_id=a.term_id AND learner_id=l.id AND subject_id=a.subject_id;
      SELECT COALESCE(jsonb_object_agg(assessment_key,mark),'{}'::jsonb) INTO v_values FROM public.assessment_marks WHERE term_id=a.term_id AND learner_id=l.id AND subject_id=a.subject_id;
      FOREACH v_key IN ARRAY v_keys LOOP
        IF v_key IN ('bot','mid','eot') THEN
          IF m.id IS NULL OR to_jsonb(m)->>v_key IS NULL THEN v_cell_missing := v_cell_missing+1; END IF;
        ELSIF v_values->>v_key IS NULL THEN v_cell_missing := v_cell_missing+1;
        END IF;
      END LOOP;
      v_missing := v_missing+v_cell_missing;
      IF v_cell_missing=0 THEN v_complete := v_complete+1; END IF;
    END LOOP;
  ELSE
    FOR l IN SELECT id FROM public.nursery_learners WHERE school_id=a.school_id AND class_id=a.nursery_class_id AND status='active' AND (a.nursery_stream_id IS NULL OR stream_id=a.nursery_stream_id) LOOP
      v_total := v_total+1; n := NULL;
      SELECT * INTO n FROM public.nursery_assessments WHERE term_id=a.term_id AND learner_id=l.id AND learning_area_id=a.learning_area_id;
      IF n.id IS NULL OR n.grade IS NULL THEN v_missing := v_missing+1; ELSE v_complete := v_complete+1; END IF;
    END LOOP;
  END IF;
  RETURN jsonb_build_object('total_learners',v_total,'complete_learners',v_complete,'missing_cells',v_missing);
END $$;
REVOKE ALL ON FUNCTION public.marks_entry_assignment_progress(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.marks_entry_assignment_progress(uuid) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.marks_entry_submit(_assignment_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE a public.marks_entry_assignments%rowtype; s public.marks_entry_submissions%rowtype; p jsonb;
BEGIN
  SELECT * INTO a FROM public.marks_entry_assignments WHERE id=_assignment_id AND teacher_id=public.marks_entry_current_teacher() FOR UPDATE;
  IF a.id IS NULL OR NOT public.marks_entry_assignment_writable(a.id,a.term_id) THEN RAISE EXCEPTION 'This assignment is locked, past its deadline, or not authorised'; END IF;
  p := public.marks_entry_assignment_progress(a.id);
  IF (p->>'missing_cells')::integer > 0 THEN RAISE EXCEPTION 'Complete % missing assessment cell(s) before submitting',p->>'missing_cells'; END IF;
  INSERT INTO public.marks_entry_submissions (school_id,assignment_id,teacher_id,status,submitted_at)
  VALUES (a.school_id,a.id,a.teacher_id,'submitted',now())
  ON CONFLICT (assignment_id) DO UPDATE SET status='submitted',submitted_at=now(),reviewed_by=NULL,reviewed_at=NULL,review_note=NULL,unlocked_at=NULL
  RETURNING * INTO s;
  INSERT INTO public.marks_entry_submission_events (school_id,submission_id,actor_id,action) VALUES (a.school_id,s.id,auth.uid(),'submit');
  RETURN jsonb_build_object('submission_id',s.id,'status',s.status,'progress',p);
END $$;
REVOKE ALL ON FUNCTION public.marks_entry_submit(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.marks_entry_submit(uuid) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.marks_entry_review(_submission_id uuid, _action text, _note text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE s public.marks_entry_submissions%rowtype; v_status text; v_note text := NULLIF(left(btrim(COALESCE(_note,'')),2000),'');
BEGIN
  IF NOT public.marks_entry_is_admin() THEN RAISE EXCEPTION 'Only administrators can review submissions'; END IF;
  SELECT * INTO s FROM public.marks_entry_submissions WHERE id=_submission_id AND school_id=public.current_user_school_id() FOR UPDATE;
  IF s.id IS NULL THEN RAISE EXCEPTION 'Submission not found'; END IF;
  IF _action NOT IN ('approve','reject','return','unlock') THEN RAISE EXCEPTION 'Invalid review action'; END IF;
  IF _action='approve' THEN
    IF s.status<>'submitted' THEN RAISE EXCEPTION 'Only submitted work can be approved'; END IF;
    v_status='approved';
  ELSIF _action='reject' THEN
    IF s.status<>'submitted' THEN RAISE EXCEPTION 'Only submitted work can be rejected'; END IF;
    IF v_note IS NULL THEN RAISE EXCEPTION 'Give the teacher a reason'; END IF;
    v_status='rejected';
  ELSE
    IF s.status NOT IN ('submitted','approved') THEN RAISE EXCEPTION 'This submission is not locked'; END IF;
    IF v_note IS NULL THEN RAISE EXCEPTION 'Give the teacher a reason'; END IF;
    v_status='returned';
  END IF;
  UPDATE public.marks_entry_submissions SET status=v_status,reviewed_by=auth.uid(),reviewed_at=now(),review_note=v_note,
    unlocked_at=CASE WHEN _action='unlock' THEN now() ELSE unlocked_at END WHERE id=s.id RETURNING * INTO s;
  INSERT INTO public.marks_entry_submission_events (school_id,submission_id,actor_id,action,note) VALUES (s.school_id,s.id,auth.uid(),_action,v_note);
  RETURN jsonb_build_object('submission_id',s.id,'status',s.status);
END $$;
REVOKE ALL ON FUNCTION public.marks_entry_review(uuid,text,text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.marks_entry_review(uuid,text,text) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.marks_entry_overview(_term_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE a record; s public.marks_entry_submissions%rowtype; v_items jsonb := '[]'::jsonb; p jsonb;
BEGIN
  IF NOT (public.marks_entry_is_admin() OR public.marks_entry_current_teacher() IS NOT NULL) THEN RAISE EXCEPTION 'Not authorised'; END IF;
  FOR a IN
    SELECT a.*,t.full_name AS teacher_name,COALESCE(c.name,nc.name) AS class_name,
      COALESCE(st.name,nst.name) AS stream_name,COALESCE(sub.name,na.name) AS subject_name
    FROM public.marks_entry_assignments a
    JOIN public.teachers t ON t.id=a.teacher_id
    LEFT JOIN public.classes c ON c.id=a.class_id LEFT JOIN public.nursery_classes nc ON nc.id=a.nursery_class_id
    LEFT JOIN public.streams st ON st.id=a.stream_id LEFT JOIN public.nursery_streams nst ON nst.id=a.nursery_stream_id
    LEFT JOIN public.subjects sub ON sub.id=a.subject_id LEFT JOIN public.nursery_learning_areas na ON na.id=a.learning_area_id
    WHERE a.term_id=_term_id AND a.school_id=public.current_user_school_id()
      AND (public.marks_entry_is_admin() OR a.teacher_id=public.marks_entry_current_teacher())
    ORDER BY t.full_name,class_name,subject_name
  LOOP
    s := NULL; SELECT * INTO s FROM public.marks_entry_submissions WHERE assignment_id=a.id;
    p := public.marks_entry_assignment_progress(a.id);
    v_items := v_items || jsonb_build_object(
      'assignment_id',a.id,'teacher_id',a.teacher_id,'teacher_name',a.teacher_name,'level',a.level,
      'class_id',COALESCE(a.class_id,a.nursery_class_id),'class_name',a.class_name,
      'stream_id',COALESCE(a.stream_id,a.nursery_stream_id),'stream_name',a.stream_name,
      'subject_id',COALESCE(a.subject_id,a.learning_area_id),'subject_name',a.subject_name,
      'academic_year',a.academic_year,'term_id',a.term_id,'deadline_at',a.deadline_at,
      'allow_edit',a.allow_edit,'centralised_entry_allowed',a.centralised_entry_allowed,
      'submission_id',s.id,'status',COALESCE(s.status,'not_started'),'submitted_at',s.submitted_at,
      'reviewed_at',s.reviewed_at,'review_note',s.review_note,'unlocked_at',s.unlocked_at,
      'total_learners',p->'total_learners','complete_learners',p->'complete_learners','missing_cells',p->'missing_cells'
    );
  END LOOP;
  RETURN v_items;
END $$;
REVOKE ALL ON FUNCTION public.marks_entry_overview(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.marks_entry_overview(uuid) TO authenticated, service_role;
