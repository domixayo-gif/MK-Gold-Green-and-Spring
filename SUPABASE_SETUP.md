# MK Gold Supabase setup

This repository hosts a static public website and a Supabase-backed staff portal. The website can be deployed on GitHub Pages without Supabase credentials; staff attendance and the visitor register require the Supabase database setup below.

## 1. Configure GitHub Actions secrets

In the repository, open **Settings → Secrets and variables → Actions → New repository secret** and add:

- `SUPABASE_ACCESS_TOKEN`: a Supabase personal access token.
- `SUPABASE_DB_PASSWORD`: the database password for project `bstihqcxjotojkwdmdnf`.

Never put either value in source code, a public issue, or a chat message.

## 2. Apply the database migration

After merging this change, open **Actions → Deploy Supabase database → Run workflow**. The workflow applies the versioned SQL migration in `supabase/migrations/`.

The migration creates/ensures:
- Staff profiles and attendance tables with row-level security.
- Employee-only access to personal attendance and admin-only access to the full attendance report.
- Atomic clock-in and clock-out RPCs that prevent multiple open shifts for one employee.
- A staff-only visitor register with check-in and check-out records, plus administrator-only record deletion for retention requests.

The migration is designed to preserve existing records. Review the SQL before applying it to any production database.

## 3. Create the first administrator

The first administrator must be bootstrapped manually in the Supabase SQL Editor. First create the owner's account in **Authentication → Users** (invite the owner or create the account securely). Then run the following SQL, replacing the name and email:

```sql
insert into public.staff_profiles (id, full_name, role, is_active)
select id, 'OWNER FULL NAME', 'admin', true
from auth.users
where lower(email) = lower('OWNER_EMAIL')
on conflict (id) do update
set full_name = excluded.full_name,
    role = 'admin',
    is_active = true;
```

Run it only for the genuine business owner/admin account. Do not make employees administrators.

## 4. Deploy the employee-creation Edge Function

The existing **Deploy Employee Function** workflow deploys `create-employee`. Run it from **Actions** after confirming `SUPABASE_ACCESS_TOKEN` is configured. The function verifies the caller's authenticated staff profile and requires the admin role before creating an employee.

## 5. Verify the live system

Use a test employee account first:
1. Sign in to `/staff.html`.
2. Clock in, refresh, and confirm the open shift remains visible.
3. Clock out and confirm the record shows both timestamps.
4. Register a test visitor and check that the visitor appears in the register.
5. Check the visitor out and confirm the departure time appears.
6. Confirm a normal employee cannot see the all-staff attendance report or create employee accounts.
7. Confirm a signed-out visitor cannot open the staff data.

Do not use real employee or visitor personal data for the first test.

## Privacy and operations

- Visitor records include name, optional phone, purpose, optional host/notes, and arrival/departure times.
- The business operator must choose and communicate a retention period, review access periodically, and use the administrator-only Delete control to remove records when no longer needed.
- Avoid recording identity-document numbers, bank details, health information, or other sensitive details in visitor notes.
- This migration does not automatically create the first administrator or deploy itself. Both are deliberate operator-controlled steps.
