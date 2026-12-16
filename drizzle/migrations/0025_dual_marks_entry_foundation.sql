CREATE TABLE public.marks_entry_settings (
  school_id uuid PRIMARY KEY REFERENCES public.schools(id) ON DELETE CASCADE,
  mode text NOT NULL DEFAULT 'centralised' CHECK (mode IN ('centralised','teacher_based')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
REVOKE ALL ON public.marks_entry_settings FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.marks_entry_settings TO authenticated;
GRANT INSERT, UPDATE ON public.marks_entry_settings TO authenticated;
GRANT ALL ON public.marks_entry_settings TO service_role;
ALTER TABLE public.marks_entry_settings ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.teachers ADD COLUMN user_id uuid;
ALTER TABLE public.teachers ADD COLUMN account_disabled_at timestamptz;
CREATE UNIQUE INDEX teachers_school_user_unique ON public.teachers (school_id, user_id) WHERE user_id IS NOT NULL;
CREATE INDEX teachers_user_idx ON public.teachers (user_id) WHERE user_id IS NOT NULL;

CREATE TABLE public.marks_entry_assignments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  school_id uuid NOT NULL REFERENCES public.schools(id) ON DELETE CASCADE,
  teacher_id uuid NOT NULL REFERENCES public.teachers(id) ON DELETE CASCADE,
  level text NOT NULL CHECK (level IN ('primary','nursery')),
  academic_year integer NOT NULL CHECK (academic_year BETWEEN 2000 AND 2100),
  term_id uuid NOT NULL REFERENCES public.terms(id) ON DELETE CASCADE,
  class_id uuid REFERENCES public.classes(id) ON DELETE CASCADE,
  stream_id uuid REFERENCES public.streams(id) ON DELETE CASCADE,
  subject_id uuid REFERENCES public.subjects(id) ON DELETE CASCADE,
  nursery_class_id uuid REFERENCES public.nursery_classes(id) ON DELETE CASCADE,
  nursery_stream_id uuid REFERENCES public.nursery_streams(id) ON DELETE CASCADE,
  learning_area_id uuid REFERENCES public.nursery_learning_areas(id) ON DELETE CASCADE,
  centralised_entry_allowed boolean NOT NULL DEFAULT false,
  allow_edit boolean NOT NULL DEFAULT true,
  deadline_at timestamptz,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (
    (level = 'primary' AND class_id IS NOT NULL AND subject_id IS NOT NULL AND nursery_class_id IS NULL AND nursery_stream_id IS NULL AND learning_area_id IS NULL)
    OR
    (level = 'nursery' AND nursery_class_id IS NOT NULL AND learning_area_id IS NOT NULL AND class_id IS NULL AND stream_id IS NULL AND subject_id IS NULL)
  )
);
REVOKE ALL ON public.marks_entry_assignments FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.marks_entry_assignments TO authenticated;
GRANT ALL ON public.marks_entry_assignments TO service_role;
ALTER TABLE public.marks_entry_assignments ENABLE ROW LEVEL SECURITY;
CREATE UNIQUE INDEX marks_entry_assignment_primary_unique ON public.marks_entry_assignments
  (teacher_id, term_id, class_id, COALESCE(stream_id, '00000000-0000-0000-0000-000000000000'::uuid), subject_id) WHERE level = 'primary';
CREATE UNIQUE INDEX marks_entry_assignment_nursery_unique ON public.marks_entry_assignments
  (teacher_id, term_id, nursery_class_id, COALESCE(nursery_stream_id, '00000000-0000-0000-0000-000000000000'::uuid), learning_area_id) WHERE level = 'nursery';
CREATE INDEX marks_entry_assignments_school_term_idx ON public.marks_entry_assignments (school_id, term_id);
CREATE INDEX marks_entry_assignments_teacher_idx ON public.marks_entry_assignments (teacher_id, term_id);
CREATE INDEX marks_entry_assignments_subject_idx ON public.marks_entry_assignments (subject_id);
CREATE INDEX marks_entry_assignments_learning_area_idx ON public.marks_entry_assignments (learning_area_id);

CREATE TABLE public.marks_entry_submissions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  school_id uuid NOT NULL REFERENCES public.schools(id) ON DELETE CASCADE,
  assignment_id uuid NOT NULL UNIQUE REFERENCES public.marks_entry_assignments(id) ON DELETE CASCADE,
  teacher_id uuid NOT NULL REFERENCES public.teachers(id) ON DELETE CASCADE,
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','submitted','approved','rejected','returned')),
  submitted_at timestamptz,
  reviewed_by uuid,
  reviewed_at timestamptz,
  review_note text,
  unlocked_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
REVOKE ALL ON public.marks_entry_submissions FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.marks_entry_submissions TO authenticated;
GRANT ALL ON public.marks_entry_submissions TO service_role;
ALTER TABLE public.marks_entry_submissions ENABLE ROW LEVEL SECURITY;
CREATE INDEX marks_entry_submissions_school_status_idx ON public.marks_entry_submissions (school_id, status);
CREATE INDEX marks_entry_submissions_teacher_idx ON public.marks_entry_submissions (teacher_id);

CREATE TABLE public.marks_entry_submission_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  school_id uuid NOT NULL REFERENCES public.schools(id) ON DELETE CASCADE,
  submission_id uuid NOT NULL REFERENCES public.marks_entry_submissions(id) ON DELETE CASCADE,
  actor_id uuid,
  action text NOT NULL CHECK (action IN ('draft','submit','approve','reject','return','unlock')),
  note text,
  created_at timestamptz NOT NULL DEFAULT now()
);
REVOKE ALL ON public.marks_entry_submission_events FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.marks_entry_submission_events TO authenticated;
GRANT ALL ON public.marks_entry_submission_events TO service_role;
ALTER TABLE public.marks_entry_submission_events ENABLE ROW LEVEL SECURITY;
CREATE INDEX marks_entry_submission_events_submission_idx ON public.marks_entry_submission_events (submission_id, created_at DESC);

