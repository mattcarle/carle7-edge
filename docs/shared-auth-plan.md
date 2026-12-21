# Plan: shared authentication for the carle7.com apps

Status: proposal, not started. Written 2026-12-18.

## Goal

One account per person, held by a single identity provider (IdP), used by every app on carle7.com
(bp-monitor, energytracker, wordwang, portfolio-tracker). Each app stops keeping its own password
table, registration, verification and reset flows. Passkeys/biometric login is then set up once, at
the IdP, instead of once per app.

## Current state

| App | Auth today | Spring Boot |
|---|---|---|
| bp-monitor | Own `app_user` table, email self-registration, verify/reset emails (Resend), bcrypt | 3.5.7 |
| energytracker (x2 instances) | Own `AppUserDetailsService`, no email/self-registration; tied to a personal Octopus account | 4.1.0 |
| wordwang | Single no-name admin account (players are anonymous) | 4.1.1 |
| portfolio-tracker | Own `AppUserDetailsService`, Postgres | 3.5.7 |

All use Spring Security form login with per-app, path-scoped session and CSRF cookies. That
isolation stays.

## Design

### Components
- **IdP** on its own hostname, e.g. `auth.carle7.com`, behind the existing carle7-edge Caddy. It
  owns: user id (`sub`), email, name, password hash, email verification, password reset, passkeys.
- **Each app** becomes an OIDC client (`spring-boot-starter-oauth2-client`, `oauth2Login`),
  replacing `formLogin`. Works on both Boot 3.5 and 4.x. Sessions remain per app and path-scoped.
- **App data stays in the apps**, keyed by the IdP's `sub`. bp-monitor's date of birth, gender,
  time zone and all readings remain in its own database; the IdP never holds health data.

### Account versus app access
- An **account** is one per person, created once at the IdP.
- **App access** is decided by each app:
  - **Open apps (bp-monitor):** access = having a local profile. On first login with no profile,
    the app shows a short first-time page (date of birth, gender, time zone; name prefilled) and
    creates the profile. No separate registration and no second password. This also covers people
    who registered elsewhere before bp-monitor existed.
  - **Restricted apps (energytracker, wordwang admin):** require an IdP role
    (`energytracker-admin`, `wordwang-admin`). Logged-in users without it see "You don't have access
    to this app". Roles are assigned by hand at the IdP.
  - **portfolio-tracker:** decide per its audience (open or role-gated); same two patterns.
- Self-registration at the IdP therefore never grants access to a restricted app.

### Choice of IdP
- **Keycloak**: full-featured, Java, mature, supports importing bcrypt hashes. Needs roughly
  0.5-1 GB RAM.
- **Lighter alternatives** (Authentik, Zitadel, etc.) if memory is the constraint.
- Not recommended: writing our own on Spring Authorization Server (ongoing security burden).
- **Server headroom (checked 2026-12-18):** 7.5 GB total, ~2.4 GB available. The two energytracker
  apps use ~1.5 GB each (energytracker2 is no longer on the landing page, so retiring it would free
  most of what Keycloak needs). Decide before starting: retire energytracker2, or choose a lighter
  IdP, or cap Keycloak's heap.

### Known trade-offs
- **Single point of failure:** if the IdP is down nobody can log in (existing sessions keep
  working). It is also the database that most needs backing up. The host is already a single
  machine, so this adds a dependency, not a new class of risk.
- **Email enumeration:** registering with an existing email reveals that the account exists.
  bp-monitor's own register flow currently avoids this (and `forgot-password` was just fixed to
  match). Options: accept it on a small personal site, or use verify-first registration plus rate
  limiting if the chosen IdP supports it.
- **Role changes** only show in a user's token after their next login.
- **Passkeys** may sync across a person's devices via iCloud/Google, depending on platform.

## Migration

1. **bp-monitor users:** import emails and bcrypt hashes into the IdP (or force a password reset).
   Add an `external_id` (`sub`) column to `app_user`; link existing rows by verified email at first
   login.
2. **Other apps:** create IdP accounts (with real emails) for the energytracker and wordwang admins
   and map their current admin roles to IdP roles. Link portfolio-tracker users by email.
3. **bp-monitor keeps a local copy of each user's email** (refreshed on login) because the reminder
   job runs without a session.
4. **Remove from bp-monitor** once cut over: registration, verification, forgot/reset password,
   the auth-token table and its mail templates. Mail for those moves to the IdP (SMTP via Resend).

## Edge and infrastructure
- DNS record for `auth.carle7.com`; Caddy site block in carle7-edge with automatic TLS.
- IdP container joins the `carle7-edge` network; its database (Postgres preferred) gets a named
  volume and a backup job.
- IdP SMTP settings use the Resend key, supplied via `.env`, never committed.

## Local development
- A dev compose file (in a shared repo: carle7-edge or a new `carle7-auth`) runs the IdP on
  `localhost:8180` plus Mailpit for verification/reset emails.
- The IdP imports a committed `realm-dev.json` on start: clients with each app's local redirect
  URLs (exact port and path prefix, e.g. `https://localhost:5174/bp-monitor/*`), roles, and test
  users (`admin` with all roles, `alice` with none, `bob` with no bp-monitor profile).
- Each app's dev profile sets `issuer-uri` to the local realm; production sets it by environment
  variable.
- Passkeys work on `localhost`. They do not work on a bare LAN IP (WebAuthn needs a hostname), so
  phone testing needs a local hostname and a certificate covering it.
- Tests do not need the IdP: use Spring Security's test support to simulate an OIDC user with chosen
  roles (same style as `ApiAccessControlTest`), plus one or two end-to-end tests against a real IdP
  container run separately.
- No "dev login bypass": a bypass left on in production is a serious hole; seeded users are as fast.

## Phases

1. **Decide** IdP product and server headroom (retire energytracker2 or choose a lighter IdP).
2. **Stand up the IdP**: DNS, Caddy, database and backups, SMTP, branding, realm with clients and
   roles; local dev compose and `realm-dev.json`.
3. **bp-monitor first** (most account logic): oauth2Login, first-time profile page, `sub` linking,
   user import, remove the old account flows, update tests.
4. **Passkeys**: enable at the IdP; verify on iPhone Safari and Android Chrome.
5. **energytracker**: oauth2Login plus role check; map admin users.
6. **wordwang** admin: oauth2Login plus role check.
7. **portfolio-tracker**: oauth2Login plus access rule.
8. **Clean up**: delete old password tables and dead code in each app; document the new flow.

Each app cuts over independently, so the others are unaffected until their turn.

## Open decisions
- Which IdP, and what to do about server memory.
- Whether portfolio-tracker is open or role-gated.
- Accept the email-enumeration trade-off at the IdP, or require verify-first registration.
- Whether to build passkeys into the first IdP release or add them after bp-monitor is migrated.
