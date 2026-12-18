import { dirname, join } from 'node:path';
import { type AiTask, aiModels } from './coach/models.ts';
import type { OffsiteConfig } from './offsite.ts';

export interface Config {
  env: 'development' | 'test' | 'production';
  host: string;
  port: number;
  dbPath: string;
  jwtSecret: string;
  codePepper: string;
  /** Optional dedicated key for TOTP secrets at rest (#930): new writes are `v2:`, `v1:` (HKDF of CODE_PEPPER) is re-encrypted on read. */
  totpKey?: string;
  appleBundleIds: string[];
  accessTtlSec: number;
  refreshTtlDays: number;
  mail: {
    transport: 'console' | 'smtp' | 'ses';
    smtpUrl?: string;
    /** SES HTTPS API (regions without an SMTP endpoint, e.g. eu-central-2). */
    ses?: { region: string; accessKeyId: string; secretAccessKey: string };
    from: string;
  };
  appName: string;
  /** Where the invite page (#745) sends friends to get the app: App Store once live, TestFlight public link until then. */
  inviteAppUrl: string;
  appStoreId: string;
  authRateLimitPerMin: number;
  /** Sign in with Apple server-to-server (code exchange + token revocation). Unset → skipped. */
  /**
   * `twoStep` (APPLE_TWO_STEP=on): Sign in with Apple also asks for the authenticator code when the member turned 2-step
   * on. Off by default until the app handles `mfa_required` on the Apple path (it does on password sign-in).
   */
  appleSignIn: { teamId?: string; keyId?: string; privateKey?: string; clientId?: string; twoStep: boolean };
  /** Reject passwords found in Have I Been Pwned (k-anonymity range API). */
  hibpCheck: boolean;
  /** Interval of the expired codes / refresh tokens purge job (0 disables the timer). */
  purgeIntervalMin: number;
  /** Receives community reports (App Store 1.2). Unset → reports are stored only. */
  moderationEmail?: string;
  /** APNs token auth (.p8 with Apple Push Notifications service enabled). Unset → remote push skipped (#69). */
  apns: { teamId?: string; keyId?: string; privateKey?: string };
  /** Workout chat (#381): ANTHROPIC_API_KEY unset → the chat answers 503 and the app hides it. COACH_CHAT_DAILY_LIMIT messages per member per day. */
  coachChat: { apiKey?: string; workspaceId?: string; dailyLimit: number; models: Record<AiTask, string> };
  /** AI_DAILY_LIMIT: paid model calls (coach chat + gym scan + food scan) across all members per UTC day. */
  aiDailyLimit: number;
  /**
   * Cost guardrails (#1168): AI_DAILY_BUDGET_USD / AI_MONTHLY_BUDGET_USD estimated US$ (Claude + Polly) per UTC day /
   * month, 0 = no $ cap; at 100 % paid AI answers "busy". POLLY_DAILY_CHARS: Polly characters per UTC day. Alerts at
   * 50/80/100 % go to COST_ALERT_EMAIL (else LEGAL_EMAIL / MODERATION_EMAIL).
   */
  costBudget: { dailyUsd: number; monthlyUsd: number; pollyDailyChars: number; alertTo?: string; label: string };
  /** MODERATION_DAILY_LIMIT: AI moderation checks across all members per UTC day, a pool apart from `aiDailyLimit` (#920). */
  moderationDailyLimit: number;
  /**
   * Studio coach voices (#395): Amazon Polly neural. POLLY_ACCESS_KEY_ID/POLLY_SECRET_ACCESS_KEY, else the SES keys (the
   * IAM user needs polly:SynthesizeSpeech); POLLY_REGION (default eu-central-1). Recordings cached in `cacheDir`.
   */
  coachVoices: { polly?: { region: string; accessKeyId: string; secretAccessKey: string }; cacheDir?: string };
  /** In-app subscriptions (#126). SUBSCRIPTIONS=off|preview|enforced (default off: nothing shown or locked). */
  subscriptions: {
    mode: 'off' | 'preview' | 'enforced';
    productIds: string[];
    /** SUBSCRIPTION_TESTS=on (staging only): fake purchases without Apple and a per-account mode, for testing Pro. */
    tests: boolean;
    /** SUBSCRIPTION_TEST_EMAILS (#924): only these accounts may use test mode. Unset: everyone in dev/test, nobody on a deployed server. */
    testEmails?: string[];
    /** Sandbox / TestFlight purchases unlock Pro (#432). SUBSCRIPTION_SANDBOX=on|off; default off on production without tests. */
    sandbox: boolean;
  };
  /** Who runs the app, shown on /privacy, /terms and /support (#125). Unset → placeholder text the owner must fill. */
  /** Member problem reports (#467): also opened as GitHub issues when a token (Issues: write) is set. */
  reports: { githubToken?: string; githubRepo: string };
  legal: { operator?: string; address?: string; email?: string; law: string; venue?: string };
  /** Passkeys (#257): relying party = the API host the app has in its Associated Domains (webcredentials:). */
  webauthn: { rpId: string; origins: string[] };
  /** Apple team id, for /.well-known/apple-app-site-association (passkeys). */
  appleTeamId?: string;
  /** Daily SQLite backups (#310) in `dir` (default `<db dir>/backups` in production; BACKUP_DIR=off disables). */
  backup: { dir?: string; keepDays: number };
  /** Encrypted off-site copy (#313): Fly Tigris bucket (secrets set by `flyctl storage create`) + BACKUP_KEY. Unset → off. */
  offsite?: OffsiteConfig;
  /**
   * TLS in this process (#1159): certificate from Let's Encrypt for `hosts` (TLS_HOSTS), served on `port` when Fly
   * passes raw TCP through. Unset = Fly's edge terminates TLS as before.
   */
  tls?: { hosts: string[]; port: number; proxyProtocol: boolean; dir: string; directory: string };
  /**
   * Over-the-air config and content packs (#583): `dir` holds `config.json` + `packs/*.json` (shipped in the image, so
   * staging gets them first and Promote to production takes the same files). CONTENT_SIGNING_KEY (base64 Ed25519
   * PKCS#8 DER) signs `/v1/app-config`; unset → unsigned, the app then checks pack hashes only.
   */
  remote: { dir: string; signingKey?: string };
}