CREATE TABLE public.marks_entry_audit_log (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  school_id uuid NOT NULL REFERENCES public.schools(id) ON DELETE CASCADE,
  table_name text NOT NULL CHECK (table_name IN ('marks','assessment_marks','nursery_assessments')),
  record_id uuid NOT NULL,
  term_id uuid,
  learner_id uuid,
  subject_id uuid,
  learning_area_id uuid,
  actor_id uuid,
  action text NOT NULL CHECK (action IN ('insert','update','delete')),
  old_values jsonb,
  new_values jsonb,
  device_id text,
  created_at timestamptz NOT NULL DEFAULT now()
);
REVOKE ALL ON public.marks_entry_audit_log FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.marks_entry_audit_log TO authenticated;
GRANT ALL ON public.marks_entry_audit_log TO service_role;
ALTER TABLE public.marks_entry_audit_log ENABLE ROW LEVEL SECURITY;
CREATE INDEX marks_entry_audit_school_created_idx ON public.marks_entry_audit_log (school_id, created_at DESC);
CREATE INDEX marks_entry_audit_record_idx ON public.marks_entry_audit_log (table_name, record_id, created_at DESC);

ALTER TABLE public.marks
  ADD COLUMN created_by uuid,
  ADD COLUMN updated_by uuid,
  ADD COLUMN created_device_id text,
  ADD COLUMN updated_device_id text,
  ADD COLUMN revision bigint NOT NULL DEFAULT 1;
ALTER TABLE public.assessment_marks
  ADD COLUMN created_by uuid,
  ADD COLUMN updated_by uuid,
  ADD COLUMN created_device_id text,
  ADD COLUMN updated_device_id text,
  ADD COLUMN revision bigint NOT NULL DEFAULT 1;
ALTER TABLE public.nursery_assessments
  ADD COLUMN created_by uuid,
  ADD COLUMN updated_by uuid,
  ADD COLUMN created_device_id text,
  ADD COLUMN updated_device_id text,
  ADD COLUMN revision bigint NOT NULL DEFAULT 1;

CREATE OR REPLACE FUNCTION public.marks_entry_is_admin()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT public.is_super_admin() OR (
    public.current_user_school_id() IS NOT NULL
    AND public.has_role(auth.uid(), 'admin'::public.app_role)
  )
$$;
REVOKE ALL ON FUNCTION public.marks_entry_is_admin() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.marks_entry_is_admin() TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.marks_entry_current_teacher()
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT t.id FROM public.teachers t
  WHERE t.user_id = auth.uid() AND t.school_id = public.current_user_school_id()
    AND t.account_disabled_at IS NULL
  LIMIT 1
$$;
REVOKE ALL ON FUNCTION public.marks_entry_current_teacher() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.marks_entry_current_teacher() TO authenticated, service_role;

