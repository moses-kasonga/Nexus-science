# Student account retention worker

This Edge Function is invoked only by a separately configured Production cron job. Do not enable the schedule until the Production URL, Vault token hash, SMTP secrets, and end-to-end dry runs have been verified.

## Security

- JWT verification is disabled only for this worker endpoint because it uses a separate 256-bit bearer secret.
- The worker verifies the supplied `x-retention-cron-secret` against a SHA-256 hash in a private database table.
- The plaintext cron secret is stored only in Supabase Vault. It is never placed in Git, Vercel environment variables, or browser code.
- The Supabase service-role key is read from the Edge Runtime environment and is never returned to the client.
- Student deletion is re-authorized immediately before the Auth Admin delete call.
- Delivery errors are retried. A deletion deadline is not started until SMTP accepts the warning message.

## Required Edge Function secrets

Configure these in the **Production Supabase project** under Edge Function secrets:

- `SMTP_HOST` — normally `smtp.gmail.com`
- `SMTP_PORT` — `465` or `587`
- `SMTP_USER` — sender mailbox
- `SMTP_PASS` — mailbox app password or SMTP credential
- `FEEDBACK_FROM_EMAIL` — must match `SMTP_USER`
- `APP_ORIGIN` — exact HTTPS origin `https://nexus-science-rho.vercel.app`

Do not copy Production credentials into Staging. Do not commit these values. Supabase injects `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` into the Edge Runtime.

## Retention behavior

- Activity is based on the latest successful Auth sign-in or Auth session refresh; never-used accounts use their creation time.
- The warning is queued after six days without activity.
- The deletion deadline is no earlier than seven days after last activity and no earlier than 24 hours after SMTP accepts the warning.
- A fresh sign-in/session refresh cancels an active notice.
- Only student accounts are eligible. Teaching assignments, course ownership, teacher-invitation creation, unverified email, and role changes suspend or exclude the account.
- After Auth deletion, free-text and personal records are erased; quantitative assessment history and revoked enrollment records are retained under a random pseudonymous UUID.

If SMTP secrets are absent or invalid, the case remains in a retry state and no deletion is performed.


## Production activation gate

- Keep the cron job disabled until SMTP delivery has been tested, the Production Edge Function secrets are present, the Vault bearer token is registered, and a no-deletion worker test has succeeded.
- The current Production admin Edge Function allows only the Production alias and the current Production deployment hostname; Staging/Preview origins are not allowed.
- Never reuse Staging Vault secrets, publishable keys, or function environment values in Production.
