ALTER TABLE public.lesson_assets
  DROP CONSTRAINT IF EXISTS lesson_assets_object_path_course_lesson_check,
  DROP CONSTRAINT IF EXISTS lesson_assets_type_mime_size_check;

ALTER TABLE public.lesson_assets
  ADD CONSTRAINT lesson_assets_object_path_course_lesson_check
  CHECK (
    length(object_path) <= 1024
    AND object_path LIKE course_id::text || '/' || lesson_id::text || '/%'
  ),
  ADD CONSTRAINT lesson_assets_type_mime_size_check
  CHECK (
    (asset_type='image'
      AND mime_type IN ('image/jpeg','image/png','image/webp','image/avif')
      AND file_size BETWEEN 1 AND 5242880)
    OR
    (asset_type='pdf'
      AND mime_type='application/pdf'
      AND file_size BETWEEN 1 AND 20971520)
    OR
    (asset_type='video'
      AND mime_type IN ('video/mp4','video/webm')
      AND file_size BETWEEN 1 AND 52428800)
  );

DROP POLICY IF EXISTS lesson_assets_teacher_update ON public.lesson_assets;
REVOKE UPDATE ON TABLE public.lesson_assets FROM authenticated;

ALTER POLICY lesson_assets_read_course_access
  ON public.lesson_assets
  USING (
    public.current_user_is_admin()
    OR public.is_course_teacher(course_id)
    OR EXISTS (
      SELECT 1
      FROM public.lessons l
      WHERE l.id=lesson_assets.lesson_id
        AND l.course_id=lesson_assets.course_id
        AND l.published=true
        AND public.has_course_access(lesson_assets.course_id)
    )
  );

ALTER POLICY lesson_assets_teacher_insert
  ON public.lesson_assets
  WITH CHECK (
    created_by=(SELECT auth.uid())
    AND (
      public.current_user_is_admin()
      OR public.is_assigned_teacher(course_id)
    )
    AND EXISTS (
      SELECT 1
      FROM public.lessons l
      WHERE l.id=lesson_assets.lesson_id
        AND l.course_id=lesson_assets.course_id
    )
  );

ALTER POLICY lesson_assets_teacher_delete
  ON public.lesson_assets
  USING (
    public.current_user_is_admin()
    OR public.is_assigned_teacher(course_id)
  );

DROP POLICY IF EXISTS lesson_assets_storage_teacher_insert ON storage.objects;
CREATE POLICY lesson_assets_storage_teacher_insert
ON storage.objects
FOR INSERT TO authenticated
WITH CHECK (
  bucket_id='lesson-assets'
  AND EXISTS (
    SELECT 1
    FROM public.lessons l
    WHERE l.course_id::text=(storage.foldername(name))[1]
      AND l.id::text=(storage.foldername(name))[2]
  )
  AND (
    public.current_user_is_admin()
    OR EXISTS (
      SELECT 1
      FROM public.lessons l
      JOIN public.course_teachers ct ON ct.course_id=l.course_id
      JOIN public.profiles teacher_profile ON teacher_profile.id=ct.teacher_id
      WHERE l.course_id::text=(storage.foldername(name))[1]
        AND l.id::text=(storage.foldername(name))[2]
        AND ct.teacher_id=(SELECT auth.uid())
        AND teacher_profile.role='teacher'
    )
  )
);

DROP POLICY IF EXISTS lesson_assets_storage_teacher_delete ON storage.objects;
CREATE POLICY lesson_assets_storage_teacher_delete
ON storage.objects
FOR DELETE TO authenticated
USING (
  bucket_id='lesson-assets'
  AND (
    public.current_user_is_admin()
    OR EXISTS (
      SELECT 1
      FROM public.lessons l
      JOIN public.course_teachers ct ON ct.course_id=l.course_id
      JOIN public.profiles teacher_profile ON teacher_profile.id=ct.teacher_id
      WHERE l.course_id::text=(storage.foldername(name))[1]
        AND l.id::text=(storage.foldername(name))[2]
        AND ct.teacher_id=(SELECT auth.uid())
        AND teacher_profile.role='teacher'
    )
  )
);

DROP POLICY IF EXISTS lesson_assets_storage_teacher_update ON storage.objects;