CREATE POLICY marks_entry_settings_read ON public.marks_entry_settings FOR SELECT TO authenticated
  USING (school_id = public.current_user_school_id() OR public.is_super_admin());
CREATE POLICY marks_entry_settings_insert ON public.marks_entry_settings FOR INSERT TO authenticated
  WITH CHECK (school_id = public.current_user_school_id() AND public.marks_entry_is_admin());
CREATE POLICY marks_entry_settings_update ON public.marks_entry_settings FOR UPDATE TO authenticated
  USING (school_id = public.current_user_school_id() AND public.marks_entry_is_admin())
  WITH CHECK (school_id = public.current_user_school_id() AND public.marks_entry_is_admin());
CREATE TRIGGER marks_entry_settings_updated BEFORE UPDATE ON public.marks_entry_settings
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

CREATE POLICY marks_entry_assignments_read ON public.marks_entry_assignments FOR SELECT TO authenticated
  USING (public.marks_entry_is_admin() OR teacher_id = public.marks_entry_current_teacher());
CREATE POLICY marks_entry_assignments_insert ON public.marks_entry_assignments FOR INSERT TO authenticated
  WITH CHECK (school_id = public.current_user_school_id() AND public.marks_entry_is_admin());
CREATE POLICY marks_entry_assignments_update ON public.marks_entry_assignments FOR UPDATE TO authenticated
  USING (school_id = public.current_user_school_id() AND public.marks_entry_is_admin())
  WITH CHECK (school_id = public.current_user_school_id() AND public.marks_entry_is_admin());
CREATE POLICY marks_entry_assignments_delete ON public.marks_entry_assignments FOR DELETE TO authenticated
  USING (school_id = public.current_user_school_id() AND public.marks_entry_is_admin());
CREATE TRIGGER marks_entry_assignments_updated BEFORE UPDATE ON public.marks_entry_assignments
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

CREATE POLICY marks_entry_submissions_read ON public.marks_entry_submissions FOR SELECT TO authenticated
  USING (public.marks_entry_is_admin() OR teacher_id = public.marks_entry_current_teacher());
CREATE POLICY marks_entry_submission_events_read ON public.marks_entry_submission_events FOR SELECT TO authenticated
  USING (public.marks_entry_is_admin() OR EXISTS (
    SELECT 1 FROM public.marks_entry_submissions s
    WHERE s.id = submission_id AND s.teacher_id = public.marks_entry_current_teacher()
  ));
CREATE POLICY marks_entry_audit_read ON public.marks_entry_audit_log FOR SELECT TO authenticated
  USING (public.marks_entry_is_admin() OR actor_id = auth.uid());

DROP POLICY IF EXISTS tenant_select_teachers ON public.teachers;
CREATE POLICY tenant_select_teachers ON public.teachers FOR SELECT TO authenticated
  USING (public.marks_entry_is_admin() OR user_id = auth.uid());

CREATE OR REPLACE FUNCTION public.marks_entry_can_read_primary(_term_id uuid, _learner_id uuid, _subject_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.marks_entry_assignments a
    JOIN public.learners l ON l.school_id = a.school_id AND l.id = _learner_id
    JOIN public.subjects s ON s.school_id = a.school_id AND s.id = _subject_id
    JOIN public.terms t ON t.school_id = a.school_id AND t.id = _term_id
    WHERE a.teacher_id = public.marks_entry_current_teacher()
      AND a.school_id = public.current_user_school_id()
      AND a.level = 'primary' AND a.term_id = _term_id AND a.academic_year = t.year
      AND a.class_id = l.class_id AND a.class_id = s.class_id AND a.subject_id = _subject_id
      AND (a.stream_id IS NULL OR a.stream_id = l.stream_id)
  )
