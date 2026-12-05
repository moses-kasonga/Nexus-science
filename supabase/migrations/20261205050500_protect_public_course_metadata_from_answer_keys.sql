-- Course metadata is readable with published courses, so it must never
-- contain assessment answer keys. Actual assessments remain in protected tables.

alter table public.courses
  add constraint courses_learning_metadata_no_answer_keys
  check (
    not (
      learning_metadata ?| array[
        'assessment_questions',
        'answer_key',
        'answer_keys',
        'correct_answers',
        'expected_answer',
        'expected_answers'
      ]
    )
  );
