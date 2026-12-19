ALTER TABLE public.marks ADD COLUMN draft_values jsonb, ADD COLUMN draft_assignment_id uuid, ADD COLUMN draft_by uuid;
ALTER TABLE public.nursery_assessments ADD COLUMN draft_values jsonb, ADD COLUMN draft_assignment_id uuid, ADD COLUMN draft_by uuid;
CREATE INDEX marks_draft_assignment_idx ON public.marks(draft_assignment_id);
CREATE INDEX nursery_draft_assignment_idx ON public.nursery_assessments(draft_assignment_id);
CREATE OR REPLACE FUNCTION public.marks_entry_guard_delete() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
BEGIN
 IF TG_TABLE_NAME='teachers' AND EXISTS(SELECT 1 FROM public.marks_entry_assignments WHERE teacher_id=OLD.id) THEN RAISE EXCEPTION 'Disable this teacher account instead; marks-entry history must be preserved'; END IF;
 IF TG_TABLE_NAME='marks_entry_assignments' AND EXISTS(SELECT 1 FROM public.marks_entry_submissions WHERE assignment_id=OLD.id) THEN RAISE EXCEPTION 'Turn off editing instead; submission history must be preserved'; END IF;
 RETURN OLD;
END $$;
REVOKE ALL ON FUNCTION public.marks_entry_guard_delete() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER marks_entry_teacher_preserve BEFORE DELETE ON public.teachers FOR EACH ROW EXECUTE FUNCTION public.marks_entry_guard_delete();
CREATE TRIGGER marks_entry_assignment_preserve BEFORE DELETE ON public.marks_entry_assignments FOR EACH ROW EXECUTE FUNCTION public.marks_entry_guard_delete();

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
    IF NOT public.marks_entry_is_admin() AND v_mark.draft_assignment_id = v_assignment.id THEN v_values := v_values || COALESCE(v_mark.draft_values,'{}'::jsonb) || v_changes; END IF;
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
    IF NOT public.marks_entry_is_admin() THEN
      INSERT INTO public.marks(school_id,term_id,learner_id,subject_id,draft_values,draft_assignment_id,draft_by,created_device_id,updated_device_id)
      VALUES(v_school,_term_id,v_learner.id,v_subject.id,v_values,v_assignment.id,auth.uid(),v_device,v_device)
      ON CONFLICT(term_id,learner_id,subject_id) DO UPDATE SET draft_values=EXCLUDED.draft_values,draft_assignment_id=EXCLUDED.draft_assignment_id,draft_by=EXCLUDED.draft_by,updated_device_id=EXCLUDED.updated_device_id;
      v_saved:=v_saved+1; CONTINUE;
    END IF;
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
    IF NOT public.marks_entry_is_admin() THEN
      INSERT INTO public.nursery_assessments(school_id,term_id,learner_id,learning_area_id,draft_values,draft_assignment_id,draft_by,created_device_id,updated_device_id)
      VALUES(v_school,_term_id,v_learner.id,(r->>'learning_area_id')::uuid,jsonb_build_object('grade',v_grade,'comment',v_comment),v_assignment.id,auth.uid(),v_device,v_device)
      ON CONFLICT(learner_id,term_id,learning_area_id) DO UPDATE SET draft_values=EXCLUDED.draft_values,draft_assignment_id=EXCLUDED.draft_assignment_id,draft_by=EXCLUDED.draft_by,updated_device_id=EXCLUDED.updated_device_id;
      v_saved:=v_saved+1; CONTINUE;
    END IF;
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
END $$;CREATE OR REPLACE FUNCTION public.marks_entry_publish(_assignment_id uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE a public.marks_entry_assignments; m public.marks; n public.nursery_assessments; v jsonb; k text; g public.grading_scales; total_value numeric;
BEGIN
 SELECT * INTO a FROM public.marks_entry_assignments WHERE id=_assignment_id;
 IF NOT public.marks_entry_admin_for(a.school_id) THEN RAISE EXCEPTION 'Not authorised to publish marks'; END IF;
 IF a.level='primary' THEN
  FOR m IN SELECT * FROM public.marks WHERE draft_assignment_id=a.id FOR UPDATE LOOP
   v:=m.draft_values;
   total_value:=public.marks_entry_final_mark(a.school_id,v);
   SELECT * INTO g FROM public.grading_scales WHERE school_id=a.school_id AND total_value>=min_mark AND total_value<=max_mark ORDER BY sort_order LIMIT 1;
   UPDATE public.marks SET bot=(v->>'bot')::numeric,mid=(v->>'mid')::numeric,eot=(v->>'eot')::numeric,total=total_value,grade=g.grade,points=g.points,remark=g.remark,teacher_initials=(SELECT initials FROM public.teachers WHERE id=a.teacher_id),draft_values=NULL,draft_assignment_id=NULL WHERE id=m.id;
   FOR k IN SELECT jsonb_object_keys(v) LOOP
    IF k IN ('bot','mid','eot') THEN CONTINUE; END IF;
    INSERT INTO public.assessment_marks(school_id,term_id,learner_id,subject_id,assessment_key,mark) VALUES(a.school_id,a.term_id,m.learner_id,a.subject_id,k,(v->>k)::numeric)
    ON CONFLICT(term_id,learner_id,subject_id,assessment_key) DO UPDATE SET mark=EXCLUDED.mark;
   END LOOP;
  END LOOP;
 ELSE
  FOR n IN SELECT * FROM public.nursery_assessments WHERE draft_assignment_id=a.id FOR UPDATE LOOP
   UPDATE public.nursery_assessments SET grade=n.draft_values->>'grade',comment=n.draft_values->>'comment',draft_values=NULL,draft_assignment_id=NULL WHERE id=n.id;
  END LOOP;
 END IF;
END $$;
REVOKE ALL ON FUNCTION public.marks_entry_publish(uuid) FROM PUBLIC,anon,authenticated;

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
    PERFORM public.marks_entry_publish(s.assignment_id);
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