$$;
REVOKE ALL ON FUNCTION public.marks_entry_can_read_primary(uuid,uuid,uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.marks_entry_can_read_primary(uuid,uuid,uuid) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.marks_entry_can_read_nursery(_term_id uuid, _learner_id uuid, _learning_area_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.marks_entry_assignments a
    JOIN public.nursery_learners l ON l.school_id = a.school_id AND l.id = _learner_id
    JOIN public.terms t ON t.school_id = a.school_id AND t.id = _term_id
    WHERE a.teacher_id = public.marks_entry_current_teacher()
      AND a.school_id = public.current_user_school_id()
      AND a.level = 'nursery' AND a.term_id = _term_id AND a.academic_year = t.year
      AND a.nursery_class_id = l.class_id AND a.learning_area_id = _learning_area_id
      AND (a.nursery_stream_id IS NULL OR a.nursery_stream_id = l.stream_id)
  )
$$;
REVOKE ALL ON FUNCTION public.marks_entry_can_read_nursery(uuid,uuid,uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.marks_entry_can_read_nursery(uuid,uuid,uuid) TO authenticated, service_role;

DROP POLICY IF EXISTS tenant_select_marks ON public.marks;
CREATE POLICY tenant_select_marks ON public.marks FOR SELECT TO authenticated
  USING (public.marks_entry_is_admin() OR public.marks_entry_can_read_primary(term_id, learner_id, subject_id));
DROP POLICY IF EXISTS "assessment_marks school select" ON public.assessment_marks;
CREATE POLICY "assessment_marks school select" ON public.assessment_marks FOR SELECT TO authenticated
  USING (public.marks_entry_is_admin() OR public.marks_entry_can_read_primary(term_id, learner_id, subject_id));
DROP POLICY IF EXISTS tenant_select_nursery_assessments ON public.nursery_assessments;
CREATE POLICY tenant_select_nursery_assessments ON public.nursery_assessments FOR SELECT TO authenticated
  USING (public.marks_entry_is_admin() OR public.marks_entry_can_read_nursery(term_id, learner_id, learning_area_id));

DROP POLICY IF EXISTS tenant_select_learners ON public.learners;
CREATE POLICY tenant_select_learners ON public.learners FOR SELECT TO authenticated
  USING (public.marks_entry_is_admin() OR EXISTS (
    SELECT 1 FROM public.marks_entry_assignments a
    WHERE a.teacher_id = public.marks_entry_current_teacher() AND a.level = 'primary'
      AND a.class_id = learners.class_id AND (a.stream_id IS NULL OR a.stream_id = learners.stream_id)
  ));
DROP POLICY IF EXISTS tenant_select_nursery_learners ON public.nursery_learners;
CREATE POLICY tenant_select_nursery_learners ON public.nursery_learners FOR SELECT TO authenticated
  USING (public.marks_entry_is_admin() OR EXISTS (
    SELECT 1 FROM public.marks_entry_assignments a
    WHERE a.teacher_id = public.marks_entry_current_teacher() AND a.level = 'nursery'
      AND a.nursery_class_id = nursery_learners.class_id
      AND (a.nursery_stream_id IS NULL OR a.nursery_stream_id = nursery_learners.stream_id)
  ));
DROP POLICY IF EXISTS tenant_select_classes ON public.classes;
CREATE POLICY tenant_select_classes ON public.classes FOR SELECT TO authenticated
  USING (public.marks_entry_is_admin() OR EXISTS (
    SELECT 1 FROM public.marks_entry_assignments a
    WHERE a.teacher_id = public.marks_entry_current_teacher() AND a.class_id = classes.id
  ));
DROP POLICY IF EXISTS tenant_select_streams ON public.streams;
CREATE POLICY tenant_select_streams ON public.streams FOR SELECT TO authenticated
  USING (public.marks_entry_is_admin() OR EXISTS (
    SELECT 1 FROM public.marks_entry_assignments a
    WHERE a.teacher_id = public.marks_entry_current_teacher() AND a.class_id = streams.class_id
      AND (a.stream_id IS NULL OR a.stream_id = streams.id)
  ));
DROP POLICY IF EXISTS tenant_select_subjects ON public.subjects;
CREATE POLICY tenant_select_subjects ON public.subjects FOR SELECT TO authenticated
  USING (public.marks_entry_is_admin() OR EXISTS (
    SELECT 1 FROM public.marks_entry_assignments a
    WHERE a.teacher_id = public.marks_entry_current_teacher() AND a.subject_id = subjects.id
  ));
DROP POLICY IF EXISTS tenant_select_nursery_classes ON public.nursery_classes;
CREATE POLICY tenant_select_nursery_classes ON public.nursery_classes FOR SELECT TO authenticated
  USING (public.marks_entry_is_admin() OR EXISTS (
    SELECT 1 FROM public.marks_entry_assignments a
    WHERE a.teacher_id = public.marks_entry_current_teacher() AND a.nursery_class_id = nursery_classes.id
  ));
DROP POLICY IF EXISTS tenant_select_nursery_streams ON public.nursery_streams;
CREATE POLICY tenant_select_nursery_streams ON public.nursery_streams FOR SELECT TO authenticated
  USING (public.marks_entry_is_admin() OR EXISTS (
    SELECT 1 FROM public.marks_entry_assignments a
    WHERE a.teacher_id = public.marks_entry_current_teacher() AND a.nursery_class_id = nursery_streams.class_id
      AND (a.nursery_stream_id IS NULL OR a.nursery_stream_id = nursery_streams.id)
  ));
DROP POLICY IF EXISTS tenant_select_nursery_learning_areas ON public.nursery_learning_areas;
CREATE POLICY tenant_select_nursery_learning_areas ON public.nursery_learning_areas FOR SELECT TO authenticated
  USING (public.marks_entry_is_admin() OR EXISTS (
    SELECT 1 FROM public.marks_entry_assignments a
    WHERE a.teacher_id = public.marks_entry_current_teacher() AND a.learning_area_id = nursery_learning_areas.id
  ));
DROP POLICY IF EXISTS tenant_select_terms ON public.terms;
CREATE POLICY tenant_select_terms ON public.terms FOR SELECT TO authenticated
  USING (public.marks_entry_is_admin() OR EXISTS (
    SELECT 1 FROM public.marks_entry_assignments a
    WHERE a.teacher_id = public.marks_entry_current_teacher() AND a.term_id = terms.id
  ));

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['school_info','classes','streams','subjects','teachers','terms','grading_scales','division_rules','comment_templates','houses','report_cards','nursery_classes','nursery_streams','nursery_learning_areas','nursery_grade_colors','nursery_report_cards'] LOOP
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', 'tenant_update_' || t, t);
    EXECUTE format('CREATE POLICY %I ON public.%I FOR UPDATE TO authenticated USING (public.marks_entry_is_admin()) WITH CHECK (public.marks_entry_is_admin())', 'tenant_update_' || t, t);
  END LOOP;
END $$;

DROP POLICY IF EXISTS tenant_select_report_cards ON public.report_cards;
CREATE POLICY tenant_select_report_cards ON public.report_cards FOR SELECT TO authenticated USING (public.marks_entry_is_admin());
DROP POLICY IF EXISTS tenant_select_nursery_report_cards ON public.nursery_report_cards;
CREATE POLICY tenant_select_nursery_report_cards ON public.nursery_report_cards FOR SELECT TO authenticated USING (public.marks_entry_is_admin());

CREATE OR REPLACE FUNCTION public.marks_entry_attribution()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    NEW.created_by := auth.uid();
    NEW.updated_by := auth.uid();
    NEW.revision := 1;
  ELSE
    NEW.created_by := OLD.created_by;
    NEW.created_device_id := OLD.created_device_id;
    NEW.updated_by := auth.uid();
    NEW.revision := OLD.revision + 1;
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.marks_entry_attribution() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.marks_entry_audit()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v record; v_action text := lower(TG_OP);
BEGIN
  IF TG_OP = 'DELETE' THEN v := OLD; ELSE v := NEW; END IF;
  INSERT INTO public.marks_entry_audit_log (
    school_id, table_name, record_id, term_id, learner_id, subject_id, learning_area_id,
    actor_id, action, old_values, new_values, device_id
  ) VALUES (
    v.school_id, TG_TABLE_NAME, v.id, v.term_id, v.learner_id,
    CASE WHEN TG_TABLE_NAME IN ('marks','assessment_marks') THEN v.subject_id ELSE NULL END,
    CASE WHEN TG_TABLE_NAME = 'nursery_assessments' THEN v.learning_area_id ELSE NULL END,
    auth.uid(), v_action,
    CASE WHEN TG_OP IN ('UPDATE','DELETE') THEN to_jsonb(OLD) ELSE NULL END,
    CASE WHEN TG_OP IN ('INSERT','UPDATE') THEN to_jsonb(NEW) ELSE NULL END,
    v.updated_device_id
  );
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;
REVOKE ALL ON FUNCTION public.marks_entry_audit() FROM PUBLIC, anon, authenticated;

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['marks','assessment_marks','nursery_assessments'] LOOP
    EXECUTE format('CREATE TRIGGER marks_entry_attribution_%s BEFORE INSERT OR UPDATE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.marks_entry_attribution()', t, t);
    EXECUTE format('CREATE TRIGGER marks_entry_audit_%s AFTER INSERT OR UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.marks_entry_audit()', t, t);
  END LOOP;
END $$;

INSERT INTO public.marks_entry_settings (school_id)
SELECT id FROM public.schools ON CONFLICT (school_id) DO NOTHING;