/** Public host of the production API (`fly.production.toml`). */
export const PRODUCTION_HOST = 'workout.monkeygrade.cloud';

/** Whole number ≥ 1, else `dflt`: a typo must not turn into NaN days and prune every backup (#432). */
export const positiveInt = (v: string | undefined, dflt: number): number => {
  const n = Number(v);
  return v !== undefined && v.trim() !== '' && Number.isInteger(n) && n >= 1 ? n : dflt;
};

const required = (name: string, env: NodeJS.ProcessEnv, prod: boolean, dev: string): string => {
  const v = env[name];
  if (v) return v;
  if (prod) throw new Error(`Missing required env ${name}`);
  return dev;
};

const subscriptionMode = (v?: string): Config['subscriptions']['mode'] => {
  const m = (v ?? 'off').toLowerCase();
  if (m !== 'off' && m !== 'preview' && m !== 'enforced') throw new Error('SUBSCRIPTIONS must be off, preview or enforced');
  return m;
};

const backupDir = (env: NodeJS.ProcessEnv, prod: boolean, dbPath: string): string | undefined => {
  const v = env.BACKUP_DIR;
  if (v && ['off', '0', 'false', 'no'].includes(v.toLowerCase())) return undefined;
  if (v) return v;
  return prod && dbPath !== ':memory:' ? join(dirname(dbPath), 'backups') : undefined;
};

const totpKey = (env: NodeJS.ProcessEnv): string | undefined => {
  const v = env.TOTP_KEY;
  if (!v) return undefined;
  if (v.length < 32) throw new Error('TOTP_KEY must be ≥ 32 chars');
  return v;
};

const pollyCreds = (env: NodeJS.ProcessEnv) => {
  if (['off', '0', 'false', 'no'].includes((env.POLLY ?? '').toLowerCase())) return undefined;
  const accessKeyId = env.POLLY_ACCESS_KEY_ID || env.SES_ACCESS_KEY_ID;
  const secretAccessKey = env.POLLY_SECRET_ACCESS_KEY || env.SES_SECRET_ACCESS_KEY;
  return accessKeyId && secretAccessKey ? { region: env.POLLY_REGION ?? 'eu-central-1', accessKeyId, secretAccessKey } : undefined;
};

