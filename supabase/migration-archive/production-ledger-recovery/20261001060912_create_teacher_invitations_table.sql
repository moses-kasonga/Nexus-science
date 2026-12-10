CREATE TABLE IF NOT EXISTS public.teacher_invitations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  email text NOT NULL,
  token_hash text NOT NULL UNIQUE,
  expires_at timestamptz NOT NULL,
  used_at timestamptz,
  revoked_at timestamptz,
  created_by uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS teacher_invitations_email_idx
ON public.teacher_invitations (email);

CREATE INDEX IF NOT EXISTS teacher_invitations_expires_idx
ON public.teacher_invitations (expires_at);

ALTER TABLE public.teacher_invitations ENABLE ROW LEVEL SECURITY;