export const loadConfig = (env: NodeJS.ProcessEnv = process.env): Config => {
  const mode = (env.NODE_ENV ?? 'development') as Config['env'];
  const prod = mode === 'production';
  const sesCreds =
    env.SES_ACCESS_KEY_ID && env.SES_SECRET_ACCESS_KEY
      ? { region: env.SES_REGION ?? 'eu-central-2', accessKeyId: env.SES_ACCESS_KEY_ID, secretAccessKey: env.SES_SECRET_ACCESS_KEY }
      : undefined;
  const transport = (env.MAIL_TRANSPORT ?? (sesCreds ? 'ses' : prod ? 'smtp' : 'console')) as Config['mail']['transport'];
  if (transport === 'smtp' && !env.SMTP_URL) throw new Error('MAIL_TRANSPORT=smtp requires SMTP_URL');
  if (transport === 'ses' && !sesCreds) throw new Error('MAIL_TRANSPORT=ses requires SES_ACCESS_KEY_ID and SES_SECRET_ACCESS_KEY');
  // Fake purchases unlock Pro for anyone (#712): never on the production host, whatever the env file says.
  if (env.SUBSCRIPTION_TESTS === 'on') {
    const hosts = [env.WEBAUTHN_RP_ID, ...(env.WEBAUTHN_ORIGINS ?? '').split(',')].map((h) => (h ?? '').trim().replace(/^https?:\/\//, '').replace(/[/:].*$/, '').toLowerCase());
    if (hosts.includes(PRODUCTION_HOST)) throw new Error(`SUBSCRIPTION_TESTS=on is not allowed on ${PRODUCTION_HOST}`);
  }
  const jwtSecret = required('JWT_SECRET', env, prod, 'dev-only-jwt-secret-change-me-0123456789');
  if (prod && jwtSecret.length < 32) throw new Error('JWT_SECRET must be ≥ 32 chars');
  return {
    env: mode,
    host: env.HOST ?? '0.0.0.0',
    port: Number(env.PORT ?? 8080),
    dbPath: env.DB_PATH ?? (prod ? '/data/app.db' : './data/dev.db'),
    jwtSecret,
    codePepper: required('CODE_PEPPER', env, prod, 'dev-only-code-pepper'),
    totpKey: totpKey(env),
    appleBundleIds: (env.APPLE_BUNDLE_IDS ?? 'Com.app.MonkeyWorkout,Com.app.MonkeyWorkout.dev')
      .split(',')
      .map((s) => s.trim())
      .filter(Boolean),
    accessTtlSec: Number(env.ACCESS_TTL_SEC ?? 900),
    refreshTtlDays: Number(env.REFRESH_TTL_DAYS ?? 60),
    mail: { transport, smtpUrl: env.SMTP_URL, ses: sesCreds, from: env.MAIL_FROM ?? 'MonkeyWorkout <no-reply@localhost>' },
    appName: env.APP_NAME ?? 'MonkeyWorkout',
    inviteAppUrl: env.INVITE_APP_URL ?? 'https://testflight.apple.com/join/cRjD9cQu',
    /** App Store app ID for `/app` (#1113): Smart App Banner + App Store button. */
    appStoreId: env.APP_STORE_ID ?? '6819971090',
    authRateLimitPerMin: Number(env.AUTH_RATE_LIMIT_PER_MIN ?? 10),
    appleSignIn: {
      teamId: env.APPLE_TEAM_ID || undefined,
      keyId: env.APPLE_KEY_ID || undefined,
      // .p8 contents; literal "\n" sequences (single-line secrets) are turned back into newlines.
      privateKey: env.APPLE_PRIVATE_KEY ? env.APPLE_PRIVATE_KEY.replace(/\\n/g, '\n') : undefined,
      clientId: env.APPLE_CLIENT_ID || undefined,
      twoStep: env.APPLE_TWO_STEP === 'on',
    },
    // On by default, off in tests; HIBP_CHECK=0 disables, HIBP_CHECK=1 forces on.
    hibpCheck: env.HIBP_CHECK !== undefined ? !['0', 'false', 'off', 'no'].includes(env.HIBP_CHECK.toLowerCase()) : mode !== 'test',
    purgeIntervalMin: Number(env.PURGE_INTERVAL_MIN ?? 60),
    moderationEmail: env.MODERATION_EMAIL || undefined,
    apns: {
      teamId: env.APNS_TEAM_ID || env.APPLE_TEAM_ID || undefined,
      keyId: env.APNS_KEY_ID || undefined,
      privateKey: env.APNS_PRIVATE_KEY ? env.APNS_PRIVATE_KEY.replace(/\\n/g, '\n') : undefined,
    },
    coachVoices: {
      polly: pollyCreds(env),
      cacheDir: env.COACH_VOICE_DIR || (prod && (env.DB_PATH ?? '/data/app.db') !== ':memory:' ? join(dirname(env.DB_PATH ?? '/data/app.db'), 'coach-voices') : undefined),
    },
    coachChat: {
      apiKey: env.ANTHROPIC_API_KEY || undefined,
      workspaceId: env.ANTHROPIC_WORKSPACE_ID || undefined,
      dailyLimit: Number(env.COACH_CHAT_DAILY_LIMIT ?? 20),
      models: aiModels(env),
    },
    aiDailyLimit: Number(env.AI_DAILY_LIMIT ?? 500),
    moderationDailyLimit: Number(env.MODERATION_DAILY_LIMIT ?? 1000),
    costBudget: {
      dailyUsd: Number(env.AI_DAILY_BUDGET_USD ?? 25),
      monthlyUsd: Number(env.AI_MONTHLY_BUDGET_USD ?? 300),
      pollyDailyChars: Number(env.POLLY_DAILY_CHARS ?? 300_000),
      alertTo: env.COST_ALERT_EMAIL || env.LEGAL_EMAIL || env.MODERATION_EMAIL || undefined,
      label: env.FLY_APP_NAME || mode,
    },
    subscriptions: {
      mode: subscriptionMode(env.SUBSCRIPTIONS),
      productIds: (env.SUBSCRIPTION_PRODUCT_IDS ?? 'monkeyworkout.pro.weekly,monkeyworkout.pro.monthly,monkeyworkout.pro.yearly,monkeyworkout.pro.lifetime')
        .split(',')
        .map((s) => s.trim())
        .filter(Boolean),
      tests: env.SUBSCRIPTION_TESTS === 'on',
      testEmails: env.SUBSCRIPTION_TEST_EMAILS !== undefined || prod
        ? (env.SUBSCRIPTION_TEST_EMAILS ?? '').split(',').map((e) => e.trim().toLowerCase()).filter(Boolean)
        : undefined,
      sandbox: env.SUBSCRIPTION_SANDBOX ? env.SUBSCRIPTION_SANDBOX === 'on' : !prod || env.SUBSCRIPTION_TESTS === 'on',
    },
    reports: {
      githubToken: env.GITHUB_REPORTS_TOKEN || undefined,
      githubRepo: env.GITHUB_REPORTS_REPO || 'jeanyves-figiel/Gym-Workout',
    },
    legal: {
      operator: env.LEGAL_OPERATOR || undefined,
      address: env.LEGAL_ADDRESS || undefined,
      email: env.LEGAL_EMAIL || env.MODERATION_EMAIL || undefined,
      law: env.LEGAL_LAW || 'Switzerland',
      venue: env.LEGAL_VENUE || undefined,
    },
    webauthn: {
      rpId: env.WEBAUTHN_RP_ID || 'localhost',
      origins: (env.WEBAUTHN_ORIGINS || `https://${env.WEBAUTHN_RP_ID || 'localhost'}${env.WEBAUTHN_RP_ID ? '' : ',http://localhost:7443'}`)
        .split(',')
        .map((s) => s.trim())
        .filter(Boolean),
    },
    appleTeamId: env.APPLE_TEAM_ID || undefined,
    backup: {
      dir: backupDir(env, prod, env.DB_PATH ?? (prod ? '/data/app.db' : './data/dev.db')),
      keepDays: positiveInt(env.BACKUP_KEEP_DAYS, 7),
    },
    offsite:
      env.AWS_ENDPOINT_URL_S3 && env.BUCKET_NAME && env.AWS_ACCESS_KEY_ID && env.AWS_SECRET_ACCESS_KEY && env.BACKUP_KEY
        ? {
            endpoint: env.AWS_ENDPOINT_URL_S3,
            bucket: env.BUCKET_NAME,
            region: env.AWS_REGION || 'auto',
            accessKeyId: env.AWS_ACCESS_KEY_ID,
            secretAccessKey: env.AWS_SECRET_ACCESS_KEY,
            passphrase: env.BACKUP_KEY,
            keepDays: positiveInt(env.BACKUP_OFFSITE_DAYS, 30),
            // Hourly encrypted copies (#923): at most an hour of data lost if the volume goes. BACKUP_OFFSITE_HOURS=0 turns them off.
            keepHours: env.BACKUP_OFFSITE_HOURS === '0' ? 0 : positiveInt(env.BACKUP_OFFSITE_HOURS, 48),
          }
        : undefined,
    tls: env.TLS_HOSTS?.trim()
      ? {
          hosts: env.TLS_HOSTS.split(',').map((h) => h.trim().toLowerCase()).filter(Boolean),
          port: Number(env.TLS_PORT ?? 8443),
          proxyProtocol: env.TLS_PROXY_PROTOCOL !== 'off',
          dir: env.TLS_DIR || join(dirname(env.DB_PATH ?? (prod ? '/data/app.db' : './data/dev.db')), 'tls'),
          directory: env.ACME_DIRECTORY || 'https://acme-v02.api.letsencrypt.org/directory',
        }
      : undefined,
    remote: { dir: env.CONTENT_DIR || join(import.meta.dirname, '..', 'content'), signingKey: env.CONTENT_SIGNING_KEY || undefined },
  };
};
